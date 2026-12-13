# SPDX-FileCopyrightText: 2026 Jei Blanchard <jjb@eng.ufl.edu>
#
# SPDX-License-Identifier: ISC

# Load guard: skip re-definition if already sourced (see compat.sh).
if test -n "${_tuish_box_loaded:-}"; then return 0; fi
_tuish_box_loaded=1

# Dependencies (auto-sourced): ord (glyph rows), str (_tuish_repeat).
tuish_need ord str

# src/box.sh — line-based box drawing (printable strings, no cursor positioning).
# Source after compat.sh.  Do not execute directly.
#
# It builds ONLY strings, so output stays capturable; an installer can print results, diff,
# or wrap in color. There are four styles × two backends:
#
#   styles:  light (default), heavy, double, rounded
#   backend: unicode (box-drawing glyphs) or ascii (+-|) — `--ascii` byte contract
#
# Every line is glyphs plus ASCII spaces, so a box of interior width N is always N+2 columns wide.
# Widths are DISPLAY columns (tuish_str_width): a CJK or emoji glyph counts as two columns, an
# ASCII glyph as one, and a combining mark as zero.
#
# Public API (result in TUISH_BOX_LINE / TUISH_BOX):
#   tuish_box_backend ascii|unicode              -  select glyph set (default unicode)
#   tuish_box_style  light|heavy|double|rounded  -  select style (default light)
#   tuish_box_top WIDTH                          -> TUISH_BOX_LINE   (e.g. ┌──────┐)
#   tuish_box_bottom WIDTH                       -> TUISH_BOX_LINE   (e.g. └──────┘)
#   tuish_box_rule WIDTH                         -> TUISH_BOX_LINE   (e.g. ├──────┤)
#   tuish_box_row WIDTH TEXT [left|center|right] -> TUISH_BOX_LINE
#   tuish_box [TEXT...]                          -> TUISH_BOX (multi-line box, auto width)

# ─── State ───────────────────────────────────────────────────────
_tuish_box_backend='unicode'
_tuish_box_style='light'

tuish_box_backend ()
{
	case "$1" in
		ascii|unicode) _tuish_box_backend=$1;;
		*) _tuish_box_backend=unicode;;
	esac
}

tuish_box_style ()
{
	case "$1" in
		light|heavy|double|rounded) _tuish_box_style=$1;;
		*) _tuish_box_style=light;;
	esac
}

# ─── Glyph table ─────────────────────────────────────────────────
# Per (backend,style): h v tl tr bl br tee_r tee_l (8 glyphs), read from the
# shared catalog in ord.sh. Those rows carry 11 glyphs; box takes the first
# eight. Rounded shares light's tees.
#
# Select the row by name, then split it WITHOUT eval: parameter expansion
# word-splits but does not re-parse; eval would read the ASCII rounded row's
# literal quote glyphs as shell quoting.
_tuish_box_glyphs ()
{
	_tuish_guard_enter
	case "${_tuish_box_backend}-${_tuish_box_style}" in
		ascii-light)     _tuish_box_row=$_tuish_box_a_light;;
		ascii-heavy)     _tuish_box_row=$_tuish_box_a_heavy;;
		ascii-double)    _tuish_box_row=$_tuish_box_a_double;;
		ascii-rounded)   _tuish_box_row=$_tuish_box_a_rounded;;
		unicode-light)   _tuish_box_row=$_tuish_box_u_light;;
		unicode-heavy)   _tuish_box_row=$_tuish_box_u_heavy;;
		unicode-double)  _tuish_box_row=$_tuish_box_u_double;;
		unicode-rounded) _tuish_box_row=$_tuish_box_u_rounded;;
		*)               _tuish_box_row=$_tuish_box_a_light;;
	esac
	set -- $_tuish_box_row
	_tuish_box_h=$1; _tuish_box_v=$2
	_tuish_box_tl=$3; _tuish_box_tr=$4; _tuish_box_bl=$5; _tuish_box_br=$6
	_tuish_box_tee_r=$7; _tuish_box_tee_l=$8
	_tuish_guard_leave
}

# ─── Border lines ────────────────────────────────────────────────
# WIDTH is interior columns (between the vertical borders).
tuish_box_top ()
{
	_tuish_box_glyphs
	_tuish_repeat "$_tuish_box_h" "$1"
	TUISH_BOX_LINE="${_tuish_box_tl}${_tuish_rep}${_tuish_box_tr}"
}

tuish_box_bottom ()
{
	_tuish_box_glyphs
	_tuish_repeat "$_tuish_box_h" "$1"
	TUISH_BOX_LINE="${_tuish_box_bl}${_tuish_rep}${_tuish_box_br}"
}

tuish_box_rule ()
{
	_tuish_box_glyphs
	_tuish_repeat "$_tuish_box_h" "$1"
	TUISH_BOX_LINE="${_tuish_box_tee_r}${_tuish_rep}${_tuish_box_tee_l}"
}

# ─── Content row ─────────────────────────────────────────────────
# tuish_box_row WIDTH TEXT [left|center|right]
tuish_box_row ()
{
	_tuish_box_glyphs
	_tuish_box_text=$2
	_tuish_box_align=${3:-left}
	# Display columns, not bytes: CJK/emoji are two, combining marks zero.
	tuish_str_width _tuish_box_text
	_tuish_box_tw=$TUISH_SWIDTH
	_tuish_box_pad=$(( $1 - _tuish_box_tw ))
	if test $_tuish_box_pad -lt 0; then _tuish_box_pad=0; fi
	case "$_tuish_box_align" in
		center) _tuish_box_l=$(( _tuish_box_pad / 2 )); _tuish_box_r=$(( _tuish_box_pad - _tuish_box_l ));;
		right)  _tuish_box_l=$_tuish_box_pad; _tuish_box_r=0;;
		*)      _tuish_box_l=0; _tuish_box_r=$_tuish_box_pad;;
	esac
	_tuish_repeat ' ' $_tuish_box_l; _tuish_box_ls=$_tuish_rep
	_tuish_repeat ' ' $_tuish_box_r; _tuish_box_rs=$_tuish_rep
	TUISH_BOX_LINE="${_tuish_box_v}${_tuish_box_ls}${_tuish_box_text}${_tuish_box_rs}${_tuish_box_v}"
}

# ─── Whole box ───────────────────────────────────────────────────
# tuish_box [TEXT...] -> TUISH_BOX (multi-line, auto width = max line + 2).
tuish_box ()
{
	_tuish_box_glyphs
	_tuish_box_max=0
	for _tuish_box_ln in "$@"
	do
		tuish_str_width _tuish_box_ln
		if test "$TUISH_SWIDTH" -gt "$_tuish_box_max"
		then _tuish_box_max=$TUISH_SWIDTH
		fi
	done
	_tuish_box_w=$(( _tuish_box_max + 2 ))   # one space padding each side

	_tuish_repeat "$_tuish_box_h" $_tuish_box_w
	TUISH_BOX="${_tuish_box_tl}${_tuish_rep}${_tuish_box_tr}"
	for _tuish_box_ln in "$@"
	do
		# left-aligned inside a 1-space margin on each side.
		tuish_str_width _tuish_box_ln
		_tuish_box_pad=$(( _tuish_box_max - TUISH_SWIDTH ))
		_tuish_repeat ' ' $_tuish_box_pad
		TUISH_BOX="${TUISH_BOX}
${_tuish_box_v} ${_tuish_box_ln}${_tuish_rep} ${_tuish_box_v}"
	done
	_tuish_repeat "$_tuish_box_h" $_tuish_box_w
	TUISH_BOX="${TUISH_BOX}
${_tuish_box_bl}${_tuish_rep}${_tuish_box_br}"
}
