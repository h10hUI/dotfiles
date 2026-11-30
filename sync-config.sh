#!/bin/bash
# Config file auto-sync with read-only protection

AI_SCRIPTS="/Applications/Adobe Illustrator 2026/Presets.localized/ja_JP/スクリプト"
AI_BACKUP="$HOME/Library/CloudStorage/GoogleDrive-admin@hi0711.xyz/マイドライブ/ai_jsx"

# Make ~/.config/nvim/lua read-only initially
chmod -R a-w ~/.config/nvim/lua

nohup fswatch -o \
  ~/.config/nvim/init.lua \
  ~/dotfiles/lua \
  ~/.config/wezterm \
  "$AI_SCRIPTS" \
| \
while read; do
  rsync -r ~/.config/nvim/init.lua ~/dotfiles/init.lua
  chmod -R u+w ~/.config/nvim/lua
  rsync -r ~/dotfiles/lua ~/.config/nvim
  chmod -R a-w ~/.config/nvim/lua
  rsync -r ~/.config/wezterm ~/dotfiles
  rsync -r "$AI_SCRIPTS/" "$AI_BACKUP/"
done &

echo "Config sync started (PID: $!)"
echo "~/.config/nvim/lua is read-only (syncs from ~/dotfiles/lua only)"
