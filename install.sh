#!/bin/bash
# Install this plugin into the Omarchy shell's plugin directory.
#
# The repository is source only. The shell reads and runs the copy under
# ~/.config/omarchy/plugins, so nothing here is read at runtime and git
# operations never touch what the shell is executing.

set -euo pipefail

src="$(cd "$(dirname "$0")" && pwd)"
dest="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/user.secure-boot-monitor"

mkdir -p "$dest"
cp "$src/manifest.json" "$src/BarWidget.qml" "$src/Status.qml" "$src/Firmware.js" "$dest/"
rm -rf "$dest/i18n"
cp -r "$src/i18n" "$dest/"

omarchy plugin validate "$dest" >/dev/null
omarchy-shell -q shell rescanPlugins >/dev/null 2>&1 || true

printf 'Installed %s\n' "$dest"
printf 'Restart the shell to apply: omarchy restart shell\n'
