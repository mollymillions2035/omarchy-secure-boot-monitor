#!/usr/bin/env bash
#
# tests/vm/lifecycle.sh — exercise the full plugin lifecycle in the Omarchy VM
#
# Purpose
#   Drive one complete install lifecycle against the running Omarchy test VM and
#   assert every step: preflight, baseline, remove, add --enable, shell restart,
#   render, update tracking, validate, and a second render.
#
# Usage
#   tests/vm/lifecycle.sh
#   VM_DIR="/path/to/omarchy_testing" tests/vm/lifecycle.sh
#   VM_PASSWORD=secret tests/vm/lifecycle.sh     # only used if the session is locked
#
#   Run it from anywhere; the repo root is resolved from this script's path.
#
# Prerequisites
#   The VM must already be running and reachable over SSH, with this plugin's
#   checkout already copied to ~/host-repo/omarchy-secure-boot-monitor by
#   tests/vm/install-plugin.sh. This script never starts the VM. If it is down:
#
#       cd "/home/user/Virtual Machines/omarchy_testing"
#       ./vm.sh start && ./vm.sh wait-ssh
#
#   Safe to re-run. Step 3 removes an existing install (if any), so every run
#   starts from a known state and ends with the plugin installed and enabled.
#
# Harness behaviour this relies on (measured 2026-12-05, Omarchy 4.6 guest)
#   1. Argument quoting: `./vm.sh ssh -- bash -lc 'a; b'` arrives in the guest
#      as `bash -lc a; b`, so only `a` runs. Every guest command is passed as
#      ONE argument, pre-quoted with `printf %q`, exactly as install-plugin.sh
#      does it.
#   2. `omarchy plugin list --json` parses cleanly on this image, so the
#      baseline checks the JSON first and falls back to the plugin directory +
#      manifest.json if that ever breaks. The `jq: parse error` seen by the
#      installer comes from `omarchy agent look plugin` (theme lookup), not from
#      `plugin list`.
#   3. The bar layout has no `omarchy bar list` or other layout query. `omarchy
#      bar` only offers use/reset/defaults/position/background/put/move/set/get,
#      and `get` reads one per-widget option. The authoritative layout is
#      ~/.config/omarchy/shell.json, the same file `omarchy bar` edits, so the
#      bar assertions read `.bar.layout[]` there with jq.
#   4. `omarchy plugin remove <id> --yes` drops the bar entry: it calls the
#      shell's setPluginEnabled false, which rewrites shell.json before
#      returning. `omarchy plugin add <local-path> --enable --yes` re-adds it.
#   5. `omarchy restart shell` exits 1 with "Refusing to restart ... while the
#      session is locked." The VM's idle lock (300s) easily trips between runs.
#      When (and only when) the lock IPC says locked, this script unlocks by
#      typing the harness password into the lock screen with wtype, then waits
#      for the lock to clear. The harness README documents omarchy/omarchy;
#      override with VM_PASSWORD. Nothing else touches the lock.
#   6. `omarchy agent look plugin <dir>` exits 0 and prints "screenshot:" and
#      "widget:" on stdout. It emits exactly one benign `jq: parse error` line
#      on stderr; any other stderr line is treated as a failure.
#   7. `omarchy plugin add` clones committed HEAD from the guest checkout and
#      records that checkout path as origin, so `omarchy plugin update` follows
#      ~/host-repo/omarchy-secure-boot-monitor. The script asserts that origin
#      and that update leaves the installed HEAD at the checkout HEAD.
#
set -euo pipefail

VM_DIR=${VM_DIR:-/home/user/Virtual Machines/omarchy_testing}
VM_PASSWORD=${VM_PASSWORD:-omarchy}
PLUGIN_ID=io.github.mollymillions2035.secure-boot-monitor
GUEST_REPO_DIR=host-repo
GUEST_SRC_NAME=omarchy-secure-boot-monitor

STEP_NAMES=(
  ""
  "preflight: VM reachable over SSH"
  "baseline: installed state and JSON query"
  "remove: uninstall and drop the bar entry"
  "add --enable: reinstall, enable, restart the shell"
  "render: the widget instantiates after add"
  "update: the installed clone tracks the guest checkout"
  "validate: the checkout passes plugin validate"
  "render and state after update"
)
STEP_TOTAL=8
STEP_NO=0
declare -A STEP_RESULT=()

say() { printf '==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

summary() {
  local i name result
  printf '\nSummary\n'
  for ((i = 1; i <= STEP_TOTAL; i++)); do
    name=${STEP_NAMES[$i]}
    result=${STEP_RESULT[$i]:-SKIP}
    printf '  %-4s %d. %s\n' "$result" "$i" "$name"
  done
}

begin_step() {
  STEP_NO=$((STEP_NO + 1))
  printf '\n==> [%d/%d] %s\n' "$STEP_NO" "$STEP_TOTAL" "${STEP_NAMES[$STEP_NO]}"
}

pass() {
  STEP_RESULT[$STEP_NO]=PASS
  printf '    ok: %s\n' "$*"
}

fail() {
  STEP_RESULT[$STEP_NO]=FAIL
  printf '    FAIL: %s\n' "$*" >&2
  summary >&2
  exit 1
}

# Run the harness from its own directory, wherever the caller is.
vm() { ( cd -- "$VM_DIR" && ./vm.sh "$@" ); }

# Run a command string in the guest through a login shell. The whole
# `bash -lc <quoted command>` is one ssh argument: see note 1 above.
guest() {
  local cmd=$1
  vm ssh -- "bash -lc $(printf '%q' "$cmd")"
}

# The bar entry for this plugin, read from the same shell.json `omarchy bar`
# edits. Prints a count; fails if the file cannot be read.
bar_entry_count() {
  local out
  out=$(guest "if test -s $GUEST_HOME/.config/omarchy/shell.json; then jq --arg id $PLUGIN_ID '[.bar.layout[]? | .[]? | select(.id == \$id)] | length' $GUEST_HOME/.config/omarchy/shell.json; else echo 0; fi") || return 1
  [[ $out =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$out"
}

# wait_for_bar present|absent — poll briefly for the layout to settle.
wait_for_bar() {
  local want=$1 count attempt
  for attempt in $(seq 1 25); do
    if ! count=$(bar_entry_count); then
      fail "could not read the bar layout from $GUEST_HOME/.config/omarchy/shell.json"
    fi
    if [[ $want == present ]]; then
      if ((count >= 1)); then return 0; fi
    elif [[ $want == absent ]]; then
      if ((count == 0)); then return 0; fi
    else
      fail "internal: wait_for_bar called with '$want'"
    fi
    sleep 0.2
  done
  fail "bar layout does not have a $want entry for $PLUGIN_ID in $GUEST_HOME/.config/omarchy/shell.json (last count: $count)"
}

# Plugin state from the list command: true, false, or absent. Uses --json when
# step 2 proved it parses; otherwise parses the text table.
plugin_enabled() {
  local out state
  if ((LIST_JSON_OK)); then
    out=$(guest "omarchy plugin list --json | jq -r --arg id $PLUGIN_ID '.[] | select(.id == \$id) | .enabled'") || return 1
    case $out in
      true | false) printf '%s\n' "$out" ;;
      "") printf 'absent\n' ;;
      *) return 1 ;;
    esac
  else
    state=$(guest "omarchy plugin list | awk -v id=$PLUGIN_ID '\$1 == id { print \$2; exit }'") || return 1
    case $state in
      enabled) printf 'true\n' ;;
      disabled) printf 'false\n' ;;
      "") printf 'absent\n' ;;
      *) return 1 ;;
    esac
  fi
}

# `omarchy restart shell` refuses while the session is locked. Unlock only when
# the lock IPC says locked, using the harness credentials and wtype (note 5).
ensure_unlocked() {
  local status locked uid wayland attempt
  status=$(guest "OMARCHY_SHELL_IPC_TIMEOUT=2s omarchy-shell lock status 2>/dev/null") || status=""
  locked=$(jq -r '.locked // false' <<<"$status" 2>/dev/null) || locked=unknown
  if [[ $locked != true ]]; then
    note "session lock: ${locked} (restart is allowed)"
    return 0
  fi

  note "session is locked; unlocking it so omarchy restart shell is allowed"
  guest "command -v wtype >/dev/null" ||
    fail "the session is locked and wtype is not installed to unlock it"

  uid=$(guest "id -u") || fail "could not read the guest uid"
  wayland=$(guest "find /run/user/$uid -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -printf '%f\\n' | head -1") ||
    wayland=""
  [[ -n $wayland ]] ||
    fail "the session is locked and no Wayland socket was found under /run/user/$uid"

  guest "export XDG_RUNTIME_DIR=/run/user/$uid WAYLAND_DISPLAY=$wayland; omarchy-shell lock wake >/dev/null 2>&1; sleep 1; wtype $(printf %q "$VM_PASSWORD") || exit 1; wtype -k Return || exit 1" ||
    fail "typing the password into the lock screen failed (set VM_PASSWORD if the guest password is not the harness default)"

  for attempt in $(seq 1 30); do
    status=$(guest "OMARCHY_SHELL_IPC_TIMEOUT=2s omarchy-shell lock status 2>/dev/null") || status=""
    locked=$(jq -r '.locked // true' <<<"$status" 2>/dev/null) || locked=true
    if [[ $locked == false ]]; then
      note "session unlocked with wtype"
      return 0
    fi
    sleep 0.5
  done
  fail "the session is still locked after typing the password; set VM_PASSWORD if the guest password is not the harness default"
}

# omarchy agent look plugin, checking exit status, the stdout markers, and that
# stderr contains nothing but the known benign jq theme-lookup error (note 6).
render_check() {
  local label=$1 out err shot widget
  if ! guest "omarchy agent look plugin $INSTALLED_DIR > /tmp/lifecycle-look.out 2> /tmp/lifecycle-look.err"; then
    err=$(guest "cat /tmp/lifecycle-look.err 2>/dev/null") || err=""
    fail "$label: omarchy agent look plugin failed${err:+ (stderr: $err)}"
  fi
  out=$(guest "cat /tmp/lifecycle-look.out") || fail "$label: could not read the look output"
  grep -q '^screenshot:' <<<"$out" || fail "$label: no screenshot: line in the look output"
  grep -q '^widget:' <<<"$out" || fail "$label: no widget: line in the look output"
  err=$(guest "grep -v '^jq: parse error' /tmp/lifecycle-look.err 2>/dev/null | sed '/^[[:space:]]*$/d' || true") || err=""
  [[ -z $err ]] || fail "$label: unexpected stderr from omarchy agent look: $err"

  shot=$(grep '^screenshot:' <<<"$out" | tail -1 | awk '{print $2}')
  widget=$(grep '^widget:' <<<"$out" | tail -1 | sed 's/^widget: //')
  note "render: $shot ($widget)"
}

# ---------------------------------------------------------------------------
# 1. preflight
# ---------------------------------------------------------------------------

begin_step
[[ -x $VM_DIR/vm.sh ]] ||
  die "no harness at \"$VM_DIR\" (set VM_DIR to the omarchy_testing directory)"
command -v jq >/dev/null 2>&1 || die "jq is required on the host"

status=$(vm status 2>&1) || die "could not query the VM: $status"
grep -q '^vm:.*running' <<<"$status" || die "the test VM is not running. Start it with:
    cd \"$VM_DIR\" && ./vm.sh start && ./vm.sh wait-ssh"

probe=$(guest 'echo ok' 2>&1) || die "SSH to the guest is not answering even though QEMU is running.
    Wait for it with: cd \"$VM_DIR\" && ./vm.sh wait-ssh
    (a LUKS prompt would need: ./vm.sh unlock)
    Last output: $probe"
[[ $probe == ok ]] || die "unexpected SSH probe output: $probe"
pass "VM is running and SSH answers in the guest"

# ---------------------------------------------------------------------------
# 2. baseline
# ---------------------------------------------------------------------------

begin_step
GUEST_HOME=$(guest 'printf %s "$HOME"') || fail "could not read the guest HOME"
[[ $GUEST_HOME == /* ]] || fail "guest HOME is not absolute: '$GUEST_HOME'"
SRC_DIR="$GUEST_HOME/$GUEST_REPO_DIR/$GUEST_SRC_NAME"
INSTALLED_DIR="$GUEST_HOME/.config/omarchy/plugins/$PLUGIN_ID"

guest "test -d $SRC_DIR" ||
  fail "the guest checkout is missing at $SRC_DIR; run tests/vm/install-plugin.sh first"
guest "test -f $SRC_DIR/manifest.json" || fail "the guest checkout has no manifest.json"
CHECKOUT_HEAD=$(guest "git -C $SRC_DIR rev-parse HEAD") ||
  fail "the guest checkout is not a readable git repo"

# Validate that plugin list --json parses before relying on it.
LIST_JSON_OK=0
LIST_JSON_COUNT=""
if guest "omarchy plugin list --json > /tmp/lifecycle-list.json 2> /tmp/lifecycle-list.err"; then
  list_json=$(guest "cat /tmp/lifecycle-list.json") || fail "could not read the plugin list output"
  list_err=$(guest "cat /tmp/lifecycle-list.err") || list_err=""
  if jq -e 'type == "array"' >/dev/null 2>&1 <<<"$list_json"; then
    LIST_JSON_OK=1
    LIST_JSON_COUNT=$(jq 'length' <<<"$list_json")
  fi
  [[ -z $list_err ]] || note "plugin list --json wrote to stderr: $list_err"
else
  note "omarchy plugin list --json exited non-zero"
fi
if ((LIST_JSON_OK)); then
  note "plugin list --json parsed ($LIST_JSON_COUNT plugins)"
else
  note "falling back to the plugin directory and manifest for baseline state"
fi

BASELINE_INSTALLED=0
BASELINE_ENABLED=absent
if guest "test -d $INSTALLED_DIR"; then
  BASELINE_INSTALLED=1
  # A previous run interrupted mid-clone can leave an unreadable manifest. That
  # is still an install to remove, not a reason to stop: step 3 clears it.
  if baseline_id=$(guest "jq -r .id $INSTALLED_DIR/manifest.json" 2>/dev/null) &&
    [[ $baseline_id == "$PLUGIN_ID" ]]; then
    note "installed manifest id: $baseline_id"
  else
    note "baseline install is incomplete or invalid (manifest id: '${baseline_id:-unreadable}'); step 3 will remove it"
  fi
  if BASELINE_ENABLED=$(plugin_enabled); then
    note "installed enabled state: $BASELINE_ENABLED"
  else
    BASELINE_ENABLED=unknown
    note "could not query the installed plugin's enabled state"
  fi
fi

BASELINE_BAR=$(bar_entry_count) || fail "could not read the bar layout from shell.json"
note "baseline: installed=$([[ $BASELINE_INSTALLED == 1 ]] && echo yes || echo no) enabled=$BASELINE_ENABLED bar_entry=$([[ $BASELINE_BAR -ge 1 ]] && echo yes || echo no)"
note "guest checkout: $SRC_DIR (HEAD ${CHECKOUT_HEAD:0:12})"
pass "baseline captured without changing the guest"

# ---------------------------------------------------------------------------
# 3. remove
# ---------------------------------------------------------------------------

begin_step
if ((BASELINE_INSTALLED)); then
  if ! remove_out=$(guest "omarchy plugin remove $PLUGIN_ID --yes" 2>&1); then
    printf '%s\n' "$remove_out" >&2
    fail "omarchy plugin remove failed"
  fi
  while IFS= read -r line; do
    [[ -n $line ]] && note "$line"
  done <<<"$remove_out"

  guest "test ! -e $INSTALLED_DIR" ||
    fail "the plugin directory still exists after remove: $INSTALLED_DIR"
  note "plugin directory is gone: $INSTALLED_DIR"
else
  note "$PLUGIN_ID was not installed; nothing to remove"
  guest "test ! -e $INSTALLED_DIR" ||
    fail "the plugin is not installed but its directory still exists: $INSTALLED_DIR"
fi

wait_for_bar absent
note "bar layout no longer lists $PLUGIN_ID in $GUEST_HOME/.config/omarchy/shell.json"
pass "remove dropped the plugin directory and its bar entry"

# ---------------------------------------------------------------------------
# 4. add --enable and restart
# ---------------------------------------------------------------------------

begin_step
if ! add_out=$(guest "omarchy plugin add $SRC_DIR --enable --yes" 2>&1); then
  printf '%s\n' "$add_out" >&2
  fail "omarchy plugin add failed"
fi
while IFS= read -r line; do
  [[ -n $line ]] && note "$line"
done <<<"$add_out"

guest "test -d $INSTALLED_DIR" ||
  fail "the plugin directory is missing after add: $INSTALLED_DIR"
manifest_id=$(guest "jq -r .id $INSTALLED_DIR/manifest.json") ||
  fail "could not read the installed manifest.json"
[[ $manifest_id == "$PLUGIN_ID" ]] ||
  fail "installed manifest id is '$manifest_id', expected '$PLUGIN_ID'"
note "manifest id: $manifest_id"

enabled=$(plugin_enabled) || fail "could not read omarchy plugin list"
[[ $enabled == true ]] ||
  fail "$PLUGIN_ID is installed but omarchy plugin list says enabled=$enabled"
note "omarchy plugin list: enabled"

ensure_unlocked
if ! restart_out=$(guest "omarchy restart shell" 2>&1); then
  printf '%s\n' "$restart_out" >&2
  fail "omarchy restart shell failed"
fi
[[ -z $restart_out ]] || note "$restart_out"

wait_for_bar present
note "bar layout lists $PLUGIN_ID in $GUEST_HOME/.config/omarchy/shell.json"
pass "added and enabled $PLUGIN_ID; directory, manifest, list state and restart are all good"

# ---------------------------------------------------------------------------
# 5. render after add
# ---------------------------------------------------------------------------

begin_step
render_check "after add"
pass "the widget instantiates in the guest shell after add"

# ---------------------------------------------------------------------------
# 6. update tracks the guest checkout
# ---------------------------------------------------------------------------

begin_step
origin=$(guest "git -C $INSTALLED_DIR remote get-url origin") ||
  fail "could not read the installed clone's origin"
[[ $origin == "$SRC_DIR" ]] ||
  fail "the installed clone tracks '$origin', expected '$SRC_DIR'"
note "origin: $origin"

if ! update_out=$(guest "omarchy plugin update $PLUGIN_ID --yes" 2>&1); then
  printf '%s\n' "$update_out" >&2
  fail "omarchy plugin update failed"
fi
while IFS= read -r line; do
  [[ -n $line ]] && note "$line"
done <<<"$update_out"

installed_head=$(guest "git -C $INSTALLED_DIR rev-parse HEAD") ||
  fail "could not read the installed clone HEAD"
[[ $installed_head == "$CHECKOUT_HEAD" ]] ||
  fail "installed HEAD ${installed_head:0:12} does not match checkout HEAD ${CHECKOUT_HEAD:0:12}"
note "HEAD after update: ${installed_head:0:12} (matches the checkout)"
pass "the installed clone tracks the guest checkout and update is a no-op at the same HEAD"

# ---------------------------------------------------------------------------
# 7. validate
# ---------------------------------------------------------------------------

begin_step
if ! validate_out=$(guest "omarchy plugin validate $SRC_DIR" 2>&1); then
  printf '%s\n' "$validate_out" >&2
  fail "omarchy plugin validate failed"
fi
[[ -z $validate_out ]] || note "validate output: $validate_out"
pass "omarchy plugin validate exits 0 on the checkout"

# ---------------------------------------------------------------------------
# 8. render and state after update
# ---------------------------------------------------------------------------

begin_step
render_check "after update"

enabled=$(plugin_enabled) || fail "could not read omarchy plugin list after update"
[[ $enabled == true ]] ||
  fail "after update the plugin is enabled=$enabled, not true"
guest "test -d $INSTALLED_DIR" || fail "the plugin directory disappeared after update"
wait_for_bar present
pass "the widget still instantiates; the plugin is installed and enabled after update"

# ---------------------------------------------------------------------------
# summary
# ---------------------------------------------------------------------------

printf '\n'
say "lifecycle complete — $PLUGIN_ID is installed, enabled and rendering"
printf '    guest checkout: %s (HEAD %s)\n' "$SRC_DIR" "${CHECKOUT_HEAD:0:12}"
printf '    installed at:   %s\n' "$INSTALLED_DIR"
printf '    origin:         %s\n' "$origin"
printf '    bar entry:      %s/.config/omarchy/shell.json\n' "$GUEST_HOME"
printf '    re-running this script is safe; step 3 removes and step 4 re-adds.\n'
summary
exit 0
