#!/usr/bin/env bash
# sync-shmenu.sh — refresh the vendored shmenu toolkit (vendor/shmenu/) from upstream.
#
# WHAT IT IS. vendor/shmenu/ is a COPY of a pinned shmenu release, not a
# submodule and not a checkout: the 9 files this project's build consumes are
# vendored flat so a release build never depends on a live remote. This script
# downloads that release's line-based source archive, verifies it against the
# release's SHA256SUMS, overwrites the vendored files, then moves the PIN — the
# single source of truth for which upstream release is in the tree.
#
# WHY RELEASE ARCHIVES. droste vendors shmenu's LINE-BASED flavor, which
# upstream GENERATES from main (scripts/line-based.sh) and publishes only as a
# release asset; it exists at no git commit, so a clone cannot fetch it.
#
# Usage: sync-shmenu.sh [TAG]
#
# With no argument the target is the tag recorded in vendor/shmenu/PIN (its
# first field), so a plain run re-syncs the pinned release. With a TAG
# (YYYY.MM.DD) it syncs that release instead and writes it to the PIN.
set -euo pipefail

SELF=$(basename "$0")
die() { printf '%s: %s\n' "$SELF" "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
usage: sync-shmenu.sh [TAG]

Re-vendor the shmenu toolkit under vendor/shmenu/ from the line-based source
archive of github.com/doctorjei/shmenu release TAG (YYYY.MM.DD), verified
against that release's SHA256SUMS. Without an argument the tag comes from
vendor/shmenu/PIN, so a plain run re-fetches the already-pinned release. The
vendored files are overwritten and the PIN becomes "<TAG> line-based <sha7>".
EOF
}

case ${1:-} in
  -h|--help) usage; exit 0 ;;
esac

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
VENDOR=$REPO/vendor/shmenu
PIN=$VENDOR/PIN

# ── Resolve and validate the tag ──────────────────────────────────────────────
if [[ $# -ge 1 ]]; then
  TAG=$1
else
  [[ -r $PIN ]] || die "no tag given and $PIN is missing"
  read -r TAG _ < "$PIN" || true
fi
[[ -n ${TAG:-} ]] || die "no tag given and $PIN is empty"
[[ $TAG =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ ]] \
  || die "invalid tag '$TAG' (expected a shmenu release tag, YYYY.MM.DD)"

BASE=https://github.com/doctorjei/shmenu/releases/download/$TAG

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# ── Fetch and verify the line-based archive ───────────────────────────────────
curl -fsSL -o "$TMP/SHA256SUMS" "$BASE/SHA256SUMS" \
  || die "could not download SHA256SUMS for release $TAG (does the tag exist?)"

TAG_RE=${TAG//./\\.}
LINES=$(grep -E "^[0-9a-f]{64} [ *]shmenu-line-based-$TAG_RE-[0-9a-f]+\.tar\.gz$" \
  "$TMP/SHA256SUMS" || true)
[[ -n $LINES ]] || die "no shmenu-line-based-$TAG-*.tar.gz in release $TAG's SHA256SUMS"
[[ $(wc -l <<<"$LINES") -eq 1 ]] \
  || die "more than one shmenu-line-based-$TAG-*.tar.gz in release $TAG's SHA256SUMS"

ARCHIVE=${LINES##* }
ARCHIVE=${ARCHIVE#\*}
SHA7=${ARCHIVE%.tar.gz}
SHA7=${SHA7##*-}

curl -fsSL -o "$TMP/$ARCHIVE" "$BASE/$ARCHIVE" \
  || die "could not download $ARCHIVE from release $TAG"
(cd "$TMP" && sha256sum -c --quiet - <<<"$LINES") \
  || die "checksum mismatch for $ARCHIVE"

# ── Extract and locate the source root ────────────────────────────────────────
# The archive nests one or two directories deep; the root is whichever
# directory holds both src/compat.sh and scripts/bundle.sh.
mkdir "$TMP/x"
tar -xzf "$TMP/$ARCHIVE" -C "$TMP/x" || die "could not extract $ARCHIVE"
ROOTS=()
while IFS= read -r f; do
  d=${f%/src/compat.sh}
  [[ -f $d/scripts/bundle.sh ]] && ROOTS+=("$d")
done < <(find "$TMP/x" -path '*/src/compat.sh' -type f)
[[ ${#ROOTS[@]} -eq 1 ]] \
  || die "expected one shmenu source root in $ARCHIVE, found ${#ROOTS[@]}"
SRC=${ROOTS[0]}

# ── Copy the vendored set and move the PIN ────────────────────────────────────
mkdir -p "$VENDOR/src"
cp "$SRC/scripts/bundle.sh"    "$VENDOR/bundle.sh"
cp "$SRC/scripts/check-app.sh" "$VENDOR/check-app.sh"
for f in compat.sh ord.sh str.sh palette.sh box.sh prompt.sh form.sh; do
  cp "$SRC/src/$f" "$VENDOR/src/$f"
done
chmod +x "$VENDOR/bundle.sh" "$VENDOR/check-app.sh"
printf '%s line-based %s\n' "$TAG" "$SHA7" > "$PIN"

echo "synced vendor/shmenu to $TAG (line-based, $SHA7)"
