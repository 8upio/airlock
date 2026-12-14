#!/bin/zsh
# Tests for the menu bar plugin (menubar/airlock.30s.sh) against a stand-in
# airlock. Runs anywhere with zsh, touches nothing outside a temp dir:
# zsh tests/menubar.zsh

emulate -L zsh
setopt pipe_fail

typeset -i pass=0 failed=0
ok()  { (( ++pass ));   print -r -- "  ok    $1" }
bad() { (( ++failed )); print -r -- "  FAIL  $1"; print -r -- "::error title=airlock menubar test::$1" }

P=${0:A:h:h}/menubar/airlock.30s.sh
tmp=$(mktemp -d); trap 'rm -rf -- $tmp' EXIT
calls=$tmp/calls
# stand-in: prints $tmp/list for 'list --porcelain', records every other call
cat >$tmp/airlock <<STUB
#!/bin/zsh
if [[ \$1 == list ]]; then cat $tmp/list; else print -r -- "\$*" >>$calls; fi
STUB
chmod +x $tmp/airlock
export AIRLOCK_BIN=$tmp/airlock
menu() { zsh $P "$@" }

: >$tmp/list
out=$(menu)
[[ ${${(f)out}[1]} == "🔒 | sfimage=lock.fill" ]] && ok "nothing open: a closed lock" || bad "nothing open: a closed lock ($out)"
[[ $out == *"No workspaces yet"* ]] && ok "no clients: says how to make one" || bad "no clients: says how to make one ($out)"

printf 'acme\topen\t80\nglobex\tclosed\t\n' >$tmp/list
out=$(menu)
[[ ${${(f)out}[1]} == "🔓 acme 1h 20m | sfimage=lock.open.fill" ]] && ok "one open: its name and today's hours in the title" || bad "one open: name and hours in the title (${${(f)out}[1]})"
[[ $out == *"acme   1h 20m today"* && $out == *"param1=close param2=acme"* ]] && ok "an open client can be closed from the menu" || bad "an open client can be closed from the menu ($out)"
[[ $out == *"globex | bash="*"param1=open param2=globex"* ]] && ok "a closed client can be opened from the menu" || bad "a closed client can be opened from the menu ($out)"
[[ $out == *"Lock all | bash="*"param1=close-all"* ]] && ok "lock all while something is open" || bad "lock all while something is open ($out)"

printf 'acme\topen\t80\nbeta\topen\t5\n' >$tmp/list
out=$(menu)
[[ ${${(f)out}[1]} == "🔓 2 open 1h 25m | sfimage=lock.open.fill" ]] && ok "two open: count and summed hours" || bad "two open: count and summed hours (${${(f)out}[1]})"

printf 'Bad|name\topen\t1\nok-1\topen\tx\n../x\tclosed\t\n' >$tmp/list
out=$(menu)
[[ $out != *"Bad|name"* && $out != *"../x"* ]] && ok "names airlock would not accept are left out (no menu syntax injection)" || bad "odd names are left out ($out)"
[[ $out == *"ok-1   0m today"* ]] && ok "minutes that are not a number count as 0" || bad "minutes that are not a number count as 0 ($out)"

: >$calls
menu open '../etc' ; menu close 'a|b'; menu time ''
[[ ! -s $calls ]] && ok "actions refuse names airlock would not accept" || bad "actions refuse odd names ($(<$calls))"

printf 'globex\tclosed\t\n' >$tmp/list
out=$(cd ${P:h:h} && zsh menubar/${P:t})
[[ $out == *"bash=\"$P\" param1=open param2=globex"* ]] && ok "menu items name the plugin by its full path, also when started by a relative one" || bad "menu items name the plugin by its full path ($out)"

AIRLOCK_BIN=$tmp/missing zsh $P >$tmp/out
[[ $(head -1 $tmp/out) == "airlock ⚠" ]] && ok "airlock missing: a warning instead of an empty menu" || bad "airlock missing: a warning ($(<$tmp/out))"

print "\n$pass passed, $failed failed"
(( failed == 0 ))
