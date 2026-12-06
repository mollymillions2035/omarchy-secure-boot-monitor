#!/usr/bin/env bash
#
# tests/vm/compare-image.sh — pixel-compare two widget renders
#
# Usage
#   tests/vm/compare-image.sh <golden.png> <rendered.png> [tolerance]
#
#   tolerance defaults to 4 (differing pixels). Exit status:
#     0  images match — same dimensions, differing pixels <= tolerance
#     1  mismatch — dimensions differ, or too many pixels differ
#     2  usage error, or an image is missing/unreadable
#
# Why a tolerance at all
#   The golden PNGs are rendered headlessly in the guest, and the compared PNG
#   is rendered the same way, so a clean run is normally AE 0. But glyph
#   rasterisation can shift by a pixel between ImageMagick/font builds, and the
#   bar strip's anti-aliased text edges are where that shows up. Four pixels
#   absorbs that kind of noise while staying far below the ~85-175 pixels that
#   separate two genuinely different states (on/audit/lapsed/...), so the icon
#   and its colours still have to be identical.
#
# Requires ImageMagick 7 (`identify`, `compare`) on the host.
#
set -euo pipefail

usage() {
  printf 'usage: %s <golden.png> <rendered.png> [tolerance]\n' "${0##*/}" >&2
  exit 2
}

[[ $# -ge 2 && $# -le 3 ]] || usage
golden=$1
rendered=$2
tolerance=${3:-4}

[[ -r $golden ]] || { printf 'error: missing golden: %s\n' "$golden" >&2; exit 2; }
[[ -r $rendered ]] || { printf 'error: missing render: %s\n' "$rendered" >&2; exit 2; }
[[ $tolerance =~ ^[0-9]+$ ]] || { printf 'error: tolerance must be an integer: %s\n' "$tolerance" >&2; exit 2; }

dims() { identify -format '%wx%h' "$1" 2>/dev/null; }

golden_dims=$(dims "$golden") || { printf 'error: not an image: %s\n' "$golden" >&2; exit 2; }
rendered_dims=$(dims "$rendered") || { printf 'error: not an image: %s\n' "$rendered" >&2; exit 2; }

if [[ $golden_dims != "$rendered_dims" ]]; then
  printf 'MISMATCH dimensions: golden %s is %s, rendered %s is %s\n' \
    "$golden" "$golden_dims" "$rendered" "$rendered_dims" >&2
  exit 1
fi

# `compare -metric AE` writes "<count> (<normalised>)" to stderr and exits
# non-zero when the images differ, so the status is deliberately ignored here.
ae_raw=$(compare -metric AE "$golden" "$rendered" null: 2>&1) || true
ae=${ae_raw%% *}

if ! [[ $ae =~ ^[0-9]+([.][0-9]+)?$ ]]; then
  printf 'error: compare produced no pixel count for %s vs %s: %s\n' \
    "$golden" "$rendered" "$ae_raw" >&2
  exit 2
fi

if awk -v a="$ae" -v t="$tolerance" 'BEGIN { exit !(a > t) }'; then
  printf 'MISMATCH: %s differs from %s by %s pixels (tolerance %s)\n' \
    "$rendered" "$golden" "$ae" "$tolerance" >&2
  exit 1
fi

printf 'match: %s vs %s (%s pixels differ, tolerance %s, %s)\n' \
  "$rendered" "$golden" "$ae" "$tolerance" "$rendered_dims"
