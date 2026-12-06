#!/bin/bash
# Install this checkout into a local Omarchy shell plugin directory.
#
# For normal use, install from the published repository instead:
#
#   omarchy plugin add https://github.com/mollymillions2035/omarchy-secure-boot-monitor.git --enable
#
# This script exists for working on the plugin from a checkout. The shell runs
# a copy under ~/.config/omarchy/plugins, so the repository is never read at
# runtime and git operations never touch the code the shell is executing.

set -euo pipefail

src="$(cd "$(dirname "$0")" && pwd)"
id="$(jq -r '.id' "$src/manifest.json")"
dest="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/$id"

mkdir -p "$dest"
cp "$src/manifest.json" "$src/BarWidget.qml" "$src/Status.qml" "$src/Firmware.js" "$dest/"
rm -rf "$dest/i18n"
cp -r "$src/i18n" "$dest/"

omarchy plugin validate "$dest" >/dev/null
omarchy-shell -q shell rescanPlugins >/dev/null 2>&1 || true

printf 'Installed %s\n' "$dest"
printf 'Restart the shell to apply: omarchy restart shell\n'
