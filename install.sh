#!/bin/zsh
# Symlink airlock into ~/.local/bin and drop an example config.
set -e
here=${0:A:h}
mkdir -p ~/.local/bin ~/.config/airlock
chmod +x "$here/bin/airlock" "$here"/raycast/*.sh
ln -sf "$here/bin/airlock" ~/.local/bin/airlock
[[ -e ~/.config/airlock/config ]] || cp "$here/config.example" ~/.config/airlock/config
mkdir -p "$HOME/.local/share/zsh/site-functions"
ln -sf "$here/share/completions/_airlock" "$HOME/.local/share/zsh/site-functions/_airlock"
print "installed: ~/.local/bin/airlock -> $here/bin/airlock"
print "config:    ~/.config/airlock/config"
print "completion: ~/.local/share/zsh/site-functions/_airlock (needs that dir in fpath before compinit)"
[[ :$PATH: == *:$HOME/.local/bin:* ]] || print "note: add ~/.local/bin to your PATH"
