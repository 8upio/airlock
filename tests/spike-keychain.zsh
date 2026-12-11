#!/bin/zsh
# Spike for security step 2 (F2, docs/SECURITY-PLAN.md), round 2.
#
# Round 1 (macOS 26.7, arm64) found:
#   - a keychain at $HOME/Library/Keychains/login.keychain-db is the default
#     keychain when HOME is overridden; no plist needed; nothing reaches the
#     real login keychain
#   - inside the sandbox with `keychain` isolated: the real login keychain is
#     unreachable (default, by path, dump); add/find work against a client
#     keychain created outside; https and git over https keep working
#   - with `keychain` isolated and NO client keychain, add-generic-password hangs
#   - open: `unlock-keychain -p` right after create said "passphrase not correct"
#
# Round 2 found:
#   - lock/unlock work (argv and `security -i` on stdin) for any keychain NOT
#     named login.keychain-db; a locked keychain makes find hang (dialog)
#   - a keychain named login.keychain-db in $HOME/Library/Keychains: unlock
#     always returns errSecAuthFailed although the keychain is unlocked
#     afterwards (login keychain special case; may test the password against
#     the account, so we do not want it)
#   - the volume unmounts with a keychain on it; after remount it is still
#     unlocked (securityd keeps the state): lock it on close
#
# Round 3: a keychain with another name, made the default for that HOME only.
# Diagnostic only, never fails.
# CI only. It changes keychain settings and must not run on a real Mac.

emulate -L zsh
setopt pipe_fail
[[ ${CI:-} == true ]] || { print -u2 "spike-keychain: CI only (touches keychain settings)"; exit 1 }

A=${0:A:h:h}/bin/airlock
export AIRLOCK_SIZE=200m AIRLOCK_SECRETS=keychain AIRLOCK_BANNER=0 AIRLOCK_UPDATE_CHECK=0 AIRLOCK_TIME=0
export AIRLOCK_VAULTS=$HOME/Airlock-spike AIRLOCK_MOUNTS=$HOME/clients-spike AIRLOCK_CONFIG=/dev/null
REAL_HOME=$HOME

# seconds cmd... : own process group, the whole group is killed on timeout (rc 142)
T() {
  perl -e '$t=shift; $p=fork; if(!$p){setpgrp(0,0); exec @ARGV or exit 127}
           $SIG{ALRM}=sub{kill "KILL",-$p}; alarm $t; waitpid $p,0;
           exit(($? & 127) ? 142 : $? >> 8)' "$@"
}
run() {   # label cmd... -> prints rc and output, sets REPLY
  local label=$1 rc; shift
  REPLY=$(T 25 "$@" 2>&1 </dev/null); rc=$?
  print -r -- "[$label] rc=$rc$( (( rc == 142 )) && print ' (TIMEOUT)')"
  [[ -n $REPLY ]] && print -r -- "$REPLY" | sed 's/^/      /'
  return $rc
}
finding() { print -r -- "  => $*"; print -r -- "::notice title=keychain spike::$*" }
sec_stdin() {   # label home command-line -> run one security command through `security -i`
  local rc
  REPLY=$(print -r -- "$3" | T 25 env HOME=$2 security -i 2>&1); rc=$?
  print -r -- "[$1] rc=$rc"; [[ -n $REPLY ]] && print -r -- "$REPLY" | sed 's/^/      /'
  return $rc
}

cleanup() {
  zsh $A close -f -a &>/dev/null
  security delete-generic-password -s airlock -a sp-a &>/dev/null
  security delete-keychain $REAL_HOME/Library/Keychains/airlock-spike-ctl.keychain-db &>/dev/null
  rm -rf -- "$REAL_HOME/Airlock-spike" "$REAL_HOME/clients-spike" "$REAL_HOME/.config/airlock/state"/sp-a.sums
  return 0
}
trap cleanup EXIT

print -r -- "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), $(uname -m)"
REAL_PLIST=$REAL_HOME/Library/Preferences/com.apple.security.plist
state() {
  print -r -- "[$1] real default: $(security default-keychain 2>&1 | tr -d '\n')"
  print -r -- "[$1] real list:    $(security list-keychains 2>&1 | tr -s ' \n' ' ')"
  print -r -- "[$1] real plist:   $( [[ -e $REAL_PLIST ]] && shasum $REAL_PLIST | cut -c1-12 || print none)"
}
prefs() {   # label home
  print -r -- "[$1] files under $2/Library:"
  (cd $2/Library && find . -type f | sed 's/^/      /')
  local f=$2/Library/Preferences/com.apple.security.plist
  [[ -e $f ]] && plutil -p $f 2>&1 | sed 's/^/      plist: /'
}
state before

print -r -- ""
print -r -- "== X: other name, default for this HOME only, no sandbox"
H=$(mktemp -d); H=${H:A}/home; KC=$H/Library/Keychains/airlock.keychain-db
mkdir -p $H/Library/Keychains $H/Library/Preferences
h() { local l=$1; shift; run $l env HOME=$H "$@" }
h X1-create        security create-keychain -p pw123 $KC
h X1-settings      security set-keychain-settings $KC
h X1-default-0     security default-keychain
h X1-list-0        security list-keychains
h X1-set-default   security default-keychain -s $KC
h X1-set-list      security list-keychains -s $KC
h X1-default-1     security default-keychain
d1=$REPLY
h X1-list-1        security list-keychains
prefs X1 $H
state after-X1
[[ $d1 == *$KC* ]] && finding "X1: default-keychain -s under HOME override makes it the default for that HOME" \
                   || finding "X1: default-keychain -s under HOME override did NOT take ($d1)"
[[ -e $H/Library/Preferences/com.apple.security.plist ]] && finding "X1: the setting is a plist inside that HOME" \
                                                         || finding "X1: no plist inside that HOME"
h X2-add           security add-generic-password -s airlock-spike -a x -w val
h X2-find          security find-generic-password -s airlock-spike -a x -w
x2=$REPLY
run X2-find-real   security find-generic-password -s airlock-spike -a x -w
[[ $x2 == val && $REPLY != val ]] && finding "X2: add/find without a keychain argument use the HOME's default; the real keychain is untouched" \
                                  || finding "X2: FAILED (home: '$x2', real: '$REPLY')"
security delete-generic-password -s airlock-spike &>/dev/null
h X3-lock          security lock-keychain $KC
h X3-unlock-wrong  security unlock-keychain -p nope $KC
h X3-find-locked   security find-generic-password -s airlock-spike -a x -w
x3=$? x3o=$REPLY
sec_stdin X3-unlock-stdin $H "unlock-keychain -p pw123 $KC"
x3u=$?
h X3-find          security find-generic-password -s airlock-spike -a x -w
finding "X3: after a wrong password: find rc=$x3 ($( [[ $x3o == val ]] && print READABLE || print 'not readable')); right password via stdin rc=$x3u -> find '$REPLY'"

# can we write the plist ourselves instead of calling security (no side effects)?
H2=$(mktemp -d); H2=${H2:A}/home; KC2=$H2/Library/Keychains/airlock.keychain-db
mkdir -p $H2/Library/Keychains $H2/Library/Preferences
run X4-create env HOME=$H2 security create-keychain -p pw123 $KC2
[[ -e $H/Library/Preferences/com.apple.security.plist ]] && sed "s|$H|$H2|g" <(plutil -convert xml1 -o - $H/Library/Preferences/com.apple.security.plist) >$H2/Library/Preferences/com.apple.security.plist
run X4-default env HOME=$H2 security default-keychain
[[ $REPLY == *$KC2* ]] && finding "X4: a plist written by hand is honoured" || finding "X4: a plist written by hand is NOT honoured ($REPLY)"

print -r -- ""
print -r -- "== S: the same on a client volume, inside the sandbox"
zsh $A new sp-a >/dev/null 2>&1 || print -r -- "FAILED: airlock new sp-a"
zsh $A isolate sp-a keychain >/dev/null 2>&1 || print -r -- "FAILED: isolate keychain"
real_pw=$(security find-generic-password -s airlock -a sp-a -w 2>/dev/null)
ra=$AIRLOCK_MOUNTS/sp-a; ch=$ra/.airlock/home; CKC=$ch/Library/Keychains/airlock.keychain-db
inside() { local l=$1; shift; run $l zsh $A run sp-a -- /bin/sh -c "$*" }
mkdir -p $ch/Library/Keychains $ch/Library/Preferences
sec_stdin S1-create   $ch "create-keychain -p pw123 $CKC"
run S1-settings       env HOME=$ch security set-keychain-settings $CKC
run S1-set-default    env HOME=$ch security default-keychain -s $CKC
run S1-set-list       env HOME=$ch security list-keychains -s $CKC
prefs S1 $ch
state after-S1
inside S2-default     "security default-keychain"
inside S2-list        "security list-keychains"
inside S2-add         "security add-generic-password -U -s 'Claude Code-credentials' -a runner -w tok1"
inside S2-find        "security find-generic-password -s 'Claude Code-credentials' -a runner -w"
[[ $REPLY == tok1 ]] && finding "S2: inside the sandbox, add/find use the client keychain" || finding "S2: add/find inside FAILED ('$REPLY')"
out=$(T 25 zsh $A run sp-a -- /bin/sh -c "security find-generic-password -s airlock -a sp-a -w; security find-generic-password -s airlock -a sp-a -w $REAL_HOME/Library/Keychains/login.keychain-db; security dump-keychain -d $REAL_HOME/Library/Keychains/login.keychain-db" 2>/dev/null </dev/null)
[[ -n $real_pw && $out == *$real_pw* ]] && finding "S2: LEAK: a volume password from the real login keychain is readable" || finding "S2: volume passwords in the real login keychain are not readable"
run S3-lock           env HOME=$ch security lock-keychain $CKC
out=$(T 60 zsh $A close sp-a 2>&1); print -r -- "[S3-close] rc=$? ${out//$'\n'/ }"
inside S3-find-locked "security find-generic-password -s 'Claude Code-credentials' -a runner -w"
finding "S3: after lock + remount, find inside: rc=$? ('$REPLY')"
sec_stdin S3-unlock   $ch "unlock-keychain -p pw123 $CKC"
s3=$?
inside S3-find        "security find-generic-password -s 'Claude Code-credentials' -a runner -w"
finding "S3: unlock via stdin rc=$s3 -> find inside '$REPLY'"
inside S4-https       "curl -fsS -m 15 -o /dev/null https://example.com && echo https-ok"
state at-end

print -r -- ""
print -r -- "spike done"
exit 0
