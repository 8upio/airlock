#!/bin/zsh

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Airlock Open
# @raycast.mode silent
# @raycast.packageName Airlock

# Optional parameters:
# @raycast.icon 🔐
# @raycast.argument1 { "type": "text", "placeholder": "client" }
# @raycast.description Mount a client volume and open a sandboxed terminal

exec "${AIRLOCK_BIN:-$HOME/.local/bin/airlock}" open "$1"
