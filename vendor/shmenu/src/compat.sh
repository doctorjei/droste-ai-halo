# SPDX-FileCopyrightText: 2026 Alexandre Gomes Gaigalas <alganet@gmail.com>
#
# SPDX-License-Identifier: ISC

# Load guard: skip re-initialization if already sourced.
if test -n "${_tuish_compat_loaded:-}"; then return 0; fi
_tuish_compat_loaded=1

# src/compat.sh - Shell compatibility layer
# Source first, before any other module.  Do not execute directly.
#
# Provides:
#   Shell options    - set -euf, zsh POSIX compat unsetopt
#   _tuish_printf   - 1 if printf is usable for output, 0 for mksh (use echo -ne)
#   _tuish_out()    - output primitive (printf or echo -ne depending on shell)
#   alias local      - ksh93 compatibility (local → typeset)
#   tuish_need       - setup-time module loader
#   tuish_fnfix      - make `local` scope in POSIX functions on ksh93
#   _tuish_*         - one-time capability probes

# ─── Shell options ───────────────────────────────────────────────

set -euf
unsetopt NO_POSIX_TRAPS FLOW_CONTROL GLOB NO_MATCH NO_SH_WORD_SPLIT NO_PROMPT_SUBST 2>/dev/null || :

# ─── Locale ──────────────────────────────────────────────────────
# Force byte-oriented locale for consistent string operations across
# all shells.

_tuish_orig_lang="${LANG:-}"
_tuish_orig_lc_all="${LC_ALL:-}"
_tuish_orig_lc_ctype="${LC_CTYPE:-}"
LC_ALL=C; export LC_ALL
LC_CTYPE=C; export LC_CTYPE

# ─── Shell detection ──────────────────────────────────────────────

_tuish_printf=1

_tuish_out ()
{
	printf "${1:-}"
}

if test -n "${KSH_VERSION:-}"
then
	if test -z "${KSH_VERSION##*Version AJM*}"
	then
		alias local=typeset
	fi
	if test -z "${KSH_VERSION##*MIRBSD*}"
	then
		_tuish_printf=0
		_tuish_out ()
		{
			echo -ne "${1:-}"
		}
	fi
fi

# ─── Module loading ──────────────────────────────────────────────
# tuish_need MODULE... — ensure each named module is loaded, in the order
# given. Setup-time dependency import, not lazy loading: a module calls it at
# the top, after its own load guard, to pull what its functions need.
#
# The check is guard-first. If the module is already loaded (manually, by an
# earlier pull, or by the caller), tuish_need does nothing. Only a missing
# module is sourced, from the first match on the module path.
#
# The module path is $_tuish_src_dir (the app's own module directory) followed
# by the colon-separated directories in $_tuish_mod_path (the toolkit, when the
# app lives in another tree). The first directory holding MODULE.sh wins; a
# later copy of the same name is reported as shadowed and ignored.
#
# BOTH variables unset means MANUAL MODE: the caller owns the source order and
# has already loaded what it needs, exactly as before auto-sourcing. tuish_need
# then skips missing modules rather than inventing a fatal error for scripts
# that never opted into the handshake. With either variable set, auto-pull is
# requested and a name found nowhere is loud.
#
#   _tuish_src_dir="${_dir}/src"
#   . "$_tuish_src_dir/compat.sh"
#   tuish_need str box           # pulls ord for str; box is already there
#
# An app in its own tree sources compat from the toolkit, then points
# _tuish_src_dir at its own modules and _tuish_mod_path at the toolkit:
#
#   _tuish_src_dir="$TUISH_SRC"
#   . "$_tuish_src_dir/compat.sh"
#   _tuish_src_dir="$HERE/installer"
#   _tuish_mod_path="$TUISH_SRC"
#   tuish_need ui form           # ui from installer, form from the toolkit
#
# A module sets its guard before pulling its own dependencies, so a dependency
# cycle cannot recurse. MODULE is a file stem ([A-Za-z0-9_]); compat.sh is never
# pulled this way — it defines this helper and must be sourced first.
tuish_need ()
{
	_tuish_need_ifs=$IFS
	while test $# -gt 0
	do
		case "$1" in
			''|*[!a-zA-Z0-9_]*)
				IFS=$_tuish_need_ifs
				printf 'tuish: invalid module name: %s\n' "$1" >&2
				return 1 ;;
		esac
		# The name was validated above; this is one identifier.
		if eval "test -n \"\${_tuish_$1_loaded:-}\""
		then
			shift
			continue
		fi
		# Manual mode: no directory to pull from. The caller's order is the
		# contract; a deps line is advisory, not an error.
		if test -z "${_tuish_src_dir:-}" && test -z "${_tuish_mod_path:-}"
		then
			shift
			continue
		fi
		_tuish_need_hit=''
		_tuish_need_shadow=''
		_tuish_need_roots="${_tuish_src_dir:-}:${_tuish_mod_path:-}"
		IFS=:
		for _tuish_need_root in $_tuish_need_roots
		do
			test -n "$_tuish_need_root" || continue
			test -f "$_tuish_need_root/$1.sh" || continue
			if test -z "$_tuish_need_hit"
			then
				_tuish_need_hit="$_tuish_need_root/$1.sh"
			elif test -z "$_tuish_need_shadow"
			then
				_tuish_need_shadow="$_tuish_need_root/$1.sh"
			fi
		done
		IFS=$_tuish_need_ifs
		if test -z "$_tuish_need_hit"
		then
			printf 'tuish: module not found: %s (searched: %s)\n' \
				"$1" "${_tuish_src_dir:-}:${_tuish_mod_path:-}" >&2
			return 1
		fi
		if test -n "$_tuish_need_shadow"
		then
			printf 'tuish: module %s shadowed: using %s, ignoring %s\n' \
				"$1" "$_tuish_need_hit" "$_tuish_need_shadow" >&2
		fi
		. "$_tuish_need_hit"
		shift
	done
	IFS=$_tuish_need_ifs
	return 0
}

# ─── Making `local` mean local ───────────────────────────────────
# On ksh93 the alias above is a lie, and it is the expensive kind.
#
# `typeset` creates a local variable in a KSH-STYLE function — `function f { ... }` — and
# NOT in a POSIX one — `f () { ... }`. Every function in this toolkit is POSIX-style. So on
# ksh93 every `local` in tuish declares a GLOBAL, and a framework helper's scratch variable
# silently overwrites any caller variable that happens to share its name.
#
# The cure is to make the functions ksh-style after the fact: dump each one with
# `typeset -f`, and re-define it with the `function` keyword. Same body, real locals.
#
# Detection is by FEATURE, not by shell name: define a POSIX function whose only act is to
# declare a local, and see whether it escapes. Shells where `local` works answer '' and skip
# the whole thing; only a shell that actually leaks pays for the fix.
#
# Ported from the same trick in Coral (core/footer.sh).

# What must stay POSIX. Space-delimited, and every entry earns its place.
#
# THE REFLECTIVE FUNCTIONS. This is the reason the conversion cannot simply be applied to
# everything. ksh-style functions are STATICALLY scoped: a caller's local is INVISIBLE to a
# function it calls. But tuish's whole no-fork idiom is to pass a variable NAME and have the
# callee dereference it (docs/str.md) — `tuish_str_width _t` — precisely so nobody has to
# fork a subshell to get an answer back. Convert the callee and it can no longer see the `_t`
# it was handed.
#
# Left POSIX, they run in the CALLER's scope and can still read the name they are given —
# even when the caller is a converted ksh function. That asymmetry is what makes the whole
# scheme work, and it is why the skip list is a design decision, not a wart.
#
# The rule is "dereferences a variable NAME", not "is public": it reaches THROUGH the public
# entry points to the private helpers they hand the name on to. _tuish_byte_val and
# _tuish_char_byte_off are here for that reason — a converted _tuish_char_byte_off takes
# tuish_str_left/right/char's whole non-ASCII path down with it, on the one shell this file
# exists to serve. Adding a name-taking helper means adding it here.
#
# ONE LINE, deliberately: the lookup is `case $skip in *" $name "*)`, so every entry has to
# be space-delimited on BOTH sides. Wrap this onto a second line and the last name on each
# line is followed by a newline instead of a space, and silently stops being skipped.
_tuish_fnfix_skip=' _tuish_fnfix _tuish_byte_val _tuish_char_byte_off tuish_str_char tuish_str_left tuish_str_len tuish_str_pad tuish_str_right tuish_str_width tuish_str_window '

# Does `local` leak out of a POSIX function in this shell?
_tuish_fnfix_leaks ()
{
	_tuish_fnfix_probe=''
	eval '_tuish_fnfix_p () { local _tuish_fnfix_probe=leaked; }' 2>/dev/null || return 1
	_tuish_fnfix_p 2>/dev/null || :
	unset -f _tuish_fnfix_p 2>/dev/null || :
	# The probe answers by SURVIVING the function that set it, so it cannot be a local —
	# but it must not outlive the question either.
	case "$_tuish_fnfix_probe" in
		leaked) unset _tuish_fnfix_probe 2>/dev/null || :; return 0 ;;
	esac
	unset _tuish_fnfix_probe 2>/dev/null || :
	return 1
}

# Re-declare every framework function as ksh-style, so `local` scopes. Call it once, AFTER
# all modules are sourced — tuish_fnfix (below) is the entry point that does.
#
# ONE FORK, not one per function. The obvious shape is a loop over `typeset +f` calling
# `$(typeset -f "$name")` for each, and that is a command substitution — a subshell, a FORK,
# ~215 of them at every ksh startup. This toolkit spent a commit (07bdc67) removing two forks
# from init; paying back two hundred for a scoping fix is not a trade worth making, and on a
# fork-constrained runtime (the browser) it is not a trade that is available.
#
# `typeset -f` with NO argument dumps every body at once. One substitution, then split it
# in-shell.
_tuish_fnfix ()
{
	_tuish_fnfix_all="$(typeset -f 2>/dev/null)" || return 0
	test -n "$_tuish_fnfix_all" || return 0

	_tuish_fnfix_n=''
	_tuish_fnfix_b=''
	_tuish_fnfix_line=''

	# Split by DEFINITION START only, and accumulate everything up to the next one.
	#
	# Do NOT try to find where a definition ENDS: ksh prints a multi-line function as
	# `name()` / `{` / body / `}` but collapses a one-liner (palette_on, palette_off) onto
	# a single `name() { ...; }` line. A parser that looks for a closing `}` at column 0
	# silently drops every one-liner — which is exactly the bug this replaced. A definition
	# runs until the next definition starts; that is true of both forms.
	#
	# A start line is an identifier at column 0 followed by `()`. Body lines in the dump are
	# indented, and `{` / `}` do not match the pattern, so they cannot be mistaken for one.
	_tuish_fnfix_ifs="$IFS"
	IFS='
'
	for _tuish_fnfix_line in $_tuish_fnfix_all
	do
		case "$_tuish_fnfix_line" in
			[A-Za-z_]*"()"*)
				test -n "$_tuish_fnfix_n" && _tuish_fnfix_emit
				# The parens MUST be quoted. Unquoted, `${n%%(*}` reads to ksh as a
				# pattern group opening with `(`, which swallows the `}` and takes the
				# whole FILE down with a syntax error — on the one shell this code
				# exists to serve.
				_tuish_fnfix_n="${_tuish_fnfix_line%%"()"*}"
				_tuish_fnfix_b="$_tuish_fnfix_line"
				continue ;;
		esac
		test -n "$_tuish_fnfix_n" || continue
		_tuish_fnfix_b="${_tuish_fnfix_b}
${_tuish_fnfix_line}"
	done
	test -n "$_tuish_fnfix_n" && _tuish_fnfix_emit
	IFS="$_tuish_fnfix_ifs"

	unset _tuish_fnfix_all _tuish_fnfix_n _tuish_fnfix_b _tuish_fnfix_line \
	      _tuish_fnfix_ifs 2>/dev/null || :
	return 0
}

# Re-declare the collected function _tuish_fnfix_n / _tuish_fnfix_b as ksh-style.
_tuish_fnfix_emit ()
{
	# Framework functions ONLY. We do not rewrite an app's functions behind its back: the
	# bug being fixed is a FRAMEWORK local overwriting an APP global, so fixing the
	# framework's side removes the collision whichever way the names fall. It is also
	# plainly rude to reach into an app.
	case "$_tuish_fnfix_n" in
		tuish_*|_tuish_*|_th_*) ;;
		*) return 0 ;;
	esac
	case "$_tuish_fnfix_skip" in
		*" $_tuish_fnfix_n "*) return 0 ;;
	esac

	# _tuish_fnfix_b holds the WHOLE definition as ksh printed it, header included. Strip
	# through the first `{` to get the body (plus its own closing `}`), and re-attach a
	# `function` header. Works for both of ksh's layouts, because both put the body after
	# the first brace.
	#
	# The trailing `;{ :; }` is not decoration: this file still has to PARSE on every shell,
	# and the parser counts braces inside the double-quoted eval string. Without a balancing
	# pair the `{` opened here is never closed as far as the parser is concerned, and
	# compat.sh dies with "`}' unexpected" — taking the alias above down with it, on every
	# shell. (Coral's footer.sh does the same for the same reason.)
	eval "function $_tuish_fnfix_n { ${_tuish_fnfix_b#*\{};{ :; }" 2>/dev/null || :
	return 0
}

# Public: call once, after every module (and your own functions) are defined. A no-op on
# every shell whose `local` already works, and safe to call more than once.
_tuish_fnfix_done=0
tuish_fnfix ()
{
	test "$_tuish_fnfix_done" -eq 1 && return 0
	_tuish_fnfix_done=1
	_tuish_fnfix_leaks || return 0
	_tuish_fnfix
	return 0
}

# Feature probes for different shells; used for graceful degradation (line editing,
# fast/slow string paths, etc.)
_tuish_probe ()
{
# Probe each feature ONCE at source time and cache as a `_tuish_*` flag for downstream; avoids
# later branches for specific shells / environments. Covers:
#
#   _tuish_readline                         bash `read -e` + readline `bind` (line editing)
#   _tuish_local                            `local` scopes inside a POSIX function
#   _tuish_pipefail                         `set -o pipefail`
#   _tuish_substr/_tuish_subst              `${var:off:len}` / `${var//pat/repl}`
#   _tuish_test/_tuish_arith                `[[ ]]` / `(( ))`
#
# The probe must *verify* behavior, not merely that the syntax parses; e.g., zsh accepts `read -n`
# (for which it is a completion flag there that reads nothing), and absent `local` fails the same
# way as a leaking one does. Each test ends in `[ … ]` to check its actual result.

	if ( set +eu; eval "$2" ) 2>/dev/null
	then
		eval "$1=1"
	else
		eval "$1=0"
	fi
}

# readline (bash's `read -e` + `bind`): the interactive line-editing backend.
# Recognition is not enough — a bash built without readline rejects -e, and
# `bind` exists only where readline does. The pipe feeds one line and the
# comparison verifies it was read, so this cannot pass on a shell that merely
# parses the flags (zsh's read -n lesson).
_tuish_probe _tuish_readline '
	test -n "${BASH_VERSION:-}" &&
	command -v bind >/dev/null 2>&1 &&
	printf "x\n" | { read -e -r _tuish_probe_v; [ "$_tuish_probe_v" = x ]; }
'

# Whether `local` scopes correctly inside a POSIX function. False when it leaks or is absent.
_tuish_probe _tuish_local '
	_tuish_probe_v=out
	_tuish_probe_f () { local _tuish_probe_v=in; }
	_tuish_probe_f && [ "$_tuish_probe_v" = out ]
'

# Shell-syntax flags (fast/slow selection).
_tuish_probe _tuish_pipefail 'set -o pipefail'
_tuish_probe _tuish_substr '_tuish_probe_v=abcdef; [ "${_tuish_probe_v:1:3}" = bcd ]'
_tuish_probe _tuish_subst '_tuish_probe_v=aaa; [ "${_tuish_probe_v//a/b}" = bbb ]'
_tuish_probe _tuish_test '[[ x = x ]]'
_tuish_probe _tuish_arith '
	_tuish_probe_v=1
	(( _tuish_probe_v += 1 ))
	[ "$_tuish_probe_v" -eq 2 ]
'

# The harness is single-use; drop it so "no re-probing" is enforced by absence.
unset -f _tuish_probe
