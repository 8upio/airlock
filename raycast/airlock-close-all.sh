#!/bin/zsh

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Airlock Close All
# @raycast.mode compact
# @raycast.packageName Airlock

# Optional parameters:
# @raycast.icon 🔒
# @raycast.description Unmount all client volumes

exec "${AIRLOCK_BIN:-$HOME/.local/bin/airlock}" close --all
