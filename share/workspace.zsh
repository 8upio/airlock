# airlock commands inside a workspace shell. Sourced by the workspace .zshrc.
# `airlock <cmd>` (or `al <cmd>`) here works on this workspace; commands that
# need the Mac outside the sandbox tell you to run them in a normal terminal.

zmodload zsh/datetime 2>/dev/null
[[ -r $AIRLOCK_ROOT/.airlock/zsh/scan.zsh ]] && source $AIRLOCK_ROOT/.airlock/zsh/scan.zsh

_al_repos() {   # -> repo paths under repos/ (one or two levels deep)
  local -a r=($AIRLOCK_ROOT/repos/*/.git(N:h) $AIRLOCK_ROOT/repos/*/*/.git(N:h))
  print -rl -- $r
}

_al_name() { print -r -- ${1#$AIRLOCK_ROOT/repos/} }

_al_each_parallel() {   # git-args... -> run in all repos at once, print one line each
  local -a repos=(${(f)"$(_al_repos)"}) ; local r tmp=$(mktemp -d) i=0
  (( ${#repos} )) || { print "no repos in $AIRLOCK_ROOT/repos"; return 0 }
  for r in $repos; do
    (( ++i ))
    (
      if [[ $1 == pull ]] && ! git -C $r rev-parse -q --verify '@{upstream}' &>/dev/null; then
        print -r -- "2"$'\t'"$(_al_name $r)"$'\t'"no upstream branch, skipped" >$tmp/$i; exit
      fi
      out=$(git -C $r "$@" 2>&1); print -r -- "$?"$'\t'"$(_al_name $r)"$'\t'"${${out//$'\n'/ }[1,90]}" >$tmp/$i
    ) &
  done
  wait
  local line rc name msg f
  for f in $tmp/*(N); do
    line=$(<$f); rc=${line%%$'\t'*}; line=${line#*$'\t'}; name=${line%%$'\t'*}; msg=${line#*$'\t'}
    if (( rc == 0 )); then printf '  \e[38;5;71m✓\e[0m %-28s %s\n' $name "${msg:-ok}"
    elif (( rc == 2 )); then printf '  \e[2m–\e[0m %-28s \e[2m%s\e[0m\n' $name $msg
    else printf '  \e[38;5;167m✗\e[0m %-28s %s\n' $name $msg; fi
  done
  rm -rf $tmp
}

_al_volume_note() {   # [used-percent free] -> one line when the volume is nearly full, nothing otherwise
  local pct=${1:-} free=${2:-}
  if (( ! $# )); then
    local -a l=(${=$(df -h $AIRLOCK_ROOT 2>/dev/null | tail -1)})
    (( ${#l} >= 5 )) || return 0
    pct=${l[5]%\%} free=${l[4]}
  fi
  [[ $pct == <-> ]] && (( pct >= 90 )) || return 0
  print -r -- "volume ${pct}% full, $free free. Tools fail in odd ways when it fills up (logins, builds). See what takes the room: al space"
}

# Guided lockdown: in mode log the proxy records every host that is not on the
# list. Once enough has come together, say so, so that log leads to enforce
# instead of staying. Counts what 'airlock net <client> learn' would ask about:
# hosts let through unlisted, minus those on the list by now.
AL_NET_HINT_HOSTS=10 AL_NET_HINT_DAYS=3
_al_net_learn_note() {   # [now in epoch seconds] -> one line when it is time to learn, nothing otherwise
  [[ ${AIRLOCK_NET:-off} == log ]] || return 0
  local a=$AIRLOCK_ROOT/.airlock nl=$AIRLOCK_ROOT/.airlock/net.log now=${1:-}
  [[ -f $nl && ! -L $nl ]] || return 0
  local -a files=($nl) out listed=() w
  [[ -f $nl.1 && ! -L $nl.1 ]] && files=($nl.1 $nl)
  # first line: the oldest time stamp, then one rule per line, as learn writes them
  out=(${(f)"$(cat -- $files | LC_ALL=C tr -d '\000-\010\013-\037\177' | awk -F'\t' '
    NR == 1 { print $1 }
    $2 == "log" || $2 == "ask-allow" { t = $3; sub(/:(80|443)$/, "", t)
      if (t ~ /^[a-z0-9]([a-z0-9._-]*[a-z0-9])?(:[0-9]+)?$/ && !(t in seen)) { seen[t] = 1; print t } }')"})
  (( ${#out} >= 2 )) || return 0
  local first=${out[1]} rule
  local -a rules=(${out[2,-1]}) left=()
  local f
  for f in $a/network $a/zsh/net-defaults; do
    [[ -r $f ]] && listed+=(${(f)"$(awk '{ sub(/#.*/, "") } ($1 == "allow" || $1 == "deny") && NF == 2 { print tolower($2) }' $f)"})
  done
  for rule in $rules; do
    for w in $listed; do
      [[ $w =~ '^[*a-z0-9._:-]+$' ]] || continue
      w=${w%:(80|443)}
      [[ $rule == ${~w} ]] && continue 2
    done
    left+=($rule)
  done
  (( ${#left} )) || return 0
  local days=0 then
  if [[ -z $now ]]; then zmodload -F zsh/datetime p:EPOCHSECONDS 2>/dev/null && now=$EPOCHSECONDS; fi
  if [[ $now == <-> ]] && zmodload -F zsh/datetime b:strftime 2>/dev/null \
     && strftime -r -s then '%Y-%m-%dT%H:%M:%SZ' $first 2>/dev/null; then
    (( days = (now - then) / 86400 ))
  fi
  (( ${#left} >= AL_NET_HINT_HOSTS || days >= AL_NET_HINT_DAYS )) || return 0
  local since=; (( days >= 1 )) && since=" in $days days"
  print -r -- "log mode: ${#left} unlisted hosts recorded$since. Lock down, outside the sandbox: airlock net $AIRLOCK learn, then airlock net $AIRLOCK mode enforce"
}

_al_space() {   # what takes the room in this workspace: caches, home, repos, single large files
  local h=$AIRLOCK_ROOT/.airlock/home
  # folders and plain files, links are not followed (a shared tool lives in your real home)
  local -a dirs=($h/Library/Caches/*(N/) $h/*(N/,.) $h/.*(N/,.) $AIRLOCK_ROOT/.airlock/claude(N/) $AIRLOCK_ROOT/.airlock/tmp(N/)
                 $AIRLOCK_ROOT/repos/*(N/,.) $AIRLOCK_ROOT/*(N/,.) $AIRLOCK_ROOT/.*(N/,.))
  dirs=(${dirs:#$h/Library}); dirs=(${dirs:#$AIRLOCK_ROOT/repos}); dirs=(${dirs:#$AIRLOCK_ROOT/.airlock})
  local -a l=(${=$(df -h $AIRLOCK_ROOT 2>/dev/null | tail -1)})
  (( ${#l} >= 5 )) && print -r -- "volume  ${l[3]} used, ${l[4]} free (${l[5]})"
  (( ${#dirs} )) || return 0
  print "measuring, this can take a minute…"
  du -xsk -- $dirs 2>/dev/null | awk '$1 >= 512' | sort -rn | head -n 12 | awk -v root="$AIRLOCK_ROOT/" '
    { k = $1; sub(/^[0-9]+[ \t]+/, ""); if (index($0, root) == 1) $0 = substr($0, length(root) + 1)
      if (k >= 1048576) printf "  %6.1f GB  %s\n", k / 1048576, $0; else printf "  %6.0f MB  %s\n", k / 1024, $0 }'
  print "Caches can go (the tool builds them again): go clean -cache, npm cache clean --force, or delete the folder."
  print "Your disk gets the room back only after, in a normal terminal: airlock close $AIRLOCK && airlock compact $AIRLOCK"
}

_al_mode() {   # tool -> its mode in this workspace (snapshot taken outside at the start), empty when unknown
  local m=$(sed -n 's/^modes=//p' $AIRLOCK_ROOT/.airlock/zsh/status 2>/dev/null)
  m=" $m "; [[ $m == *" $1:"* ]] || return 0
  m=${m#* $1:}; print -r -- ${m%% *}
}

# The state of this workspace in plain words: what is closed, what is open, and
# which command of the user (outside) changes it. Read-only: it changes nothing.
# 'airlock info' prints it; .airlock/bin/claude hands it to Claude Code.
_al_info() {
  local c=$AIRLOCK root=$AIRLOCK_ROOT t
  local -a l=(${=$(df -h $root 2>/dev/null | tail -1)})
  local -a socks=(${(f)"$(awk '{ sub(/#.*/, "") } $1 == "socket" && NF == 2 { print $2 }' $root/.airlock/network 2>/dev/null)"})
  local -a extra=(${(f)"$(grep -vE '^[[:space:]]*(#|$)' $root/.airlock/allow-read 2>/dev/null)"})
  local iso=$(sed -n 's/^isolated=//p' $root/.airlock/zsh/status 2>/dev/null) shr=$(sed -n 's/^shared=//p' $root/.airlock/zsh/status 2>/dev/null)
  print -r -- "You are running inside an airlock workspace for the client \"$c\": a macOS sandbox around one encrypted volume. The user works for several clients and keeps them apart this way."
  print -r -- "Workspace: $root (repos in $root/repos). HOME is $HOME, a home of this client's own, not the user's real one."
  print -r -- ""
  print -r -- "You cannot change what is closed, and you must not look for a way around it. The commands marked OUTSIDE only work in a normal terminal outside the workspace: the user has to run them. They take effect in the next airlock shell, or at once when the user types 'airlock reload' in the workspace shell. That restarts the shell and ends this session (it continues with: claude --continue), so you cannot run it yourself. When something fails for one of the reasons below, tell the user the exact command and what it opens up."
  print -r -- ""
  print -r -- "- Files outside the workspace cannot be read (\"Operation not permitted\"): the user's real home, other clients, other volumes.${extra:+ Readable in addition: ${(j:, :)extra}.} For one more folder, read-only, the user adds its path to $root/.airlock/allow-read (OUTSIDE)."
  if [[ $(_al_mode clipboard) == shared* ]]; then
    print -r -- "- Clipboard: open in both directions (pbcopy, pbpaste)."
  else
    print -r -- "- Clipboard: closed, pbcopy and pbpaste fail. OUTSIDE: airlock share $c clipboard. That opens both directions: the workspace can then read whatever the user copies, passwords included. Say so."
  fi
  print -r -- "- Unix sockets outside the workspace are closed: Docker (\"Cannot connect to the Docker daemon\", \"permission denied\"), password-manager and gpg agents, a database or tmux server of the Mac. Open now: ${${(j:, :)socks}:-none}. OUTSIDE: airlock net $c socket <path>, for Docker usually $AIRLOCK_REAL_HOME/.docker/run/docker.sock. That works at once, without restarting anything: within a second the socket is offered as $root/.airlock/run/<its file name>, and docker is already pointed there (DOCKER_HOST=${DOCKER_HOST:-not set}); try again after the user ran the command. Sockets in /tmp only open with the next start. With the Docker socket a container can mount folders of the Mac, which leads out of this sandbox. Say so."
  case ${AIRLOCK_NET:-off} in
    off)     print -r -- "- Network: open, nothing is filtered or recorded." ;;
    log)     print -r -- "- Network: every host is reachable through a proxy that records it." ;;
    ask)     print -r -- "- Network: listed hosts only, through a proxy; for any other host the user is asked in a window outside, so a connection can wait or be refused. 'airlock net' here shows the list and what was refused. OUTSIDE: airlock net $c allow <host>. 'open <url>' does not open a browser: print the URL." ;;
    *)       print -r -- "- Network: listed hosts only, through a proxy; anything else is refused (HTTP 403 from the proxy, or a connection error). 'airlock net' here shows the list and what was refused. OUTSIDE: airlock net $c allow <host>. 'open <url>' does not open a browser: print the URL." ;;
  esac
  print -r -- "- Logins and tool configs are per client. Own login in this workspace (log in here, e.g. gh auth login): ${iso:-none}. Taken from the user's real home: ${shr:-none}. OUTSIDE: airlock share $c <tool> or airlock isolate $c <tool>; 'airlock tools $c' lists all."
  if [[ ${AIRLOCK_SSH:-isolated} == isolated ]]; then
    print -r -- "- SSH: this client has its own key and no agent. 'airlock key' here prints the public key, which the user adds at the git host."
  else
    print -r -- "- SSH: the user's own keys and agent."
  fi
  [[ $(_al_mode keychain) == shared* ]] || print -r -- "- Keychain: a keychain of this client's own; items of the user's login keychain are not there."
  [[ -n ${AIRLOCK_SCRUBBED:-} ]] && print -r -- "- Environment: these variables of the user's shell were removed on the way in: ${AIRLOCK_SCRUBBED// /, }. What this client needs goes into $root/.airlock/secrets.env (OUTSIDE)."
  print -r -- "- $root/.airlock is read-only for you, except home, claude, tmp and the time log."
  (( ${#l} >= 5 )) && print -r -- "- Volume: ${l[3]} used, ${l[4]} free (${l[5]}). When it fills up, tools fail in odd ways; 'airlock space' lists the largest folders and files, build caches can be deleted."
  print -r -- ""
  print -r -- "Commands that work here: airlock info (this text, current), status, space, net, scan, env, key, time, note. Only typed by the user into the workspace shell: airlock reload. Not here: close, compact, tools, share, isolate, secret, update."
}

_al_status() {
  local -a repos=(${(f)"$(_al_repos)"}); local r br dirty ab ahead behind when state
  local note=$(_al_volume_note); [[ -n $note ]] && print -r -- $'  \e[38;5;167m'"$note"$'\e[0m'
  (( ${#repos} )) || { print "no repos in $AIRLOCK_ROOT/repos"; return 0 }
  for r in $repos; do
    br=$(git -C $r symbolic-ref --short -q HEAD 2>/dev/null || git -C $r rev-parse --short HEAD 2>/dev/null)
    dirty=$(git -C $r status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    ab=$(git -C $r rev-list --left-right --count '@{upstream}...HEAD' 2>/dev/null)
    behind=${ab%%[[:space:]]*} ahead=${ab##*[[:space:]]}
    when=$(git -C $r log -1 --format=%cr 2>/dev/null)
    state=
    (( dirty > 0 )) && state+=$'\e[38;5;179m'"●$dirty"$'\e[0m '
    [[ -n $ab && $ahead != 0 ]] && state+=$'\e[38;5;71m'"↑$ahead"$'\e[0m '
    [[ -n $ab && $behind != 0 ]] && state+=$'\e[38;5;167m'"↓$behind"$'\e[0m '
    [[ -z $ab ]] && state+=$'\e[2m'"no upstream"$'\e[0m '
    [[ -z $state ]] && state=$'\e[38;5;71m✓\e[0m '
    printf "  %-28s \e[38;5;208m%-22s\e[0m %s\e[2m%s\e[0m\n" "$(_al_name $r)" "$br" "$state" "$when"
  done
}

_al_minutes() {   # since-epoch -> worked minutes since then
  local f
  local -a files=($AIRLOCK_ROOT/.airlock/time/heartbeats-*.log(N))
  (( ${#files} )) || { print 0; return }
  awk -v d=$1 '$1>=d { m=int($1/60); if (!s[m]++) c++ } END { print c+0 }' $files
}

_al_hm() { printf '%d:%02d h' $(( $1 / 60 )) $(( $1 % 60 )) }

_al_time() {
  local today week month t
  strftime -s t '%Y-%m-%d' $EPOCHSECONDS; strftime -r -s today '%Y-%m-%d' $t
  week=$(( today - ( ($(strftime %u $EPOCHSECONDS) - 1) * 86400 ) ))
  strftime -s t '%Y-%m-01' $EPOCHSECONDS; strftime -r -s month '%Y-%m-%d' $t
  print "  today       $(_al_hm $(_al_minutes $today))"
  print "  this week   $(_al_hm $(_al_minutes $week))"
  print "  this month  $(_al_hm $(_al_minutes $month))"
  local nf=$AIRLOCK_ROOT/.airlock/time/notes-${t[1,7]}.log
  if [[ -r $nf ]]; then
    print "\n  notes today:"
    local e txt hm
    while IFS=$'\t' read -r e txt; do
      (( e >= today )) || continue
      strftime -s hm '%H:%M' $e; print -r -- "    $hm  $txt"
    done <$nf
  fi
  print "\n  full report: airlock time $AIRLOCK   (in a normal terminal)"
}

_al_clone() {
  local usage="usage: airlock clone <url | owner/repo> [dir]
       airlock clone --org <owner> [--match <text>] [--limit N]   clone every missing repo of an org (gh)"
  [[ -n ${1:-} ]] || { print -r -- $usage; return 1 }
  if [[ $1 == --org ]]; then
    local org=${2:-} match= limit=200; shift 2 2>/dev/null
    [[ -n $org ]] || { print -r -- $usage; return 1 }
    while (( $# )); do
      case $1 in --match) match=$2; shift ;; --limit) limit=$2; shift ;; *) print -r -- $usage; return 1 ;; esac
      shift
    done
    command -v gh >/dev/null || { print "gh not found"; return 1 }
    local -a all=(${(f)"$(gh repo list $org --limit $limit --no-archived --json nameWithOwner --jq '.[].nameWithOwner' 2>&1)"}) || true
    if [[ ${all[1]:-} != */* ]]; then print -r -- "gh repo list $org failed: ${all[*]}"; print "logged in for this host? gh auth status  (GHE: set GH_HOST in secrets.env)"; return 1; fi
    [[ -n $match ]] && all=(${(M)all:#*${match}*})
    local -a todo=() ; local r
    for r in $all; do [[ -d $AIRLOCK_ROOT/repos/${r:t} ]] || todo+=($r); done
    print "$org: ${#all} repos, ${#todo} to clone"
    (( ${#todo} )) || return 0
    local tmp=$(mktemp -d) i=0
    for r in $todo; do
      (( ++i ))
      ( if out=$(gh repo clone $r "$AIRLOCK_ROOT/repos/${r:t}" -- --quiet 2>&1); then print -r -- "0"$'\t'"${r:t}" >$tmp/$i
        else print -r -- "1"$'\t'"${r:t}"$'\t'"${${out//$'\n'/ }[1,90]}" >$tmp/$i; fi ) &
      (( i % 4 == 0 )) && wait
    done
    wait
    local f line
    for f in $tmp/*(N); do
      line=$(<$f)
      if [[ ${line%%$'\t'*} == 0 ]]; then printf '  \e[38;5;71m✓\e[0m %s\n' ${${line#*$'\t'}%%$'\t'*}
      else printf '  \e[38;5;167m✗\e[0m %s  %s\n' ${${line#*$'\t'}%%$'\t'*} ${line##*$'\t'}; fi
    done
    rm -rf $tmp
    if (( $+functions[_al_scan_count] )); then
      local -a cnt=($(_al_scan_count))
      (( cnt[1] + cnt[2] )) && print "scan: ${cnt[1]} new, ${cnt[2]} changed files that run code by themselves · airlock scan"
    fi
    return 0
  fi
  local src=$1 dir
  if [[ $src =~ '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' ]]; then
    dir=${2:-${src:t}}
    command -v gh >/dev/null || { print "owner/repo needs gh; or pass a full git URL"; return 1 }
    gh repo clone $src "$AIRLOCK_ROOT/repos/$dir" || return 1
  else
    dir=${2:-${${src:t}%.git}}
    git clone "$src" "$AIRLOCK_ROOT/repos/$dir" || return 1
  fi
  cd "$AIRLOCK_ROOT/repos/$dir"
  # F7: say what this repo brings that runs without being asked
  if (( $+functions[_al_scan_raw] )) && [[ -n $(_al_scan_raw full "$AIRLOCK_ROOT/repos/$dir") ]]; then
    print "scan of $dir:"; _al_scan "$AIRLOCK_ROOT/repos/$dir" || true
  fi
}

airlock() {
  local sub=${1:-help}; (( $# )) && shift
  # outside these take the client first; typed the same way here, the name is dropped
  [[ $sub == (net|scan|key|time|info|space|du|status|st|reload) && ${1:-} == $AIRLOCK && -n $AIRLOCK ]] && shift
  case $sub in
    pull)   print "pulling (fast-forward only)…"; _al_each_parallel pull --ff-only --quiet ;;
    fetch)  print "fetching…"; _al_each_parallel fetch --all --prune --quiet ;;
    status|st) _al_status ;;
    space|du) _al_space ;;
    info) _al_info ;;
    reload)
      # A running sandbox cannot be widened. The process outside that started
      # this shell waits for this exit code and starts a new one in its place.
      if [[ ! -o interactive ]]; then
        print "airlock reload restarts the workspace shell, so it only works typed into that shell (not from a program or an agent: it would end with the shell). It ends what runs in the shell; Claude Code continues afterwards with: claude --continue"
        return 1
      fi
      print -r -- $PWD >|$AIRLOCK_ROOT/.airlock/tmp/.reload-cwd 2>/dev/null
      exit 87 ;;
    each)
      (( $# )) || { print "usage: airlock each <command…>"; return 1 }
      local r
      for r in ${(f)"$(_al_repos)"}; do
        print -P "%F{208}── $(_al_name $r)%f"
        ( cd $r && eval "$*" )
      done ;;
    clone) _al_clone "$@" ;;
    cd)
      if [[ -z ${1:-} ]]; then cd $AIRLOCK_ROOT; return; fi
      local -a hit=(${(M)${(f)"$(_al_repos)"}:#*$1*})
      case ${#hit} in
        0) print "no repo matching '$1'"; return 1 ;;
        1) cd ${hit[1]} ;;
        *) print "several match: ${(j:, :)${hit[@]#$AIRLOCK_ROOT/repos/}}"; cd ${hit[1]} ;;
      esac ;;
    note)
      (( $# )) || { print "usage: airlock note <what you did>"; return 1 }
      local d=$AIRLOCK_ROOT/.airlock/time; mkdir -p $d
      print -r -- "$EPOCHSECONDS"$'\t'"$*" >>$d/notes-${(%):-%D{%Y-%m}}.log
      print "noted." ;;
    time)  _al_time ;;
    key)
      local k=$AIRLOCK_ROOT/.airlock/ssh/id_ed25519.pub
      [[ -r $k ]] || { print "no SSH key yet: run 'airlock key $AIRLOCK' in a normal terminal"; return 1 }
      cat $k; pbcopy <$k 2>/dev/null && print "(copied to clipboard)" ;;
    env)
      print "workspace  $AIRLOCK  ($AIRLOCK_ROOT)"
      print "HOME       $HOME"
      print "ssh        ${AIRLOCK_SSH:-?}"
      [[ -r $AIRLOCK_ROOT/.airlock/zsh/status ]] && sed -n 's/^isolated=/isolated   /p; s/^shared=/shared     /p' $AIRLOCK_ROOT/.airlock/zsh/status
      if [[ -r $AIRLOCK_ROOT/.airlock/secrets.env ]]; then
        local -a keys=(${(f)"$(grep -vE '^[[:space:]]*(#|$)' $AIRLOCK_ROOT/.airlock/secrets.env | cut -d= -f1)"})
        print "secrets    ${(j:, :)${keys:-none}}"
      fi
      [[ -n ${AIRLOCK_SCRUBBED:-} ]] && print "removed    ${AIRLOCK_SCRUBBED// /, }  (from the shell airlock was started in; what this client needs goes into secrets.env)"
      return 0 ;;
    scan)
      (( $+functions[_al_scan] )) || { print "scan is not available: leave this shell and start the workspace again"; return 1 }
      if [[ ${1:-} == approve ]]; then
        print "approving happens outside the sandbox: run 'airlock scan $AIRLOCK approve' in a normal terminal."; return 1
      fi
      _al_scan "$@" ;;
    net)
      local nf=$AIRLOCK_ROOT/.airlock/network nd=$AIRLOCK_ROOT/.airlock/zsh/net-defaults nl=$AIRLOCK_ROOT/.airlock/net.log
      if [[ -n ${1:-} ]]; then
        print "the network list is changed outside the sandbox: run 'airlock net $AIRLOCK $*' in a normal terminal."; return 1
      fi
      print "mode     ${AIRLOCK_NET:-off}"
      if [[ ${AIRLOCK_NET:-off} == off ]]; then
        print "         the network is open. Outside: airlock net $AIRLOCK mode log"; return 0
      fi
      [[ -r $nf ]] && awk '{ sub(/#.*/, "") } ($1 == "allow" || $1 == "deny" || $1 == "port" || $1 == "socket") && NF == 2 { printf "%-8s %s\n", $1, $2 }' $nf
      [[ -r $nd ]] && awk '{ sub(/#.*/, "") } $1 == "allow" && NF == 2 { printf "%-8s %-32s (for every client)\n", $1, $2 }' $nd
      local learn=$(_al_net_learn_note); [[ -n $learn ]] && { print; print -r -- $learn }
      if [[ -r $nl ]]; then
        local -a blocked=(${(f)"$({ [[ -r $nl.1 ]] && cat $nl.1; cat $nl } | LC_ALL=C tr -d '\000-\010\013-\037\177' | awk -F'\t' '$2 == "deny" || $2 == "ask-deny" || $2 == "local" { n[$3]++; last[$3] = $1 } END { for (t in n) printf "%s  %-40s %d times\n", last[t], t, n[t] }' | sort | tail -n 15)"})
        if (( ${#blocked} )); then
          print; print "refused (last time, target):"
          print -rl -- "  ${^blocked}"
          print "to allow one, outside the sandbox: airlock net $AIRLOCK allow <host>"
        fi
      fi ;;
    banner) [[ -r $AIRLOCK_ROOT/.airlock/zsh/banner.zsh ]] && source $AIRLOCK_ROOT/.airlock/zsh/banner.zsh ;;
    open|shell|close|c|compact|new|setup|list|ls|tools|t|isolate|share|secret|autolock|menubar|update|profile|doctor|run)
      print "'airlock $sub' needs the Mac outside the sandbox: run it in a normal terminal."
      [[ $sub == (close|c) ]] && print "(leave this shell first, or open files keep the volume busy)"
      return 1 ;;
    help|-h|--help|*)
      cat <<'HELP'
airlock commands in this workspace:
  pull              git pull --ff-only in every repo (parallel)
  fetch             git fetch --all --prune in every repo
  status            branch, changes, ahead/behind, last commit per repo
  each <cmd…>       run a command in every repo
  clone <url|owner/repo> [dir]   clone into repos/ and cd there
  clone --org <owner> [--match x] clone every missing repo of an org (gh)
  cd [repo]         jump to a repo (or the workspace root)
  note <text>       log what you did (shows up in the time report)
  time              hours today / this week / this month, today's notes
  key               show and copy this workspace's SSH public key
  scan [repo]       files in the repos that run code by themselves (hooks, MCP, .envrc, …)
  net               network mode, allowed hosts, what was refused
  env               workspace, isolated/shared tools, secret names
  info              what is closed in this workspace and which command outside opens it
  reload            start this shell again with what you changed outside (tools, sockets, network)
  space             how full the volume is and the largest folders and files in it
  banner            show the start banner again
Everything else (close, tools, secret, update, …): run airlock in a normal terminal.
HELP
      ;;
  esac
}
alias al=airlock

_airlock_ws_complete() {
  if (( CURRENT == 2 )); then
    local -a c=('pull:pull all repos' 'fetch:fetch all repos' 'status:repo overview' 'each:run in every repo'
      'clone:clone into repos/' 'cd:jump to a repo' 'note:log what you did' 'time:hours worked'
      'key:SSH public key' 'scan:files that run code by themselves' 'net:allowed hosts and what was refused' 'env:workspace settings' 'info:what is closed here and what opens it' 'reload:start this shell again with the current settings' 'space:largest folders and files in the volume' 'banner:start banner' 'help:help')
    _describe -t commands 'airlock' c
  elif [[ ${words[2]} == (cd|scan) ]]; then
    local -a r=(${${(f)"$(_al_repos)"}#$AIRLOCK_ROOT/repos/})
    compadd -a r
  fi
}
(( $+functions[compdef] )) && compdef _airlock_ws_complete airlock al
