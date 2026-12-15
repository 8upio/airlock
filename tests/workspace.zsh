#!/bin/zsh
# Tests for the commands inside a workspace (share/workspace.zsh) that need no
# volume and no sandbox. Runs anywhere with zsh: zsh tests/workspace.zsh

emulate -L zsh
setopt pipe_fail

typeset -i pass=0 failed=0
ok()  { (( ++pass ));   print -r -- "  ok    $1" }
bad() { (( ++failed )); print -r -- "  FAIL  $1"; print -r -- "::error title=airlock workspace test::$1" }

tmp=$(mktemp -d); trap 'rm -rf -- $tmp' EXIT
export AIRLOCK_ROOT=$tmp/ws AIRLOCK=acme
mkdir -p $AIRLOCK_ROOT/repos/api $AIRLOCK_ROOT/.airlock/home/Library/Caches/go-build $AIRLOCK_ROOT/.airlock/home/.npm
source ${0:A:h:h}/share/workspace.zsh

# ---- volume nearly full ----
[[ -z $(_al_volume_note 89 5Gi) ]] && ok "no note below 90 percent" || bad "no note below 90 percent"
out=$(_al_volume_note 90 4Gi)
[[ $out == *"90% full"*"4Gi free"*"al space"* ]] && ok "a note from 90 percent on, with the free room and where to look" || bad "a note from 90 percent on: $out"
[[ -n $(_al_volume_note 100 32Mi) ]] && ok "a note at 100 percent" || bad "a note at 100 percent"
[[ -z $(_al_volume_note '' '') && -z $(_al_volume_note x y) ]] && ok "no note when df gave nothing usable" || bad "no note when df gave nothing usable"
_al_volume_note >/dev/null && ok "reading the real volume does not fail" || bad "reading the real volume does not fail"

# ---- guided lockdown in mode log ----
nl=$AIRLOCK_ROOT/.airlock/net.log
mkdir -p $AIRLOCK_ROOT/.airlock/zsh
now=$(date -u +%s)
hosts() {   # count [day stamp]: count unlisted hosts let through in mode log
  local i; for i in {1..$1}; do printf '%s\tlog\th%s.example.com:443\tnot on the list, mode log\n' ${2:-2026-12-14T10:00:00Z} $i; done
}
stamp() { date -u -r $(( now - $1 * 86400 )) +%Y-%m-%dT%H:%M:%SZ }
hosts 9 $(stamp 0) >$nl
AIRLOCK_NET=log
[[ -z $(_al_net_learn_note $now) ]] && ok "lockdown: no note with 9 hosts on the first day" || bad "lockdown: no note with 9 hosts on the first day: $(_al_net_learn_note $now)"
hosts 10 $(stamp 0) >$nl
out=$(_al_net_learn_note $now)
[[ $out == *"10 unlisted hosts"*"airlock net acme learn"*"mode enforce"* ]] && ok "lockdown: a note from 10 hosts on, with learn and enforce" || bad "lockdown: a note from 10 hosts on: $out"
AIRLOCK_NET=enforce
[[ -z $(_al_net_learn_note $now) ]] && ok "lockdown: no note outside mode log" || bad "lockdown: no note outside mode log"
AIRLOCK_NET=log
hosts 2 $(stamp 4) >$nl.1; hosts 1 $(stamp 0) >$nl
out=$(_al_net_learn_note $now)
[[ $out == *"2 unlisted hosts recorded in 4 days"* ]] && ok "lockdown: a note after 3 days, counting both halves of the log once per host" || bad "lockdown: a note after 3 days: $out"
rm -f $nl.1
{ hosts 14 $(stamp 0); printf '%s\tlog\tgit.example.com:22\tx\n%s\tdeny\tevil.example.com:443\tx\n%s\tlog\tBAD\x01HOST:443\tx\n' $(stamp 0) $(stamp 0) $(stamp 0) } >$nl
printf 'mode log\nallow h1.example.com\nallow h2.example.com:443\ndeny h3.example.com\nallow git.example.com:22\n' >$AIRLOCK_ROOT/.airlock/network
printf 'allow h4.example.com\n' >$AIRLOCK_ROOT/.airlock/zsh/net-defaults
out=$(_al_net_learn_note $now)
[[ $out == *" 10 unlisted hosts"* ]] && ok "lockdown: hosts on the list by now, in the defaults, refused or malformed are not counted" || bad "lockdown: hosts on the list by now are not counted: $out"
printf 'mode log\nallow *.example.com\nallow git.example.com:22\n' >$AIRLOCK_ROOT/.airlock/network
[[ -z $(_al_net_learn_note $now) ]] && ok "lockdown: no note once a wildcard covers them all" || bad "lockdown: no note once a wildcard covers them all: $(_al_net_learn_note $now)"
rm -f $nl $AIRLOCK_ROOT/.airlock/network $AIRLOCK_ROOT/.airlock/zsh/net-defaults
[[ -z $(_al_net_learn_note $now) ]] && ok "lockdown: no note without a log" || bad "lockdown: no note without a log"
_al_net_learn_note >/dev/null && ok "lockdown: works without a time given" || bad "lockdown: works without a time given"
unset AIRLOCK_NET

# ---- al space ----
head -c 3000000 /dev/zero >$AIRLOCK_ROOT/.airlock/home/Library/Caches/go-build/blob
head -c 1200000 /dev/zero >$AIRLOCK_ROOT/.airlock/home/.npm/blob
head -c 1200000 /dev/zero >$AIRLOCK_ROOT/repos/api/blob
out=$(airlock space)
first=$(print -r -- $out | grep -n 'MB\|GB' | head -1)
[[ $first == *".airlock/home/Library/Caches/go-build" ]] && ok "al space lists the largest folder first, caches by name" || bad "al space lists the largest folder first: $out"
[[ $out == *".airlock/home/.npm"* && $out == *"repos/api"* ]] && ok "al space covers hidden home folders and repos" || bad "al space covers hidden home folders and repos: $out"
[[ $out != *$AIRLOCK_ROOT/* ]] && ok "al space shows paths relative to the workspace" || bad "al space shows paths relative to the workspace: $out"
head -c 5000000 /dev/zero >$AIRLOCK_ROOT/.airlock/home/big.bin
head -c 2000000 /dev/zero >$AIRLOCK_ROOT/export.zip
mkdir -p $AIRLOCK_ROOT/.airlock/home/.emptyish
out=$(airlock space)
first=$(print -r -- $out | grep -n 'MB\|GB' | head -1)
[[ $first == *".airlock/home/big.bin" ]] && ok "al space also lists single large files in the home" || bad "al space also lists single large files in the home: $out"
[[ $out == *" export.zip"* ]] && ok "al space lists what lies at the top of the workspace" || bad "al space lists what lies at the top of the workspace: $out"
[[ $out != *".emptyish"* && $out != *" 0 MB"* ]] && ok "al space leaves out what takes no room" || bad "al space leaves out what takes no room: $out"
[[ $(print -r -- $out | grep -c 'home/Library$') == 0 ]] && ok "the Library folder itself is not counted on top of its caches" || bad "Library counted twice: $out"

# ---- airlock info and the briefing for Claude Code ----
B=${0:A:h:h}/share/bin
mkdir -p $AIRLOCK_ROOT/.airlock/zsh $tmp/real $tmp/wsbin
cp ${0:A:h:h}/share/workspace.zsh $AIRLOCK_ROOT/.airlock/zsh/workspace.zsh
cp $B/claude $B/airlock $tmp/wsbin/
print -l 'isolated=aws gh' 'shared=node' 'modes=aws:isolated clipboard:isolated gh:isolated keychain:isolated' >$AIRLOCK_ROOT/.airlock/zsh/status
print -l '# list' 'allow example.com' 'socket /tmp/db.sock' >$AIRLOCK_ROOT/.airlock/network
export AIRLOCK_REAL_HOME=/Users/me AIRLOCK_NET=enforce AIRLOCK_SSH=isolated AIRLOCK_SCRUBBED="GH_TOKEN NODE_OPTIONS"
out=$($tmp/wsbin/airlock info)
[[ $out == *'workspace for the client "acme"'* ]] && ok "airlock info works without an interactive shell and names the client" || bad "airlock info names the client: $out"
[[ $out == *"Clipboard: closed"*"airlock share acme clipboard"* ]] && ok "info: closed clipboard, with the command that opens it" || bad "info: closed clipboard"
[[ $out == *"Open now: /tmp/db.sock"*"airlock net acme socket"* ]] && ok "info: the sockets that are open, and how to open one" || bad "info: sockets"
[[ $out == *"listed hosts only"*"airlock net acme allow"* ]] && ok "info: network mode enforce" || bad "info: network mode enforce"
[[ $out == *"removed on the way in: GH_TOKEN, NODE_OPTIONS"* ]] && ok "info: names of removed variables" || bad "info: removed variables"
print -l 'isolated=aws gh' 'shared=node' 'modes=aws:isolated clipboard:shared gh:isolated keychain:isolated' >$AIRLOCK_ROOT/.airlock/zsh/status
out=$(AIRLOCK_NET=off $tmp/wsbin/airlock info)
[[ $out == *"Clipboard: open"* && $out != *"share acme clipboard"* && $out == *"Network: open"* ]] && ok "info follows the state: shared clipboard, open network" || bad "info follows the state: $out"

print -r -- '#!/bin/sh
for a in "$@"; do printf "[%s]\n" "$a"; done' >$tmp/real/claude; chmod +x $tmp/real/claude
run_claude() { PATH=$tmp/wsbin:$tmp/real:/usr/bin:/bin $tmp/wsbin/claude "$@" }
out=$(run_claude)
[[ $out == "[--append-system-prompt]"$'\n'"[You are running inside an airlock workspace"* ]] && ok "claude starts with the briefing" || bad "claude starts with the briefing: ${out[1,200]}"
out=$(run_claude -p "what is here")
[[ $out == *"[--append-system-prompt]"*"[-p]"$'\n'"[what is here]" ]] && ok "the user's own arguments follow unchanged" || bad "the user's own arguments follow unchanged: ${out[-200,-1]}"
[[ $(run_claude mcp list) == "[mcp]"$'\n'"[list]" ]] && ok "a subcommand (claude mcp list) gets no briefing" || bad "a subcommand gets no briefing"
[[ $(run_claude --append-system-prompt mine) == "[--append-system-prompt]"$'\n'"[mine]" ]] && ok "a system prompt of the user's own is left alone" || bad "a system prompt of the user's own is left alone"
[[ $(AIRLOCK_CLAUDE_BRIEF=0 run_claude -c) == "[-c]" ]] && ok "AIRLOCK_CLAUDE_BRIEF=0 turns it off" || bad "AIRLOCK_CLAUDE_BRIEF=0 turns it off"
out=$(PATH=$tmp/wsbin:/usr/bin:/bin $tmp/wsbin/claude 2>&1); rc=$?
[[ $rc == 127 && $out == *"not installed"* ]] && ok "without a real claude it says so and does not call itself" || bad "without a real claude: rc=$rc $out"

out=$($tmp/wsbin/airlock reload); rc=$?
[[ $rc == 1 && $out == *"only works typed into that shell"* && ! -e $AIRLOCK_ROOT/.airlock/tmp/.reload-cwd ]] && ok "airlock reload from a program explains itself and restarts nothing" || bad "airlock reload from a program: rc=$rc $out"

# ---- the client name typed as outside ----
out=$(airlock net acme port 8765)
[[ $out == *"'airlock net acme port 8765'"* && $out != *"acme acme"* ]] && ok "airlock net <client> … inside names the outside command without doubling the client" || bad "client name doubled: $out"
out=$(airlock net port 8765)
[[ $out == *"'airlock net acme port 8765'"* ]] && ok "airlock net … without the client still names the outside command" || bad "outside command: $out"
[[ $(airlock net acme) == $(airlock net) && $(airlock info acme) == $(airlock info) ]] && ok "the own client name after a command is accepted" || bad "the own client name after a command is accepted"

print "\n$pass passed, $failed failed"
(( failed == 0 ))
