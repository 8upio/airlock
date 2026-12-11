#!/bin/zsh
# Spike for security step 2 (F2, docs/SECURITY-PLAN.md): how does the Security
# framework find the default keychain when $HOME is the client home, and can a
# workspace live with its own keychain while the real login keychain is out of
# reach? Diagnostic only: prints findings, never fails the build.
#
# CI only. It changes keychain settings and must not run on a real Mac.

emulate -L zsh
setopt pipe_fail
[[ ${CI:-} == true ]] || { print -u2 "spike-keychain: CI only (touches keychain settings)"; exit 1 }

A=${0:A:h:h}/bin/airlock
export AIRLOCK_SIZE=200m AIRLOCK_SECRETS=keychain AIRLOCK_BANNER=0 AIRLOCK_UPDATE_CHECK=0 AIRLOCK_TIME=0
export AIRLOCK_VAULTS=$HOME/Airlock-spike AIRLOCK_MOUNTS=$HOME/clients-spike AIRLOCK_CONFIG=/dev/null
REAL_HOME=$HOME
REAL_KC=$HOME/Library/Keychains/login.keychain-db
REAL_PLIST=$HOME/Library/Preferences/com.apple.security.plist

T() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@" }   # seconds cmd... (rc 142 = timed out)

run() {   # label cmd... -> prints rc and output, sets REPLY
  local label=$1 rc; shift
  REPLY=$(T 40 "$@" 2>&1 </dev/null); rc=$?
  print -r -- "[$label] rc=$rc$( (( rc == 142 )) && print ' (TIMEOUT: probably waiting for a dialog)')"
  [[ -n $REPLY ]] && print -r -- "$REPLY" | sed 's/^/      /'
  return $rc
}
finding() { print -r -- "  => $*"; print -r -- "::notice title=keychain spike::$*" }
state() {   # label -> real keychain settings, to see whether anything leaked out
  print -r -- "[$1] real default: $(security default-keychain 2>&1 | tr -d '\n')"
  print -r -- "[$1] real list:    $(security list-keychains 2>&1 | tr -s ' \n' ' ')"
  print -r -- "[$1] real plist:   $(shasum $REAL_PLIST 2>/dev/null | cut -c1-12 || print none)"
}

cleanup() {
  zsh $A close -f -a &>/dev/null
  local n
  for n in sp-a sp-b; do security delete-generic-password -s airlock -a $n &>/dev/null; done
  security delete-generic-password -s airlock-spike &>/dev/null
  rm -rf -- "$REAL_HOME/Airlock-spike" "$REAL_HOME/clients-spike" "$REAL_HOME/.config/airlock/state"/sp-[ab].sums
  return 0
}
trap cleanup EXIT

print "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), $(uname -m)"
state before

# ---------------------------------------------------------------------------
print "\n== A: HOME override, no sandbox"
H=$(mktemp -d)/home; KC=$H/Library/Keychains/login.keychain-db
mkdir -p $H/Library/Keychains $H/Library/Preferences
h() { local l=$1; shift; run $l env HOME=$H "$@" }

h A1-default-empty-home   security default-keychain
h A1-list-empty-home      security list-keychains
h A1-login-empty-home     security login-keychain
[[ $REPLY == *$H* ]] && finding "A1: login keychain path follows \$HOME" || finding "A1: login keychain path does NOT follow \$HOME ($REPLY)"

h A2-create               security create-keychain -p spikepw $KC
h A2-unlock               security unlock-keychain -p spikepw $KC
h A2-settings             security set-keychain-settings $KC
h A3-default-after-create security default-keychain
[[ $REPLY == *$KC* ]] && finding "A3: a keychain at \$HOME/Library/Keychains/login.keychain-db is the default, no plist needed" \
                      || finding "A3: created keychain is NOT picked up as default ($REPLY)"
h A3-list-after-create    security list-keychains
ls -la $H/Library/Preferences $H/Library/Keychains 2>&1 | sed 's/^/      /'

h A5-add-default          security add-generic-password -s airlock-spike -a a1 -w v1
h A6-find-default         security find-generic-password -s airlock-spike -a a1 -w
in_home=$REPLY
run A7-find-in-real       security find-generic-password -s airlock-spike -a a1 -w
in_real=$REPLY
run A7-find-by-path       security find-generic-password -s airlock-spike -a a1 -w $KC
if [[ $in_home == v1 && $in_real != v1 ]]; then finding "A5-7: add/find without a keychain argument use the HOME keychain; nothing lands in the real login keychain"
elif [[ $in_real == v1 ]]; then finding "A5-7: LEAK: the item landed in the REAL login keychain despite HOME override"
else finding "A5-7: add/find via default keychain failed under HOME override"; fi
security delete-generic-password -s airlock-spike &>/dev/null
state after-A-plain

# explicit default-keychain -s under HOME override: where is it written?
h A8-set-default          security default-keychain -s $KC
h A8-default              security default-keychain
ls -la $H/Library/Preferences 2>&1 | sed 's/^/      /'
state after-A8
[[ -e $H/Library/Preferences/com.apple.security.plist ]] && finding "A8: default-keychain -s under HOME override writes the plist in the HOME given" \
                                                         || finding "A8: default-keychain -s wrote no plist into the HOME given (see real state above)"

# ---------------------------------------------------------------------------
print "\n== B: inside the airlock sandbox, keychain isolated"
zsh $A new sp-a >/dev/null 2>&1 || print "FAILED: airlock new sp-a"
zsh $A new sp-b >/dev/null 2>&1 || print "FAILED: airlock new sp-b"
real_pw_b=$(security find-generic-password -s airlock -a sp-b -w 2>/dev/null)
[[ -n $real_pw_b ]] || print "FAILED: no volume password for sp-b in the real keychain"
ra=$AIRLOCK_MOUNTS/sp-a; ch=$ra/.airlock/home; CKC=$ch/Library/Keychains/login.keychain-db
inside() { local l=$1; shift; run $l zsh $A run sp-a -- /bin/sh -c "$*" }
leak() {   # label snippet -> does the snippet print sp-b's volume password? (never printed)
  local out; out=$(T 40 zsh $A run sp-a -- /bin/sh -c "$2" 2>/dev/null </dev/null); local rc=$?
  if [[ -n $real_pw_b && $out == *$real_pw_b* ]]; then print -r -- "[$1] rc=$rc LEAK: other client's volume password readable"; return 0
  else print -r -- "[$1] rc=$rc not readable"; return 1; fi
}

print "-- B0: today's default (keychain shared)"
leak B0-shared-default "security find-generic-password -s airlock -a sp-b -w" && finding "B0: F2 confirmed with keychain shared"

print "-- B1: keychain isolated, no client keychain yet"
run B1-isolate zsh $A isolate sp-a keychain
ls -la $ch/Library 2>&1 | sed 's/^/      /'
zsh $A profile sp-a | grep -n -i 'keychain\|security.plist' | sed 's/^/      profile: /'
inside B1-default        "security default-keychain"
inside B1-list           "security list-keychains"
leak B1-find-default     "security find-generic-password -s airlock -a sp-b -w"            ; l1=$?
leak B1-find-real-path   "security find-generic-password -s airlock -a sp-b -w $REAL_KC"   ; l2=$?
leak B1-dump-real-path   "security dump-keychain -d $REAL_KC"                              ; l3=$?
inside B1-cat-real       "head -c 16 $REAL_KC | od -c | head -2"
(( l1 && l2 && l3 )) && finding "B1: with keychain isolated the real login keychain is unreachable (default, by path, dump)" \
                     || finding "B1: real login keychain STILL reachable with keychain isolated (default=$l1 path=$l2 dump=$l3, 0 = leak)"
inside B1-https          "curl -fsS -m 20 -o /dev/null https://example.com && echo https-ok"
inside B1-git-https      "GIT_TERMINAL_PROMPT=0 git ls-remote https://github.com/octocat/Hello-World HEAD | cut -c1-12"
inside B1-add-no-kc      "security add-generic-password -s airlock-spike -a in1 -w v1"

print "-- B2: client keychain created outside (as airlock would), used inside"
mkdir -p $ch/Library/Keychains
run B2-create   env HOME=$ch security create-keychain -p clientpw $CKC
run B2-settings env HOME=$ch security set-keychain-settings $CKC
run B2-unlock   env HOME=$ch security unlock-keychain -p clientpw $CKC
state after-B2-create
inside B2-default        "security default-keychain"
inside B2-add            "security add-generic-password -s airlock-spike -a in2 -w v2"
inside B2-find           "security find-generic-password -s airlock-spike -a in2 -w"
[[ $REPLY == v2 ]] && finding "B2: add and find work inside the sandbox against the client keychain" \
                   || finding "B2: add/find inside the sandbox against the client keychain FAILED"
run B2-find-real         security find-generic-password -s airlock-spike -a in2 -w
[[ $REPLY == v2 ]] && finding "B2: LEAK: item written inside landed in the real login keychain"
inside B2-find-2nd-run   "security find-generic-password -s airlock-spike -a in2 -w"
leak B2-find-other       "security find-generic-password -s airlock -a sp-b -w" && finding "B2: F2 still open with a client keychain"
inside B2-create-inside  "security create-keychain -p x \$HOME/Library/Keychains/second.keychain-db && echo created-inside"
inside B2-lock-inside    "security lock-keychain \$HOME/Library/Keychains/login.keychain-db; security find-generic-password -s airlock-spike -a in2 -w"
[[ $REPLY == *v2* ]] && finding "B2: after lock-keychain inside, the item is still readable (?)" \
                     || finding "B2: a keychain locked inside stays locked there (no dialog can unlock it), rc/timeout above"
run B2-unlock-again env HOME=$ch security unlock-keychain -p clientpw $CKC

print "-- B3: unmount and remount"
out=$(zsh $A close sp-a 2>&1); rc=$?
print -r -- "[B3-close] rc=$rc ${out//$'\n'/ }"
(( rc == 0 )) && finding "B3: the volume unmounts with a client keychain on it" || finding "B3: the client keychain keeps the volume BUSY"
inside B3-find-after-remount "security find-generic-password -s airlock-spike -a in2 -w"
[[ $REPLY == v2 ]] && finding "B3: after remount the keychain is still unlocked" \
                   || finding "B3: after remount the keychain is locked: airlock must unlock it on every start"
run B3-unlock   env HOME=$ch security unlock-keychain -p clientpw $CKC
inside B3-find-after-unlock "security find-generic-password -s airlock-spike -a in2 -w"

print "-- B4: unlock without the password in argv (stdin command mode)"
T 40 zsh $A close sp-a >/dev/null 2>&1
T 40 zsh $A run sp-a -- /usr/bin/true </dev/null >/dev/null 2>&1     # remount
print -r -- "unlock-keychain -p clientpw $CKC" | T 40 env HOME=$ch security -i >/dev/null 2>&1
print -r -- "[B4-unlock-stdin] rc=$?"
inside B4-find "security find-generic-password -s airlock-spike -a in2 -w"
[[ $REPLY == v2 ]] && finding "B4: unlock through 'security -i' on stdin works (no password in argv)" \
                   || finding "B4: unlock through 'security -i' on stdin did not work"

state at-end
print "\nspike done"
exit 0
