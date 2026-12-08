#!/bin/zsh

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Airlock List
# @raycast.mode fullOutput
# @raycast.packageName Airlock

# Optional parameters:
# @raycast.icon 📋
# @raycast.description Show client workspaces and which are mounted

exec "${AIRLOCK_BIN:-$HOME/.local/bin/airlock}" list
