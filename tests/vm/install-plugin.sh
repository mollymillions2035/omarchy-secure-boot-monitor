#!/usr/bin/env bash
#
# tests/vm/install-plugin.sh — install this checkout into the Omarchy test VM
#
# Purpose
#   Copy this plugin checkout into a running Omarchy test VM, install it with
#   `omarchy plugin add --enable`, restart the shell, and verify that the widget
#   actually instantiates offscreen — once normally and once with
#   previewState=lapsed.
#
# Usage
#   tests/vm/install-plugin.sh
#   VM_DIR="/path/to/omarchy_testing" tests/vm/install-plugin.sh
#
#   Run it from anywhere; the repo root is resolved from this script's path.
#
# Prerequisites
#   The VM must already be running and reachable over SSH. This script never
#   starts it; if it is down, start it first:
#
#       cd "$VM_DIR" && ./vm.sh start && ./vm.sh wait-ssh
#
#   Host tools: git, tar, ssh/socat (whatever `./vm.sh ssh` uses).
#   Safe to re-run: an existing install of the same plugin id is removed first,
#   the guest copy of the checkout is replaced, and the plugin is reinstalled.
#
# Harness behaviour this relies on (measured 2026-12-05, Omarchy 4.6 guest)
#   1. Argument quoting: `./vm.sh ssh` execs ssh with its arguments unchanged,
#      and OpenSSH joins multiple arguments with spaces. So
#      `./vm.sh ssh -- bash -lc 'a; b'` arrives in the guest as
#      `bash -lc a; b` — the quoting is lost and only `a` runs. Every guest
#      command below is therefore passed as ONE argument, pre-quoted with
#      `printf %q`, so the guest's login shell receives exactly the string
#      built here. (The README's `./vm.sh ssh -- bash -lc 'omarchy ...'`
#      example silently truncates multi-word commands for the same reason.)
#   2. stdin over ssh: vsock does NOT pass stdin through. A token piped into
#      `./vm.sh ssh --vsock -- "bash -lc 'cat'"` came back empty on every
#      repeated run (one isolated run delivered a stale 13-byte line), so
#      vsock is unusable for streaming a tar. The TCP fallback (`--tcp`, the
#      passt forward on 127.0.0.1:2222) round-tripped the token every time.
#      This script probes both transports with a known token and streams the
#      checkout over whichever one actually works, preferring vsock when it
#      does. On this host that is `--tcp` today; hence the tar pipe below.
#   3. `omarchy plugin add` accepts a LOCAL ABSOLUTE PATH: it hands the path to
#      `git clone`, so `~/host-repo/omarchy-secure-boot-monitor` works. No
#      `file://` URL and no bare-repo staging directory are needed.
#   4. `plugin add` clones only committed HEAD, so after adding we overlay the
#      checkout's working tree (minus .git) onto the installed clone. That way
#      an uncommitted edit being tested is what the widget renders.
#   5. `omarchy agent look plugin` exits 0 and prints "screenshot: <path>" and
#      "widget: WxH". On this image it also emits a harmless `jq: parse error`
#      line on stderr (theme lookup), so only stdout is checked for the marker.
#
set -euo pipefail

VM_DIR=${VM_DIR:-/home/user/Virtual Machines/omarchy_testing}
PLUGIN_ID=io.github.mollymillions2035.secure-boot-monitor
GUEST_REPO_DIR=host-repo
GUEST_SRC_NAME=omarchy-secure-boot-monitor

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd -P)

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Run the harness from its own directory, wherever the caller is.
vm() { ( cd -- "$VM_DIR" && ./vm.sh "$@" ); }

# Run a command string in the guest through a login shell. OMARCHY_PATH and the
# rest of the profile come from `bash -l`, so the login shell is required.
# The whole `bash -lc <quoted command>` is one ssh argument: see note 1 above.
guest() {
  local cmd=$1
  vm ssh -- "bash -lc $(printf '%q' "$cmd")"
}

# Trivial stdin round-trip test for one transport.
stdin_works() {
  local via=$1 out
  out=$(printf '%s\n' 'omarchy-plugin-stdin-probe' |
    vm ssh "$via" -- "bash -lc 'cat'" 2>/dev/null) || return 1
  [[ $out == omarchy-plugin-stdin-probe ]]
}

# ---------------------------------------------------------------------------
# 1. the VM must be up
# ---------------------------------------------------------------------------

[[ -x $VM_DIR/vm.sh ]] ||
  die "no harness at \"$VM_DIR\" (set VM_DIR to the omarchy_testing directory)"

say "checking the VM at $VM_DIR"
status=$(vm status 2>&1) || die "could not query the VM: $status"
grep -q '^vm:.*running' <<<"$status" ||
  die "the test VM is not running. Start it with:
    cd \"$VM_DIR\" && ./vm.sh start && ./vm.sh wait-ssh"

if ! probe=$(guest 'echo ok' 2>&1); then
  die "SSH to the guest is not answering even though QEMU is running.
    Wait for it with: cd \"$VM_DIR\" && ./vm.sh wait-ssh
    (a LUKS prompt would need: ./vm.sh unlock)
    Last output: $probe"
fi
[[ $probe == ok ]] || die "unexpected SSH probe output: $probe"

# ---------------------------------------------------------------------------
# 2. pick the transport that actually carries stdin, then copy the checkout
# ---------------------------------------------------------------------------

TRANSPORT=--vsock
if ! stdin_works --vsock; then
  say "vsock ssh does not pass stdin; falling back to the TCP transport"
  if stdin_works --tcp; then
    TRANSPORT=--tcp
  else
    die "neither vsock nor TCP ssh passes stdin, so the checkout cannot be
    streamed into the guest. Check the harness: cd \"$VM_DIR\" && ./vm.sh status"
  fi
fi

say "copying $REPO_ROOT into the guest (~/$GUEST_REPO_DIR/$GUEST_SRC_NAME)"
guest "rm -rf \$HOME/$GUEST_REPO_DIR/$GUEST_SRC_NAME"
guest "mkdir -p \$HOME/$GUEST_REPO_DIR/$GUEST_SRC_NAME"
if ! tar -C "$REPO_ROOT" -cf - . |
  vm ssh "$TRANSPORT" -- "bash -lc $(printf '%q' "tar -xf - -C \$HOME/$GUEST_REPO_DIR/$GUEST_SRC_NAME")"; then
  die "copying the checkout into the guest failed (transport: ${TRANSPORT#--})"
fi

# The copy must be byte-identical and at the same commit.
host_head=$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null) ||
  die "$REPO_ROOT is not a git checkout"
guest_head=$(guest "git -C \$HOME/$GUEST_REPO_DIR/$GUEST_SRC_NAME rev-parse HEAD 2>/dev/null") ||
  die "the copied checkout is not a readable git repo inside the guest"
[[ $guest_head == "$host_head" ]] ||
  die "guest checkout is at $guest_head, host is at $host_head"

host_sum=$(sha256sum "$REPO_ROOT/BarWidget.qml" | cut -d' ' -f1)
guest_sum=$(guest "sha256sum \$HOME/$GUEST_REPO_DIR/$GUEST_SRC_NAME/BarWidget.qml | cut -d' ' -f1")
[[ $guest_sum == "$host_sum" ]] || die "BarWidget.qml differs after the copy"

# ---------------------------------------------------------------------------
# 3. install (idempotent: remove any previous copy of this id first)
# ---------------------------------------------------------------------------

INSTALLED_DIR="\$HOME/.config/omarchy/plugins/$PLUGIN_ID"

if guest "test -d $INSTALLED_DIR"; then
  say "removing the previous install of $PLUGIN_ID"
  # --yes is the documented flag; rm is a belt-and-braces cleanup if a broken
  # install is present but still not registered with the shell.
  guest "omarchy plugin remove $PLUGIN_ID --yes || rm -rf $INSTALLED_DIR"
fi
guest "test ! -e $INSTALLED_DIR" ||
  die "could not clear the old install at ~/.config/omarchy/plugins/$PLUGIN_ID"
guest "rm -rf \$HOME/.config/omarchy/plugins/.add.tmp.*"

say "adding the plugin from the guest copy"
if ! add_out=$(guest "omarchy plugin add \$HOME/$GUEST_REPO_DIR/$GUEST_SRC_NAME --enable --yes" 2>&1); then
  printf '%s\n' "$add_out" >&2
  die "omarchy plugin add failed"
fi
printf '%s\n' "$add_out" | sed 's/^/    /'

# `plugin add` cloned HEAD; overlay the working tree so uncommitted edits are
# what gets verified. .git stays as cloned, so the copy is still a git clone.
say "overlaying the working tree onto the installed clone"
if ! tar -C "$REPO_ROOT" --exclude=./.git -cf - . |
  vm ssh "$TRANSPORT" -- "bash -lc $(printf '%q' "tar -xf - -C $INSTALLED_DIR")"; then
  die "overlaying the working tree onto the installed clone failed"
fi

say "restarting the Omarchy shell"
guest "omarchy restart shell"

# ---------------------------------------------------------------------------
# 4. verify
# ---------------------------------------------------------------------------

say "verifying the install"
guest "test -d $INSTALLED_DIR" ||
  die "plugin directory ~/.config/omarchy/plugins/$PLUGIN_ID is missing"
manifest_id=$(guest "jq -r .id $INSTALLED_DIR/manifest.json") ||
  die "could not read the installed manifest.json"
[[ $manifest_id == "$PLUGIN_ID" ]] ||
  die "installed manifest id is '$manifest_id', expected '$PLUGIN_ID'"
version=$(guest "jq -r .version $INSTALLED_DIR/manifest.json")

if ! enabled=$(guest "omarchy plugin list --json | jq -e --arg id '$PLUGIN_ID' '.[] | select(.id == \$id) | .enabled'" 2>&1); then
  printf '%s\n' "$enabled" >&2
  die "$PLUGIN_ID is missing from omarchy plugin list"
fi
[[ $enabled == true ]] ||
  die "$PLUGIN_ID is installed but not enabled (omarchy plugin list says: $enabled)"

if ! validate_out=$(guest "omarchy plugin validate $INSTALLED_DIR" 2>&1); then
  printf '%s\n' "$validate_out" >&2
  die "omarchy plugin validate failed"
fi

if ! look_out=$(guest "omarchy agent look plugin $INSTALLED_DIR" 2>&1); then
  printf '%s\n' "$look_out" >&2
  die "omarchy agent look plugin failed"
fi
grep -q '^screenshot:' <<<"$look_out" || {
  printf '%s\n' "$look_out" >&2
  die "the normal render produced no screenshot line"
}

if ! lapsed_out=$(guest "omarchy agent look plugin $INSTALLED_DIR --set previewState=lapsed" 2>&1); then
  printf '%s\n' "$lapsed_out" >&2
  die "omarchy agent look plugin --set previewState=lapsed failed"
fi
grep -q '^screenshot:' <<<"$lapsed_out" || {
  printf '%s\n' "$lapsed_out" >&2
  die "the previewState=lapsed render produced no screenshot line"
}

# ---------------------------------------------------------------------------
# 5. summary
# ---------------------------------------------------------------------------

render_line=$(grep '^widget:' <<<"$look_out" | tail -1)
shot_normal=$(grep '^screenshot:' <<<"$look_out" | tail -1 | awk '{print $2}')
shot_lapsed=$(grep '^screenshot:' <<<"$lapsed_out" | tail -1 | awk '{print $2}')

printf '\n'
say "done — $PLUGIN_ID $version is installed, enabled and rendering"
printf '    guest source:  ~/%s/%s (HEAD %s)\n' \
  "$GUEST_REPO_DIR" "$GUEST_SRC_NAME" "$(git -C "$REPO_ROOT" rev-parse --short HEAD)"
printf '    installed at:  ~/.config/omarchy/plugins/%s\n' "$PLUGIN_ID"
printf '    shell:         restarted\n'
printf '    render:        %s (%s)\n' "$shot_normal" "${render_line#widget: }"
printf '    lapsed:        %s\n' "$shot_lapsed"
printf '    re-running this script is safe; it reinstalls over itself.\n'
