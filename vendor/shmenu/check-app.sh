#!/bin/sh
# SPDX-FileCopyrightText: 2026 Jei Blanchard <jjb@eng.ufl.edu>
#
# SPDX-License-Identifier: ISC

# scripts/check-app.sh — source/artifact drift checks for a shmenu app.
#
# Builds the app with scripts/bundle.sh and checks properties a successful
# build does not prove on its own:
#
#   1. The app bundles, and the build writes nothing to stderr (a shadowed
#      module is a finding, not just a warning).
#   2. Two builds are byte-identical.
#   3. The artifact carries no #@bundle or #@embed directive.
#   4. Every regular file under each --embed-root DIR is named by some #@embed
#      in the app or its modules. bundle.sh --list-embeds supplies the set, so
#      path resolution has one implementation.
#
# Silent on success. Findings go to stderr, one per line prefixed with the
# tool's name; the exit status is 1 when any check fails.
#
# Usage: check-app.sh APP [--src DIR] [--mod-dir DIR] [--embed-root DIR]...
#
#   --src DIR         toolkit module directory (default: <repo>/src)
#   --mod-dir DIR     the app's own module directory
#   --embed-root DIR  a directory whose files must all be embedded; repeatable
#   -h, --help        this text

set -efu

SELF=${0##*/}
_self_dir=$(cd "$(dirname "$0")" && pwd)
BUNDLE="$_self_dir/bundle.sh"

_usage () {
	cat <<'EOF'
usage: check-app.sh APP [--src DIR] [--mod-dir DIR] [--embed-root DIR]...

Build APP with bundle.sh and check: the build is silent, two builds are
byte-identical, the artifact keeps no #@bundle/#@embed directive, and every
file under each --embed-root is embedded somewhere.

Silent on success; findings go to stderr; exit 1 when any check fails.
EOF
}

APP=''
SRC=''
MOD=''
EMBED_ROOTS=''
while test $# -gt 0
do
	case $1 in
		--src) test $# -ge 2 || { printf '%s: --src needs a directory\n' "$SELF" >&2; exit 1; }
		       SRC=$2; shift 2 ;;
		--src=*) SRC=${1#*=}; shift ;;
		--mod-dir) test $# -ge 2 || { printf '%s: --mod-dir needs a directory\n' "$SELF" >&2; exit 1; }
		       MOD=$2; shift 2 ;;
		--mod-dir=*) MOD=${1#*=}; shift ;;
		--embed-root) test $# -ge 2 || { printf '%s: --embed-root needs a directory\n' "$SELF" >&2; exit 1; }
		       test -d "$2" || { printf '%s: no directory at --embed-root %s\n' "$SELF" "$2" >&2; exit 1; }
		       EMBED_ROOTS=${EMBED_ROOTS}${EMBED_ROOTS:+
}$2; shift 2 ;;
		--embed-root=*) test -d "${1#*=}" || { printf '%s: no directory at --embed-root %s\n' "$SELF" "${1#*=}" >&2; exit 1; }
		       EMBED_ROOTS=${EMBED_ROOTS}${EMBED_ROOTS:+
}${1#*=}; shift ;;
		-h|--help) _usage; exit 0 ;;
		-*) printf '%s: unknown option: %s\n' "$SELF" "$1" >&2; exit 1 ;;
		*) test -z "$APP" || { printf '%s: only one app may be checked at a time\n' "$SELF" >&2; exit 1; }
		   APP=$1; shift ;;
	esac
done
test -n "$APP" || { _usage >&2; exit 1; }
test -r "$APP" || { printf '%s: cannot read app: %s\n' "$SELF" "$APP" >&2; exit 1; }

TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT INT TERM HUP

_fail=0
_report () { printf '%s: %s\n' "$SELF" "$*" >&2; _fail=1; }

_bundle () {   # OUT [BUNDLE ARGS...]
	_out=$1; shift
	set -- "$APP" "$@"
	if test -n "$SRC"; then set -- "$@" --src "$SRC"; fi
	if test -n "$MOD"; then set -- "$@" --mod-dir "$MOD"; fi
	sh "$BUNDLE" "$@" > "$_out" 2> "$TMP/err"
}

# 1. It builds, silently. Stop after a build failure: the rest would be noise.
if ! _bundle "$TMP/first"
then
	printf '%s: the app does not bundle\n' "$SELF" >&2
	cat "$TMP/err" >&2
	exit 1
fi
if test -s "$TMP/err"
then
	_report 'the build wrote to stderr:'
	sed 's/^/  /' "$TMP/err" >&2
fi

# 2. A second build is byte-identical.
if ! _bundle "$TMP/second"
then
	printf '%s: the second build failed\n' "$SELF" >&2
	cat "$TMP/err" >&2
	exit 1
fi
if ! cmp -s "$TMP/first" "$TMP/second"
then
	_report 'two builds differ'
fi

# 3. No directive survives.
if grep -q '^#@bundle' "$TMP/first"
then
	_report 'a #@bundle directive survived into the artifact'
fi
if grep -q '^#@embed' "$TMP/first"
then
	_report 'a #@embed directive survived into the artifact'
fi

# 4. Embed coverage: every file under each root is embedded once (or more;
#    bundle already refuses more than once).
if test -n "$EMBED_ROOTS"
then
	if ! _bundle "$TMP/embeds" --list-embeds
	then
		printf '%s: could not list embedded files\n' "$SELF" >&2
		cat "$TMP/err" >&2
		exit 1
	fi
	_embedded=$(cat "$TMP/embeds")
	_old_ifs=$IFS
	IFS='
'
	for _root in $EMBED_ROOTS
	do
		for _file in $(find "$_root" -type f 2>/dev/null | LC_ALL=C sort)
		do
			_abs=$(cd "$(dirname "$_file")" && pwd)/$(basename "$_file")
			if ! printf '%s\n' "$_embedded" | grep -Fqx "$_abs"
			then
				_report "not embedded: $_abs"
			fi
		done
	done
	IFS=$_old_ifs
fi

test "$_fail" -eq 0
