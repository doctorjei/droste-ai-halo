#!/usr/bin/env bash
# build-droste-setup.sh — emit the single-file droste-setup.sh on STDOUT.
#
# WHAT IT IS. droste-setup.sh is a BUNDLE, not a concatenation (installer
# amalgamation phase 3): its app lives in installer/app.sh, its own modules in
# installer/*.sh, and the drawing toolkit it loads is the vendored shmenu under
# vendor/shmenu/. This script is a thin wrapper over the vendored bundler —
# vendor/shmenu/bundle.sh — which inlines the modules the app needs and checks
# them, then a release stamp pass, then the artifact on stdout. It deliberately
# contains no assembly logic of its own: bundle.sh owns the build.
#
# STDOUT IS THE PRODUCT. Nothing lands anywhere unless the caller redirects:
#
#   scripts/build-droste-setup.sh > droste-setup.sh          # CI, release asset
#   scripts/build-droste-setup.sh | bash                     # run the tree
#   scripts/build-droste-setup.sh | cmp - droste-setup.sh
#
# SILENT ON SUCCESS. Not "diagnostics go to stderr" — no non-error output at
# all. That makes "anything on stderr means something went wrong" trivially
# true rather than a convention every future edit has to remember. There is
# deliberately no --verbose and no --quiet; bundle.sh's own stderr is the only
# error channel, and it is silent on success too.
#
# BUFFERED. A pipe means a half-finished build has already fed a truncated
# script to bash. The whole artifact is built and checked before a single byte
# reaches stdout.
#
# Usage: build-droste-setup.sh [--version <X.Y.Z>]
#
# --version stamps the artifact as a RELEASE: it fixes the version the installer
# writes into every config file it creates, and the image line it pins. Without
# it the artifact is `dev` and tracks `:latest`, which is what a checkout, a dev
# pipe and CI all want — and what keeps two builds byte-identical.
set -euo pipefail

SELF=$(basename "$0")
die() { printf '%s: %s\n' "$SELF" "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
usage: build-droste-setup.sh [--version X.Y.Z]

Bundle installer/app.sh together with the vendored shmenu toolkit
(vendor/shmenu/) and the installer's own modules (installer/*.sh) into the
single-file droste-setup.sh on STDOUT. The build is buffered and `bash -n`
checked before its first byte reaches stdout; the script is silent on success.

  --version X.Y.Z   stamp the release identity into the artifact: substitutes
                    DROSTE_VERSION -> X.Y.Z and DROSTE_IMAGE_TAG -> X.Y (or the
                    exact tag for a pre-release, e.g. X.Y.Z-rc1). Without it the
                    artifact carries the unreleased defaults (`dev` / `latest`).
  -h, --help        this text
EOF
}

VERSION=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --version)    [[ $# -ge 2 ]] || die "--version needs a version"; VERSION=$2; shift 2 ;;
    --version=*)  VERSION=${1#*=}; shift ;;
    -h|--help)    usage; exit 0 ;;
    *)            die "unknown option: $1" ;;
  esac
done

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$SCRIPT_DIR/.." && pwd)

BUNDLE=$SCRIPT_DIR/../vendor/shmenu/bundle.sh
APP=$REPO/installer/app.sh
BUNDLE_SRC=$REPO/vendor/shmenu/src
MOD_DIR=$REPO/installer
[[ -x $BUNDLE ]] || die "no vendored bundler at $BUNDLE (run scripts/sync-shmenu.sh?)"
[[ -r $APP ]]    || die "cannot read $APP"
[[ -d $BUNDLE_SRC ]] || die "no vendored shmenu src at $BUNDLE_SRC"
[[ -d $MOD_DIR ]]    || die "no installer module dir at $MOD_DIR"

TMP=""
cleanup() { [[ -n $TMP ]] && rm -rf "$TMP"; }
trap cleanup EXIT

TMP=$(mktemp -d)
BUF=$TMP/droste-setup.sh

# ── Compose: the vendored bundler owns the build ─────────────────────────────
# bundle.sh is silent on success and writes the artifact to stdout; its stderr
# passes straight through, so its diagnostics reach the caller unmodified. The
# artifact is buffered here, then checked, before a byte reaches this script's
# stdout.
"$BUNDLE" --src "$BUNDLE_SRC" --mod-dir "$MOD_DIR" "$APP" > "$BUF" \
  || die "bundling failed; see the vendored bundle.sh error above"

# The artifact is bash; parse it before anything reaches stdout.
bash -n "$BUF" || die "the bundled script does not parse"

# ── --version: the release identity, substituted into the artifact ───────────
# The installer stamps every config file it writes with the version, and pins
# the image line it installs from. Both are NAMED CONSTANTS in installer/contract.sh
# carrying their unreleased defaults (`dev` and `latest`); a release substitutes
# them here, at the one moment the version is actually known.
#
# 🚨 SILENCE ON A MISSED LINE WOULD SHIP `dev` IN A RELEASE — a stamp that reads
# as authoritative and is wrong, and an installer pinned to `latest` while
# claiming to pin a line. So each substitution asserts EXACTLY ONE matching line
# before it makes it, and dies naming the constant otherwise.
# ⚠️ NOTHING RUNS WHEN --version IS ABSENT, which is what keeps CI's "two builds
# are byte-identical" gate meaningful: the version may not come from the clock,
# the environment or a `git describe`.
subst_const() {   # NAME VALUE FILE
  local name=$1 value=$2 file=$3 n
  n=$(grep -c "^$name=\"" "$file" || true)
  [[ $n -eq 1 ]] \
    || die "expected exactly one $name=\" line in the artifact, found $n — installer/contract.sh moved"
  awk -v n="$name" -v v="$value" '
    !done && index($0, n "=\"") == 1 { print n "=\"" v "\""; done = 1; next }
    { print }
  ' "$file" > "$file.subst" || die "could not substitute $name"
  mv "$file.subst" "$file"
}

if [[ -n $VERSION ]]; then
  V=${VERSION#v}
  [[ $V =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] \
    || die "--version '$VERSION' is not X.Y.Z or X.Y.Z-prerelease"
  # 🚨 A PRE-RELEASE PINS ITS EXACT TAG, NOT ITS X.Y LINE. release.yml moves the
  # `X.Y` and `X` aliases only for a STABLE tag, leaving them on the last stable
  # release — so an rc installer pinning `0.7` would install a different build
  # than the one it shipped beside, or nothing at all if `0.7` does not exist yet.
  if [[ $V == *-* ]]; then TAG=$V; else TAG=${V%.*}; fi
  subst_const DROSTE_VERSION   "$V"   "$BUF"
  subst_const DROSTE_IMAGE_TAG "$TAG" "$BUF"
fi

cat "$BUF"
