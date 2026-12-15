# Sourced by docs/demo/demo.tape on a throwaway CI Mac (workflow demo.yml):
# another client (globex) with a file, a private key in the real home, and the
# osascript stand-in that turns new Terminal windows into tmux panes.
# Never source this on your own Mac: it creates real volumes and keychain items.

[[ $CI == true ]] || { print -u2 "docs/demo/setup.zsh runs on CI only"; return 1 }

export AIRLOCK_SIZE=200m AIRLOCK_SECRETS=keychain AIRLOCK_UPDATE_CHECK=0 AIRLOCK_NET_DIALOG=0 AIRLOCK_CONFIG=/dev/null
export DEMO=$PWD/docs/demo
export PATH=$DEMO/bin:$PWD/bin:$PATH

{
  airlock new globex
  print -r -- "globex: draft contract, confidential" > ~/clients/globex/contract.md
  mkdir -p ~/.ssh && ssh-keygen -q -t ed25519 -N '' -C demo -f ~/.ssh/id_ed25519
} </dev/null >/dev/null 2>&1

export PS1='%n@%m %F{8}%~%f $ ' PROMPT='%n@%m %F{8}%~%f $ '
cd ~
clear
print ready
