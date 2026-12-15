# airlock start banner, sourced by the workspace .zshrc inside the sandbox.
# Disable with AIRLOCK_BANNER=0 in ~/.config/airlock/config.

() {
  emulate -L zsh
  setopt extended_glob null_glob
  local root=$AIRLOCK_ROOT a=$AIRLOCK_ROOT/.airlock
  local dim=$'\e[2m' bold=$'\e[1m' rst=$'\e[0m'
  local c_or=$'\e[38;5;208m' c_ok=$'\e[38;5;71m' c_warn=$'\e[38;5;179m' c_bad=$'\e[38;5;167m' c_dim=$'\e[38;5;244m'

  # ---- logo (orange gradient) ----
  local -a logo=(
    ' █████╗ ██╗██████╗ ██╗      ██████╗  ██████╗██╗  ██╗'
    '██╔══██╗██║██╔══██╗██║     ██╔═══██╗██╔════╝██║ ██╔╝'
    '███████║██║██████╔╝██║     ██║   ██║██║     █████╔╝ '
    '██╔══██║██║██╔══██╗██║     ██║   ██║██║     ██╔═██╗ '
    '██║  ██║██║██║  ██║███████╗╚██████╔╝╚██████╗██║  ██╗'
    '╚═╝  ╚═╝╚═╝╚═╝  ╚═╝╚══════╝ ╚═════╝  ╚═════╝╚═╝  ╚═╝'
  )
  local -a grad=(202 208 208 214 214 220)
  local i
  print
  for i in {1..6}; do print -r -- "  "$'\e[38;5;'${grad[i]}'m'"${logo[i]}$rst"; done
  print -r -- "  ${c_dim}sealed workspace${rst}  ${bold}${c_or}${AIRLOCK}${rst}  ${c_dim}${root}${rst}"
  local upd=
  [[ -r $a/zsh/status ]] && upd=$(sed -n 's/^update=//p' $a/zsh/status)
  [[ -n $upd ]] && print -r -- "  ${c_warn}update available: ${upd}${rst}  ${c_dim}run: airlock update${rst}"
  print

  _airlock_row() { printf "  ${c_dim}%-9s${rst} %s\n" "$1" "$2" }


  # ---- volume ----
  local -a df_line=(${=$(df -h "$root" 2>/dev/null | tail -1)})
  (( ${#df_line} >= 4 )) && _airlock_row volume "${df_line[3]} used, ${df_line[4]} free ${c_dim}(encrypted)${rst}"
  local full=; (( $+functions[_al_volume_note] )) && full=$(_al_volume_note)
  [[ -n $full ]] && print -r -- "  ${c_bad}${full}${rst}"

  # ---- tools (precomputed outside the sandbox) ----
  if [[ -r $a/zsh/status ]]; then
    local iso= sh=
    iso=$(sed -n 's/^isolated=//p' $a/zsh/status)
    sh=$(sed -n 's/^shared=//p' $a/zsh/status)
    [[ -n $iso ]] && _airlock_row isolated "${c_ok}${iso}${rst}"
    [[ -n $sh ]]  && _airlock_row shared "${c_warn}${sh}${rst}"
  fi

  # ---- time today ----
  if [[ ${AIRLOCK_TIME:-1} != 0 ]]; then
    zmodload zsh/datetime
    local today midnight hb mins
    strftime -s today '%Y-%m-%d' $EPOCHSECONDS
    strftime -r -s midnight '%Y-%m-%d' $today
    hb=$a/time/heartbeats-${today[1,7]}.log
    mins=0
    [[ -r $hb ]] && mins=$(awk -v d=$midnight '$1>=d { m=int($1/60); if (!s[m]++) c++ } END { print c+0 }' $hb)
    _airlock_row today "$(printf '%d:%02d h' $(( mins / 60 )) $(( mins % 60 ))) ${c_dim}(airlock time $AIRLOCK)${rst}"
  fi

  # ---- ssh ----
  if [[ $AIRLOCK_SSH == isolated ]]; then
    if [[ -r $a/ssh/id_ed25519.pub ]]; then
      _airlock_row ssh "$(ssh-keygen -lf $a/ssh/id_ed25519.pub 2>/dev/null | awk '{print $2}') ${c_dim}(airlock key $AIRLOCK)${rst}"
    else
      _airlock_row ssh "${c_warn}no key yet${rst} ${c_dim}run: airlock key $AIRLOCK${rst}"
    fi
  else
    _airlock_row ssh "${c_warn}your own keys (shared)${rst}"
  fi

  # ---- network ----
  local net=${AIRLOCK_NET:-off}
  case $net in
    off)     _airlock_row network "${c_warn}open${rst} ${c_dim}(outside: airlock net $AIRLOCK mode log)${rst}" ;;
    enforce) _airlock_row network "${c_ok}listed hosts only${rst} ${c_dim}(al net)${rst}" ;;
    ask)     _airlock_row network "${c_ok}listed hosts, others ask you${rst} ${c_dim}(al net)${rst}" ;;
    *)       _airlock_row network "${c_warn}all hosts, recorded${rst} ${c_dim}(al net)${rst}" ;;
  esac
  local learn=; (( $+functions[_al_net_learn_note] )) && learn=$(_al_net_learn_note)
  [[ -n $learn ]] && print -r -- "  ${c_warn}${learn}${rst}"

  # ---- claude ----
  local cj=$HOME/.claude.json acct=
  [[ -n ${CLAUDE_CONFIG_DIR:-} ]] && cj=$CLAUDE_CONFIG_DIR/.claude.json
  [[ -r $cj ]] && acct=$(grep -o '"emailAddress"[[:space:]]*:[[:space:]]*"[^"]*"' $cj 2>/dev/null | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
  if [[ -n $acct ]]; then _airlock_row claude "$acct"
  elif [[ -n ${ANTHROPIC_API_KEY:-} ]]; then _airlock_row claude "API key from secrets.env"
  else _airlock_row claude "${c_warn}not logged in${rst} ${c_dim}run: claude login${rst}"; fi

  # ---- secrets (names only) ----
  if [[ -r $a/secrets.env ]]; then
    local -a keys=(${(f)"$(grep -vE '^[[:space:]]*(#|$)' $a/secrets.env | cut -d= -f1)"})
    keys=(${keys:#})
    (( ${#keys} )) && _airlock_row secrets "${(j:, :)keys}"
  fi

  # ---- repos ----
  local -a repos=($root/repos/*/.git(N:h) $root/repos/*/*/.git(N:h))
  print
  if (( ! ${#repos} )); then
    _airlock_row repos "${c_dim}none yet, clone into $root/repos${rst}"
  else
    print -r -- "  ${c_dim}repos${rst}"
    local r br dirty ab ahead behind when state n=0
    for r in $repos; do
      (( ++n > 12 )) && { print -r -- "  ${c_dim}… $(( ${#repos} - 12 )) more${rst}"; break }
      br=$(git -C $r symbolic-ref --short -q HEAD 2>/dev/null || git -C $r rev-parse --short HEAD 2>/dev/null)
      dirty=$(git -C $r status --porcelain 2>/dev/null | wc -l | tr -d ' ')
      ab=$(git -C $r rev-list --left-right --count '@{upstream}...HEAD' 2>/dev/null)
      behind=${ab%%[[:space:]]*} ahead=${ab##*[[:space:]]}
      when=$(git -C $r log -1 --format=%cr 2>/dev/null)
      state=
      (( dirty > 0 )) && state+="${c_warn}●${dirty}${rst} "
      [[ -n $ab && $ahead != 0 ]] && state+="${c_ok}↑${ahead}${rst} "
      [[ -n $ab && $behind != 0 ]] && state+="${c_bad}↓${behind}${rst} "
      [[ -z $state ]] && state="${c_ok}✓${rst} "
      printf "    %-28s ${c_or}%-22s${rst} %s${c_dim}%s${rst}\n" "${r#$root/repos/}" "$br" "$state" "$when"
    done
    # F7: files that run code without being asked and that you have not approved
    if (( $+functions[_al_scan_count] )); then
      local -a cnt=($(_al_scan_count 2>/dev/null))
      (( ${cnt[1]:-0} + ${cnt[2]:-0} )) && print -r -- "  ${c_warn}scan${rst}  ${cnt[1]} new, ${cnt[2]} changed files that run code by themselves ${c_dim}(airlock scan)${rst}"
    fi
  fi
  print
  unfunction _airlock_row
}
