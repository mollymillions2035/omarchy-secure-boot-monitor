#!/usr/bin/env bash
#
# tests/vm/preview-states.sh — render every Secure Boot state in the test VM
# and pixel-compare the screenshots against goldens in tests/golden/
#
# Usage
#   tests/vm/preview-states.sh                   # compare against goldens
#   tests/vm/preview-states.sh --update-goldens  # rewrite tests/golden/*.png
#   VM_DIR="/path/to/omarchy_testing" tests/vm/preview-states.sh
#
#   Run it from anywhere; the repo root is resolved from this script's path.
#
# What it does
#   1. Checks the VM is running and SSH answers; never starts it.
#   2. Finds the installed plugin under ~/.config/omarchy/plugins/.
#   3. For each state, runs, in the guest:
#        omarchy agent look plugin <dir> --set previewState=<state> \
#          --out /tmp/sb-preview-<state>.png
#      and requires exit 0, a `screenshot:` line on stdout, and no stderr
#      other than the benign `jq: parse error` line this image always prints.
#   4. Copies each PNG to a host temp dir (see note 2 on the transport).
#   5. Compares each PNG with tests/golden/<state>.png using
#      tests/vm/compare-image.sh (ImageMagick, tolerance in that file), and
#      asserts identical dimensions.
#   6. Prints PASS/FAIL per state; exits 0 only if all states pass.
#
#   --update-goldens rewrites tests/golden/ from the fresh renders, but only
#   after all eight have rendered cleanly (so a broken render cannot poison
#   the goldens).
#
# Prerequisites
#   A running VM (`cd "$VM_DIR" && ./vm.sh start && ./vm.sh wait-ssh`).
#   Host tools: ImageMagick 7 (identify, compare), od, base64.
#
# Harness behaviour this relies on (measured 2026-12-05, Omarchy 4.6 guest)
#   1. Argument quoting: `./vm.sh ssh` execs ssh with its arguments unchanged
#      and OpenSSH joins them with spaces, so `./vm.sh ssh -- bash -lc 'a; b'`
#      arrives as `bash -lc a; b` and only `a` runs. Every guest command here
#      is ONE argument, pre-quoted with `printf %q`, exactly as
#      tests/vm/install-plugin.sh does it.
#   2. Copying out of the guest: stdin over vsock is unreliable, but the TCP
#      transport (`--tcp`, the passt forward) carries both directions. The
#      guest writes the PNG, then `cat` over `--tcp` streams it to the host.
#      Each fetched file is checked for the PNG magic bytes and for being
#      non-empty; if a fetch fails, the same channel is retried with base64.
#   3. `omarchy agent look plugin` writes its screenshot path to stdout and,
#      on this image, one harmless theme-lookup line to stderr:
#        jq: parse error: Invalid numeric literal at line 1, column 28
#      That exact message is ignored; any other stderr line fails the state.
#   4. The goldens must be rendered in the guest: the strip's fonts, theme and
#      scale come from the guest, so host-rendered references would not match.
#
set -euo pipefail

VM_DIR=${VM_DIR:-/home/user/Virtual Machines/omarchy_testing}
PLUGIN_ID=io.github.mollymillions2035.secure-boot-monitor
STATES=(on audit lapsed off pending unknown unsupported unconfigured)
BENIGN_STDERR='jq: parse error: Invalid numeric literal'
REGEN_HINT='tests/vm/preview-states.sh --update-goldens'

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd -P)
GOLDEN_DIR=$REPO_ROOT/tests/golden
COMPARE=$SCRIPT_DIR/compare-image.sh

MODE=compare
case ${1:-} in
  '') ;;
  --update-goldens) MODE=update ;;
  -h | --help) sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) printf 'error: unknown argument: %s\n' "$1" >&2; exit 2 ;;
esac

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

vm() { ( cd -- "$VM_DIR" && ./vm.sh "$@" ); }

# Run a command string in the guest through a login shell (omarchy needs the
# profile). The whole `bash -lc <quoted>` is one ssh argument: see note 1.
guest() {
  local cmd=$1
  vm ssh -- "bash -lc $(printf '%q' "$cmd")"
}

# Field of a labelled section in a guest probe transcript.
section() { awk -v want="$1" '$0 == "--- " want " ---" { f = 1; next } /^--- [a-z]+ ---$/ { f = 0 } f' <<<"$2"; }

png_ok() {
  [[ -s $1 ]] || return 1
  [[ $(od -An -tx1 -N4 -- "$1" | tr -d ' \n') == 89504e47 ]]
}

# Copy one guest file to the host. `cat` over --tcp first; base64 as fallback.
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

# ---------------------------------------------------------------------------
# 0. host tools and the VM
# ---------------------------------------------------------------------------

for tool in identify compare base64 od; do
  command -v "$tool" >/dev/null || die "host tool '$tool' is missing (ImageMagick 7 is required)"
done
[[ -x $COMPARE ]] || die "missing helper: $COMPARE"

[[ -x $VM_DIR/vm.sh ]] ||
  die "no harness at \"$VM_DIR\" (set VM_DIR to the omarchy_testing directory)"

status=$(vm status 2>&1) || die "could not query the VM: $status"
grep -q '^vm:.*running' <<<"$status" ||
  die "the test VM is not running. Start it with:
    cd \"$VM_DIR\" && ./vm.sh start && ./vm.sh wait-ssh"

if ! probe=$(guest 'echo ok' 2>&1); then
  die "SSH to the guest is not answering even though QEMU is running.
    Wait for it with: cd \"$VM_DIR\" && ./vm.sh wait-ssh
    Last output: $probe"
fi
[[ $probe == ok ]] || die "unexpected SSH probe output: $probe"

# ---------------------------------------------------------------------------
# 1. locate the installed plugin
# ---------------------------------------------------------------------------

matches=$(guest "ls \$HOME/.config/omarchy/plugins/ | grep secure-boot-monitor" 2>/dev/null) ||
  die "could not list ~/.config/omarchy/plugins in the guest"

# Prefer the exact id; otherwise accept a single match.
dir_name=$PLUGIN_ID
if ! grep -qxF "$PLUGIN_ID" <<<"$matches"; then
  count=$(grep -c . <<<"$matches" || true)
  [[ $count -eq 1 ]] ||
    die "cannot pick the plugin directory; candidates:
$matches"
  dir_name=$(head -1 <<<"$matches")
fi

INSTALLED=$(guest "ls -d \$HOME/.config/omarchy/plugins/$dir_name" 2>/dev/null) ||
  die "the plugin directory ~/.config/omarchy/plugins/$dir_name does not exist"

say "plugin: $INSTALLED"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/sb-preview.XXXXXX")
KEEP=0
cleanup() { [[ $KEEP -eq 1 ]] || rm -rf -- "$TMP"; }
trap cleanup EXIT

# ---------------------------------------------------------------------------
# 2. render every state in the guest
# ---------------------------------------------------------------------------

declare -A STDERR_EXTRA=() RENDER_OK=()
failures=()

for state in "${STATES[@]}"; do
  remote=/tmp/sb-preview-$state.png
  # One ssh call keeps stdout and stderr apart and carries the exit status.
  transcript=$(guest "
    err=\$(mktemp)
    out=\$(omarchy agent look plugin '$INSTALLED' --set previewState=$state --out $remote 2>\"\$err\")
    rc=\$?
    printf 'rc=%s\n' \"\$rc\"
    printf -- '--- stdout ---\n%s\n' \"\$out\"
    printf -- '--- stderr ---\n'
    cat \"\$err\"
    rm -f \"\$err\"
  ") || true

  rc=$(sed -n 's/^rc=//p' <<<"$transcript" | head -1)
  out=$(section stdout "$transcript")
  err=$(section stderr "$transcript")

  STDERR_EXTRA[$state]=$(grep -vF "$BENIGN_STDERR" <<<"$err" | sed '/^[[:space:]]*$/d' || true)
  RENDER_OK[$state]=0

  # grep exits 1 when there is no match; without `|| true` pipefail would make
  # that assignment abort the script instead of recording the failed state.
  shot=$(grep -m1 '^screenshot:' <<<"$out" | awk '{print $2}' || true)

  if [[ ${rc:-} != 0 ]]; then
    failures+=("$state: omarchy agent look plugin exited ${rc:-?}")
  elif [[ -z ${shot:-} ]]; then
    failures+=("$state: no 'screenshot:' line on stdout")
  elif [[ $shot != "$remote" ]]; then
    failures+=("$state: screenshot path '$shot' != '$remote'")
  elif [[ -n ${STDERR_EXTRA[$state]} ]]; then
    failures+=("$state: unexpected stderr: ${STDERR_EXTRA[$state]}")
  else
    RENDER_OK[$state]=1
  fi
done

# ---------------------------------------------------------------------------
# 3. copy the renders to the host
# ---------------------------------------------------------------------------

for state in "${STATES[@]}"; do
  [[ ${RENDER_OK[$state]:-0} == 1 ]] || continue
  fetch "/tmp/sb-preview-$state.png" "$TMP/$state.png" ||
    failures+=("$state: could not copy the PNG out of the guest")
done

# ---------------------------------------------------------------------------
# 4. compare (or update) goldens
# ---------------------------------------------------------------------------

mkdir -p "$GOLDEN_DIR"
declare -A RESULT=()

if [[ $MODE == update ]]; then
  if [[ ${#failures[@]} -gt 0 ]]; then
    printf '\nREFUSING to update goldens; not every state rendered cleanly:\n' >&2
    printf '    %s\n' "${failures[@]}" >&2
    KEEP=1
    die "goldens left untouched (renders in $TMP)"
  fi
  for state in "${STATES[@]}"; do
    [[ -f $TMP/$state.png ]] || {
      KEEP=1
      die "missing host render for $state (renders in $TMP)"
    }
    cp -- "$TMP/$state.png" "$GOLDEN_DIR/$state.png"
    RESULT[$state]='WROTE golden'
  done
  say "wrote ${#STATES[@]} goldens to $GOLDEN_DIR"
else
  for state in "${STATES[@]}"; do
    golden=$GOLDEN_DIR/$state.png
    if [[ ${RENDER_OK[$state]:-0} != 1 ]]; then
      RESULT[$state]='FAIL (render)'
    elif [[ ! -f $golden ]]; then
      RESULT[$state]="FAIL (no golden; $REGEN_HINT)"
      failures+=("$state: missing golden $golden")
    elif compare_out=$("$COMPARE" "$golden" "$TMP/$state.png" 2>&1); then
      ae=$(sed -n 's/.*(\([0-9.]*\) pixels differ.*/\1/p' <<<"$compare_out")
      RESULT[$state]="PASS (AE ${ae:-0})"
    else
      RESULT[$state]="FAIL ${compare_out}"
      failures+=("$state: golden mismatch — $compare_out
    re-render goldens with: $REGEN_HINT")
    fi
  done
fi

# ---------------------------------------------------------------------------
# 5. summary
# ---------------------------------------------------------------------------

printf '\n'
printf '%-12s %-24s %s\n' STATE RESULT DETAIL
for state in "${STATES[@]}"; do
  dims=$(identify -format '%wx%h' "$TMP/$state.png" 2>/dev/null || printf -- '-')
  size=$(stat -c '%s B' "$TMP/$state.png" 2>/dev/null || printf -- '-')
  printf '%-12s %-24s %s %s\n' "$state" "${RESULT[$state]:-FAIL}" "$dims" "$size"
done

printf '\n'
if [[ ${#failures[@]} -gt 0 ]]; then
  KEEP=1
  printf 'FAILED (%d problem(s)); renders kept in %s\n' "${#failures[@]}" "$TMP" >&2
  printf '  - %s\n' "${failures[@]}" >&2
  exit 1
fi

if [[ $MODE == update ]]; then
  say "ok — ${#STATES[@]}/${#STATES[@]} states rendered cleanly and the goldens were regenerated"
  say "now verify them: tests/vm/preview-states.sh"
else
  say "ok — 8/8 states match their goldens"
fi
