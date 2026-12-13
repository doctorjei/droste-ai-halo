# SPDX-FileCopyrightText: 2026 Jei Blanchard <jjb@eng.ufl.edu>
#
# SPDX-License-Identifier: ISC

# Load guard: skip re-definition if already sourced (see compat.sh).
if test -n "${_tuish_palette_loaded:-}"; then return 0; fi
_tuish_palette_loaded=1

# src/palette.sh — a small, general, re-themable color surface.
#
# A thin, dependency-free, dash-clean layer over plain SGR. Roles are semantic names for a
# style; a style is composed from independent axes:
#
#   colors      0-7 basic, 8-15 bright, 16-255 indexed, R:G:B truecolor, or `default`
#   attributes  bold dim italic underline blink reverse strikethrough
#   reset       always emitted first (absolute styles; nothing inherits)
#
# Roles are *general*, chosen from ordinary TUI needs, with sensible defaults. They can be
# re-themed with `palette_set`, and modules add their own element roles with
# `palette_define` (first definition wins). (See docs/palette.md.)
#
# On/off is flag-based (deterministic), not tty/env-based:
# - PALETTE_ANSI env: read once at source time: unset or "1" = on, "0"/"false"/"off" = off
# - palette_on / palette_off : runtime override
# - NO_COLOR is *not* honored to keep default output byte-identical; it must be wired to use it:
#     `test -n "${NO_COLOR:-}" && palette_off`
#
# API:
#   palette_define ROLE SPEC -> register a default (first definition wins)
#   palette_set ROLE SPEC    -> override a role's style (or set a raw SGR string)
#   palette_code SPEC        -> print the style (ESC[...m), or nothing when off
#   palette_wrap SPEC TEXT   -> print TEXT in the style + reset; TEXT verbatim when off
#   palette_reset            -> print the reset sequence (ESC[0m), or nothing when off
#   palette_roles            -> print "role<TAB>spec" for every known role
#
# SPEC is a role name, optionally followed by modifiers:
#
#   "error"                  the role as defined
#   "error bold"             role + an added attribute (attributes accumulate)
#   "path fg=12 italic"      role + a replaced foreground + an added attribute
#   "text bg=236"            a background color (0-7, 8-15, 16-255, R:G:B, default)
#
# A role definition is a composition of the same modifiers, and may reference another role
# with `@name`, resolved at paint time (so an override of the referenced role applies, no
# matter which was loaded first). References expand at most eight times per style, which
# also terminates reference cycles.
#
# A raw SGR string (e.g. "1;91") is accepted by palette_set as an escape hatch for any
# style the grammar cannot express. It is emitted verbatim; modifiers appended to it are
# ignored.
#
# The literal ESC byte carries no backslash or '%', so palette_code output can be passed
# directly to any output primitive.

# ─── on/off state ──────────────────────────────────────────────────
_palette_on=1
case "${PALETTE_ANSI:-}" in
	0|false|no|off) _palette_on=0;;
esac

palette_on  () { _palette_on=1; }
palette_off () { _palette_on=0; }

# palette_enabled — rc 0 when color is on. For a backend that must know whether
# emitting escapes at all is acceptable (the prompt's readline backend).
palette_enabled () { test "$_palette_on" -eq 1; }

# The literal ESC byte. Computed once; the emit helpers gate on _palette_on.
_palette_esc="$(printf '\033')"

# ─── registry ─────────────────────────────────────────────────────
# Role names are space-delimited and space-wrapped. Dash cannot enumerate
# dynamic variables, so palette_roles and the namespace test read these lists.
_palette_names=' '
_palette_def_names=' '

# palette_define ROLE SPEC — register a role default. First definition wins;
# a later definition (another module) cannot steal the name. A client override
# (palette_set) is a separate layer and always wins at paint time.
palette_define ()
{
	case "$1" in ''|*[!a-zA-Z0-9_]*) return 1;; esac
	case "$_palette_def_names" in *" $1 "*) return 0;; esac
	eval "_palette_def_$1=\$2"
	_palette_def_names="${_palette_def_names}$1 "
	case "$_palette_names" in *" $1 "*) ;; *) _palette_names="${_palette_names}$1 ";; esac
	return 0
}

# palette_set ROLE SPEC — override a role's style (or a raw SGR string).
palette_set ()
{
	case "$1" in ''|*[!a-zA-Z0-9_]*) return 1;; esac
	eval "_palette_ov_$1=\$2"
	case "$_palette_names" in *" $1 "*) ;; *) _palette_names="${_palette_names}$1 ";; esac
	return 0
}

# _palette_known ROLE — rc 0 when the name is a definition or an override.
_palette_known ()
{
	case "$_palette_names" in *" $1 "*) return 0;; esac
	return 1
}

# _palette_effective ROLE -> _palette_spec (override beats definition).
_palette_effective ()
{
	eval "_palette_spec=\"\${_palette_ov_$1:-}\""
	if test -z "$_palette_spec"
	then eval "_palette_spec=\"\${_palette_def_$1:-}\""
	fi
	return 0
}

# palette_roles — print "role<TAB>spec" for every known role, registry order.
palette_roles ()
{
	# Role names are identifiers today, but the split must not glob against
	# the caller's working directory now that compat.sh restores host globbing.
	_tuish_guard_enter
	for _palette_r in $_palette_names
	do
		_palette_effective "$_palette_r"
		printf '%s\t%s\n' "$_palette_r" "$_palette_spec"
	done
	_tuish_guard_leave
	return 0
}

# ─── style accumulator ────────────────────────────────────────────
# One composition at a time; _palette_parse fills these from the role's
# definition and then from the caller's modifiers.
_palette_a_reset ()
{
	_palette_a_bold=''      _palette_a_dim=''       _palette_a_italic=''
	_palette_a_underline='' _palette_a_blink=''     _palette_a_reverse=''
	_palette_a_strike=''    _palette_a_fg=''        _palette_a_bg=''
	return 0
}

# _palette_parse SPEC — fold SPEC's tokens into the accumulator. References are
# expanded in place by splicing the referenced style ahead of the remaining
# tokens; at most eight expansions, so cycles terminate.
_palette_parse ()
{
	_palette_p_work=$1
	_palette_p_exp=0
	while test -n "$_palette_p_work"
	do
		# Trim leading spaces; an all-space tail ends the walk.
		_palette_p_work=${_palette_p_work#"${_palette_p_work%%[! ]*}"}
		test -n "$_palette_p_work" || break

		case "$_palette_p_work" in
			*' '*)
				_palette_p_tok=${_palette_p_work%% *}
				_palette_p_rest=${_palette_p_work#* } ;;
			*)
				_palette_p_tok=$_palette_p_work
				_palette_p_rest='' ;;
		esac

		case "$_palette_p_tok" in
			bold)          _palette_a_bold=1;;
			dim)           _palette_a_dim=1;;
			italic)        _palette_a_italic=1;;
			underline)     _palette_a_underline=1;;
			blink)         _palette_a_blink=1;;
			reverse)       _palette_a_reverse=1;;
			strikethrough) _palette_a_strike=1;;
			fg=*)
				_palette_fg_param "${_palette_p_tok#fg=}"
				if test -n "$_palette_cp"; then _palette_a_fg=${_palette_p_tok#fg=}; fi;;
			bg=*)
				_palette_bg_param "${_palette_p_tok#bg=}"
				if test -n "$_palette_cp"; then _palette_a_bg=${_palette_p_tok#bg=}; fi;;
			@*)
				_palette_p_ref=${_palette_p_tok#@}
				case "$_palette_p_ref" in
					''|*[!a-zA-Z0-9_]*) ;;
					*)
						if test "$_palette_p_exp" -lt 8
						then
							_palette_p_exp=$((_palette_p_exp + 1))
							_palette_effective "$_palette_p_ref"
							# A raw SGR reference cannot compose; skip it.
							case "$_palette_spec" in
								''|[0-9]*) ;;
								*) _palette_p_rest="$_palette_spec $_palette_p_rest" ;;
							esac
						fi
						;;
				esac;;
			*) ;;
		esac
		_palette_p_work=$_palette_p_rest
	done
	return 0
}

# _palette_fg_param VALUE -> _palette_cp (fg SGR parameter, '' when invalid)
_palette_fg_param ()
{
	_palette_cp=''
	case "$1" in
		'') return 0;;
		default) _palette_cp=39; return 0;;
		*:*:*)
			_palette_c_r=${1%%:*}
			_palette_c_rest=${1#*:}
			_palette_c_g=${_palette_c_rest%%:*}
			_palette_c_b=${_palette_c_rest#*:}
			case "$_palette_c_r$_palette_c_g$_palette_c_b" in
				''|*[!0-9]*) return 0;;
			esac
			_palette_cp="38;2;$_palette_c_r;$_palette_c_g;$_palette_c_b"
			return 0;;
		*[!0-9]*) return 0;;
	esac
	if test "$1" -lt 8
	then _palette_cp="3$1"
	elif test "$1" -lt 16
	then _palette_cp="9$(( $1 - 8 ))"
	else _palette_cp="38;5;$1"
	fi
	return 0
}

# _palette_bg_param VALUE -> _palette_cp (bg SGR parameter, '' when invalid)
_palette_bg_param ()
{
	_palette_cp=''
	case "$1" in
		'') return 0;;
		default) _palette_cp=49; return 0;;
		*:*:*)
			_palette_c_r=${1%%:*}
			_palette_c_rest=${1#*:}
			_palette_c_g=${_palette_c_rest%%:*}
			_palette_c_b=${_palette_c_rest#*:}
			case "$_palette_c_r$_palette_c_g$_palette_c_b" in
				''|*[!0-9]*) return 0;;
			esac
			_palette_cp="48;2;$_palette_c_r;$_palette_c_g;$_palette_c_b"
			return 0;;
		*[!0-9]*) return 0;;
	esac
	if test "$1" -lt 8
	then _palette_cp="4$1"
	elif test "$1" -lt 16
	then _palette_cp="10$(( $1 - 8 ))"
	else _palette_cp="48;5;$1"
	fi
	return 0
}

# _palette_emit — build the absolute SGR sequence from the accumulator.
_palette_emit ()
{
	_palette_e='0'
	if test -n "$_palette_a_bold";      then _palette_e="$_palette_e;1"; fi
	if test -n "$_palette_a_dim";       then _palette_e="$_palette_e;2"; fi
	if test -n "$_palette_a_italic";    then _palette_e="$_palette_e;3"; fi
	if test -n "$_palette_a_underline"; then _palette_e="$_palette_e;4"; fi
	if test -n "$_palette_a_blink";     then _palette_e="$_palette_e;5"; fi
	if test -n "$_palette_a_reverse";   then _palette_e="$_palette_e;7"; fi
	if test -n "$_palette_a_strike";    then _palette_e="$_palette_e;9"; fi
	if test -n "$_palette_a_fg"
	then
		_palette_fg_param "$_palette_a_fg"
		if test -n "$_palette_cp"; then _palette_e="$_palette_e;$_palette_cp"; fi
	fi
	if test -n "$_palette_a_bg"
	then
		_palette_bg_param "$_palette_a_bg"
		if test -n "$_palette_cp"; then _palette_e="$_palette_e;$_palette_cp"; fi
	fi
	_palette_out="${_palette_esc}[${_palette_e}m"
	return 0
}

# _palette_code_for SPEC -> _palette_out ('' when off or the role is unknown).
_palette_code_for ()
{
	_palette_out=''
	test "$_palette_on" -eq 1 || return 0
	test -n "$1" || return 0

	case "$1" in
		*' '*)
			_palette_p_role=${1%% *}
			_palette_p_mods=${1#* } ;;
		*)
			_palette_p_role=$1
			_palette_p_mods='' ;;
	esac
	case "$_palette_p_role" in
		''|*[!a-zA-Z0-9_]*) return 0;;
	esac
	_palette_known "$_palette_p_role" || return 0

	_palette_effective "$_palette_p_role"
	_palette_p_spec=$_palette_spec

	# Raw SGR: verbatim; appended modifiers cannot compose and are ignored.
	case "$_palette_p_spec" in
		[0-9]*)
			_palette_out="${_palette_esc}[${_palette_p_spec}m"
			return 0;;
	esac

	_palette_a_reset
	if test -n "$_palette_p_spec"; then _palette_parse "$_palette_p_spec"; fi
	if test -n "$_palette_p_mods"; then _palette_parse "$_palette_p_mods"; fi
	_palette_emit
	return 0
}

# ─── emit helpers ──────────────────────────────────────────────────
palette_code ()
{
	_palette_code_for "$1"
	if test -n "$_palette_out"; then printf '%s' "$_palette_out"; fi
	return 0
}

palette_reset ()
{
	test "$_palette_on" -eq 1 || return 0
	printf '%s' "${_palette_esc}[0m"
}

palette_wrap ()
{
	_palette_code_for "$1"
	if test -n "$_palette_out"
	then
		printf '%s%s' "$_palette_out" "$2"
		palette_reset
	else
		printf '%s' "$2"
	fi
	return 0
}

# ─── generic roles ─────────────────────────────────────────────────
# The general vocabulary. Modules add element roles of their own with
# palette_define; a client re-themes either layer with palette_set.
palette_define error      'bold fg=1'         # bold red — failure / danger
palette_define warning    'bold fg=3'         # bold yellow — caution
palette_define success    'bold fg=2'         # bold green — success / affirmative
palette_define info       'fg=6'              # cyan — neutral info / chrome
palette_define accent     'fg=5'              # magenta — keyword / emphasis
palette_define path       'fg=4'              # blue — a path / file / link
palette_define value      'bold fg=6'         # bold cyan — a value / answer / input
palette_define text       'fg=default'        # default foreground
palette_define note       'italic'            # italic — explainers / follow-on notes
palette_define muted      'dim'               # dim / de-emphasized
palette_define strong     'bold'              # bold
palette_define label      'fg=15'             # bright white — a field label
palette_define heading    'bold underline'    # bold underline
palette_define subtitle   'underline'         # underline
palette_define title      'bold fg=4'         # bold blue
