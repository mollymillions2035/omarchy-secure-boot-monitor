#!/usr/bin/env bash
#
# tests/vm/run.sh — run the whole test story from the host
#
# Usage
#   tests/vm/run.sh              local tier, then the VM tier
#   tests/vm/run.sh --local      local tier only (node tests, qmllint, validate)
#   tests/vm/run.sh --vm         VM tier only
#   tests/vm/run.sh --keep-vm    accepted for symmetry; see the policy note
#   VM_DIR="/path/to/omarchy_testing" tests/vm/run.sh
#
#   Run it from anywhere; the repo root is resolved from this script's path.
#
# Tiers
#   local  node --test tests/*.test.js       fatal if any test fails
#          qmllint on the top-level QML       informational: exit code is
#                                            reported, never fatal (the shell's
#                                            import path is absent on the host,
#                                            so warnings are expected)
#          omarchy plugin validate .          fatal, when omarchy is installed
#   vm     install-plugin.sh, lifecycle.sh, preview-states.sh, firmware-states.sh
#
#   The VM scripts share one VM, so they always run SEQUENTIALLY, in that order,
#   and this script never runs them in parallel.
#
# Prerequisites
#   Local tier: node (the major Omarchy ships), optionally qmllint and omarchy.
#   VM tier: a running Omarchy test VM from the harness in
#   "/home/user/Virtual Machines/omarchy_testing" — see its own README. The
#   scripts refuse to start it themselves; start and wait for SSH with:
#
#       cd "$VM_DIR" && ./vm.sh start && ./vm.sh wait-ssh
#
# Policy: this runner never starts or stops the VM. --keep-vm is accepted only
# so the invocation reads explicitly; leaving the VM running is already the
# behaviour of every VM script, and they own that policy.
#
set -euo pipefail

VM_DIR=${VM_DIR:-/home/user/Virtual Machines/omarchy_testing}
VM_SCRIPTS=(install-plugin.sh lifecycle.sh preview-states.sh firmware-states.sh)

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd -P)

MODE=all
KEEP_VM=0

LOCAL_NAMES=() LOCAL_RESULTS=() LOCAL_DETAILS=()
VM_NAMES=() VM_RESULTS=() VM_DETAILS=()
FAILED=0

say() { printf '==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 2; }

usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
  exit 0
}

while (($# > 0)); do
  case $1 in
    --local) MODE=local ;;
    --vm) MODE=vm ;;
    --keep-vm) KEEP_VM=1 ;;
    -h | --help) usage ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
  shift
done

TMP=$(mktemp -d "${TMPDIR:-/tmp}/sb-run.XXXXXX")
KEEP_TMP=0
cleanup() { [[ $KEEP_TMP -eq 1 ]] || rm -rf -- "$TMP"; }
trap cleanup EXIT

# Run a command from the repo root, streaming its output and keeping a log.
# Returns the command's own exit status (not tee's).
run_logged() {
  local log=$1
  shift
  if ( cd -- "$REPO_ROOT" && "$@" ) 2>&1 | tee "$log"; then
    return 0
  else
    return "${PIPESTATUS[0]}"
  fi
}

record_local() {
  LOCAL_NAMES+=("$1")
  LOCAL_RESULTS+=("$2")
  LOCAL_DETAILS+=("$3")
}

record_vm() {
  VM_NAMES+=("$1")
  VM_RESULTS+=("$2")
  VM_DETAILS+=("$3")
}

# ---------------------------------------------------------------------------
# local tier
# ---------------------------------------------------------------------------

run_local() {
  say "local tier"

  local pass_count test_count details lint_rc warnings
  local -a node_files=()
  local f
  while IFS= read -r f; do node_files+=("$f"); done \
    < <(cd -- "$REPO_ROOT" && printf '%s\n' tests/*.test.js)

  if ! command -v node >/dev/null 2>&1; then
    record_local "node --test tests/*.test.js" FAIL "node is not installed"
    FAILED=1
  elif ((${#node_files[@]} == 0)); then
    record_local "node --test tests/*.test.js" FAIL "no tests/*.test.js found"
    FAILED=1
  elif run_logged "$TMP/node.log" node --test "${node_files[@]}"; then
    pass_count=$(awk '$2 == "pass" { print $3 }' "$TMP/node.log" | tail -1)
    test_count=$(awk '$2 == "tests" { print $3 }' "$TMP/node.log" | tail -1)
    details=${pass_count:+${pass_count}/${test_count:-$pass_count} tests passed}
    record_local "node --test tests/*.test.js" PASS "${details:-all tests passed}"
  else
    record_local "node --test tests/*.test.js" FAIL "see output above"
    FAILED=1
  fi

  # qmllint — informational only: the host lacks the shell's import path, so
  # warnings are expected. Report the exit code but never fail the run.
  local qmllint=""
  if [[ -x /usr/lib/qt6/bin/qmllint ]]; then
    qmllint=/usr/lib/qt6/bin/qmllint
  elif command -v qmllint >/dev/null 2>&1; then
    qmllint=qmllint
  fi

  if [[ -z $qmllint ]]; then
    record_local "qmllint (informational)" SKIP "qmllint is not installed"
  else
    local -a qml_files=()
    while IFS= read -r f; do qml_files+=("$f"); done \
      < <(cd -- "$REPO_ROOT" && printf '%s\n' ./*.qml)
    if run_logged "$TMP/qmllint.log" "$qmllint" -I /usr/share/omarchy/shell "${qml_files[@]}"; then
      lint_rc=0
    else
      lint_rc=$?
    fi
    warnings=$(awk '/Warning:/ { n++ } END { print n + 0 }' "$TMP/qmllint.log")
    note "qmllint: exit $lint_rc, $warnings warning(s); informational, not fatal"
    record_local "qmllint (informational)" INFO "exit $lint_rc, $warnings warning(s)"
  fi

  # omarchy plugin validate — only when omarchy is actually installed.
  if command -v omarchy >/dev/null 2>&1; then
    if run_logged "$TMP/validate.log" omarchy plugin validate .; then
      record_local "omarchy plugin validate ." PASS "exit 0"
    else
      record_local "omarchy plugin validate ." FAIL "see output above"
      FAILED=1
    fi
  else
    record_local "omarchy plugin validate ." SKIP "omarchy is not installed"
  fi
}

# ---------------------------------------------------------------------------
# VM tier
# ---------------------------------------------------------------------------

vm_running() {
  [[ -x $VM_DIR/vm.sh ]] || return 1
  local status
  status=$(cd -- "$VM_DIR" && ./vm.sh status 2>&1) || return 1
  grep -q '^vm:.*running' <<<"$status"
}

start_hint() {
  printf '    the test VM is not reachable; start it with:\n'
  printf '      cd "%s" && ./vm.sh start && ./vm.sh wait-ssh\n' "$VM_DIR"
  printf '    (harness README: %s/README.md)\n' "$VM_DIR"
}

run_vm() {
  say "VM tier"

  if ! vm_running; then
    if [[ ! -x $VM_DIR/vm.sh ]]; then
      note "no harness at \"$VM_DIR\""
    fi
    start_hint
    record_vm "VM reachable" FAIL "not running"
    FAILED=1
    return
  fi
  note "VM at $VM_DIR is running"
  record_vm "VM reachable" PASS "harness reports running"

  # The scripts share one VM: strictly sequential, in this order. Never
  # background them or run them in parallel.
  local script path started elapsed rc
  for script in "${VM_SCRIPTS[@]}"; do
    path=$SCRIPT_DIR/$script
    if [[ ! -f $path ]]; then
      record_vm "$script" FAIL "missing: tests/vm/$script"
      FAILED=1
      continue
    fi
    if [[ ! -x $path ]]; then
      record_vm "$script" FAIL "not executable (chmod +x tests/vm/$script)"
      FAILED=1
      continue
    fi

    say "running tests/vm/$script"
    started=$SECONDS
    if run_logged "$TMP/$script.log" env VM_DIR="$VM_DIR" bash "$path"; then
      rc=0
    else
      rc=$?
    fi
    elapsed=$((SECONDS - started))

    if [[ $rc -eq 0 ]]; then
      record_vm "$script" PASS "${elapsed}s"
    else
      record_vm "$script" FAIL "exit $rc after ${elapsed}s"
      FAILED=1
    fi
  done
}

# ---------------------------------------------------------------------------
# run
# ---------------------------------------------------------------------------

case $MODE in
  all) run_local; printf '\n'; run_vm ;;
  local) run_local ;;
  vm) run_vm ;;
esac

# ---------------------------------------------------------------------------
# summary
# ---------------------------------------------------------------------------

printf '\nSummary\n'
for i in "${!LOCAL_NAMES[@]}"; do
  printf '  %-4s local  %-38s %s\n' \
    "${LOCAL_RESULTS[$i]}" "${LOCAL_NAMES[$i]}" "${LOCAL_DETAILS[$i]}"
done
for i in "${!VM_NAMES[@]}"; do
  printf '  %-4s vm     %-38s %s\n' \
    "${VM_RESULTS[$i]}" "${VM_NAMES[$i]}" "${VM_DETAILS[$i]}"
done

printf '\n'
if ((FAILED)); then
  KEEP_TMP=1
  printf 'FAILED — logs kept in %s\n' "$TMP" >&2
  exit 1
fi

if [[ $MODE != local ]]; then
  if ((KEEP_VM)); then
    printf 'ok — all tiers passed. The VM is left running (--keep-vm).\n'
  else
    printf 'ok — all tiers passed. The VM is left running; this runner never stops it.\n'
  fi
else
  printf 'ok — local tier passed. The VM was not touched.\n'
fi
