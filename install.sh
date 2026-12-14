#!/bin/zsh
# Symlink airlock into ~/.local/bin and drop an example config.
set -e
here=${0:A:h}
mkdir -p ~/.local/bin ~/.config/airlock
chmod +x "$here/bin/airlock" "$here"/raycast/*.sh "$here"/menubar/*.sh
ln -sf "$here/bin/airlock" ~/.local/bin/airlock
[[ -e ~/.config/airlock/config ]] || cp "$here/config.example" ~/.config/airlock/config
if ! ls "$here"/libexec/airlock-proxy-* &>/dev/null; then
  # a checkout: releases ship the proxy built
  if command -v go >/dev/null; then "$here/scripts/build-proxy" || true
  else print "note: airlock-proxy is not built. Network control (airlock net) needs it: install Go, then scripts/build-proxy"; fi
fi
mkdir -p "$HOME/.local/share/zsh/site-functions"
ln -sf "$here/share/completions/_airlock" "$HOME/.local/share/zsh/site-functions/_airlock"
print "installed: ~/.local/bin/airlock -> $here/bin/airlock"
print "config:    ~/.config/airlock/config"
print "completion: ~/.local/share/zsh/site-functions/_airlock (needs that dir in fpath before compinit)"
[[ :$PATH: == *:$HOME/.local/bin:* ]] || print "note: add ~/.local/bin to your PATH"
