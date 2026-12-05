#!/bin/sh
# SPDX-FileCopyrightText: 2026 Jei Blanchard <jjb@eng.ufl.edu>
#
# SPDX-License-Identifier: ISC

# scripts/bundle.sh — emit a single-file bundle of a shmenu app on STDOUT.
#
# WHAT IT IS. A shmenu app loads modules at run time (`. "$_tuish_src_dir/..."`,
# `tuish_need`). A bundle inlines the modules the app needs, so the artifact is
# one file with no src/ tree beside it. It is deliberately boring — a text
# substitution with closed-list checks — because an artifact that builds is not
# the same as an artifact that runs, and a build step clever enough to transform
# anything is a build step clever enough to be wrong.
#
# THE APP MARKS ITS LOADING REGION. `#@bundle` and `#@bundle-end` each alone on
# their line bracket the loading-only region:
#
#     #!/bin/sh
#     # header, kept verbatim
#
#     #@bundle
#     _dir="$(cd "$(dirname "$0")" && pwd)"
#     _tuish_src_dir="${_dir}/../src"
#     . "$_tuish_src_dir/compat.sh"
#     tuish_need form
#     #@bundle-end
#
#     # app body, kept verbatim
#
# The region is DISCARDED and replaced by the module prologue. Inside it, only
# these are allowed: blank lines, comments, variable assignments, if/then/else/
# elif/fi, `. "$_tuish_src_dir/NAME.sh"`, and `tuish_need NAME...`. Anything
# else is an error naming the line, so a form the bundler does not understand
# cannot silently vanish from the artifact. Assignments the body needs (a
# standalone flag, `_dir`) belong BELOW `#@bundle-end`.
#
# STDOUT IS THE PRODUCT. Nothing lands anywhere unless the caller redirects:
#
#     scripts/bundle.sh examples/line-demo.sh > line-demo.sh
#     scripts/bundle.sh app.sh | sh
#
# SILENT ON SUCCESS and BUFFERED: the artifact is composed and parsed under the
# interpreter its shebang names before its first byte reaches stdout, so a
# failed build cannot feed a truncated script to a pipe. The one exception is a
# shadowed module name: the build succeeds and warns on stderr, naming both
# files.
#
# EMBEDDED FILES. A line alone, inside text bundle copies, may ask for a file
# to be inlined at that point:
#
#     cat <<'PY'
#     #@embed py/pull_manifest.py
#     PY
#
# The path is relative to the file the directive appears in. The line above it
# must open a QUOTED heredoc (`<<'DELIM'`), the embedded file must contain no
# line equal to DELIM, and each file may be embedded once per build. The header
# above the markers is kept verbatim and is not scanned; the app body and every
# inlined module are.
#
# Usage: bundle.sh APP [--src DIR] [--mod-dir DIR] [--list-embeds]
#
#   --src DIR      toolkit module directory (default: <repo>/src)
#   --mod-dir DIR  the app's own module directory; looked up first, so an app
#                  module shadows a toolkit module of the same name (warned)
#   --list-embeds  print the resolved embedded file paths instead of the
#                  artifact; every check still runs
#   -h, --help     this text
#
# The artifact keeps the app's shebang; modules are POSIX sh. Modules are
# emitted in dependency order (compat first), each wrapped in its own load
# guard so a host that already loaded them keeps its state. `_tuish_src_dir`
# and `_tuish_mod_path` are cleared while the modules are inlined and restored
# afterwards.

set -efu

SELF=${0##*/}
die () { printf '%s: %s\n' "$SELF" "$*" >&2; exit 1; }

_usage () {
	cat <<'EOF'
usage: bundle.sh APP [--src DIR] [--mod-dir DIR]

Emit APP with the shmenu modules it needs inlined, as one file on stdout. APP
marks its loading region with `#@bundle` / `#@bundle-end`; the region is
replaced by the modules, the text above and below is kept verbatim. A line
`#@embed REL` alone inside a quoted heredoc is replaced by that file's contents
(path relative to the file holding the directive).

  --src DIR      toolkit module directory (default: <repo>/src)
  --mod-dir DIR  the app's own module directory, looked up before --src
  --list-embeds  print the resolved embedded file paths (one per line)
                 instead of the artifact; every check still runs
  -h, --help     this text

Silent on success, except a module name found in both directories: the first
wins and the shadowed copy is reported on stderr. Diagnostics go to stderr.
The artifact is buffered and parsed under its shebang's interpreter before a
byte reaches stdout.
EOF
}

APP=''
SRC_DIR=''
MOD_DIR=''
LIST_EMBEDS=0
while test $# -gt 0
do
	case $1 in
		--src)    test $# -ge 2 || die '--src needs a directory'; SRC_DIR=$2; shift 2 ;;
		--src=*)  SRC_DIR=${1#*=}; shift ;;
		--mod-dir) test $# -ge 2 || die '--mod-dir needs a directory'
		           test -z "$MOD_DIR" || die 'only one --mod-dir may be given'
		           MOD_DIR=$2; shift 2 ;;
		--mod-dir=*) test -z "$MOD_DIR" || die 'only one --mod-dir may be given'
		           MOD_DIR=${1#*=}; shift ;;
		--list-embeds) LIST_EMBEDS=1; shift ;;
		-h|--help) _usage; exit 0 ;;
		-*)       die "unknown option: $1" ;;
		*)        test -z "$APP" || die 'only one app may be bundled at a time'
		          APP=$1; shift ;;
	esac
done
test -n "$APP" || die 'usage: bundle.sh APP [--src DIR] [--mod-dir DIR] [--list-embeds]'
test -r "$APP" || die "cannot read app: $APP"
if test -z "$SRC_DIR"
then
	_self_dir=$(cd "$(dirname "$0")" && pwd)
	SRC_DIR="$_self_dir/../src"
fi
test -d "$SRC_DIR" || die "no module directory at: $SRC_DIR"
SRC_DIR=$(cd "$SRC_DIR" && pwd)
if test -n "$MOD_DIR"
then
	test -d "$MOD_DIR" || die "no module directory at: $MOD_DIR"
	MOD_DIR=$(cd "$MOD_DIR" && pwd)
fi
APP_DIR=$(cd "$(dirname "$APP")" && pwd)

# ── The marker pair ──────────────────────────────────────────────────────────
# Exactly one of each, in order. Two would make "which region" ambiguous; none
# would leave the bundler guessing at a preamble, which is the failure this
# design exists to rule out.
_start=$(awk '/^#@bundle[[:space:]]*$/ { print NR; exit }' "$APP")
_end=$(awk '/^#@bundle-end[[:space:]]*$/ { print NR; exit }' "$APP")
_nstart=$(grep -c '^#@bundle[[:space:]]*$' "$APP" || :)
_nend=$(grep -c '^#@bundle-end[[:space:]]*$' "$APP" || :)
test "$_nstart" -eq 1 || die "$APP needs exactly one '#@bundle' line (found $_nstart)"
test "$_nend" -eq 1 || die "$APP needs exactly one '#@bundle-end' line (found $_nend)"
test "$_start" -lt "$_end" || die "'#@bundle' must come before '#@bundle-end' in $APP"

TMP=$(mktemp -d) || die 'could not create a temporary directory'
cleanup () { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM HUP

awk -v s="$_start" -v e="$_end" 'NR > s && NR < e' "$APP" > "$TMP/region"
awk -v e="$_end" 'NR > e' "$APP" > "$TMP/body"
awk -v s="$_start" 'NR < s' "$APP" > "$TMP/header"

_valid_mod () {
	case ${1:-} in
		''|*[!A-Za-z0-9_]*) die "not a module name: [$1]" ;;
	esac
}

# ── The region, parsed against a closed list ─────────────────────────────────
# Everything the bundler accepts is listed here. An unrecognised statement is a
# hard error: it would otherwise be dropped from the artifact without a trace.
_app_mods=''
while IFS= read -r _line || test -n "$_line"
do
	_line=${_line#"${_line%%[![:space:]]*}"}
	_line=${_line%"${_line##*[![:space:]]}"}
	case $_line in
		''|'#'*) continue ;;
	esac

	# Assignment: an identifier, '=', anything. Dropped — loading state.
	case $_line in
		*=*)
			_name=${_line%%=*}
			case $_name in
				''|*[!A-Za-z0-9_]*|[0-9]*) : ;;
				*) continue ;;
			esac
			;;
	esac

	# Shell control flow used only to guard the loading block (`if -z loaded`).
	case $_line in
		if|if\ *|then|else|elif|elif\ *|fi) continue ;;
	esac

	# tuish_need NAME...
	case $_line in
		tuish_need|tuish_need[[:space:]]*)
			_rest=${_line#tuish_need}
			for _m in $(printf '%s\n' "$_rest")
			do
				_valid_mod "$_m"
				_app_mods="$_app_mods $_m"
			done
			continue ;;
	esac

	# . "$_tuish_src_dir/NAME.sh"
	if test "${_line%"${_line#?}"}" = '.'
	then
		_rest=${_line#.}
		_rest=${_rest#"${_rest%%[![:space:]]*}"}
		case $_rest in
			\"*\"|\'*\') _rest=${_rest#?}; _rest=${_rest%?} ;;
		esac
		case $_rest in
			'$_tuish_src_dir/'*.sh)   _m=${_rest#'$_tuish_src_dir/'} ;;
			'${_tuish_src_dir}/'*.sh) _m=${_rest#'${_tuish_src_dir}/'} ;;
			*) die "$APP: unsupported source line in the bundle region: $_line" ;;
		esac
		_m=${_m%.sh}
		_valid_mod "$_m"
		_app_mods="$_app_mods $_m"
		continue
	fi

	die "$APP: unsupported statement in the bundle region: $_line"
done < "$TMP/region"

# ── The body must not defeat the bundle ──────────────────────────────────────
# A `tuish_need` in the body is a load the app performs later; include it in the
# closure. A dynamic source or any `_tuish_src_dir` use in the body cannot be
# resolved at build time, so it fails here rather than at run time on a machine
# that never had a src/ tree.
while IFS= read -r _line || test -n "$_line"
do
	_l=${_line#"${_line%%[![:space:]]*}"}
	case $_l in
		'#'*) continue ;;
		*_tuish_src_dir*) die "$APP: the body references _tuish_src_dir; dynamic loading cannot be bundled" ;;
		tuish_need|tuish_need[[:space:]]*)
			_rest=${_l#tuish_need}
			for _m in $(printf '%s\n' "$_rest")
			do
				_valid_mod "$_m"
				_app_mods="$_app_mods $_m"
			done ;;
	esac
done < "$TMP/body"

# ── Dependency closure ───────────────────────────────────────────────────────
# Each module declares its own deps with a top-level `tuish_need` line; walking
# those transitively gives the closure. Post-order emission puts every
# dependency before its dependents. compat is seeded first because it defines
# tuish_need itself and every module's prologue assumes it.
#
# A name is looked up in --mod-dir first, then --src. The first match wins; a
# later copy is reported once as shadowed and ignored. A name in neither
# directory is a hard error.
_done=''
_active=''
_order=''
_warned=''
_mod_file=''

_resolve_mod () {
	_mod_file=''
	_shadow=''
	if test -n "$MOD_DIR" && test -f "$MOD_DIR/$1.sh"
	then
		_mod_file="$MOD_DIR/$1.sh"
	fi
	if test -f "$SRC_DIR/$1.sh"
	then
		if test -z "$_mod_file"
		then
			_mod_file="$SRC_DIR/$1.sh"
		else
			_shadow="$SRC_DIR/$1.sh"
		fi
	fi
	if test -z "$_mod_file"
	then
		if test -n "$MOD_DIR"
		then die "module not found: $1 (searched: $MOD_DIR:$SRC_DIR)"
		else die "module not found: $1 (searched: $SRC_DIR)"
		fi
	fi
	if test -n "$_shadow"
	then
		case " $_warned " in
			*" $1 "*) : ;;
			*) _warned="$_warned $1"
			   printf '%s: warning: module %s shadowed: using %s, ignoring %s\n' \
				"$SELF" "$1" "$_mod_file" "$_shadow" >&2 ;;
		esac
	fi
}

_module_deps () {
	while IFS= read -r _dl
	do
		_dl=${_dl#tuish_need}
		_dl=${_dl#"${_dl%%[![:space:]]*}"}
		# `tuish_need ()` is the definition in compat.sh, not a call.
		case $_dl in '('*) continue ;; esac
		for _dd in $(printf '%s\n' "$_dl")
		do
			printf '%s\n' "$_dd"
		done
	done <<EOF
$(grep '^tuish_need[[:space:]]' "$1" || :)
EOF
}

_visit () {
	case " $_done " in *" $1 "*) return 0 ;; esac
	case " $_active " in *" $1 "*) die "dependency cycle through module: $1" ;; esac
	_resolve_mod "$1"
	_mfile=$_mod_file
	_active="$_active $1"
	for _dep in $(_module_deps "$_mfile")
	do
		_valid_mod "$_dep"
		_visit "$_dep"
	done
	_active=${_active% $1}
	_done="$_done $1"
	_order="$_order $1"
}

_visit compat
for _m in $(printf '%s\n' "$_app_mods")
do
	_visit "$_m"
done

# ── Emit ─────────────────────────────────────────────────────────────────────
_stamp=unknown
if command -v git >/dev/null 2>&1
then
	_repo=$(cd "$(dirname "$SRC_DIR")" && pwd)
	if git -C "$_repo" rev-parse --git-dir >/dev/null 2>&1
	then
		_stamp=$(git -C "$_repo" rev-parse HEAD 2>/dev/null || printf unknown)
		git -C "$_repo" diff --quiet HEAD -- 2>/dev/null || _stamp="$_stamp-dirty"
	fi
fi
_prov="# bundled by scripts/bundle.sh from $_stamp; modules:$_order"

# ── #@embed expansion ────────────────────────────────────────────────────────
# Emit SOURCE_FILE with its `#@embed REL` lines replaced by the named file's
# contents. REL is relative to BASE_DIR (the directory of the file the directive
# appears in). GUARD_LINE, when given, is the module's own load guard and is
# dropped. The directive must sit inside a quoted heredoc opened on the previous
# source line; the embedded file must not contain the heredoc delimiter; each
# embedded file may be used once per build.
_embedded=''

_ewe_find () {   # ROOT REL → _ewe_hit (empty when absent)
	_ewe_hit=''
	_ewe_hitdir=$(cd "$1/$(dirname "$2")" 2>/dev/null && pwd) || return 0
	test -r "$_ewe_hitdir/$(basename "$2")" || return 0
	_ewe_hit="$_ewe_hitdir/$(basename "$2")"
}

_emit_with_embeds () {   # SOURCE_FILE BASE_DIR [GUARD_LINE]
	_ewe_guard=${3-}
	# Fast path: most files embed nothing, so keep the plain copy.
	if ! grep -q '^#@embed' "$1"
	then
		if test -n "$_ewe_guard"
		then
			grep -v -x -F "$_ewe_guard" "$1"
		else
			cat "$1"
		fi
		return 0
	fi
	_ewe_prev=''
	while IFS= read -r _ewe_line || test -n "$_ewe_line"
	do
		if test -n "$_ewe_guard" && test "$_ewe_line" = "$_ewe_guard"
		then
			continue
		fi
		case $_ewe_line in
			'#@embed'[[:space:]]*)
				_ewe_rel=${_ewe_line#*@embed}
				_ewe_rel=${_ewe_rel#"${_ewe_rel%%[![:space:]]*}"}
				_ewe_rel=${_ewe_rel%"${_ewe_rel##*[![:space:]]}"}
				test -n "$_ewe_rel" || die "$1: empty #@embed directive"
				case $_ewe_rel in
					/*) die "$1: #@embed path must be relative: $_ewe_rel" ;;
					*[[:space:]]*) die "$1: #@embed path contains whitespace: $_ewe_rel" ;;
				esac
				_ewe_find "$2" "$_ewe_rel"; _ewe_file=$_ewe_hit
				_ewe_searched=$2
				if test -z "$_ewe_file" && test -n "${MOD_DIR:-}" && test "$MOD_DIR" != "$2"
				then
					_ewe_find "$MOD_DIR" "$_ewe_rel"; _ewe_file=$_ewe_hit
					_ewe_searched="$_ewe_searched:$MOD_DIR"
				fi
				test -n "$_ewe_file" || \
					die "$1: cannot read embedded file: $_ewe_rel (searched: $_ewe_searched)"
				_ewe_delim=$(printf '%s\n' "$_ewe_prev" \
					| sed -n "s/.*<<'\([A-Za-z_][A-Za-z0-9_]*\)'.*/\1/p")
				test -n "$_ewe_delim" || \
					die "$1: #@embed $_ewe_rel is not inside a quoted heredoc"
				if grep -qxF "$_ewe_delim" "$_ewe_file"
				then
					die "$_ewe_file contains a line reading exactly '$_ewe_delim' — it would truncate the heredoc"
				fi
				if printf '%s\n' "$_embedded" | grep -Fqx "$_ewe_file"
				then
					die "$_ewe_file is embedded more than once"
				fi
				_embedded="${_embedded}${_embedded:+
}$_ewe_file"
				cat "$_ewe_file"
				test -z "$(tail -c 1 "$_ewe_file")" || printf '\n'
				_ewe_prev=''
				continue ;;
		esac
		printf '%s\n' "$_ewe_line"
		_ewe_prev=$_ewe_line
	done < "$1"
}

{
	# Header verbatim; the provenance stamp goes on line 2, after the shebang.
	if head -n 1 "$TMP/header" | grep -q '^#!'
	then
		head -n 1 "$TMP/header"
		printf '%s\n' "$_prov"
		tail -n +2 "$TMP/header"
	else
		printf '%s\n' '#!/bin/sh'
		printf '%s\n' "$_prov"
		cat "$TMP/header"
	fi

	printf '\n# ── Bundled shmenu modules (generated; do not edit) ─────────────\n'
	# Modules must see manual mode: no module path to pull from, whatever the
	# host environment carries. The host's values are restored below.
	printf '%s\n' '_tuish_bundle_src_dir=${_tuish_src_dir-}'
	printf '%s\n' '_tuish_bundle_mod_path=${_tuish_mod_path-}'
	printf '%s\n' "_tuish_src_dir=''"
	printf '%s\n' "_tuish_mod_path=''"

	for _m in $(printf '%s\n' "$_order")
	do
		_resolve_mod "$_m"
		_guard="if test -n \"\${_tuish_${_m}_loaded:-}\"; then return 0; fi"
		_nguard=$(grep -c -x -F "$_guard" "$_mod_file" || :)
		test "$_nguard" -eq 1 || \
			die "$_mod_file: expected exactly one load guard '$_guard' (found $_nguard)"
		printf '\n# ── %s.sh ' "$_m"
		i=0
		while test $i -lt 40
		do printf '%s' '-'; i=$((i + 1)); done
		printf '\n'
		printf '%s\n' "if test -z \"\${_tuish_${_m}_loaded:-}\"; then"
		_emit_with_embeds "$_mod_file" "$(dirname "$_mod_file")" "$_guard"
		printf '%s\n' 'fi'
	done

	printf '%s\n' '' '_tuish_src_dir=$_tuish_bundle_src_dir'
	printf '%s\n' '_tuish_mod_path=$_tuish_bundle_mod_path'
	printf '%s\n' 'unset _tuish_bundle_src_dir _tuish_bundle_mod_path'

	printf '\n'
	_emit_with_embeds "$TMP/body" "$APP_DIR"
} > "$TMP/out" || die 'could not compose the bundle'

# ── The artifact's own guarantees ────────────────────────────────────────────
# Parse under the interpreter the artifact's shebang names. The app's shebang
# is kept on line 1; an unrecognized or unavailable interpreter falls back to
# sh, exactly as pack.sh does.
IFS= read -r _first < "$TMP/out" || _first=''
case $_first in
	'#!'*) _intr=${_first##* } ;;
	*)     _intr=sh ;;
esac
case $_intr in
	*/sh|*/bash|*/dash|*/ksh|*/mksh|*/zsh|*/ash) _intr=${_intr##*/} ;;
esac
case $_intr in
	sh|bash|dash|ksh|mksh|zsh|ash) ;;
	*) _intr=sh ;;
esac
command -v "$_intr" >/dev/null 2>&1 || _intr=sh
LC_ALL=C "$_intr" -n "$TMP/out" || die "the assembled script does not parse under $_intr"
if grep -q '^#@bundle' "$TMP/out"
then
	die 'a bundle marker survived into the artifact'
fi
if grep -q '^#@embed' "$TMP/out"
then
	die 'an #@embed directive survived into the artifact'
fi

if test "$LIST_EMBEDS" -eq 1
then
	test -z "$_embedded" || printf '%s\n' "$_embedded"
else
	cat "$TMP/out"
fi
