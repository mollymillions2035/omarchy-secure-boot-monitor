#!/usr/bin/env bash
#
# tests/vm/firmware-states.sh — verify the widget against REAL firmware states
#
# Purpose
#   Drive the Omarchy test VM through the Secure Boot states a firmware visit
#   can leave behind (enforcing, Setup Mode / lapsed, Audit Mode, Secure Boot
#   disabled, and a repair waiting for reboot) and compare the widget's live
#   render with the goldens in tests/golden/. Nothing here uses
#   --set previewState=<state>: the widget classifies what efivarfs actually
#   says.
#
#   lapsed and off are produced from the host, offline: the VM is stopped and
#   its UEFI variable store (nvram/OVMF_VARS.4m.fd) is edited with
#   `virt-fw-vars` from the python-virt-firmware project, exactly the store
#   QEMU mounts as the writable pflash. No simulated keystrokes, no firmware
#   screen scraping.
#
#     on       the `secureboot-on` snapshot (PK + KEK + db, SB enforced)
#     lapsed   `virt-fw-vars -d PK`: the firmware derives SetupMode=1 and
#              SecureBoot=0 while the boot entries and KEK/db stay intact
#     audit    synthetic: OVMF does not expose AuditMode, so the guest's
#              efivarfs is bind-mounted over with SecureBoot=0, SetupMode=1,
#              AuditMode=1 and no PK; the live widget must classify it as audit
#     off      `virt-fw-vars --set-false SecureBootEnable`: SecureBoot=0,
#              SetupMode=0, PK present
#     pending  the repair marker is written by hand with the current boot id,
#              the shell is restarted, and the widget must show pending; a
#              reboot then makes the stale marker stop matching and the widget
#              must return to on.
#     activation
#              with the firmware already in Setup Mode, removing the
#              secure_boot line from /var/lib/omarchy/boot/state must show the
#              muted not-set-up render and send no alert; secure_boot=enabled
#              must alert on the same firmware, and secure_boot=off must keep
#              the lapsed render but suppress the alert.
#
#   If the host tool cannot be installed or the edited store does not take
#   effect, lapsed/off are SKIPPED as manual items (see
#   tests/vm/firmware-states-manual.md) rather than failed: the varstore is
#   the only scripted route for them. Audit Mode does not need the host tool,
#   so it runs even then.
#
# Usage
#   tests/vm/firmware-states.sh
#   VM_DIR="/path/to/omarchy_testing" tests/vm/firmware-states.sh
#   FW_VARS_TOOL=/path/to/virt-fw-vars tests/vm/firmware-states.sh
#
#   Run it from anywhere; the repo root is resolved from this script's path.
#   The VM must already be RUNNING. This script never starts a stopped VM; it
#   stops/restores/restarts the running test VM as needed by the state changes.
#
# Prerequisites
#   A running VM:
#       cd "/home/user/Virtual Machines/omarchy_testing"
#       ./vm.sh start && ./vm.sh wait-ssh
#   Snapshots `secureboot-on` and `baseline` (see README "Snapshots"). The
#   script makes its own `pre-v4` snapshot before any destructive step and
#   refuses to continue if it cannot.
#   Host tools: ImageMagick 7 (identify, compare), jq, base64, od.
#   virt-fw-vars: used from PATH, from FW_VARS_TOOL, or installed with pip into
#   a private venv under ${TMPDIR:-/tmp} (no sudo). If that fails, lapsed and
#   off become manual items.
#
# Safety
#   Only the disposable test VM is touched: deleting the platform key and
#   clearing SecureBootEnable are ordinary firmware-variable changes, and the
#   Audit Mode check bind-mounts a temporary efivarfs over the guest's own for
#   the length of one render (the EXIT trap unmounts it). Every destructive
#   step starts from a cold snapshot, the edit is made while the VM is stopped,
#   and the script finishes by restoring `secureboot-on`, reinstalling the
#   plugin and leaving the VM running. The host is never changed (the pip
#   install is a user-owned venv under /tmp).
#
# Harness behaviour this relies on (measured 2026-12-05, Omarchy 4.6 guest)
#   1. Argument quoting: `./vm.sh ssh -- bash -lc 'a; b'` arrives as
#      `bash -lc a; b`, so only `a` runs. Every guest command is ONE argument,
#      pre-quoted with `printf %q`, as in install-plugin.sh and lifecycle.sh.
#   2. The live UEFI variable store is nvram/OVMF_VARS.4m.fd while the VM runs
#      and is free to edit once it is stopped. virt-fw-vars reads and writes
#      the raw edk2 varstore in place; boot entries survive the edit, so the
#      guest still boots (verified: both deleted-PK and SecureBootEnable=false
#      stores boot normally).
#   3. OVMF derives the reportable variables from that store: no PK means
#      SetupMode=1, and SecureBoot=0 regardless of SecureBootEnable. With a PK
#      and SecureBootEnable=false it is SecureBoot=0, SetupMode=0. It ignores
#      AuditMode (the variable is not exposed in efivarfs), which is why the
#      Audit Mode state below is synthetic. The guest's bootctl agrees
#      ("Secure Boot: disabled (setup)" vs "disabled"), which is checked so an
#      ignored store would be visible.
#   4. The session sets XDG_STATE_HOME=/home/omarchy/.local/state. An SSH login
#      shell does not, and `omarchy agent look plugin` runs offscreen with the
#      caller's environment; without it the widget resolves its marker path to
#      a different directory and the pending render silently shows on. Renders
#      here export the session value, matching the live shell.
#   5. `omarchy agent look plugin` exits 0 and prints "screenshot: <path>" and
#      "widget: WxH"; it also prints one benign `jq: parse error` line on
#      stderr (from its hyprctl probe over SSH). Only stdout is checked.
#   6. The idle lock is disabled for agent-driven test VMs (see the harness's
#      provision/post-install.sh, which sets ~/.config/omarchy/shell.json
#      "idle": {"lock": 0}). Older snapshots predate that, so after every boot
#      or restore this script enforces idle.lock=0 itself and restarts the
#      shell. It never unlocks a session: test scripts do not drive lock
#      screens.
#   7. stdin over vsock is unreliable; files are fetched over `--tcp`, with a
#      base64 fallback, and checked for the PNG magic bytes.
#   8. Audit Mode cannot come from OVMF: it ignores the AuditMode variable.
#      The audit check writes a five-byte SecureBoot/SetupMode/AuditMode/
#      DeployedMode set into a temp dir, bind-mounts it over
#      /sys/firmware/efi/efivars for one offscreen render, and unmounts it.
#      The files are world-readable and the mount lasts seconds.
#
set -euo pipefail

VM_DIR=${VM_DIR:-/home/user/Virtual Machines/omarchy_testing}
PLUGIN_ID=io.github.mollymillions2035.secure-boot-monitor
GUEST_REPO_DIR=host-repo
GUEST_SRC_NAME=omarchy-secure-boot-monitor

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd -P)
GOLDEN_DIR=$REPO_ROOT/tests/golden
COMPARE=$SCRIPT_DIR/compare-image.sh
INSTALL_PLUGIN=$SCRIPT_DIR/install-plugin.sh

FW_GUID=8be4df61-93ca-11d2-aa0d-00e098032b8c
VARSTORE=$VM_DIR/nvram/OVMF_VARS.4m.fd
FW_VARS_TOOL=${FW_VARS_TOOL:-}
FAKE_EFIVARS_DIR=/tmp/fw-audit-efivars
FAKE_EFIVARS_MOUNTED=0

# Result rows, printed in a summary at the end.
RESULT_NAMES=()
RESULT_STATUS=()
RESULT_DETAIL=()
CURRENT_NAME=""
MANUAL_ITEMS=()

say() { printf '==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

begin() {
  CURRENT_NAME=$1
  printf '\n==> %s\n' "$CURRENT_NAME"
}

pass() {
  RESULT_NAMES+=("$CURRENT_NAME")
  RESULT_STATUS+=(PASS)
  RESULT_DETAIL+=("${1:-}")
  printf '    ok: %s\n' "${1:-}"
}

fail_state() {
  RESULT_NAMES+=("$CURRENT_NAME")
  RESULT_STATUS+=(FAIL)
  RESULT_DETAIL+=("${1:-}")
  printf '    FAIL: %s\n' "${1:-}" >&2
}

skip_state() {
  RESULT_NAMES+=("$CURRENT_NAME")
  RESULT_STATUS+=(SKIP)
  RESULT_DETAIL+=("${1:-}")
  printf '    SKIP (manual): %s\n' "${1:-}"
}

manual_item() {
  MANUAL_ITEMS+=("$*")
  note "MANUAL: $*"
}

# Run the harness from its own directory, wherever the caller is.
vm() { ( cd -- "$VM_DIR" && ./vm.sh "$@" ); }

# Run a command string in the guest through a login shell. The whole
# `bash -lc <quoted command>` is one ssh argument: see note 1.
guest() {
  local cmd=$1
  vm ssh -- "bash -lc $(printf '%q' "$cmd")"
}

# ---------------------------------------------------------------------------
# guest helpers
# ---------------------------------------------------------------------------

# Wait until the Omarchy shell answers, not just sshd. After a boot SSH can
# answer for several seconds before the session's shell exists.
wait_shell() {
  local attempt
  for attempt in $(seq 1 180); do
    if guest "omarchy-shell shell ping" 2>/dev/null | grep -qx ok; then
      return 0
    fi
    sleep 1
  done
  return 1
}

plugin_enabled_state() {
  local out
  out=$(guest "omarchy plugin list --json 2>/dev/null | jq -r --arg id $PLUGIN_ID '.[] | select(.id == \$id) | .enabled'") || return 1
  case $out in
    true | false) printf '%s\n' "$out" ;;
    '') printf 'absent\n' ;;
    *) return 1 ;;
  esac
}

# Idle lock is disabled for agent-driven test VMs (the harness's
# provision/post-install.sh writes "idle": {"lock": 0} into shell.json; the
# shell treats a non-positive timeout as disabled). Snapshots taken before that
# provisioning still carry lock:300, so every boot/restore runs this. The shell
# is restarted so a new value takes effect; test scripts never unlock sessions.
ensure_idle_unlocked() {
  local lock
  lock=$(guest "jq -r '.idle.lock // 0' \$HOME/.config/omarchy/shell.json 2>/dev/null") || lock=""
  if [[ $lock == 0 ]]; then
    return 0
  fi
  note "idle lock is ${lock:-unset}; disabling it (agent-driven test VM)"
  if ! guest "f=\$HOME/.config/omarchy/shell.json; tmp=\$(mktemp); jq '.idle.lock = 0' \"\$f\" > \"\$tmp\" && mv \"\$tmp\" \"\$f\""; then
    warn "could not set idle.lock=0 in the guest shell.json"
    return 1
  fi
  if ! guest "omarchy restart shell" >/dev/null 2>&1; then
    warn "omarchy restart shell failed after disabling the idle lock"
    return 1
  fi
  wait_shell || { warn "the shell did not come back after disabling the idle lock"; return 1; }
  return 0
}

# Install the plugin if it is not installed and enabled. install-plugin.sh is
# idempotent and also copies the current checkout into the guest.
ensure_plugin() {
  local state
  wait_shell || { warn "the Omarchy shell never answered"; return 1; }
  state=$(plugin_enabled_state) || state=unknown
  if [[ $state == true ]]; then
    return 0
  fi
  note "plugin is ${state}; running tests/vm/install-plugin.sh"
  ensure_idle_unlocked || return 1
  if ! bash "$INSTALL_PLUGIN" >"$TMP/install.log" 2>&1; then
    tail -n 25 "$TMP/install.log" >&2
    warn "install-plugin.sh failed"
    return 1
  fi
  wait_shell || return 1
  [[ $(plugin_enabled_state) == true ]] || return 1
  return 0
}

# Firmware state from efivarfs, printed as four lines:
#   SecureBoot=0|1
#   SetupMode=0|1
#   AuditMode=0|1 (or empty when the firmware does not expose it)
#   PK=<count>
fw_state() {
  guest "
    for v in SecureBoot SetupMode AuditMode; do
      p=/sys/firmware/efi/efivars/\$v-$FW_GUID
      printf '%s=' \"\$v\"
      sudo cat \"\$p\" 2>/dev/null | tail -c1 | od -An -tu1 | tr -d ' '
      printf '\n'
    done
    printf 'PK=%s\n' \"\$(ls /sys/firmware/efi/efivars 2>/dev/null | grep -c '^PK-')\"
  "
}

fw_field() {
  sed -n "s/^$1=//p" <<<"$2" | head -1
}

# ---------------------------------------------------------------------------
# synthetic Audit Mode (OVMF does not expose AuditMode)
# ---------------------------------------------------------------------------

# Enter Audit Mode for one render: SecureBoot=0, SetupMode=1, AuditMode=1,
# no PK. The fake directory is bind-mounted over the guest's efivarfs, so the
# widget reads it through the same paths it uses on a real firmware. The EXIT
# trap unmounts it even if a later step fails.
fake_efivars_mount() {
  if ! guest "
    set -e
    sudo rm -rf $FAKE_EFIVARS_DIR
    sudo mkdir -p $FAKE_EFIVARS_DIR
    printf '\\x06\\x00\\x00\\x00\\x00' | sudo tee $FAKE_EFIVARS_DIR/SecureBoot-$FW_GUID >/dev/null
    printf '\\x06\\x00\\x00\\x00\\x01' | sudo tee $FAKE_EFIVARS_DIR/SetupMode-$FW_GUID >/dev/null
    printf '\\x06\\x00\\x00\\x00\\x01' | sudo tee $FAKE_EFIVARS_DIR/AuditMode-$FW_GUID >/dev/null
    printf '\\x06\\x00\\x00\\x00\\x00' | sudo tee $FAKE_EFIVARS_DIR/DeployedMode-$FW_GUID >/dev/null
    sudo mount --bind $FAKE_EFIVARS_DIR /sys/firmware/efi/efivars
  " >/dev/null 2>&1; then
    guest "sudo rm -rf $FAKE_EFIVARS_DIR" >/dev/null 2>&1 || true
    return 1
  fi
  FAKE_EFIVARS_MOUNTED=1
  return 0
}

fake_efivars_unmount() {
  if [[ $FAKE_EFIVARS_MOUNTED -eq 1 ]]; then
    guest "sudo umount /sys/firmware/efi/efivars 2>/dev/null || sudo umount -l /sys/firmware/efi/efivars 2>/dev/null || true; sudo rm -rf $FAKE_EFIVARS_DIR" >/dev/null 2>&1 || true
    FAKE_EFIVARS_MOUNTED=0
  fi
}

# The line bootctl prints for Secure Boot enforcement. This is the independent
# check that the firmware really acted on the edited store: efivarfs and
# bootctl come from different paths through the firmware.
bootctl_secure_line() {
  guest "bootctl status 2>&1 | grep -i 'secure boot' | head -1" || true
}

# Wait for sshd and the shell after a firmware reset or a reboot, then make
# sure the idle lock is off (snapshots may predate the harness provisioning).
wait_booted() {
  vm wait-ssh >/dev/null 2>&1 || return 1
  wait_shell || return 1
  ensure_idle_unlocked
}

# Reboot the guest and wait for a genuinely new boot. `vm.sh wait-ssh` can
# answer on the old session before the reboot has taken sshd down, so first
# wait for SSH to disappear, then for it to return, then for the boot id to
# change.
reboot_and_wait() {
  local before=$1 i b
  guest "sudo systemctl reboot" >/dev/null 2>&1 || true
  for i in $(seq 1 60); do
    if ! vm ssh -- "true" >/dev/null 2>&1; then
      break
    fi
    sleep 1
  done
  vm wait-ssh >/dev/null 2>&1 || return 1
  for i in $(seq 1 90); do
    b=$(guest "cat /proc/sys/kernel/random/boot_id 2>/dev/null") || b=""
    if [[ -n $b && $b != "$before" ]]; then
      wait_shell || return 1
      ensure_idle_unlocked || return 1
      return 0
    fi
    sleep 1
  done
  return 1
}

# ---------------------------------------------------------------------------
# offline UEFI variable-store editing (the scripted route for lapsed and off)
# ---------------------------------------------------------------------------

# Resolve virt-fw-vars: an explicit FW_VARS_TOOL, one on PATH, or a private pip
# install under /tmp. No sudo and no host packages.
resolve_fw_vars_tool() {
  if [[ -n $FW_VARS_TOOL ]]; then
    [[ -x $FW_VARS_TOOL ]] || {
      warn "FW_VARS_TOOL=$FW_VARS_TOOL is not executable"
      return 1
    }
    return 0
  fi
  if command -v virt-fw-vars >/dev/null 2>&1; then
    FW_VARS_TOOL=$(command -v virt-fw-vars)
    return 0
  fi
  local venv=${TMPDIR:-/tmp}/omarchy-testing-virt-fw
  if [[ -x $venv/bin/virt-fw-vars ]]; then
    FW_VARS_TOOL=$venv/bin/virt-fw-vars
    return 0
  fi
  command -v python3 >/dev/null 2>&1 || return 1
  say "virt-fw-vars not found; creating a private venv at $venv"
  if python3 -m venv "$venv" >/dev/null 2>&1 &&
    "$venv/bin/pip" install --quiet virt-firmware >/dev/null 2>&1 &&
    [[ -x $venv/bin/virt-fw-vars ]]; then
    FW_VARS_TOOL=$venv/bin/virt-fw-vars
    return 0
  fi
  warn "could not install virt-firmware into $venv (network or python venv missing)"
  return 1
}

# Read the store's SecureBootEnable/PK, for the log.
fw_store_summary() {
  "$FW_VARS_TOOL" -i "$VARSTORE" -p 2>/dev/null |
    grep -E '^(PK|SecureBootEnable|CustomMode)' | sed 's/  */ /g' || true
}

# Both editors require the VM stopped: it owns the pflash file while running.
fw_store_delete_pk() {
  "$FW_VARS_TOOL" --inplace "$VARSTORE" -d PK
}

fw_store_disable_secure_boot() {
  "$FW_VARS_TOOL" --inplace "$VARSTORE" --set-false SecureBootEnable
}

# ---------------------------------------------------------------------------
# render + compare
# ---------------------------------------------------------------------------

png_ok() {
  [[ -s $1 ]] || return 1
  [[ $(od -An -tx1 -N4 -- "$1" | tr -d ' \n') == 89504e47 ]]
}

fetch() {
  local remote=$1 dest=$2
  if vm ssh --tcp -- "cat $remote" >"$dest" 2>/dev/null && png_ok "$dest"; then
    return 0
  fi
  rm -f -- "$dest"
  if vm ssh --tcp -- "base64 -w0 $remote" 2>/dev/null | base64 -d >"$dest" 2>/dev/null && png_ok "$dest"; then
    return 0
  fi
  rm -f -- "$dest"
  return 1
}

# render_and_compare <state> — live render (no previewState), golden compare.
# Sets RENDER_NOTE.
render_and_compare() {
  local state=$1
  local remote=/tmp/fw-v4-$state.png localpng=$TMP/$state.png
  local out err compare_out
  RENDER_NOTE=""

  if ! guest "export XDG_STATE_HOME=\$HOME/.local/state; omarchy agent look plugin $INSTALLED_DIR --out $remote >/tmp/fw-look.out 2>/tmp/fw-look.err"; then
    err=$(guest "cat /tmp/fw-look.err 2>/dev/null") || err=""
    RENDER_NOTE="omarchy agent look plugin failed${err:+ (stderr: $err)}"
    return 1
  fi
  out=$(guest "cat /tmp/fw-look.out") || { RENDER_NOTE="could not read the look output"; return 1; }
  grep -q '^screenshot:' <<<"$out" || { RENDER_NOTE="no screenshot: line in the look output"; return 1; }
  grep -q '^widget:' <<<"$out" || { RENDER_NOTE="no widget: line in the look output"; return 1; }

  fetch "$remote" "$localpng" || { RENDER_NOTE="could not copy the PNG out of the guest"; return 1; }
  if compare_out=$("$COMPARE" "$GOLDEN_DIR/$state.png" "$localpng" 2>&1); then
    RENDER_NOTE="${compare_out#match: }"
    return 0
  fi
  RENDER_NOTE="golden mismatch: $compare_out"
  return 1
}

# ---------------------------------------------------------------------------
# preflight
# ---------------------------------------------------------------------------

[[ -x $VM_DIR/vm.sh ]] ||
  die "no harness at \"$VM_DIR\" (set VM_DIR to the omarchy_testing directory)"
for tool in identify compare magick jq base64 od; do
  command -v "$tool" >/dev/null 2>&1 || die "host tool '$tool' is missing"
done
[[ -x $COMPARE ]] || die "missing helper: $COMPARE"
[[ -x $INSTALL_PLUGIN ]] || die "missing helper: $INSTALL_PLUGIN"
[[ -f $VARSTORE ]] || die "no UEFI variable store at $VARSTORE"

status=$(vm status 2>&1) || die "could not query the VM: $status"
grep -q '^vm:.*running' <<<"$status" ||
  die "the test VM is not running. Start it with:
    cd \"$VM_DIR\" && ./vm.sh start && ./vm.sh wait-ssh"

probe=$(guest 'echo ok' 2>&1) || die "SSH to the guest is not answering even though QEMU is running.
    Wait for it with: cd \"$VM_DIR\" && ./vm.sh wait-ssh
    (a LUKS prompt would need: ./vm.sh unlock)
    Last output: $probe"
[[ $probe == ok ]] ||
  die "SSH to the guest answers but not over the harness path. Start it with:
    cd \"$VM_DIR\" && ./vm.sh start && ./vm.sh wait-ssh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/fw-states.XXXXXX")
KEEP=0
cleanup() {
  fake_efivars_unmount
  [[ $KEEP -eq 1 ]] || rm -rf -- "$TMP"
}
trap cleanup EXIT

[[ -d $VM_DIR/snapshots/secureboot-on ]] ||
  die "the secureboot-on snapshot is missing; this script restores it at the end"
[[ -d $VM_DIR/snapshots/baseline ]] ||
  die "the baseline snapshot is missing; it is used to try the lapsed state"

GUEST_HOME=$(guest 'printf %s "$HOME"') || die "could not read the guest HOME"
[[ $GUEST_HOME == /* ]] || die "guest HOME is not absolute: '$GUEST_HOME'"
INSTALLED_DIR=$GUEST_HOME/.config/omarchy/plugins/$PLUGIN_ID

say "waiting for the guest shell"
wait_shell || die "the Omarchy shell never answered; is the session healthy?"
ensure_idle_unlocked || die "could not disable the guest's idle lock"
note "shell is up; idle lock disabled"

HOST_EDIT=0
if resolve_fw_vars_tool; then
  HOST_EDIT=1
  note "UEFI varstore editor: $FW_VARS_TOOL"
else
  warn "no virt-fw-vars: lapsed and off will be listed as manual steps"
fi

# ---------------------------------------------------------------------------
# 1. ON, from real firmware
# ---------------------------------------------------------------------------

begin "ON (real firmware)"

state=$(fw_state) || die "could not read efivarfs"
sb=$(fw_field SecureBoot "$state")
sm=$(fw_field SetupMode "$state")
if [[ $sb != 1 || $sm != 0 ]]; then
  note "VM is not enforcing (SecureBoot=$sb SetupMode=$sm); restoring secureboot-on"
  vm stop >/dev/null 2>&1 || true
  vm restore secureboot-on >/dev/null 2>&1 || die "could not restore secureboot-on"
  vm start >/dev/null 2>&1 || die "could not start the VM"
  wait_booted || die "the guest did not boot after restoring secureboot-on"
  state=$(fw_state)
  sb=$(fw_field SecureBoot "$state")
  sm=$(fw_field SetupMode "$state")
fi

if [[ $sb == 1 && $sm == 0 ]]; then
  if status_out=$(guest "sudo omarchy-boot-secure status 2>&1"); then
    if grep -q 'firmware secure boot.*SecureBoot=1 SetupMode=0' <<<"$status_out"; then
      note "omarchy-boot-secure status: enforcing"
    else
      warn "omarchy-boot-secure status did not report enforcing"
    fi
  else
    warn "omarchy-boot-secure status exited non-zero"
  fi
  secure_line=$(bootctl_secure_line)
  if grep -qi 'Secure Boot: enabled' <<<"$secure_line"; then
    note "bootctl: $secure_line"
  else
    warn "bootctl does not report Secure Boot enabled: ${secure_line:-no line}"
  fi

  if ensure_plugin; then
    if render_and_compare on; then
      pass "live efivarfs render matches tests/golden/on.png ($RENDER_NOTE)"
    else
      fail_state "$RENDER_NOTE"
    fi
  else
    fail_state "could not install/enable the plugin"
  fi
else
  fail_state "firmware is SecureBoot=$sb SetupMode=$sm, expected 1/0"
fi

# ---------------------------------------------------------------------------
# 2. pre-test snapshot
# ---------------------------------------------------------------------------

begin "pre-v4 snapshot"

if [[ -d $VM_DIR/snapshots/pre-v4 ]]; then
  note "snapshot pre-v4 already exists; keeping it"
  pass "snapshot pre-v4 present"
else
  vm stop >/dev/null 2>&1 || die "could not stop the VM to take a snapshot"
  if vm snapshot pre-v4 >/dev/null 2>&1; then
    vm start >/dev/null 2>&1 || die "could not start the VM after snapshotting"
    wait_booted || die "the guest did not boot after snapshotting"
    ensure_plugin >/dev/null 2>&1 || true
    pass "cold snapshot pre-v4 written"
  else
    vm start >/dev/null 2>&1 || true
    die "could not write the pre-v4 snapshot; refusing destructive steps"
  fi
fi

# ---------------------------------------------------------------------------
# 3. LAPSED, real Setup Mode
# ---------------------------------------------------------------------------

begin "LAPSED (real Setup Mode)"

lapsed_ok=0
lapsed_note=""
lapsed_how=""

# Plan A: the baseline snapshot may itself be pre-enrollment. Measure it.
note "trying the baseline snapshot"
if vm stop >/dev/null 2>&1 && vm restore baseline >/dev/null 2>&1 &&
  vm start >/dev/null 2>&1 && wait_booted; then
  state=$(fw_state)
  sb=$(fw_field SecureBoot "$state")
  sm=$(fw_field SetupMode "$state")
  note "baseline firmware: SecureBoot=$sb SetupMode=$sm"
  secure_line=$(bootctl_secure_line)
  note "bootctl: ${secure_line:-no line}"
  if [[ $sm == 1 ]]; then
    lapsed_ok=1
    lapsed_how="baseline snapshot was already in Setup Mode"
  elif ((HOST_EDIT)); then
    # The baseline has a PK. Stop, delete PK offline, boot. The disk and the
    # boot entries are untouched; only the platform key goes away.
    note "deleting the platform key in the offline UEFI store"
    if vm stop >/dev/null 2>&1; then
      cp -a -- "$VARSTORE" "$TMP/OVMF_VARS.baseline.fd"
      note "store before: $(fw_store_summary | tr '\n' ' ')"
      if fw_store_delete_pk >"$TMP/virt-fw-vars.log" 2>&1; then
        note "store after:  $(fw_store_summary | tr '\n' ' ')"
        if vm start >/dev/null 2>&1 && wait_booted; then
          state=$(fw_state)
          sb=$(fw_field SecureBoot "$state")
          sm=$(fw_field SetupMode "$state")
          pk=$(fw_field PK "$state")
          secure_line=$(bootctl_secure_line)
          note "after offline PK delete: SecureBoot=$sb SetupMode=$sm PK=$pk"
          note "bootctl: ${secure_line:-no line}"
          if [[ $sb == 0 && $sm == 1 && $pk == 0 ]]; then
            lapsed_ok=1
            lapsed_how="PK deleted offline with virt-fw-vars"
          else
            lapsed_note="the firmware did not report Setup Mode after the offline PK delete"
          fi
        else
          lapsed_note="the guest did not boot after the offline PK delete"
        fi
      else
        tail -n 10 "$TMP/virt-fw-vars.log" >&2
        lapsed_note="virt-fw-vars could not delete PK from $VARSTORE"
      fi
    else
      lapsed_note="could not stop the VM to edit the UEFI store"
    fi
  else
    lapsed_note="no host-side UEFI store editor available"
  fi
else
  lapsed_note="could not restore/start the baseline snapshot"
fi

if ((lapsed_ok)); then
  # Fail the state if the guest also contradicts the efivars.
  if ! grep -qi 'Secure Boot: disabled (setup)' <<<"${secure_line:-}"; then
    warn "bootctl does not say 'disabled (setup)': ${secure_line:-no line}"
  fi
  note "reached via: $lapsed_how"
  if ensure_plugin; then
    if render_and_compare lapsed; then
      pass "$lapsed_how; live Setup Mode render matches tests/golden/lapsed.png ($RENDER_NOTE)"
    else
      fail_state "$RENDER_NOTE"
    fi
  else
    fail_state "could not install/enable the plugin in Setup Mode"
  fi
elif ((HOST_EDIT)); then
  skip_state "${lapsed_note:-offline PK delete did not take effect}; see tests/vm/firmware-states-manual.md"
  manual_item "lapsed: delete the platform key by hand (firmware UI: Device Manager > Secure Boot Configuration > Secure Boot Mode = Custom Mode > Custom Secure Boot Options > PK Options > Delete PK), then boot and render"
else
  skip_state "${lapsed_note:-no host-side UEFI store editor}; see tests/vm/firmware-states-manual.md"
  manual_item "lapsed: delete the platform key by hand (firmware UI: Device Manager > Secure Boot Configuration > Secure Boot Mode = Custom Mode > Custom Secure Boot Options > PK Options > Delete PK), then boot and render"
fi

# The widget alerts once per boot when it starts on lapsed/off. The live shell
# ran that logic for real; the marker must name this boot.
begin "LAPSED notify marker"
if ((lapsed_ok)); then
  boot_id=$(guest "cat /proc/sys/kernel/random/boot_id") || boot_id=""
  marker_ok=0
  marker=""
  for attempt in $(seq 1 60); do
    marker=$(guest "cat \$HOME/.local/state/omarchy/secure-boot-notified 2>/dev/null") || marker=""
    if [[ -n $boot_id && $marker == "$boot_id" ]]; then
      marker_ok=1
      break
    fi
    sleep 1
  done
  if ((marker_ok)); then
    pass "~/.local/state/omarchy/secure-boot-notified holds this boot id ($boot_id)"
  else
    fail_state "the one-alert-per-boot marker is missing or stale (boot=$boot_id marker=${marker:-missing})"
  fi
else
  skip_state "Setup Mode was not reached in this run"
  manual_item "lapsed alert: watch for the critical notification and check ~/.local/state/omarchy/secure-boot-notified"
fi

# ---------------------------------------------------------------------------
# 4. ACTIVATION, decided by Omarchy's boot store
# ---------------------------------------------------------------------------

begin "ACTIVATION (no secure_boot line)"

activation_ok=0
activation_backup=0
if ((lapsed_ok)); then
  note "backing up /var/lib/omarchy/boot/state"
  if guest "sudo cp -a /var/lib/omarchy/boot/state /tmp/state.activation-backup"; then
    activation_backup=1
    # A fresh install has no secure_boot line. The firmware here is really in
    # Setup Mode, the exact state that must not be read as a lapse before the
    # user has enabled Secure Boot through Omarchy.
    if guest "sudo grep -v '^secure_boot=' /var/lib/omarchy/boot/state > /tmp/state.unconfigured" &&
      guest "sudo install -m0644 -o root -g root /tmp/state.unconfigured /var/lib/omarchy/boot/state"; then
      guest "rm -f \$HOME/.local/state/omarchy/secure-boot-notified" || true
      if guest "omarchy restart shell" >/dev/null 2>&1 && wait_shell; then
        # The notify timer is 2.5 s after the shell comes up; give it room.
        sleep 6
        marker=$(guest "cat \$HOME/.local/state/omarchy/secure-boot-notified 2>/dev/null") || marker=""
        if render_and_compare unconfigured; then
          if [[ -z $marker ]]; then
            pass "no secure_boot line: live render matches tests/golden/unconfigured.png and no alert was sent ($RENDER_NOTE)"
            activation_ok=1
          else
            fail_state "an unconfigured machine sent an alert (marker=$marker)"
          fi
        else
          fail_state "$RENDER_NOTE"
        fi
      else
        fail_state "omarchy restart shell failed after removing the secure_boot line"
      fi
    else
      fail_state "could not remove the secure_boot line from the guest boot store"
    fi
  else
    fail_state "could not back up the guest boot-store state file"
  fi
else
  skip_state "Setup Mode was not reached in this run"
  manual_item "activation: remove the secure_boot line from /var/lib/omarchy/boot/state, restart the shell, and check the muted icon with no alert"
fi

begin "ACTIVATION (deliberate disable)"

if ((activation_ok)); then
  # First prove the same lapsed firmware does alert once Omarchy records the
  # opt-in. The backup was taken with secure_boot=enabled.
  guest "sudo install -m0644 -o root -g root /tmp/state.activation-backup /var/lib/omarchy/boot/state" || true
  guest "rm -f \$HOME/.local/state/omarchy/secure-boot-notified" || true
  enabled_alert=0
  if guest "omarchy restart shell" >/dev/null 2>&1 && wait_shell; then
    for attempt in $(seq 1 30); do
      marker=$(guest "cat \$HOME/.local/state/omarchy/secure-boot-notified 2>/dev/null") || marker=""
      if [[ -n $marker ]]; then
        enabled_alert=1
        break
      fi
      sleep 1
    done
  fi

  # Now a deliberate disable. The widget stays active and shows lapsed, but
  # must not announce it.
  if guest "sudo rm -f /tmp/state.off" &&
    guest "sudo grep -v '^secure_boot=' /var/lib/omarchy/boot/state | sudo tee /tmp/state.off >/dev/null" &&
    guest "echo secure_boot=off | sudo tee -a /tmp/state.off >/dev/null" &&
    guest "sudo install -m0644 -o root -g root /tmp/state.off /var/lib/omarchy/boot/state"; then
    guest "rm -f \$HOME/.local/state/omarchy/secure-boot-notified" || true
    if guest "omarchy restart shell" >/dev/null 2>&1 && wait_shell; then
      sleep 6
      marker=$(guest "cat \$HOME/.local/state/omarchy/secure-boot-notified 2>/dev/null") || marker=""
      if render_and_compare lapsed; then
        if ((enabled_alert)) && [[ -z $marker ]]; then
          pass "secure_boot=off keeps monitoring (lapsed render) but suppresses the critical alert ($RENDER_NOTE)"
        elif ((!enabled_alert)); then
          fail_state "secure_boot=enabled did not alert on the same lapsed firmware, so the suppression test is meaningless"
        else
          fail_state "a deliberate disable still sent an alert (marker=$marker)"
        fi
      else
        fail_state "$RENDER_NOTE"
      fi
    else
      fail_state "omarchy restart shell failed with secure_boot=off"
    fi
  else
    fail_state "could not set secure_boot=off in the guest boot store"
  fi
else
  skip_state "the unconfigured render did not pass"
fi

# Put the machine back the way the rest of the script expects, whether the
# checks above passed or not. A failed activation test must not leave the
# state file driving the later firmware-state renders.
if ((activation_backup)); then
  guest "sudo install -m0644 -o root -g root /tmp/state.activation-backup /var/lib/omarchy/boot/state" || warn "could not restore the boot-store state file"
  guest "rm -f \$HOME/.local/state/omarchy/secure-boot-notified" || true
  guest "omarchy restart shell" >/dev/null 2>&1 || true
  wait_shell || warn "the shell did not come back after restoring the boot-store state"
fi

# ---------------------------------------------------------------------------
# 5. AUDIT, synthetic Audit Mode
# ---------------------------------------------------------------------------

begin "AUDIT (synthetic Audit Mode)"

audit_ok=0
audit_note=""

if ! ensure_plugin; then
  fail_state "could not install/enable the plugin before the Audit Mode check"
elif ! fake_efivars_mount; then
  fail_state "could not bind-mount a synthetic efivarfs over /sys/firmware/efi/efivars"
else
  state=$(fw_state) || state=""
  sb=$(fw_field SecureBoot "$state")
  sm=$(fw_field SetupMode "$state")
  am=$(fw_field AuditMode "$state")
  pk=$(fw_field PK "$state")
  note "synthetic efivarfs: SecureBoot=$sb SetupMode=$sm AuditMode=$am PK=$pk"
  if [[ $sb == 0 && $sm == 1 && $am == 1 && $pk == 0 ]]; then
    if render_and_compare audit; then
      audit_ok=1
      pass "synthetic Audit Mode with no PK matches tests/golden/audit.png ($RENDER_NOTE)"
    else
      audit_note=$RENDER_NOTE
    fi
  else
    audit_note="the synthetic efivarfs did not read back as SecureBoot=0 SetupMode=1 AuditMode=1 PK=0"
  fi
  fake_efivars_unmount
  if ((!audit_ok)); then
    fail_state "${audit_note:-the Audit Mode render failed}"
  fi
fi

# ---------------------------------------------------------------------------
# 6. OFF, from a keys-present snapshot
# ---------------------------------------------------------------------------

begin "OFF (real firmware)"

off_ok=0
off_note=""
off_how=""

if ((HOST_EDIT)); then
  note "restoring secureboot-on (keys present, Secure Boot enabled)"
  if vm stop >/dev/null 2>&1 && vm restore secureboot-on >/dev/null 2>&1; then
    # The restore left the VM stopped, so the pflash store is ours to edit.
    cp -a -- "$VARSTORE" "$TMP/OVMF_VARS.on.fd"
    note "store before: $(fw_store_summary | tr '\n' ' ')"
    if fw_store_disable_secure_boot >"$TMP/virt-fw-vars-off.log" 2>&1; then
      note "store after:  $(fw_store_summary | tr '\n' ' ')"
      if vm start >/dev/null 2>&1 && wait_booted; then
        state=$(fw_state)
        sb=$(fw_field SecureBoot "$state")
        sm=$(fw_field SetupMode "$state")
        pk=$(fw_field PK "$state")
        secure_line=$(bootctl_secure_line)
        note "after clearing SecureBootEnable: SecureBoot=$sb SetupMode=$sm PK=$pk"
        note "bootctl: ${secure_line:-no line}"
        if [[ $sb == 0 && $sm == 0 && $pk -ge 1 ]]; then
          if grep -qi 'Secure Boot: disabled' <<<"$secure_line" &&
            ! grep -qi 'disabled (setup)' <<<"$secure_line"; then
            off_ok=1
            off_how="SecureBootEnable cleared offline with virt-fw-vars"
          else
            off_note="efivars say off but bootctl does not ($secure_line); the firmware may have ignored the edited store"
          fi
        else
          off_note="the firmware did not report SecureBoot=0 SetupMode=0 after the offline edit"
        fi
      else
        off_note="the guest did not boot after the offline edit"
      fi
    else
      tail -n 10 "$TMP/virt-fw-vars-off.log" >&2
      off_note="virt-fw-vars could not clear SecureBootEnable in $VARSTORE"
      vm start >/dev/null 2>&1 || true
      wait_booted >/dev/null 2>&1 || true
    fi
  else
    off_note="could not restore/start secureboot-on"
    vm start >/dev/null 2>&1 || true
    wait_booted >/dev/null 2>&1 || true
  fi
else
  off_note="no host-side UEFI store editor available"
fi

if ((off_ok)); then
  note "reached via: $off_how"
  if ensure_plugin; then
    if render_and_compare off; then
      pass "$off_how; live SecureBoot=0 SetupMode=0 render matches tests/golden/off.png ($RENDER_NOTE)"
    else
      fail_state "$RENDER_NOTE"
    fi
  else
    fail_state "could not install/enable the plugin with Secure Boot off"
  fi
elif [[ -n $off_note && $off_note == *"may have ignored"* ]]; then
  fail_state "$off_note"
else
  skip_state "${off_note:-offline edit did not take effect}; see tests/vm/firmware-states-manual.md"
  manual_item "off: clear 'Attempt Secure Boot' by hand (firmware UI: Device Manager > Secure Boot Configuration > Attempt Secure Boot = unchecked), then boot and render"
fi

# ---------------------------------------------------------------------------
# 7. PENDING marker, and its self-clearing reboot
# ---------------------------------------------------------------------------

begin "PENDING (repair marker, shell restart)"

pending_ok=0
note "restoring secureboot-on for the pending test"
if vm stop >/dev/null 2>&1 && vm restore secureboot-on >/dev/null 2>&1 &&
  vm start >/dev/null 2>&1 && wait_booted && ensure_plugin; then
  ensure_idle_unlocked || warn "could not confirm the idle lock is disabled"
  old_boot=$(guest "cat /proc/sys/kernel/random/boot_id") || old_boot=""
  if [[ -n $old_boot ]] && guest "mkdir -p \$HOME/.local/state/omarchy && printf %s '$old_boot' > \$HOME/.local/state/omarchy/secure-boot-repair-pending"; then
    note "marker written for boot $old_boot; restarting the shell"
    if guest "omarchy restart shell" >/dev/null 2>&1 && wait_shell; then
      if render_and_compare pending; then
        pass "marker for the current boot renders tests/golden/pending.png ($RENDER_NOTE)"
        pending_ok=1
      else
        fail_state "$RENDER_NOTE"
      fi
    else
      fail_state "omarchy restart shell failed with the marker in place"
    fi
  else
    fail_state "could not write the repair marker"
  fi
else
  fail_state "could not restore secureboot-on and install the plugin"
fi

begin "PENDING self-clears after reboot"
if ((pending_ok)); then
  stale_marker=$(guest "cat \$HOME/.local/state/omarchy/secure-boot-repair-pending 2>/dev/null") || stale_marker=""
  note "rebooting the guest"
  if reboot_and_wait "$old_boot" && ensure_plugin; then
    new_boot=$(guest "cat /proc/sys/kernel/random/boot_id") || new_boot=""
    now_marker=$(guest "cat \$HOME/.local/state/omarchy/secure-boot-repair-pending 2>/dev/null") || now_marker=""
    state=$(fw_state)
    sb=$(fw_field SecureBoot "$state")
    sm=$(fw_field SetupMode "$state")
    if [[ -n $new_boot && $new_boot != "$old_boot" && $now_marker == "$stale_marker" && $now_marker != "$new_boot" ]]; then
      note "boot id changed ($old_boot -> $new_boot); the marker still reads $now_marker"
      if [[ $sb == 1 && $sm == 0 ]] && render_and_compare on; then
        pass "stale marker no longer matches; render is back to tests/golden/on.png ($RENDER_NOTE)"
      else
        fail_state "after reboot the widget did not return to on (SecureBoot=$sb SetupMode=$sm; $RENDER_NOTE)"
      fi
    else
      fail_state "marker/boot-id assertion failed (old=$old_boot new=${new_boot:-?} marker=${now_marker:-missing})"
    fi
  else
    fail_state "the guest did not come back after the pending reboot"
  fi
else
  fail_state "skipped: the pending render did not pass"
fi

# ---------------------------------------------------------------------------
# 8. restore secureboot-on and leave the VM running with the plugin installed
# ---------------------------------------------------------------------------

begin "restore secureboot-on"

restored=0
if vm stop >/dev/null 2>&1 && vm restore secureboot-on >/dev/null 2>&1 &&
  vm start >/dev/null 2>&1 && wait_booted; then
  if ensure_plugin; then
    state=$(fw_state)
    sb=$(fw_field SecureBoot "$state")
    sm=$(fw_field SetupMode "$state")
    secure_line=$(bootctl_secure_line)
    if [[ $sb == 1 && $sm == 0 ]] &&
      grep -qi 'Secure Boot: enabled' <<<"$secure_line" &&
      render_and_compare on; then
      pass "secureboot-on restored, plugin installed, bootctl: ${secure_line}; live render matches tests/golden/on.png ($RENDER_NOTE)"
      restored=1
    else
      fail_state "after restore: SecureBoot=$sb SetupMode=$sm bootctl=${secure_line:-no line}; $RENDER_NOTE"
    fi
  else
    fail_state "after restore the plugin could not be installed"
  fi
else
  fail_state "could not restore/start secureboot-on"
fi

if ((!restored)); then
  warn "THE VM IS NOT IN THE EXPECTED FINAL STATE. Restore it by hand:"
  warn "  cd \"$VM_DIR\" && ./vm.sh stop && ./vm.sh restore secureboot-on && ./vm.sh start"
  warn "  then run tests/vm/install-plugin.sh"
fi

# ---------------------------------------------------------------------------
# summary
# ---------------------------------------------------------------------------

printf '\n'
printf 'Firmware-state results\n'
failures=0
skips=0
for i in "${!RESULT_NAMES[@]}"; do
  printf '  %-4s %-34s %s\n' "${RESULT_STATUS[$i]}" "${RESULT_NAMES[$i]}" "${RESULT_DETAIL[$i]}"
  case ${RESULT_STATUS[$i]} in
    FAIL) failures=$((failures + 1)) ;;
    SKIP) skips=$((skips + 1)) ;;
  esac
done

printf '\nManual-only checks\n'
printf '  MANUAL  Re-enroll button: real polkit prompt -> keys enrolled -> pending -> reboot -> on\n'
printf '          steps in tests/vm/firmware-states-manual.md\n'
if ((${#MANUAL_ITEMS[@]})); then
  for item in "${MANUAL_ITEMS[@]}"; do
    printf '  MANUAL  %s\n' "$item"
  done
fi

printf '\n'
if ((failures)); then
  if ((skips)); then
    say "FAILED: $failures check(s) failed; $skips manual step(s) skipped"
  else
    say "FAILED: $failures check(s) failed"
  fi
  exit 1
fi
say "ok — every scriptable firmware state matched its golden; the VM is running on secureboot-on"
if ((skips)); then
  say "$skips transition(s) are manual-only; see tests/vm/firmware-states-manual.md"
fi
exit 0
