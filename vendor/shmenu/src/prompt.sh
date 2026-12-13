# SPDX-FileCopyrightText: 2026 Jei Blanchard <jjb@eng.ufl.edu>
#
# SPDX-License-Identifier: ISC

# Load guard: skip re-definition if already sourced (see compat.sh).
if test -n "${_tuish_prompt_loaded:-}"; then return 0; fi
_tuish_prompt_loaded=1

# Dependencies (auto-sourced): palette (semantic roles).
tuish_need palette

# Element roles: one slot per painted piece, so a client can re-theme a bracket
# without touching separators, options, or the body. Defaults reference the
# generic roles; an override of the generic role moves these too, and a direct
# override of an element role wins.
palette_define prompt_text             '@text'
palette_define prompt_separator        '@text'
palette_define prompt_bracket          '@muted'
palette_define prompt_default_bracket  '@prompt_bracket'
palette_define prompt_option_bracket   '@prompt_bracket'
palette_define prompt_default          '@accent'
palette_define prompt_option           '@muted'
palette_define prompt_input            '@value'

# src/prompt.sh — prompt layer: choice, yes/no, and free-text input.
# Source after compat.sh.  Do not execute directly.
#
# Entry points:
#   tuish_prompt      primitive (choice cluster, full argument list)
#   tuish_ask_choice  looped choice convenience
#   tuish_ask_yn      looped yes/no convenience (sets TUISH_PROMPT_BOOL)
#   tuish_ask_ync     looped three-way prose convenience (y/n/case-by-case)
#   tuish_ask_text    free-text input (default shown in brackets, no loop)
#   tuish_ask_path    path text input (same contract; uses file completion in capable backend)
#
# tuish_prompt PROMPT OPTIONS [SUFFIX=': '] [DEFAULT_ENTRY=0] [LOOPED=1] [INVALID_MSG]
#   PROMPT        — question text. Bare; does not end in '?', ':', or other suffix punctuation.
#   OPTIONS       — option keys in display order. Two grammars:
#                     "ync"                    — one character per option;
#                                                renders the cluster [y/N/c]
#                     "y:es n:o c:ase-by-case" — KEY:LABEL tokens, whitespace
#                                                separated; renders the prose cluster
#                                                [y]es, [N]o, or [c]ase-by-case.
#                   Labels are display only: the answer is always the KEY. A labeled
#                   prompt accepts the key, the whole displayed word (yes), or the
#                   label alone (case), case-insensitively.
#   SUFFIX        — text after cluster (default ": "; yes/no prompts pass "? ").
#   DEFAULT_ENTRY — 0-based index into OPTIONS of the default (default 0; -1 = none)
#   LOOPED        — 1/true/yes/on (default) loop until valid; 0/false/no/off return after one read
#   INVALID_MSG   — printed to stderr on invalid input (default "Invalid choice"; empty = none)
#
# Indent is changed by setting  TUISH_PROMPT_INDENT (default two spaces; empty = none).
#
# Result (the distinct outcomes of a non-looping call):
#   TUISH_PROMPT_RESULT  = choice | quit | invalid | eof
#   TUISH_PROMPT_CHOICE  = chosen character (lowercase) for `choice` only.
#   TUISH_PROMPT_ANSWER  = the line as typed, before trimming, lowercasing or
#                          default substitution (for echoing a captured run).
#   rc                   = 0 for choice/quit; 1 for invalid/eof
#
# Piped-input transcript: with TUISH_PROMPT_ECHO on (1/true/yes/on), each line
# read by the LINE backend is echoed after the prompt, in the `value` role,
# followed by a newline. Stdin has no terminal echo, so without this a captured
# run shows the prompts but not the answers (and an invalid answer leaves no
# trace at all). Off by default: a terminal already echoes what the user types,
# and readline owns its own line.
#
# "quit" is matched *before* options; it wins if it overlaps an option. The quit value is settable
# via TUISH_PROMPT_QUIT (default "q quit"), a space-separated list of tokens (e.g., "q quit",
# "exit", …). Empty = disabled. Matched case-insensitively & shared by choice & text prompts.
#
# Rendering is as follows: "<INDENT><PROMPT> [<options>] {SUFFIX}". Examples, for INDENT="  ":
# 'tuish_prompt "Which option" "abc" ": " 1' => "  Which option [a/B/c]: "
# 'tuish_prompt "Proceed" "yn" "? " 0'       => "  Proceed [Y/n]? "
# 'tuish_prompt "Start:" "y:es n:o c:ase-by-case" "? " 0'
#                                            => "  Start: [Y]es, [n]o, or [c]ase-by-case? "
#
# The default option is capitalized and highlighted. If palette is off, this degrades to plain
# text. Input is a single line read (Enter-terminated). When LOOPED=0, invoke in a guard (not bare).

# The palette element roles this prompt paints with are as follows:
#   prompt_text            — prompt body and suffix
#   prompt_separator       — separators ("/", ", ", ", or ")
#   prompt_bracket         — the [ ] of a key-run cluster / a default value
#   prompt_default_bracket — the [ ] of the default option in a prose cluster
#   prompt_option_bracket  — the [ ] of a non-default option in a prose cluster
#   prompt_default         — default option (capitalized) and a default value
#   prompt_option          — non-default options
#   prompt_input           — what the user types (line echo / readline tail)
#
# They default to @text, @text, @muted, @prompt_bracket, @prompt_bracket,
# @accent, @muted, @value; re-theme them with palette_set, or re-theme the
# generic roles they reference.

# Settable options
TUISH_PROMPT_QUIT='q quit' # Quit tokens (space-separated, case-insensitive). Empty = none

TUISH_PROMPT_INDENT='  ' # Leading prompt indent; set to '' to remove it.

# Completion hint for completion-capable backend:
#   'path' — filename completion (TAB)
#   ''     — no completion
#
# NOTE: Pure line backend cannot complete; it ignores this & reads the line.
TUISH_PROMPT_COMPLETE=''

# Echo each answer into the output stream (piped/captured runs; see above).
# Only the line backend echoes: a terminal's readline already does.
TUISH_PROMPT_ECHO=''

# Backend selection (read at call time):
#   auto (default) — readline when the shell has it, stdin is a terminal, and
#                    escapes are acceptable (palette on); otherwise line
#   line           — the POSIX floor: one `read -r` line, no escape sequences
#   readline       — bash's `read -e`: arrows, history, TAB. Still needs the
#                    shell support and a terminal; it bypasses the palette gate
#                    (an app that forces it owns the escape contract)
TUISH_PROMPT_BACKEND='auto'

# Which backend the last call actually used: line or readline.
TUISH_PROMPT_BACKEND_USED=''

# _tuish_prompt_echo_answer — echo TUISH_PROMPT_ANSWER into a captured run.
# Called right after each read; a no-op unless TUISH_PROMPT_ECHO is on.
_tuish_prompt_echo_answer ()
{
	case "${TUISH_PROMPT_ECHO:-0}" in
		1|true|yes|on) ;;
		*) return 0;;
	esac
	if test -n "$TUISH_PROMPT_ANSWER"
	then
		palette_code prompt_input
		printf '%s' "$TUISH_PROMPT_ANSWER"
		palette_reset
		printf '\n'
	else
		palette_reset
		printf '\n'
	fi
	return 0
}

# _tuish_prompt_optkeys SPEC -> _tuish_prompt_keys
# Resolve an OPTIONS spec to its keys, in order, as one compact string. Handles
# both grammars ("ync" and "y:es n:o c:ase-by-case"); the form layer uses this
# to test item letters against the real keys rather than against the labels.
# Returns 1 on a malformed labeled token.
_tuish_prompt_optkeys ()
{
	case ${1:-} in
		*:*)
			_tuish_prompt_keys=''
			for _tuish_prompt_tok in $(printf '%s\n' "$1")
			do
				case $_tuish_prompt_tok in
					*:*) _tuish_prompt_key=${_tuish_prompt_tok%%:*} ;;
					*) _tuish_prompt_keys=''; return 1 ;;
				esac
				if test "${#_tuish_prompt_key}" -ne 1
				then
					_tuish_prompt_keys=''
					return 1
				fi
				_tuish_prompt_keys="$_tuish_prompt_keys$_tuish_prompt_key"
			done
			;;
		*) _tuish_prompt_keys=${1:-} ;;
	esac
	return 0
}

# ── backends ─────────────────────────────────────────────────────
# The call sites never choose; this does, per call (stdin can change).

# _tuish_prompt_backend — set _tuish_pb to line|readline.
# 'auto' requires all three: the shell has bash readline (the cached probe),
# stdin is a terminal (read -e only edits one, and bash prints -p prompts only
# then), and escapes are acceptable (palette on — the line backend is the
# zero-escape floor). An explicit 'readline' skips the palette test only: an
# app that forces the backend owns that contract. Either way, a missing shell
# feature or a non-terminal falls back to line.
_tuish_prompt_backend ()
{
	_tuish_pb=line
	case "${TUISH_PROMPT_BACKEND:-auto}" in
		line) return 0 ;;
	esac
	test "${_tuish_readline:-0}" -eq 1 || return 0
	test -t 0 || return 0
	case "${TUISH_PROMPT_BACKEND:-auto}" in
		readline) ;;
		*) palette_enabled || return 0 ;;
	esac
	_tuish_pb=readline
	return 0
}

# _tuish_prompt_render — print the painted prompt (no newline).
# Reads the caller's resolved fields: _tuish_prompt_text/_choices/_keys/
# _prose/_suffix/_defidx. Shared by both backends: the line backend prints it
# directly; the readline backend captures it and hands it to read.
_tuish_prompt_render ()
{
	printf '%s' "$TUISH_PROMPT_INDENT"
	palette_code prompt_text
	printf '%s ' "$_tuish_prompt_text"
	if test "$_tuish_prompt_prose" -eq 1
	then
		# Prose cluster: [y]es, [N]o, or [c]ase-by-case. Separators are
		# ", " and ", or " before the LAST option (whatever the count);
		# the default's letter is capitalised and both letter and label
		# wear the accent role.
		_tuish_prompt_i=0
		_tuish_prompt_nk=${#_tuish_prompt_keys}
		for _tuish_prompt_tok in $(printf '%s\n' "$_tuish_prompt_choices")
		do
			_tuish_prompt_key=${_tuish_prompt_tok%%:*}
			_tuish_prompt_lab=${_tuish_prompt_tok#*:}
			if test $_tuish_prompt_i -gt 0
			then
				palette_code prompt_separator
				if test $_tuish_prompt_i -eq $((_tuish_prompt_nk - 1))
				then printf ', or '
				else printf ', '
				fi
			fi
			if test $_tuish_prompt_i -eq $_tuish_prompt_defidx
			then palette_code prompt_default_bracket
			else palette_code prompt_option_bracket
			fi
			printf '['
			if test $_tuish_prompt_i -eq $_tuish_prompt_defidx
			then
				_tuish_prompt_u=$(printf '%s' "$_tuish_prompt_key" | tr 'a-z' 'A-Z')
				palette_code prompt_default
				printf '%s' "$_tuish_prompt_u"
			else
				palette_code prompt_option
				printf '%s' "$_tuish_prompt_key"
			fi
			if test $_tuish_prompt_i -eq $_tuish_prompt_defidx
			then palette_code prompt_default_bracket
			else palette_code prompt_option_bracket
			fi
			printf ']'
			if test $_tuish_prompt_i -eq $_tuish_prompt_defidx
			then palette_code prompt_default
			else palette_code prompt_option
			fi
			printf '%s' "$_tuish_prompt_lab"
			_tuish_prompt_i=$((_tuish_prompt_i + 1))
		done
	else
		palette_code prompt_bracket
		printf '['
		_tuish_prompt_rest=$_tuish_prompt_choices
		_tuish_prompt_i=0
		while test -n "$_tuish_prompt_rest"
		do
			_tuish_prompt_c=${_tuish_prompt_rest%"${_tuish_prompt_rest#?}"}
			_tuish_prompt_rest=${_tuish_prompt_rest#?}
			if test $_tuish_prompt_i -gt 0
			then
				palette_code prompt_separator
				printf '/'
			fi
			if test $_tuish_prompt_i -eq $_tuish_prompt_defidx
			then
				_tuish_prompt_u=$(printf '%s' "$_tuish_prompt_c" | tr 'a-z' 'A-Z')
				palette_code prompt_default
				printf '%s' "$_tuish_prompt_u"
			else
				palette_code prompt_option
				printf '%s' "$_tuish_prompt_c"
			fi
			_tuish_prompt_i=$((_tuish_prompt_i + 1))
		done
		palette_code prompt_bracket
		printf ']'
	fi
	palette_code prompt_text
	printf '%s' "$_tuish_prompt_suffix"
	palette_reset
	return 0
}

# _tuish_text_render — print the painted text prompt (no newline).
_tuish_text_render ()
{
	printf '%s' "$TUISH_PROMPT_INDENT"
	palette_code prompt_text
	printf '%s' "$_tuish_text_prompt"
	if test -n "$_tuish_text_def"
	then
		printf ' '
		palette_code prompt_bracket
		printf '['
		palette_code prompt_default
		printf '%s' "$_tuish_text_def"
		palette_code prompt_bracket
		printf ']'
	fi
	palette_code prompt_text
	printf ': '
	palette_reset
	return 0
}

# _tuish_prompt_fence PAINTED → TUISH_PROMPT_FENCED.
# readline counts the prompt it is GIVEN, so every non-printing SGR sequence
# must be fenced with \001..\002 or its escapes are counted as width; the
# first redraw (Ctrl-A, then type) then reprints the answer OVER the prompt.
# The painters emit only SGR (ESC[...m), so that is what is consumed.
_tuish_prompt_fence ()
{
	_tuish_pf_in=$1
	_tuish_pf_out=''
	_tuish_pf_esc=$(printf '\033')
	_tuish_pf_so=$(printf '\001')
	_tuish_pf_si=$(printf '\002')
	while :
	do
		case $_tuish_pf_in in
			*"${_tuish_pf_esc}["*)
				_tuish_pf_pre=${_tuish_pf_in%%"${_tuish_pf_esc}["*}
				_tuish_pf_rest=${_tuish_pf_in#*"${_tuish_pf_esc}["}
				case $_tuish_pf_rest in
					*m*) ;;
					*) _tuish_pf_out=$_tuish_pf_out$_tuish_pf_in; break ;;
				esac
				_tuish_pf_sgr=${_tuish_pf_rest%%m*}
				_tuish_pf_rest=${_tuish_pf_rest#*m}
				_tuish_pf_out="${_tuish_pf_out}${_tuish_pf_pre}${_tuish_pf_so}${_tuish_pf_esc}[${_tuish_pf_sgr}m${_tuish_pf_si}"
				_tuish_pf_in=$_tuish_pf_rest
				;;
			*) _tuish_pf_out=$_tuish_pf_out$_tuish_pf_in; break ;;
		esac
	done
	TUISH_PROMPT_FENCED=$_tuish_pf_out
	return 0
}

# _tuish_prompt_tab_set MACRO — TAB inserts MACRO at this prompt; empty =
# readline's filename completion. Readline is the only backend with a TAB; a
# shell without it is a no-op. `bind` in a non-interactive shell warns on
# stderr and still returns 0, and the binding does reach a later `read -e`
# (measured through a pty), so stderr is dropped and the status ignored.
_tuish_prompt_tab_set ()
{
	test "${_tuish_readline:-0}" -eq 1 || return 0
	if test -n "${1:-}"
	then
		bind "\"\\t\": \"$1\"" 2>/dev/null || :
	else
		bind '"\t": complete' 2>/dev/null || :
	fi
	return 0
}

tuish_prompt ()
{
	# ── params ───────────────────────────────────────────────────
	_tuish_prompt_text=$1
	_tuish_prompt_choices=$2
	_tuish_prompt_suffix=${3-': '}
	_tuish_prompt_defidx=${4:-0}
	_tuish_prompt_looped=${5:-1}
	# '-' not ':-': an explicitly empty message is the documented way to
	# re-prompt in silence (droste's transcript carries no invalid messages).
	_tuish_prompt_invalid=${6-'Invalid choice'}
	TUISH_PROMPT_ANSWER=''
	case "$_tuish_prompt_looped" in
		0|false|no|off|none) _tuish_prompt_looped=0;;
		*) _tuish_prompt_looped=1;;
	esac

	# ── option grammar ───────────────────────────────────────────
	# A colon means the labeled grammar; anything else is the legacy letter
	# run. Keys drive validation and the default; labels are display only.
	if ! _tuish_prompt_optkeys "$_tuish_prompt_choices"
	then
		printf 'tuish: prompt: malformed OPTIONS: %s\n' "$_tuish_prompt_choices" >&2
		TUISH_PROMPT_RESULT=invalid
		TUISH_PROMPT_CHOICE=''
		return 1
	fi
	case $_tuish_prompt_choices in
		*:*) _tuish_prompt_prose=1 ;;
		*)   _tuish_prompt_prose=0 ;;
	esac

	# lowercase the quit tokens once
	_tuish_prompt_quit=$(printf '%s' "$TUISH_PROMPT_QUIT" | tr 'A-Z' 'a-z')

	# ── resolve the default character (or none) ──────────────────
	_tuish_prompt_defchar=''
	if test $_tuish_prompt_defidx -ge 0
	then
		_tuish_prompt_s=$_tuish_prompt_keys
		_tuish_prompt_i=$_tuish_prompt_defidx
		while test $_tuish_prompt_i -gt 0
		do
			_tuish_prompt_s=${_tuish_prompt_s#?}
			_tuish_prompt_i=$((_tuish_prompt_i - 1))
		done
		_tuish_prompt_defchar=${_tuish_prompt_s%"${_tuish_prompt_s#?}"}
	fi

	# ── prompt loop ──────────────────────────────────────────────
	_tuish_prompt_backend
	TUISH_PROMPT_BACKEND_USED=$_tuish_pb
	while :
	do
		if test "$_tuish_pb" = readline
		then
			# readline owns the line: it needs the whole painted prompt, and
			# the trailing value role leaves what the user types in the answer
			# color (the terminal echoes it, so the reset follows the read).
			_tuish_prompt_paint=$( _tuish_prompt_render; palette_code prompt_input )
			_tuish_prompt_fence "$_tuish_prompt_paint"
			_tuish_prompt_tab_set "$_tuish_prompt_defchar"
			if IFS= read -e -r -p "$TUISH_PROMPT_FENCED" _tuish_prompt_ans
			then :
			else
				_tuish_prompt_tab_set ''
				palette_reset
				TUISH_PROMPT_RESULT=eof
				TUISH_PROMPT_CHOICE=''
				TUISH_PROMPT_ANSWER=''
				return 1
			fi
			_tuish_prompt_tab_set ''
			palette_reset
		else
			# paint "  PROMPT [X/y/z]: " (no newline), then open the answer
			# color for the terminal's own echo.
			_tuish_prompt_render
			if test -t 0; then palette_code prompt_input; fi
			if IFS= read -r _tuish_prompt_ans
			then :
			else
				if test -t 0; then palette_reset; fi
				TUISH_PROMPT_RESULT=eof
				TUISH_PROMPT_CHOICE=''
				TUISH_PROMPT_ANSWER=''
				return 1
			fi
			if test -t 0; then palette_reset; fi
		fi
		TUISH_PROMPT_ANSWER=$_tuish_prompt_ans
		if test "$_tuish_pb" = line; then _tuish_prompt_echo_answer; fi
		_tuish_prompt_ans=${_tuish_prompt_ans#"${_tuish_prompt_ans%%[! ]*}"}
		_tuish_prompt_ans=${_tuish_prompt_ans%"${_tuish_prompt_ans##*[! ]}"}
		_tuish_prompt_ans=$(printf '%s' "$_tuish_prompt_ans" | tr 'A-Z' 'a-z')

		# 1. quit (before options, so it wins on overlap)
		if test -n "$_tuish_prompt_ans"
		then
			# Quit words are host-supplied. Split them with globbing off, then
			# restore immediately: the body returns early and must not leak
			# noglob to the host.
			case $- in *f*) _tuish_prompt_hadf=1;; *) _tuish_prompt_hadf=0; set -f;; esac
			set -- $_tuish_prompt_quit
			if test $_tuish_prompt_hadf -eq 0; then set +f; fi
			for _tuish_prompt_q in "$@"
			do
				if test "$_tuish_prompt_ans" = "$_tuish_prompt_q"
				then
					TUISH_PROMPT_RESULT=quit
					TUISH_PROMPT_CHOICE=''
					return 0
				fi
			done
		fi

		# 2. default on empty
		if test -z "$_tuish_prompt_ans"
		then
			if test -n "$_tuish_prompt_defchar"
			then
				TUISH_PROMPT_RESULT=choice
				TUISH_PROMPT_CHOICE=$_tuish_prompt_defchar
				return 0
			fi
		else
			if test $_tuish_prompt_prose -eq 1
			then
				# 3a. labeled prompt: the answer is a case-insensitive
				# PREFIX of the displayed word (key+label). That covers the
				# key itself ("y"), the whole word ("yes") and the natural
				# middle forms a reader types ("case" for case-by-case),
				# which is droste's own accepted set. The answer was
				# lowercased above.
				for _tuish_prompt_tok in $(printf '%s\n' "$_tuish_prompt_choices")
				do
					_tuish_prompt_key=${_tuish_prompt_tok%%:*}
					_tuish_prompt_lab=${_tuish_prompt_tok#*:}
					_tuish_prompt_keylow=$(printf '%s' "$_tuish_prompt_key" | tr 'A-Z' 'a-z')
					_tuish_prompt_lablow=$(printf '%s' "$_tuish_prompt_lab" | tr 'A-Z' 'a-z')
					_tuish_prompt_word="${_tuish_prompt_keylow}${_tuish_prompt_lablow}"
					case $_tuish_prompt_word in
						"$_tuish_prompt_ans"*) _tuish_prompt_hit=1 ;;
						*) _tuish_prompt_hit=0 ;;
					esac
					if test $_tuish_prompt_hit -eq 1
					then
						TUISH_PROMPT_RESULT=choice
						TUISH_PROMPT_CHOICE=$_tuish_prompt_keylow
						return 0
					fi
				done
			elif test "${#_tuish_prompt_ans}" -eq 1
			then
				# 3b. legacy: a single character in the key run.
				case "$_tuish_prompt_choices" in
					*"$_tuish_prompt_ans"*)
						TUISH_PROMPT_RESULT=choice
						TUISH_PROMPT_CHOICE=$_tuish_prompt_ans
						return 0;;
				esac
			fi
		fi

		# invalid
		TUISH_PROMPT_CHOICE=''
		if test -n "$_tuish_prompt_invalid"
		then
			printf '%s\n' "$_tuish_prompt_invalid" >&2
		fi
		if test $_tuish_prompt_looped -eq 0
		then
			TUISH_PROMPT_RESULT=invalid
			return 1
		fi
	done
}

# ── convenience functions ───────────────────────────────────────────────────────────────────────
#
# Looped wrappers over tuish_prompt — same contract & results.
#
#   tuish_ask_choice PROMPT OPTIONS [DEFAULT_ENTRY=0]
#       → TUISH_PROMPT_RESULT / TUISH_PROMPT_CHOICE, as tuish_prompt.
#
#   tuish_ask_yn PROMPT [DEFAULT_ENTRY=0]
#       → as above, plus TUISH_PROMPT_BOOL = 1 (y) | 0 (n) when RESULT=choice;
#         empty on quit/eof. DEFAULT_ENTRY=0 shows capital Y as the default.
#
#   tuish_ask_ync PROMPT [DEFAULT_ENTRY=0]
#       → the three-way prose prompt, "  PROMPT: [y]es, [N]o, or [c]ase-by-case? ".
#         TUISH_PROMPT_CHOICE = y | n | c. Accepts the key, the whole word
#         (yes / no / case-by-case) or the label (case); empty takes the default.
#         DEFAULT_ENTRY indexes y (0), n (1), c (2).
#
# ⚠ Wrappers loop; invalid input repaints prompt. 1 is returned only on EOF. Use guard if needed.

tuish_ask_choice ()
{
	tuish_prompt "$1" "$2" ': ' "${3:-0}" 1 'Invalid choice'
}

tuish_ask_yn ()
{
	TUISH_PROMPT_BOOL=''
	# yes/no closes with '? ' after the cluster.
	tuish_prompt "$1" 'yn' '? ' "${2:-0}" 1 'Please answer y or n' || return 1
	if test "$TUISH_PROMPT_RESULT" = choice
	then
		case "$TUISH_PROMPT_CHOICE" in
			y) TUISH_PROMPT_BOOL=1;;
			*) TUISH_PROMPT_BOOL=0;;
		esac
	fi
	return 0
}

tuish_ask_ync ()
{
	# The label ends in ':' — the prompt adds one space, then the prose
	# cluster, then the '? ' suffix: "PROMPT: [y]es, [N]o, or [c]ase...? ".
	tuish_prompt "$1:" 'y:es n:o c:ase-by-case' '? ' "${2:-0}" 1 \
		'Please answer y, n or c'
}

# ── free-text input ──────────────────────────────────────────────────────────
#
# tuish_ask_text PROMPT [DEFAULT]
#   PROMPT  — bare label (no trailing ':' — the suffix supplies it)
#   DEFAULT — shown in brackets; empty/absent = no default & no brackets; printed as given:
#     "  <label> [<default>]: "     with a default
#     "  <label>: "                 with none
#
# Result:
#   TUISH_PROMPT_RESULT = text | quit | eof
#   TUISH_PROMPT_TEXT   = answer (DEFAULT substituted when answer is empty); '' on quit/eof.
#   rc: 0 for text/quit; 1 for eof.
#
# Answer is returned as typed (no trimming except for quit check), so leading/trailing spaces
# survive. Empty answer with NO default is valid empty result; caller decides whther to re-ask.
#
# ⚠ Non-looping. Returns 1 on EOF; compat.sh runs `set -e`, so guard calls when EOF matters.

tuish_ask_text ()
{
	_tuish_text_prompt=$1
	_tuish_text_def=${2-}
	TUISH_PROMPT_ANSWER=''
	_tuish_text_quit=$(printf '%s' "$TUISH_PROMPT_QUIT" | tr 'A-Z' 'a-z')

	# paint "  label [default]: " (no newline) and read one line
	_tuish_prompt_backend
	TUISH_PROMPT_BACKEND_USED=$_tuish_pb
	if test "$_tuish_pb" = readline
	then
		_tuish_text_paint=$( _tuish_text_render; palette_code prompt_input )
		_tuish_prompt_fence "$_tuish_text_paint"
		_tuish_prompt_tab_set ''
		if IFS= read -e -r -p "$TUISH_PROMPT_FENCED" _tuish_text_ans
		then :
		else
			_tuish_prompt_tab_set ''
			palette_reset
			TUISH_PROMPT_RESULT=eof
			TUISH_PROMPT_TEXT=''
			TUISH_PROMPT_ANSWER=''
			return 1
		fi
		_tuish_prompt_tab_set ''
		palette_reset
	else
		_tuish_text_render
		if test -t 0; then palette_code prompt_input; fi
		if IFS= read -r _tuish_text_ans
		then :
		else
			if test -t 0; then palette_reset; fi
			TUISH_PROMPT_RESULT=eof
			TUISH_PROMPT_TEXT=''
			TUISH_PROMPT_ANSWER=''
			return 1
		fi
		if test -t 0; then palette_reset; fi
	fi
	TUISH_PROMPT_ANSWER=$_tuish_text_ans
	if test "$_tuish_pb" = line; then _tuish_prompt_echo_answer; fi

	# quit: whole answer, trimmed of spaces and case-folded (the value is not
	# trimmed — this trimmed copy is only for the comparison)
	_tuish_text_trim=${_tuish_text_ans#"${_tuish_text_ans%%[! ]*}"}
	_tuish_text_trim=${_tuish_text_trim%"${_tuish_text_trim##*[! ]}"}
	_tuish_text_trim=$(printf '%s' "$_tuish_text_trim" | tr 'A-Z' 'a-z')
	if test -n "$_tuish_text_trim"
	then
		# Split with globbing off; restore before the loop body, which returns.
		case $- in *f*) _tuish_text_hadf=1;; *) _tuish_text_hadf=0; set -f;; esac
		set -- $_tuish_text_quit
		if test $_tuish_text_hadf -eq 0; then set +f; fi
		for _tuish_text_q in "$@"
		do
			if test "$_tuish_text_trim" = "$_tuish_text_q"
			then
				TUISH_PROMPT_RESULT=quit
				TUISH_PROMPT_TEXT=''
				return 0
			fi
		done
	fi

	# empty answer takes default
	if test -z "$_tuish_text_ans" && test -n "$_tuish_text_def"
	then
		_tuish_text_ans=$_tuish_text_def
	fi
	TUISH_PROMPT_TEXT=$_tuish_text_ans
	TUISH_PROMPT_RESULT=text
	return 0
}

# ── path input ───────────────────────────────────────────────────────────────
#
# tuish_ask_path PROMPT [DEFAULT]
#
# Same rendering, handling, & result contract as tuish_ask_text. Variant exists so completion-
# capable backend knows this is filesystem path & should offer tab filename completion. It sets
# TUISH_PROMPT_COMPLETE='path' for duration of call & restores previous value afterwards. Current
# line backend ignores hint: it cannot complete & reads the line.
#
#  Path existence, creation, `~`/relative resolution, & "None" handling are app policy.

tuish_ask_path ()
{
	_tuish_path_prev=$TUISH_PROMPT_COMPLETE
	_tuish_path_rc=0
	TUISH_PROMPT_COMPLETE='path'
	tuish_ask_text "$1" "${2-}" || _tuish_path_rc=$?
	TUISH_PROMPT_COMPLETE=$_tuish_path_prev
	return $_tuish_path_rc
}
