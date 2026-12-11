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
# Round 2: lock, unlock (argv, stdin), remount. Diagnostic only, never fails.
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

# cycle <label> <home> <keychain path>: create, add, lock, find, unlock variants
cycle() {
  local l=$1 home=$2 kc=$3
  local -a e=(env HOME=$home)
  mkdir -p ${kc:h}
  run $l-create        $e security create-keychain -p pw123 $kc
  run $l-settings      $e security set-keychain-settings $kc
  run $l-info          $e security show-keychain-info $kc
  run $l-add           $e security add-generic-password -s airlock-spike -a x -w val $kc
  run $l-unlock-fresh  $e security unlock-keychain -p pw123 $kc
  local fresh=$?
  run $l-lock          $e security lock-keychain $kc
  run $l-info-locked   $e security show-keychain-info $kc
  run $l-find-locked   $e security find-generic-password -s airlock-spike -a x -w $kc
  local locked_rc=$? locked_out=$REPLY
  run $l-unlock-wrong  $e security unlock-keychain -p nope $kc
  run $l-unlock-argv   $e security unlock-keychain -p pw123 $kc
  local argv=$?
  run $l-find-unlocked $e security find-generic-password -s airlock-spike -a x -w $kc
  local after=$REPLY
  run $l-lock2         $e security lock-keychain $kc
  sec_stdin $l-unlock-stdin $home "unlock-keychain -p pw123 $kc"
  local stdin=$?
  run $l-find-stdin    $e security find-generic-password -s airlock-spike -a x -w $kc
  finding "$l: unlock fresh rc=$fresh, locked find rc=$locked_rc ($( [[ $locked_out == val ]] && print READABLE || print 'not readable')), unlock argv rc=$argv -> find '$after', unlock stdin rc=$stdin -> find '$REPLY'"
}

print -r -- ""
print -r -- "== U: lock and unlock, no sandbox"
H=$(mktemp -d); H=${H:A}/home; mkdir -p $H/Library/Keychains
cycle U1-control-real-home   $REAL_HOME $REAL_HOME/Library/Keychains/airlock-spike-ctl.keychain-db
cycle U2-home-login          $H         $H/Library/Keychains/login.keychain-db
cycle U3-home-other-name     $H         $H/Library/Keychains/other.keychain-db
cycle U4-home-other-dir      $H         $H/kc/elsewhere.keychain-db

print -r -- ""
print -r -- "== S: client keychain on the volume, sandbox, remount"
zsh $A new sp-a >/dev/null 2>&1 || print -r -- "FAILED: airlock new sp-a"
zsh $A isolate sp-a keychain >/dev/null 2>&1 || print -r -- "FAILED: isolate keychain"
ra=$AIRLOCK_MOUNTS/sp-a; ch=$ra/.airlock/home; CKC=$ch/Library/Keychains/login.keychain-db
inside() { local l=$1; shift; run $l zsh $A run sp-a -- /bin/sh -c "$*" }
mkdir -p $ch/Library/Keychains
run S1-create    env HOME=$ch security create-keychain -p pw123 $CKC
run S1-settings  env HOME=$ch security set-keychain-settings $CKC
inside S1-add    "security add-generic-password -s airlock-spike -a in -w val"
inside S1-find   "security find-generic-password -s airlock-spike -a in -w"
[[ $REPLY == val ]] || finding "S1: add/find inside FAILED this time"

inside S2-lock-inside "security lock-keychain"
inside S2-find-locked "security find-generic-password -s airlock-spike -a in -w"
s2=$? s2o=$REPLY
finding "S2: find inside while locked: rc=$s2 ($( [[ $s2o == val ]] && print READABLE || print 'not readable'))$( (( s2 == 142 )) && print ', it HANGS (dialog nobody sees)')"
inside S2-unlock-inside "security unlock-keychain -p pw123"
finding "S2: unlock from inside the sandbox with the password: rc=$?"
run S2-lock      env HOME=$ch security lock-keychain $CKC
run S2-unlock    env HOME=$ch security unlock-keychain -p pw123 $CKC
inside S2-find-after-unlock "security find-generic-password -s airlock-spike -a in -w"
finding "S2: after unlock outside, find inside -> '$REPLY'"

out=$(T 60 zsh $A close sp-a 2>&1); rc=$?
print -r -- "[S3-close] rc=$rc ${out//$'\n'/ }"
(( rc == 0 )) && finding "S3: the volume unmounts with a client keychain on it" || finding "S3: the client keychain keeps the volume BUSY"
inside S3-find-after-remount "security find-generic-password -s airlock-spike -a in -w"
s3=$? s3o=$REPLY
finding "S3: after remount, without unlocking: rc=$s3 ($( [[ $s3o == val ]] && print 'still unlocked' || print 'locked'))"
sec_stdin S3-unlock-stdin $ch "unlock-keychain -p pw123 $CKC"
inside S3-find-after-unlock "security find-generic-password -s airlock-spike -a in -w"
finding "S3: after remount and unlock via stdin: find -> '$REPLY'"

# what gh and Claude Code do: add -U (update), then find, from inside
inside S4-add-update "security add-generic-password -U -s 'Claude Code-credentials' -a runner -w tok1 && security add-generic-password -U -s 'Claude Code-credentials' -a runner -w tok2 && security find-generic-password -s 'Claude Code-credentials' -a runner -w"
finding "S4: add -U twice and find inside -> '$REPLY'"

print -r -- ""
print -r -- "spike done"
exit 0
