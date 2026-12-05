#!/usr/bin/env bash
# sync-shmenu.sh — refresh the vendored shmenu toolkit (vendor/shmenu/) from upstream.
#
# WHAT IT IS. vendor/shmenu/ is a COPY of a pinned shmenu commit, not a
# submodule and not a checkout: the 9 files this project's build consumes are
# vendored flat so a release build never depends on a live remote. This script
# re-fetches that commit from upstream and overwrites the vendored files, then
# moves the PIN — the single source of truth for which upstream commit is in
# the tree.
#
# Usage: sync-shmenu.sh [sha]
#
# With no argument the target is the sha already recorded in vendor/shmenu/PIN,
# so a plain run re-syncs the pinned commit. With a sha (full, short, branch or
# tag) it syncs that instead and writes it to the PIN.
set -euo pipefail

SELF=$(basename "$0")
die() { printf '%s: %s\n' "$SELF" "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
usage: sync-shmenu.sh [sha]

Re-vendor the shmenu toolkit under vendor/shmenu/ from the upstream
github.com/doctorjei/shmenu.git checkout at [sha]. Without an argument the
sha comes from vendor/shmenu/PIN, so a plain run re-fetches the already-pinned
commit. The vendored files are overwritten and the PIN is updated.
EOF
}

case ${1:-} in
  -h|--help) usage; exit 0 ;;
esac

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
VENDOR=$REPO/vendor/shmenu
PIN=$VENDOR/PIN

if [[ $# -ge 1 ]]; then
  SHA=$1
else
  [[ -r $PIN ]] || die "no sha given and $PIN is missing"
  SHA=$(tr -d '[:space:]' < "$PIN")
fi
[[ -n $SHA ]] || die "no sha given and $PIN is empty"

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# ── Fetch the target ──────────────────────────────────────────────────────────
# Shallow, but --no-single-branch: a plain `--depth 1` clone fetches the DEFAULT
# branch's tip alone, so a short sha that is the tip of another branch (which is
# what the PIN records) cannot be resolved from it — git has no object to
# disambiguate against, and GitHub does not serve a short sha as a clone branch.
# Fetching every branch tip (still depth 1) puts the pinned commit in the object
# store, where `checkout` resolves the short sha locally.
git clone --depth 1 --no-single-branch https://github.com/doctorjei/shmenu.git "$TMP/shmenu" \
  || die "could not clone github.com/doctorjei/shmenu.git"
git -C "$TMP/shmenu" checkout -q "$SHA" \
  || die "could not check out $SHA from the shmenu clone"

# ── Copy the vendored set and move the PIN ────────────────────────────────────
mkdir -p "$VENDOR/src"
cp "$TMP/shmenu/scripts/bundle.sh"   "$VENDOR/bundle.sh"
cp "$TMP/shmenu/scripts/check-app.sh" "$VENDOR/check-app.sh"
for f in compat.sh ord.sh str.sh palette.sh box.sh prompt.sh form.sh; do
  cp "$TMP/shmenu/src/$f" "$VENDOR/src/$f"
done
chmod +x "$VENDOR/bundle.sh" "$VENDOR/check-app.sh"
printf '%s\n' "$SHA" > "$PIN"

echo "synced vendor/shmenu to $SHA"
