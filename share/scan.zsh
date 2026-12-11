# airlock repository scan (F7): files in a cloned repo that run code or steer
# an agent without you asking. Sourced inside a workspace (`al scan`, banner)
# and used by `airlock scan <client>` on the host, which runs the collecting
# part inside the client's sandbox and only reads its output.
#
# This is a warning layer. Approvals are recorded by hash OUTSIDE the sandbox
# (~/.config/airlock/state/<client>.scan); the workspace only sees a read-only
# copy in .airlock/zsh/scan-approved, so it cannot approve anything itself.
#
# Limits: files ignored by git are only seen at the top of a repo, and in
# .git/hooks; `quick` (the banner) looks at the top of each repo only.

# quick|full [repo dir...] -> one line per finding: sha <TAB> key <TAB> kind <TAB> detail
#   key  = path below repos/ (with #… for a part of a file)
#   sha  = sha256 of what was looked at, `info` (presence only) or `-` (cannot be approved)
_al_scan_raw() {
  emulate -L zsh; setopt extended_glob null_glob
  local mode=$1; shift
  local base=$AIRLOCK_ROOT/repos tab=$'\t' nl=$'\n' nul=$'\0'
  local -a repos=("$@")
  (( $# )) || repos=($base/*/.git(N:h) $base/*/*/.git(N:h))
  (( ${#repos} )) || return 0

  local -a fkey fpath fkind fdet     # hashed by content
  local -a tkey ttext tkind tdet     # hashed by a text (link target, setting, matching lines)
  local -a okey okind osha odet      # no hash
  local -a pkgs                      # package.json candidates
  local r f g key kind det txt hp hd res gtxt= k v n
  local -a cand more small

  f=${GIT_CONFIG_GLOBAL:-$HOME/.gitconfig}
  [[ -f $f ]] && gtxt=$(<$f) 2>/dev/null
  for r in $repos; do
    [[ -d $r ]] || continue
    cand=($r/.envrc $r/.mcp.json $r/.claude/settings.json $r/.claude/settings.local.json $r/.vscode/tasks.json)
    more=($r/package.json)
    if [[ $mode == full ]]; then
      # tracked and untracked-but-not-ignored files further down
      for g in ${(ps:\0:)"$(git -c core.fsmonitor=false -C $r ls-files -co --exclude-standard -z -- \
          ':(glob)**/.envrc' ':(glob)**/.mcp.json' ':(glob)**/.claude/settings.json' \
          ':(glob)**/.claude/settings.local.json' ':(glob)**/.vscode/tasks.json' ':(glob)**/package.json' 2>/dev/null)"}; do
        [[ -n $g ]] || continue
        [[ ${g:t} == package.json ]] && more+=($r/$g) || cand+=($r/$g)
      done
    fi
    pkgs+=($more)

    # hooks git runs by itself; .git may be a file (worktree), then there are none here
    [[ -d $r/.git/hooks ]] && cand+=($r/.git/hooks/*~*.sample(N^/))
    # core.hooksPath moves them elsewhere (husky). git itself says where: the
    # setting can sit in an included file or in the client's global gitconfig.
    # Without the word in either config there is nothing to ask (saves a fork).
    txt=
    [[ -f $r/.git/config && ! -L $r/.git/config ]] && txt=$(<$r/.git/config) 2>/dev/null
    if [[ ! -d $r/.git || -L $r/.git/config || -e $r/.git/config.worktree || -L $r/.git/config.worktree \
          || $gtxt$txt == (#i)*(hookspath|include|worktreeconfig)* ]]; then
      hp=$(git -c core.fsmonitor=false -C $r config --type=path --get core.hooksPath 2>/dev/null); n=$?
      if (( n > 1 )); then      # 1 = not set; anything else: git could not read the config
        okey+=("${r#$base/}/.git/config#hooksPath"); okind+=("git hooks path"); osha+=(-); odet+=("git cannot read this repo's config, look at it by hand")
      elif [[ -n $hp ]]; then
        tkey+=("${r#$base/}/.git/config#hooksPath"); ttext+=("$hp"); tkind+=("git hooks path"); tdet+=("$hp")
        [[ $hp == /* ]] && hd=$hp || hd=$r/$hp
        [[ -d $hd ]] && cand+=($hd/*(N^/))
      fi
    fi

    for f in ${(u)cand}; do
      [[ -e $f || -L $f ]] || continue
      key=${f#$base/}
      [[ $key == /* ]] && key="${r#$base/}/.git/config#hooksPath:$f"     # a hooks path outside the repo
      case $key in
        */.envrc)                 kind="direnv" ;;
        */.mcp.json)              kind="MCP servers" ;;
        */.claude/settings*.json) kind="Claude settings" ;;
        */.vscode/tasks.json)     kind="VS Code tasks" ;;
        *)                        kind="git hook" ;;
      esac
      if [[ $key == *[[:cntrl:]\\]* ]]; then
        okey+=("${key//[[:cntrl:]]/?}"); okind+=("$kind"); osha+=(-); odet+=("unusual file name, look at it by hand")
      elif [[ -L $f ]]; then
        # A link inside the repo is compared by the content behind it (or the
        # target could change unnoticed). Anything else is never read and can
        # never be approved: it may point outside the repo.
        res=${f:A}
        if [[ -f $res && $res == ${r:A}/* && $res != *[[:cntrl:]\\]* ]]; then
          fkey+=("$key"); fpath+=("$res"); fkind+=("$kind"); fdet+=("symlink to $(readlink $f 2>/dev/null)")
        else
          okey+=("$key"); okind+=("$kind"); osha+=(-); odet+=("symlink to $(readlink $f 2>/dev/null), outside the repo: cannot be approved")
        fi
      elif [[ -f $f ]]; then
        det=
        small=($f(N.Lk-512))
        if [[ $kind == (Claude settings|MCP servers) ]] && (( ${#small} )); then
          txt=$(<$f) 2>/dev/null
          for g in hooks permissions env apiKeyHelper statusLine enableAllProjectMcpServers enabledMcpjsonServers; do
            [[ $kind == Claude* && $txt == *\"$g\"* ]] && det+="${det:+, }$g"
          done
          [[ $kind == MCP* && $txt == *\"command\"* ]] && det+="${det:+, }starts commands"
          [[ $kind == MCP* && $txt == *\"url\"* ]] && det+="${det:+, }remote servers"
        fi
        fkey+=("$key"); fpath+=("$f"); fkind+=("$kind"); fdet+=("$det")
      fi
    done

    # presence only: these steer an agent, but change too often to approve by hash
    for f in $r/CLAUDE.md $r/AGENTS.md; do
      [[ -e $f || -L $f ]] && { okey+=("${f#$base/}"); okind+=("agent instructions"); osha+=(info); odet+=("") }
    done
  done

  # package.json: the scripts npm runs by itself on install. Read as JSON
  # (plutil), not by matching text: a key can be written with \u escapes or sit
  # on another line than its value. Whenever that reading is not certain, the
  # whole file is compared instead.
  local -a life=(preinstall install postinstall prepublish preprepare prepare postprepare) found
  local whole pairs
  for f in ${(u)pkgs}; do
    [[ -f $f && ! -L $f && $f != *[[:cntrl:]\\]* ]] || continue
    small=($f(N.Lk-1024))
    (( ${#small} )) || { fkey+=("${f#$base/}"); fpath+=("$f"); fkind+=("package.json"); fdet+=("too large to read the scripts, whole file compared"); continue }
    txt=$(<$f) 2>/dev/null
    found=() whole= pairs=
    for k in $life; do
      v=${txt//\"$k\"/}; n=$(( (${#txt} - ${#v}) / (${#k} + 2) ))
      (( n )) && found+=($k)
      (( n > 1 )) && whole="\"$k\" appears more than once"
    done
    # \u escapes can spell a key a second time, and a second "scripts" block
    # would win in npm: no extracting then, the whole file is compared
    [[ $txt == *\\u* ]] && { found=($life); whole="has \\u escapes" }
    v=${txt//\"scripts\"/}
    (( ${#found} && ${#txt} - ${#v} > 9 )) && whole="\"scripts\" appears more than once"
    (( ${#found} )) || continue
    if [[ -z $whole ]]; then
      if [[ ! -x /usr/bin/plutil ]]; then whole="no JSON reader here"
      else
        for k in $found; do
          v=$(/usr/bin/plutil -extract scripts.$k raw -o - -- $f 2>/dev/null) && pairs+="${pairs:+$nl}$k: $v"
        done
        [[ -z $pairs ]] && ! /usr/bin/plutil -convert json -o /dev/null -- $f &>/dev/null && whole="not valid JSON"
      fi
    fi
    if [[ -n $whole ]]; then
      fkey+=("${f#$base/}"); fpath+=("$f"); fkind+=("package.json"); fdet+=("$whole, whole file compared")
    elif [[ -n $pairs ]]; then
      tkey+=("${f#$base/}#scripts"); ttext+=("$pairs"); tkind+=("npm lifecycle scripts"); tdet+=("${pairs//$nl/ · }")
    fi
  done

  # one shasum for everything
  local -A sum
  local tmp= i line
  if (( ${#tkey} )); then
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/airlock-scan.XXXXXX") || return 1
    for (( i = 1; i <= ${#tkey}; i++ )); do print -rn -- "${ttext[i]}" >$tmp/$i; done
  fi
  if (( ${#fpath} + ${#tkey} )); then
    local out
    local -a tfiles=()
    [[ -n $tmp ]] && tfiles=($tmp/*(Nn))
    out=$(shasum -a 256 -- $fpath $tfiles 2>/dev/null)
    for line in ${(f)out}; do sum[${line[67,-1]}]=${line[1,64]}; done
  fi

  local s
  for (( i = 1; i <= ${#fkey}; i++ )); do
    s=${sum[${fpath[i]}]:--}; [[ $s == - ]] && fdet[i]="cannot be read"
    print -r -- "$s$tab${fkey[i]}$tab${fkind[i]}$tab${fdet[i]//[[:cntrl:]]/ }"
  done
  for (( i = 1; i <= ${#tkey}; i++ )); do
    print -r -- "${sum[$tmp/$i]:--}$tab${tkey[i]}$tab${tkind[i]}$tab${tdet[i]//[[:cntrl:]]/ }"
  done
  for (( i = 1; i <= ${#okey}; i++ )); do
    print -r -- "${osha[i]}$tab${okey[i]}$tab${okind[i]}$tab${odet[i]}"
  done
  [[ -n $tmp ]] && rm -rf -- $tmp
  return 0
}

# raw lines on stdin + approvals file -> status <TAB> sha <TAB> key <TAB> kind <TAB> detail, sorted by key
#   status: new | changed | ok | info
# Lines are checked and cleaned here: on the host they come out of the sandbox.
_al_scan_status() {
  emulate -L zsh; setopt extended_glob
  local approved=${1:-$AIRLOCK_ROOT/.airlock/zsh/scan-approved} tab=$'\t'
  local -A ap
  local line sha key kind det st
  if [[ -r $approved ]]; then
    while IFS=$tab read -r sha key; do [[ -n $key ]] && ap[$key]=$sha; done <$approved
  fi
  local -a out
  while IFS= read -r line; do
    local -a p=("${(@ps:\t:)line}")
    (( ${#p} >= 3 )) || continue
    sha=${p[1]} key=${p[2]//[[:cntrl:]]/?} kind=${p[3]//[[:cntrl:]]/ } det=${${p[4]:-}//[[:cntrl:]]/ }
    [[ -n $key ]] || continue
    (( ${#det} > 110 )) && det="${det[1,107]}…"
    if [[ $sha == info ]]; then st=info
    elif [[ $sha != [0-9a-f](#c64) ]]; then sha=-; st=new
    elif (( ! ${+ap[$key]} )); then st=new
    elif [[ ${ap[$key]} == $sha ]]; then st=ok
    else st=changed; fi
    out+=("$key$tab$st$tab$sha$tab$kind$tab$det")
  done
  for line in ${(o)out}; do
    key=${line%%$tab*}; line=${line#*$tab}; st=${line%%$tab*}; line=${line#*$tab}
    print -r -- "$st$tab${line%%$tab*}$tab$key$tab${line#*$tab}"
  done
}

# status lines on stdin -> readable list, one block per repo. Returns 1 if something needs a look.
_al_scan_print() {
  emulate -L zsh
  local tab=$'\t' st sha key kind det det2 repo last= mark n_new=0 n_chg=0 n_ok=0
  local rst=$'\e[0m' dim=$'\e[2m' warn=$'\e[38;5;179m' bad=$'\e[38;5;167m' good=$'\e[38;5;71m' or=$'\e[38;5;208m'
  [[ -t 1 ]] || rst= dim= warn= bad= good= or=
  while IFS=$tab read -r st sha key kind det; do
    repo=${key%%/*}      # repos sit one or two levels below repos/
    [[ -e $AIRLOCK_ROOT/repos/$repo/.git ]] || { det2=${key#*/}; repo=$repo/${det2%%/*} }
    [[ $repo == $last ]] || { print -r -- "  ${or}$repo${rst}"; last=$repo }
    case $st in
      new)     (( ++n_new )); mark="${warn}new    ${rst}" ;;
      changed) (( ++n_chg )); mark="${bad}changed${rst}" ;;
      ok)      (( ++n_ok ));  mark="${good}ok     ${rst}" ;;
      *)       mark="${dim}info   ${rst}" ;;
    esac
    printf '    %s  %-34s %s%s\n' "$mark" "${key#$repo/}" "$kind" "${det:+${dim}: $det${rst}}"
  done
  if (( n_new + n_chg + n_ok == 0 )) && [[ -z $last ]]; then print "  nothing found"; return 0; fi
  if (( n_new + n_chg )); then
    print -r -- "  ${n_new} new, ${n_chg} changed since you approved, ${n_ok} approved"
    return 1
  fi
  print -r -- "  ${n_ok} approved, nothing to review"
}

# quick count for the banner: -> "<new> <changed>"
_al_scan_count() {
  emulate -L zsh
  local tab=$'\t' st rest n=0 c=0
  _al_scan_raw quick | _al_scan_status | while IFS=$tab read -r st rest; do
    case $st in new) (( ++n )) ;; changed) (( ++c )) ;; esac
  done
  print -r -- "$n $c"
}

# al scan [repo...]
_al_scan() {
  emulate -L zsh
  local -a dirs=() all=($AIRLOCK_ROOT/repos/*/.git(N:h) $AIRLOCK_ROOT/repos/*/*/.git(N:h)) hit
  local a rc=0
  for a in "$@"; do
    if [[ -d $a/.git || -f $a/.git ]]; then dirs+=(${a:A}); continue; fi
    hit=(${(M)all:#*$a*})
    (( ${#hit} )) || { print "no repo matching '$a'"; return 2 }
    dirs+=($hit)
  done
  (( $# == 0 && ${#all} == 0 )) && { print "no repos in $AIRLOCK_ROOT/repos"; return 0 }
  _al_scan_raw full $dirs | _al_scan_status | _al_scan_print || rc=1
  (( rc )) && print -r -- "  look at them, then approve in a normal terminal: airlock scan ${AIRLOCK:-<client>} approve"
  return $rc
}
