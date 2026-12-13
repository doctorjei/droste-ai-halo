# SPDX-FileCopyrightText: 2026 Jei Blanchard <jjb@eng.ufl.edu>
#
# SPDX-License-Identifier: ISC

# Load guard: skip re-definition if already sourced (see compat.sh).
if test -n "${_tuish_form_loaded:-}"; then return 0; fi
_tuish_form_loaded=1

# Dependencies (auto-sourced): box (glyph rows), prompt (the choice prompt),
# palette (semantic roles). box pulls ord and str; prompt pulls palette.
tuish_need box prompt palette

# Element roles: one painted piece, one slot. Defaults reference the generic
# roles, so re-theming `muted` (etc.) moves these too; a direct `palette_set`
# on an element role wins.
palette_define form_frame               '@muted'
palette_define form_section_name        '@label'
palette_define form_section_name_intro  '@strong'
palette_define form_subtitle            '@subtitle'
palette_define form_subtitle_intro      '@muted'
palette_define form_subheader           '@heading'
palette_define form_explainer           '@note'
palette_define form_header              '@strong'
palette_define form_banner_frame        '@muted'
palette_define form_banner_title        '@title'
palette_define form_banner_title_bold   '@heading'
palette_define form_status_ok           '@success'
palette_define form_status_note         '@warning'
palette_define form_status_bad          '@error'
palette_define form_status_hint         '@text'
palette_define form_list_bracket        '@text'
palette_define form_subnote_arrow       '@error'
palette_define form_subnote_text        '@text'
palette_define form_menu_bracket        '@muted'
palette_define form_menu_default        '@accent'
palette_define form_menu_option         '@text'
palette_define form_menu_tail           '@muted'

# src/form.sh — line-based forms: sections, hierarchy, and the composite
# question.
#
# This is the layer above prompt.sh / palette.sh / box.sh, shaped after
# droste's ui.sh: a drawn hierarchy (section/sub/subhdr/explain/hdr/banner,
# status rows, inline name lists and subnotes) and a question that renders a
# preamble, its optional menu rows, and then the existing prompt.
#
# The question uses a register-then-run shape: begin resets the block, item
# appends a row, ask renders and reads. Nothing is a subshell; results live in
# caller variables.
#
# The option string is the prompt's source of truth. It accepts both prompt
# grammars — the key run or labeled KEY:LABEL tokens; item letters are
# validated against the KEYS, never the labels. Menu rows are an OPTIONAL
# display layer validated against it, so an itemless question is simply begin
# -> (preamble) -> ask. Item letters are lowercase; the default row's letter is
# capitalised for display, exactly as the prompt capitalises it.
#
# Configuration (read at call time):
#   TUISH_FORM_WIDTH   drawn width; 0 = auto (78, clamped to COLUMNS-1; floor 40)
#   TUISH_FORM_SIMPLE  1/true/yes/on = **Section** / _Banner_, no rules
#
# Results (after tuish_question_ask):
#   TUISH_PROMPT_RESULT / _CHOICE / _BOOL   the prompt layer's
#   TUISH_QUESTION_LABEL / _TAIL            the chosen row's fields; '' if none

TUISH_FORM_WIDTH=${TUISH_FORM_WIDTH:-0}
TUISH_FORM_SIMPLE=${TUISH_FORM_SIMPLE:-0}
TUISH_BANNER_W=0

_tuish_form_nl='
'

# ─── Width and modes ─────────────────────────────────────────────

_tuish_form_width ()
{
	_tuish_fw=${TUISH_FORM_WIDTH:-0}
	case "$_tuish_fw" in ''|*[!0-9]*) _tuish_fw=0;; esac
	if test "$_tuish_fw" -le 0
	then
		_tuish_fw=78
		case "${COLUMNS:-}" in
			''|*[!0-9]*) ;;
			*) if test "$COLUMNS" -gt 1 && test $((COLUMNS - 1)) -lt "$_tuish_fw"
			   then _tuish_fw=$((COLUMNS - 1)); fi;;
		esac
	fi
	test "$_tuish_fw" -lt 40 && _tuish_fw=40
	return 0
}

_tuish_form_simple ()
{
	_tuish_fs_simple=0
	case "${TUISH_FORM_SIMPLE:-0}" in 1|true|yes|on) _tuish_fs_simple=1;; esac
	return 0
}

# _tuish_form_glyph_row STYLE -> _tuish_fgr_h/v/tl/tr/bl/br
# Select a named row from ord.sh WITHOUT touching box.sh's current style.
# Droste's banner weights: Unicode double for a normal banner, heavy for a bold
# one; ASCII uses the rounded row ("." / "'" corners). Sections ask for light.
_tuish_form_glyph_row ()
{
	_tuish_guard_enter
	case "$_tuish_box_backend-$1" in
		ascii-*)        _tuish_fgr_row=$_tuish_box_a_rounded;;
		unicode-double) _tuish_fgr_row=$_tuish_box_u_double;;
		unicode-heavy)  _tuish_fgr_row=$_tuish_box_u_heavy;;
		unicode-light)  _tuish_fgr_row=$_tuish_box_u_light;;
		*)              _tuish_fgr_row=$_tuish_box_u_light;;
	esac
	set -- $_tuish_fgr_row
	_tuish_fgr_h=$1;  _tuish_fgr_v=$2
	_tuish_fgr_tl=$3; _tuish_fgr_tr=$4; _tuish_fgr_bl=$5; _tuish_fgr_br=$6
	_tuish_guard_leave
	return 0
}

# ─── Text wrapping ───────────────────────────────────────────────
# _tuish_form_wrap TEXT PREFIX ROLE
# Print TEXT wrapped to the form width; every line is indented by PREFIX and
# painted in ROLE. Embedded newlines are hard breaks (a blank input line prints
# a blank line), so a caller can pass a paragraph block. A word longer than the
# budget is kept whole rather than split.
_tuish_form_wrap ()
{
	# `set -- $_fw_line` splits caller prose. With the host's globbing restored,
	# a word like `*Data` would expand against the CWD, so pin noglob (and byte
	# mode) for the walk and restore on the single exit below.
	_tuish_guard_enter
	local _fw_text=$1 _fw_pre=$2 _fw_role=$3
	local _fw_rest _fw_line _fw_word _fw_out _fw_cur _fw_ww _fw_budget _fw_v
	_tuish_form_width
	_fw_budget=$(( _tuish_fw - ${#_fw_pre} ))
	test "$_fw_budget" -lt 1 && _fw_budget=1
	_fw_rest=$_fw_text
	while test -n "$_fw_rest"
	do
		case "$_fw_rest" in
			*"$_tuish_form_nl"*) _fw_line=${_fw_rest%%"$_tuish_form_nl"*}
			                    _fw_rest=${_fw_rest#*"$_tuish_form_nl"} ;;
			*) _fw_line=$_fw_rest; _fw_rest='' ;;
		esac
		set -- $_fw_line
		if test $# -eq 0
		then printf '\n'; continue; fi
		_fw_out='' _fw_cur=0
		for _fw_word in "$@"
		do
			_fw_v=$_fw_word
			tuish_str_width _fw_v
			_fw_ww=$TUISH_SWIDTH
			if test "$_fw_cur" -eq 0
			then _fw_out=$_fw_word; _fw_cur=$_fw_ww
			elif test $((_fw_cur + 1 + _fw_ww)) -le "$_fw_budget"
			then _fw_out="${_fw_out} ${_fw_word}"; _fw_cur=$((_fw_cur + 1 + _fw_ww))
			else
				palette_wrap "$_fw_role" "${_fw_pre}${_fw_out}"
				printf '\n'
				_fw_out=$_fw_word; _fw_cur=$_fw_ww
			fi
		done
		if test -n "$_fw_out"
		then palette_wrap "$_fw_role" "${_fw_pre}${_fw_out}"; printf '\n'; fi
	done
	_tuish_guard_leave
	return 0
}

# ─── Section hierarchy ───────────────────────────────────────────

# tuish_section NAME [intro]
# A divider on its own line: "── Name ─────…". The intro style uses the
# heavier role droste gives its opening sections. Simple mode prints **Name**.
tuish_section ()
{
	local _fs_name=$1 _fs_intro=${2:-} _fs_role _fs_d _fs_n _fs_fill _fs_v
	_tuish_form_width
	_tuish_form_simple
	if test "$_tuish_fs_simple" -eq 1
	then
		case "$_fs_intro" in intro) _fs_role=form_section_name_intro;; *) _fs_role=form_section_name;; esac
		printf '\n'
		palette_wrap "$_fs_role" "**${_fs_name}**"
		printf '\n'
		return 0
	fi
	_tuish_form_glyph_row light
	_fs_d=$_tuish_fgr_h
	_fs_v=$_fs_name
	tuish_str_width _fs_v
	_fs_n=$(( _tuish_fw - TUISH_SWIDTH - 5 ))
	test "$_fs_n" -lt 1 && _fs_n=1
	_tuish_repeat "$_fs_d" "$_fs_n"; _fs_fill=$_tuish_rep
	case "$_fs_intro" in intro) _fs_role=form_section_name_intro;; *) _fs_role=form_section_name;; esac
	printf '\n'
	palette_wrap form_frame "${_fs_d}${_fs_d}"
	palette_wrap "$_fs_role" " ${_fs_name}"
	palette_wrap form_frame " ${_fs_fill}${_fs_d}"
	printf '\n'
}

# tuish_sub TEXT [intro]
# Underlined subtitle under a section, indented two spaces.
tuish_sub ()
{
	local _fsub_role=form_subtitle
	case "${2:-}" in intro) _fsub_role=form_subtitle_intro;; esac
	printf '\n'
	palette_wrap "$_fsub_role" "  $1"
	printf '\n'
}

# tuish_subhdr TEXT
# The heavier grouping line inside a section, indented two spaces.
tuish_subhdr ()
{
	printf '\n'
	palette_wrap form_subheader "  $1"
	printf '\n'
}

# tuish_explain TEXT
# Wrapped italic explainer above a run of questions (palette role note).
tuish_explain ()
{
	test -n "$1" || return 0
	printf '\n'
	_tuish_form_wrap "$1" '  ' form_explainer
	return 0
}

# tuish_hdr TEXT
# A plain bold header, no indent and no leading blank (droste's hdr).
tuish_hdr ()
{
	palette_wrap form_header "$1"
	printf '\n'
}

# tuish_banner TEXT [bold] [min-inner-width]
# A titled 3-line box with droste's weights: Unicode double-ruled normally,
# heavy when bold; ASCII uses the rounded ".'" row. The backend still chooses
# ASCII vs Unicode, but the banner no longer follows box.sh's current style.
# Simple mode prints _Title_. TUISH_BANNER_W is the outer width of the last
# banner drawn.
tuish_banner ()
{
	local _fb_text=$1 _fb_bold=${2:-} _fb_minw=${3:-0} _fb_tw _fb_n _fb_fill _fb_pad _fb_tv _fb_trole
	local _fb_style _fb_h _fb_gv _fb_tl _fb_tr _fb_bl _fb_br
	_tuish_form_simple
	if test "$_tuish_fs_simple" -eq 1
	then
		printf '\n'
		palette_wrap form_banner_title "  _${_fb_text}_"
		printf '\n'
		return 0
	fi
	case "$_fb_minw" in ''|*[!0-9]*) _fb_minw=0;; esac
	case "$_fb_bold" in bold) _fb_style=heavy; _fb_trole=form_banner_title_bold;; *) _fb_style=double; _fb_trole=form_banner_title;; esac
	_tuish_form_glyph_row "$_fb_style"
	_fb_h=$_tuish_fgr_h;  _fb_gv=$_tuish_fgr_v
	_fb_tl=$_tuish_fgr_tl; _fb_tr=$_tuish_fgr_tr
	_fb_bl=$_tuish_fgr_bl; _fb_br=$_tuish_fgr_br
	_fb_tv=$_fb_text
	tuish_str_width _fb_tv
	_fb_tw=$TUISH_SWIDTH
	_fb_n=$(( _fb_tw + 2 ))
	if test "$_fb_minw" -gt "$_fb_n"; then _fb_n=$_fb_minw; fi
	_tuish_repeat "$_fb_h" "$_fb_n"; _fb_fill=$_tuish_rep
	_fb_pad=$(( _fb_n - _fb_tw - 1 ))
	TUISH_BANNER_W=$(( _fb_n + 2 ))
	printf '\n'
	palette_wrap form_banner_frame "  ${_fb_tl}${_fb_fill}${_fb_tr}"
	printf '\n'
	printf '  '
	palette_wrap form_banner_frame "${_fb_gv} "
	palette_wrap "$_fb_trole" "$_fb_text"
	_tuish_repeat ' ' "$_fb_pad"
	palette_wrap form_banner_frame "${_tuish_rep}${_fb_gv}"
	printf '\n'
	palette_wrap form_banner_frame "  ${_fb_bl}${_fb_fill}${_fb_br}"
	printf '\n'
}

# ─── Status rows (droste's preflight vocabulary) ─────────────────
# Two-space indent, a backend-appropriate marker, one space, the text. The
# Unicode markers are two columns; the ASCII markers four. The hint lines up
# under the text.
_tuish_form_status ()
{
	case "$_tuish_box_backend-$1" in
		ascii-ok) _tuish_fst_mark='[ok]';;
		ascii-*)  _tuish_fst_mark='[!!]';;
		*-ok)     _tuish_fst_mark='✅';;
		*-note)   _tuish_fst_mark='🔶';;
		*)        _tuish_fst_mark='🚨';;
	esac
	case "$1" in
		ok)   _tuish_fst_role=form_status_ok;;
		note) _tuish_fst_role=form_status_note;;
		*)    _tuish_fst_role=form_status_bad;;
	esac
	case "$_tuish_box_backend" in ascii) _tuish_fst_ind='       ';; *) _tuish_fst_ind='     ';; esac
	return 0
}

tuish_status_ok ()
{
	_tuish_form_status ok
	printf '  %s' "$_tuish_fst_mark"
	palette_wrap "$_tuish_fst_role" " $1"
	printf '\n'
}

tuish_status_note ()
{
	_tuish_form_status note
	printf '  %s' "$_tuish_fst_mark"
	palette_wrap "$_tuish_fst_role" " $1"
	printf '\n'
}

tuish_status_bad ()
{
	_tuish_form_status bad
	printf '  %s' "$_tuish_fst_mark"
	palette_wrap "$_tuish_fst_role" " $1"
	printf '\n'
}

tuish_status_hint ()
{
	_tuish_form_status note
	printf '%s' "$_tuish_fst_ind"
	palette_wrap form_status_hint "$1"
	printf '\n'
}

# tuish_name_list ROLE NAME...
# Inline "[a, b, c]": brackets and separators in the body role, the names in
# ROLE. Prints NO newline, so it can sit inside a sentence or a status row.
tuish_name_list ()
{
	local _nl_role=$1 _nl_first=1 _nl_n
	shift
	palette_wrap form_list_bracket '['
	for _nl_n in "$@"
	do
		if test "$_nl_first" -eq 1
		then _nl_first=0
		else palette_wrap form_list_bracket ', '
		fi
		palette_wrap "$_nl_role" "$_nl_n"
	done
	palette_wrap form_list_bracket ']'
	return 0
}

# tuish_subnote TEXT
# An indented follow-on note under an answer, set off by a blank line after it.
tuish_subnote ()
{
	printf '  '
	palette_wrap form_subnote_arrow '`->'
	printf ' '
	palette_wrap form_subnote_text "$1"
	printf '\n\n'
}

# ─── Question model ──────────────────────────────────────────────
# begin -> (preamble | item)* -> ask. One block at a time, single use.

_tuish_q_active=0
_tuish_q_kind=''
_tuish_q_textdef=''
_tuish_q_us=$(printf '\037')
_tuish_q_rs=$(printf '\036')

# _tuish_form_upper CHAR -> _tuish_form_uc
_tuish_form_upper ()
{
	case "$1" in
		[a-z]) _tuish_ord "$1"; eval "_tuish_form_uc=\$_tuish_chr_$(( _tuish_code - 32 ))";;
		*)     _tuish_form_uc=$1;;
	esac
	return 0
}

# _tuish_q_default -> _tuish_q_defl
# Lowercase the DEFAULT_ENTRY-th option character ('' when there is none).
_tuish_q_default ()
{
	_tuish_q_defl=''
	_tuish_q_ds=$_tuish_q_opts
	_tuish_q_di=$_tuish_q_def
	test "$_tuish_q_di" -ge 0 || return 0
	while test "$_tuish_q_di" -gt 0 && test -n "$_tuish_q_ds"
	do _tuish_q_ds=${_tuish_q_ds#?}; _tuish_q_di=$((_tuish_q_di - 1)); done
	test "$_tuish_q_di" -eq 0 && test -n "$_tuish_q_ds" || return 0
	_tuish_q_defl=${_tuish_q_ds%"${_tuish_q_ds#?}"}
	case "$_tuish_q_defl" in
		[A-Z]) _tuish_ord "$_tuish_q_defl"
		       eval "_tuish_q_defl=\$_tuish_chr_$(( _tuish_code + 32 ))";;
	esac
	return 0
}

# _tuish_q_check_def VALUE — DEFAULT_ENTRY must be -1 or a small integer.
_tuish_q_check_def ()
{
	case "$1" in
		-1|[0-9]|[0-9][0-9]|[0-9][0-9][0-9]) return 0;;
	esac
	printf 'tuish: question: DEFAULT_ENTRY must be -1 or an integer\n' >&2
	return 1
}

# _tuish_q_reset — start a fresh block. The begin function sets the kind and
# prompt fields first; everything a previous block accumulated is dropped.
_tuish_q_reset ()
{
	_tuish_q_pre=''
	_tuish_q_recs=''
	_tuish_q_seen=''
	_tuish_q_n=0
	_tuish_q_active=1
	return 0
}

# tuish_question_begin PROMPT OPTIONS [SUFFIX] [DEFAULT_ENTRY] [LOOPED] [INVALID_MSG]
# A choice question. Reset the block and record the prompt spec. Same argument
# order as tuish_prompt, so a caller can move between them without reshuffling.
tuish_question_begin ()
{
	_tuish_q_check_def "${4:-0}" || return 1
	if test -z "${2:-}"
	then
		printf 'tuish: question: OPTIONS is empty\n' >&2
		return 1
	fi
	_tuish_q_kind=choice
	_tuish_q_prompt=$1
	_tuish_q_opts=$2
	_tuish_q_suffix=${3-': '}
	_tuish_q_def=${4:-0}
	_tuish_q_looped=${5:-1}
	_tuish_q_invalid=${6-'Invalid choice'}
	_tuish_q_textdef=''
	_tuish_q_reset
	return 0
}

# tuish_question_begin_yn PROMPT [DEFAULT_ENTRY=0]
# A yes/no question; the prompt renders "  PROMPT [Y/n]? ".
tuish_question_begin_yn ()
{
	_tuish_q_check_def "${2:-0}" || return 1
	_tuish_q_kind=yn
	_tuish_q_prompt=$1
	_tuish_q_opts='yn'
	_tuish_q_suffix='? '
	_tuish_q_def=${2:-0}
	_tuish_q_looped=1
	_tuish_q_invalid='Please answer y or n'
	_tuish_q_textdef=''
	_tuish_q_reset
	return 0
}

# tuish_question_begin_text PROMPT [DEFAULT]
# A free-text question; ask calls tuish_ask_text.
tuish_question_begin_text ()
{
	_tuish_q_kind=text
	_tuish_q_prompt=$1
	_tuish_q_opts=''
	_tuish_q_suffix=': '
	_tuish_q_def=0
	_tuish_q_looped=1
	_tuish_q_invalid=''
	_tuish_q_textdef=${2-}
	_tuish_q_reset
	return 0
}

# tuish_question_begin_path PROMPT [DEFAULT]
# A path question; ask calls tuish_ask_path (completion seam included).
tuish_question_begin_path ()
{
	_tuish_q_kind=path
	_tuish_q_prompt=$1
	_tuish_q_opts=''
	_tuish_q_suffix=': '
	_tuish_q_def=0
	_tuish_q_looped=1
	_tuish_q_invalid=''
	_tuish_q_textdef=${2-}
	_tuish_q_reset
	return 0
}

_tuish_q_need_begin ()
{
	test "$_tuish_q_active" -eq 1 && return 0
	printf 'tuish: question: call tuish_question_begin first\n' >&2
	return 1
}

# tuish_question_preamble TEXT
# Accumulate a preamble paragraph; ask renders the block with a blank line
# between paragraphs. The text is wrapped and muted.
tuish_question_preamble ()
{
	_tuish_q_need_begin || return 1
	test -n "$1" || return 0
	if test -n "$_tuish_q_pre"
	then _tuish_q_pre="${_tuish_q_pre}${_tuish_form_nl}${_tuish_form_nl}$1"
	else _tuish_q_pre=$1
	fi
	return 0
}

# tuish_question_item LETTER LABEL [TAIL]
# Append one menu row. LETTER must be one lowercase [a-z0-9] present in the
# block's OPTIONS and not already used. TAIL is right-aligned after the widest
# label; empty = no tail column.
tuish_question_item ()
{
	_tuish_q_need_begin || return 1
	if test "$_tuish_q_kind" != choice
	then
		printf 'tuish: question: menu items are only for choice questions\n' >&2
		return 1
	fi
	local _qi_l=$1 _qi_lab=${2:-} _qi_t=${3:-} _qi_up
	case "$_qi_l" in
		[a-z0-9]) ;;
		*) printf 'tuish: question: item letter must be one lowercase [a-z0-9]: %s\n' "$_qi_l" >&2
		   return 1;;
	esac
	case "$_tuish_q_seen" in
		*"$_qi_l"*)
			printf 'tuish: question: duplicate item letter: %s\n' "$_qi_l" >&2
			return 1;;
	esac
	case "$_qi_lab$_qi_t" in
		*"$_tuish_q_us"*|*"$_tuish_q_rs"*)
			printf 'tuish: question: label/tail may not contain the record separators\n' >&2
			return 1;;
	esac
	_tuish_form_upper "$_qi_l"; _qi_up=$_tuish_form_uc
	# OPTIONS may be the legacy key run or labeled KEY:LABEL tokens; test the
	# letter against the resolved KEYS, never against the labels (a letter like
	# 'a' occurs inside "case-by-case" but is not an option).
	if ! _tuish_prompt_optkeys "$_tuish_q_opts"
	then
		printf 'tuish: question: malformed OPTIONS (%s)\n' "$_tuish_q_opts" >&2
		return 1
	fi
	case "$_tuish_prompt_keys" in
		*"$_qi_l"*|*"$_qi_up"*) ;;
		*) printf 'tuish: question: item letter %s is not in OPTIONS (%s)\n' "$_qi_l" "$_tuish_q_opts" >&2
		   return 1;;
	esac
	_tuish_q_seen="${_tuish_q_seen}${_qi_l}"
	_tuish_q_n=$((_tuish_q_n + 1))
	_tuish_q_recs="${_tuish_q_recs}${_qi_l}${_tuish_q_us}${_qi_lab}${_tuish_q_us}${_qi_t}${_tuish_q_rs}"
	return 0
}

# tuish_question_ask
# Render the preamble and rows, run the prompt, and map the answer back to the
# chosen row. Returns the prompt's status; the prompt result variables are set
# as usual, plus TUISH_QUESTION_LABEL / TUISH_QUESTION_TAIL.
tuish_question_ask ()
{
	_tuish_q_need_begin || return 1
	local _qa_rc=0 _qa_max=0 _qa_rest _qa_rec _qa_l _qa_lab _qa_t
	local _qa_tw _qa_pad _qa_defl _qa_dl _qa_tmp _qa_v
	TUISH_QUESTION_LABEL=''
	TUISH_QUESTION_TAIL=''
	TUISH_PROMPT_CHOICE=''
	TUISH_PROMPT_BOOL=''
	TUISH_PROMPT_TEXT=''
	if test -n "$_tuish_q_pre"; then tuish_explain "$_tuish_q_pre"; fi

	if test "$_tuish_q_kind" = choice
	then
		_tuish_q_default; _qa_defl=$_tuish_q_defl

		# Pass 1: widest label, so the tails share one column.
		_qa_rest=$_tuish_q_recs
		while test -n "$_qa_rest"
		do
			_qa_rec=${_qa_rest%%"$_tuish_q_rs"*}
			_qa_rest=${_qa_rest#*"$_tuish_q_rs"}
			_qa_lab=${_qa_rec#*"$_tuish_q_us"}
			_qa_lab=${_qa_lab%%"$_tuish_q_us"*}
			_qa_v=$_qa_lab
			tuish_str_width _qa_v
			if test "$TUISH_SWIDTH" -gt "$_qa_max"; then _qa_max=$TUISH_SWIDTH; fi
		done

		# Pass 2: the rows.
		_qa_rest=$_tuish_q_recs
		while test -n "$_qa_rest"
		do
			_qa_rec=${_qa_rest%%"$_tuish_q_rs"*}
			_qa_rest=${_qa_rest#*"$_tuish_q_rs"}
			_qa_l=${_qa_rec%%"$_tuish_q_us"*}
			_qa_tmp=${_qa_rec#*"$_tuish_q_us"}
			_qa_lab=${_qa_tmp%%"$_tuish_q_us"*}
			_qa_t=${_qa_tmp#*"$_tuish_q_us"}
			_qa_v=$_qa_lab
			tuish_str_width _qa_v
			_qa_tw=$TUISH_SWIDTH
			_qa_dl=$_qa_l
			if test "$_qa_l" = "$_qa_defl"
			then
				_tuish_form_upper "$_qa_l"
				_qa_dl=$_tuish_form_uc
			fi
			printf '  '
			palette_wrap form_menu_bracket '['
			if test "$_qa_l" = "$_qa_defl"
			then palette_wrap form_menu_default "$_qa_dl"
			else palette_wrap form_menu_option "$_qa_dl"
			fi
			palette_wrap form_menu_bracket ']'
			if test "$_qa_l" = "$_qa_defl"
			then palette_wrap form_menu_default "$_qa_lab"
			else palette_wrap form_menu_option "$_qa_lab"
			fi
			if test -n "$_qa_t"
			then
				_qa_pad=$(( _qa_max - _qa_tw + 2 ))
				_tuish_repeat ' ' "$_qa_pad"
				palette_wrap form_menu_tail "${_tuish_rep}${_qa_t}"
			fi
			printf '\n'
		done

		if tuish_prompt "$_tuish_q_prompt" "$_tuish_q_opts" "$_tuish_q_suffix" \
		                "$_tuish_q_def" "$_tuish_q_looped" "$_tuish_q_invalid"
		then _qa_rc=0; else _qa_rc=$?; fi

		if test "$TUISH_PROMPT_RESULT" = choice && test -n "$TUISH_PROMPT_CHOICE"
		then
			_qa_rest=$_tuish_q_recs
			while test -n "$_qa_rest"
			do
				_qa_rec=${_qa_rest%%"$_tuish_q_rs"*}
				_qa_rest=${_qa_rest#*"$_tuish_q_rs"}
				_qa_l=${_qa_rec%%"$_tuish_q_us"*}
				if test "$_qa_l" = "$TUISH_PROMPT_CHOICE"
				then
					_qa_tmp=${_qa_rec#*"$_tuish_q_us"}
					TUISH_QUESTION_LABEL=${_qa_tmp%%"$_tuish_q_us"*}
					TUISH_QUESTION_TAIL=${_qa_tmp#*"$_tuish_q_us"}
					break
				fi
			done
		fi
	elif test "$_tuish_q_kind" = yn
	then
		if tuish_ask_yn "$_tuish_q_prompt" "$_tuish_q_def"
		then _qa_rc=0; else _qa_rc=$?; fi
	elif test "$_tuish_q_kind" = text
	then
		if tuish_ask_text "$_tuish_q_prompt" "$_tuish_q_textdef"
		then _qa_rc=0; else _qa_rc=$?; fi
	elif test "$_tuish_q_kind" = path
	then
		if tuish_ask_path "$_tuish_q_prompt" "$_tuish_q_textdef"
		then _qa_rc=0; else _qa_rc=$?; fi
	fi

	_tuish_q_active=0
	_tuish_q_pre=''
	_tuish_q_recs=''
	_tuish_q_seen=''
	_tuish_q_n=0
	return "$_qa_rc"
}
