#!/bin/zsh
# <xbar.title>airlock</xbar.title>
# <xbar.version>1</xbar.version>
# <xbar.author>8up</xbar.author>
# <xbar.desc>Which airlock workspaces are open (decrypted), hours today, lock all.</xbar.desc>
# <xbar.dependencies>airlock</xbar.dependencies>
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideLastUpdated>true</swiftbar.hideLastUpdated>
# <swiftbar.hideDisablePlugin>true</swiftbar.hideDisablePlugin>
#
# Menu bar plugin for SwiftBar (https://swiftbar.app) and xbar: shows the open
# workspaces with today's hours, opens and closes them, and locks all at once.
# Install: link this file into the plugin folder of SwiftBar or xbar. The name
# sets the refresh: airlock.30s.sh every 30 seconds.
# Menu items call this script again with an action, so that a failure shows
# up as a notification instead of disappearing.

emulate -L zsh
setopt no_unset pipe_fail
self=${0:A}   # before the cd: a relative $0 would point elsewhere after it
A=${AIRLOCK_BIN:-$HOME/.local/bin/airlock}; A=${A:A}
cd /    # never hold a client volume (it would block unmounting)
path=($HOME/.local/bin /opt/homebrew/bin /usr/local/bin $path)   # GUI apps start with a short PATH: op, bw, gh

notify() {   # message: argv, never part of the script text
  /usr/bin/osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "airlock"' -e 'end run' "$1" >/dev/null 2>&1
}

hm() {   # minutes -> "1h 20m"
  local m=$1
  if (( m >= 60 )); then print -r -- "$(( m / 60 ))h $(( m % 60 ))m"; else print -r -- "${m}m"; fi
}

valid() { [[ ${1:-} =~ '^[a-z0-9][a-z0-9-]{0,40}$' ]] }   # as valid_name in bin/airlock

run_action() {   # action [client]
  local out
  case $1 in
    open)
      valid ${2:-} || return 1
      out=$("$A" open $2 2>&1) || notify "could not open $2: ${${out##*airlock: }[1,180]}" ;;
    close)
      valid ${2:-} || return 1
      out=$("$A" close $2 2>&1) || notify "$2 is still open: ${${out//$'\n'/ }[1,180]}. Close its programs, or in a terminal: airlock close -f $2" ;;
    close-all)
      out=$("$A" close --all 2>&1) && notify "all workspaces locked" \
        || notify "not all could be locked: ${${out//$'\n'/ }[1,180]}. In a terminal: airlock close -f -a" ;;
    time)
      valid ${2:-} || return 1
      out=$("$A" time $2 today 2>&1); notify "${${out//$'\n'/ }[1,200]}" ;;
  esac
}

if (( $# )); then run_action "$@"; exit 0; fi

if [[ ! -x $A ]]; then
  print -r -- "airlock ⚠"
  print -- "---"
  print -r -- "airlock not found at $A | color=red"
  print -r -- "Install: https://github.com/8upio/airlock | href=https://github.com/8upio/airlock"
  exit 0
fi

local -a open=() closed=() w
local line total=0 m
for line in ${(f)"$("$A" list --porcelain 2>/dev/null)"}; do
  w=("${(@ps:\t:)line}")
  valid ${w[1]:-} || continue
  if [[ ${w[2]:-} == open ]]; then
    m=${w[3]:-0}; [[ $m == <-> ]] || m=0
    open+=("${w[1]}:$m")
    (( total += m ))
  else
    closed+=(${w[1]})
  fi
done

# title: closed lock when nothing is decrypted, else the open clients
local e n
if (( ${#open} == 0 )); then
  print -r -- "🔒 | sfimage=lock.fill"
elif (( ${#open} == 1 )); then
  print -r -- "🔓 ${open[1]%%:*} $(hm ${open[1]##*:}) | sfimage=lock.open.fill"
else
  print -r -- "🔓 ${#open} open $(hm $total) | sfimage=lock.open.fill"
fi
print -- "---"

if (( ${#open} )); then
  print -- "Open (decrypted) | size=11"
  for e in $open; do
    n=${e%%:*} m=${e##*:}
    print -r -- "$n   $(hm $m) today"
    print -r -- "--Open a terminal | bash=\"$self\" param1=open param2=$n terminal=false"
    print -r -- "--Hours today | bash=\"$self\" param1=time param2=$n terminal=false"
    print -r -- "--Close | bash=\"$self\" param1=close param2=$n terminal=false refresh=true"
  done
  print -- "---"
  print -r -- "Lock all | bash=\"$self\" param1=close-all terminal=false refresh=true sfimage=lock.fill"
  print -- "---"
fi
if (( ${#closed} )); then
  print -- "Closed | size=11"
  for n in $closed; do
    print -r -- "$n | bash=\"$self\" param1=open param2=$n terminal=false refresh=true"
  done
  print -- "---"
fi
(( ${#open} + ${#closed} )) || { print -- "No workspaces yet. In a terminal: airlock new <client>"; print -- "---" }
print -- "Refresh | refresh=true"
