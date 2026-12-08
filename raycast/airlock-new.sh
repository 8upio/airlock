#!/bin/zsh

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Airlock New
# @raycast.mode compact
# @raycast.packageName Airlock

# Optional parameters:
# @raycast.icon 🆕
# @raycast.argument1 { "type": "text", "placeholder": "client (a-z, 0-9, -)" }
# @raycast.description Create an encrypted client workspace and open it

bin=${AIRLOCK_BIN:-$HOME/.local/bin/airlock}
"$bin" new "$1" && exec "$bin" open "$1"
