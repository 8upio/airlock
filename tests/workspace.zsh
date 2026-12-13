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

# ---- al space ----
head -c 3000000 /dev/zero >$AIRLOCK_ROOT/.airlock/home/Library/Caches/go-build/blob
head -c 1200000 /dev/zero >$AIRLOCK_ROOT/.airlock/home/.npm/blob
out=$(airlock space)
first=$(print -r -- $out | grep -n 'MB\|GB' | head -1)
[[ $first == *".airlock/home/Library/Caches/go-build" ]] && ok "al space lists the largest folder first, caches by name" || bad "al space lists the largest folder first: $out"
[[ $out == *".airlock/home/.npm"* && $out == *"repos/api"* ]] && ok "al space covers hidden home folders and repos" || bad "al space covers hidden home folders and repos: $out"
[[ $out != *$AIRLOCK_ROOT/* ]] && ok "al space shows paths relative to the workspace" || bad "al space shows paths relative to the workspace: $out"
[[ $(print -r -- $out | grep -c 'home/Library$') == 0 ]] && ok "the Library folder itself is not counted on top of its caches" || bad "Library counted twice: $out"

print "\n$pass passed, $failed failed"
(( failed == 0 ))
