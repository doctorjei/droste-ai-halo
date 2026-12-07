#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Jei Blanchard <jjb@eng.ufl.edu>
# SPDX-License-Identifier: ISC

set -euo pipefail

#@bundle
_toolkit="${TUISH_SRC:-../shmenu/src}"
_tuish_src_dir="$_toolkit"
. "$_tuish_src_dir/compat.sh"
_tuish_src_dir="$(cd "$(dirname "$0")" && pwd)"
_tuish_mod_path="$_toolkit"
tuish_need assoc list contract dryrun paths ui state preflight cfg existing interview relocate emit execute pull ladder report main
#@bundle-end

# The role table is re-themed to droste's shades. The general palette ships
# neutral defaults; these are this project's choices, set through the
# documented override (palette_set), never by editing the toolkit.
#
# Composition grammar: colors are 0-7 / 8-15 (bright) / 16-255 / R:G:B /
# default; attributes add; fg=/bg= replace. The generic roles below are the
# fallbacks; the element roles are the pieces the toolkit actually paints, and
# they name droste's atoms directly (C_PBRK, C_PDEF, C_IN, ...).

# Generic fallbacks.
palette_set text     'fg=7'          # C_TEXT 0;37
palette_set muted    'fg=12'         # C_FRAME 0;94
palette_set strong   'bold fg=15'    # C_SUBJ 1;97
palette_set label    'fg=15'         # C_LABEL 0;97
palette_set heading  'bold underline fg=15'  # C_HDR 1;4;97
palette_set subtitle 'underline fg=15'       # C_SUB 4;97
palette_set title    'bold fg=14'    # C_TITLE 1;96
palette_set note     'italic fg=7'   # C_QTXT 0;3;37
palette_set success  'fg=2'          # C_OKB 0;32
palette_set warning  'fg=3'          # C_NOTB 0;33
palette_set error    'bold fg=9'     # C_ERR 1;91
palette_set accent   'bold fg=10'    # C_PDEF 1;92
palette_set value    'bold fg=11'    # C_IN 1;93
palette_set path     'bold fg=12'    # C_PALT 1;94

# Prompt cluster (prompt.sh): C_PBRK / C_PDEF / C_PALT / C_IN / C_TEXT.
palette_set prompt_text      'fg=7'
palette_set prompt_separator 'fg=7'
palette_set prompt_bracket   'bold fg=15'
palette_set prompt_default_bracket 'fg=2'   # C_BRK 0;32 (prose default)
palette_set prompt_option_bracket  'fg=4'   # C_TBRK 0;34 (prose other)
palette_set prompt_default   'bold fg=10'
palette_set prompt_option    'bold fg=12'
palette_set prompt_input     'bold fg=11'

# Form hierarchy and status rows (form.sh): C_FRAME / C_LABEL / C_LABEL2 /
# C_SUB / C_SUB2 / C_HDR / C_QTXT / C_TITLE / C_BTITLE / C_OKB / C_BADB /
# C_NOTB / C_TEXT.
palette_set form_frame               'fg=12'
palette_set form_section_name        'fg=15'
palette_set form_section_name_intro  'bold fg=15'
palette_set form_subtitle            'underline fg=15'
palette_set form_subtitle_intro      'underline fg=7'
palette_set form_subheader           'bold underline fg=15'
palette_set form_explainer           'italic fg=7'
palette_set form_header              'bold fg=15'
palette_set form_banner_frame        'fg=12'
palette_set form_banner_title        'bold fg=14'
palette_set form_banner_title_bold   'fg=14'
palette_set form_status_ok           'fg=2'
palette_set form_status_note         'fg=3'
palette_set form_status_bad          'fg=1'
palette_set form_status_hint         'fg=7'

# The question model's rows: droste paints its own opt_row with C_BRK /
# C_TBRK / C_OPTD / C_OPTN, so these keep any form-drawn menu in the same
# shades. droste's own opt_row is untouched.
palette_set form_menu_bracket 'fg=12'
palette_set form_menu_default 'bold fg=10'
palette_set form_menu_option  'bold fg=12'
palette_set form_menu_tail    'fg=12'
palette_set form_list_bracket 'fg=7'
palette_set form_subnote_arrow 'bold fg=9'
palette_set form_subnote_text  'fg=7'

# droste owns the word "quit" (see quit_notice): the prompt layer is told to
# recognize it so it can be caught BEFORE validation, exactly as ask_raw did,
# and the wrapper decides whether this run is far enough along to honor it.
TUISH_PROMPT_QUIT='quit'
TUISH_PROMPT_INDENT='  '

# ── Output / display helpers ─────────────────────────────────────────────────
# The mode is settled BEFORE the option loop proper, because usage() and the
# unknown-option error are themselves output: they have to be able to print
# through the atoms below. So --ascii is read from argv in a pass of its own,
# and the loop that consumes the arguments runs after the atoms exist.
# TWO AXES, DETECTED FIRST AND THEN OVERRIDDEN BY AN EXPLICIT FLAG.
#   GLYPH_ASCII 1 = the ASCII drawing, 0 = the unicode one
#   ANSI        1 = escape sequences allowed (color, erase, line editing)
# ⚠️ ESCAPES IS NOT THE SAME QUESTION AS "CAN WE REDRAW". Redrawing needs only \r,
# which is not an escape -- see REPAINT below, which is derived rather than chosen.
# ⭐ SPLITTING THEM FIXES A REAL LOSS: a terminal in a non-UTF-8 locale used to
# forfeit COLOR as well, because one flag carried both. A locale says what BYTES
# render, not whether SGR works, so it now moves the glyph axis alone. TERM=dumb
# still drops both -- that terminal has neither.
# ── THE RENDERING CASCADE: five choices, each defaulting from the one above ──
# 🚨 A CASCADE, NOT FIVE INDEPENDENT SWITCHES (Jei, s66). The two populations want
# opposite things -- "for piping, minimal text and simple parsing should be the
# default; for the user, it is the visualization" -- so naming ONE flag should pull
# a coherent set with it. A user only names a flag where they depart from the norm
# at that step, and most never name one at all.
#
#   1 --tty / --piped        the sink
#   2 --repaint / --no-repaint  may a line be redrawn in place (i.e. may \r appear)
#   3 (presentation)         full / simple -- COMPUTED BUT NOT YET EXPOSED
#   4 --unicode / --ascii    charset
#   5 --ansi / --no-ansi     escape sequences
#
# ⇒ piped with no flags is  --piped --no-repaint --simple --ascii --no-ansi
# ⇒ a TTY with no flags is  --tty --repaint --full --unicode --ansi
#
# 🚨 AN EXPLICIT FLAG IS HONORED 100%, WHATEVER THE SINK IS. Detection chooses the
# default at level 1 and nothing more; --ascii means ASCII in a pipe and on a
# terminal alike. ⚠️ DEFAULTS FLOW DOWNWARD ONLY -- naming a lower flag never
# re-decides a higher one, which is what keeps the sequence a sequence.
SINK="" REPAINT="" PRESENT="" GLYPH="" ANSI=""
for arg in "$@"; do case "$arg" in
  --tty)         SINK="tty" ;;
  --piped)       SINK="piped" ;;
  --repaint)     REPAINT=1 ;;
  --no-repaint)  REPAINT=0 ;;
  --full)        PRESENT="full" ;;
  --simple)      PRESENT="simple" ;;
  --unicode)     GLYPH="unicode" ;;
  --ascii)       GLYPH="ascii" ;;
  --ansi)        ANSI=1 ;;
  --no-ansi)     ANSI=0 ;;
esac; done

# What the user actually NAMED, captured before any default fills a blank in.
# ⭐ This is what lets TERM and the locale refine a DEFAULT without ever
# overriding a flag: they only write where the user was silent.
GLYPH_NAMED=$GLYPH ANSI_NAMED=$ANSI

# TERM and the locale are detection, so they touch defaults only, and they run
# BEFORE the cascade so that a charset they choose still feeds level 5.
# ⭐ A locale says which BYTES render, not whether SGR works, so it moves the
# charset alone and leaves color be. TERM=dumb has neither.
case "${TERM:-dumb}" in
  dumb|unknown)
    [[ -z $GLYPH_NAMED ]] && GLYPH="ascii"
    [[ -z $ANSI_NAMED  ]] && ANSI=0 ;;
esac
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
  *[Uu][Tt][Ff]*8*|*[Uu][Tt][Ff]*) : ;;
  *) [[ -z $GLYPH_NAMED ]] && GLYPH="ascii" ;;
esac

# The cascade itself. Each line fires only where nothing has decided yet.
if [[ -z $SINK    ]]; then if [[ -t 1 ]];              then SINK="tty";      else SINK="piped";     fi; fi
if [[ -z $REPAINT ]]; then if [[ $SINK == tty ]];      then REPAINT=1;     else REPAINT=0;      fi; fi
if [[ -z $PRESENT ]]; then if [[ $REPAINT -eq 1 ]];    then PRESENT="full";  else PRESENT="simple"; fi; fi
if [[ -z $GLYPH   ]]; then if [[ $PRESENT == full ]];  then GLYPH="unicode"; else GLYPH="ascii";    fi; fi
if [[ -z $ANSI    ]]; then if [[ $GLYPH == unicode ]]; then ANSI=1;        else ANSI=0;         fi; fi

# Derived, not chosen: the charset flag the atom blocks below read.
GLYPH_ASCII=0; [[ $GLYPH == ascii ]] && GLYPH_ASCII=1
# ⭐ LEVEL 3 IS LAYOUT, NOT CHARSET OR COLOR, and the three are independent: a
# --simple --ansi run is legal and gets the plain shapes IN COLOR, because an
# explicit flag is honored 100%. Simple replaces the DRAWING (rules, borders,
# bars) with plain markers; it never decides what bytes or escapes may be used.
SIMPLE=0; [[ $PRESENT == simple ]] && SIMPLE=1
# \r is permitted exactly when repainting is. Level 2 IS this permission.
ALLOW_CR=$REPAINT

# Hand the two drawing axes to the line layer. The box backend selects the
# section divider, the banner glyphs and the status markers; TUISH_FORM_SIMPLE
# selects the private-marker presentation (the plain-marker transcript).
case "$GLYPH" in ascii) tuish_box_backend ascii ;; *) tuish_box_backend unicode ;; esac
TUISH_FORM_SIMPLE=$SIMPLE

# ── GLYPH AXIS: which characters the drawing is made of ─────────────────────
# 🚨 TWO INDEPENDENT AXES SINCE s66, WHERE THERE USED TO BE ONE FLAG. `--ascii`
# collapsed charset and escapes together, so a terminal that could not render
# unicode also lost every color -- and there was no way to ask for the ASCII
# drawing WITH color. Splitting them costs one extra variable and buys the two
# middle modes. ⚠️ THE BLANKING PASS BELOW IS WHAT KEEPS THEM INDEPENDENT: this
# branch sets glyphs ONLY, and never touches a color atom.
if [[ $GLYPH_ASCII -eq 1 ]]; then
  # Prose typography, transliterated at the mode boundary so the sentences
  # themselves are written once: em-dash -> "--", ellipsis -> "...". ELL has no
  # caller at the moment (its last one was a preflight hint the marker rework
  # retired) and is kept anyway: it is one of exactly two atoms standing between
  # a typed "…" and a broken --ascii byte contract, and it costs one assignment.
  # shellcheck disable=SC2034
  EMD="--" ELL="..."
  BAR_F="#" BAR_E="-"
  # Dashboard state cell — ONE glyph triplet serves all three of On/BoxSv/HostSv.
  # The ASCII glyph already carries its own brackets, so the Legend adds none
  # (GB_L/GB_R empty). Jei's rev-2 spelling is [Y]/[N]/[?] (it supersedes the
  # earlier [+]/[-]/[?], and only here — no other ASCII fallback changed).
  GS_YES="[Y]" GS_NO="[N]" GS_NA="[?]" W_STATE=3 GB_L="" GB_R=""
  BULLET="-" ARROW_G=" ---> " ARROW_M="-->"
  # The three status markers: ok / caution / blocker. They open every preflight
  # row, and the caution sign is also the one marker a QUESTION wears (the
  # stale-cache offer). ASCII keeps the transcript's long-standing [ok]/[!!]
  # pair, so CAUT and BAD deliberately COLLAPSE onto [!!] here: this palette has
  # never spelled a third state, and inventing one ([XX]) would change rows the
  # ASCII transcript has drawn the same way since the rework.
  MK_OK="[ok]" MK_CAUT="[!!]" MK_BAD="[!!]"
  # Hint indent = 2 (row indent) + 4 (marker width) + 1 (the space after it), so a
  # follow-on line starts under its parent row's TEXT rather than under the marker.
  PF_IND="       "
  BOXTL="." BOXTR="." BOXBL="'" BOXBR="'" BOXH="-" BOXV="|"
  # The two banner weights collapse onto the same ASCII drawing in --ascii.
  BANTL="." BANTR="." BANBL="'" BANBR="'" BANH="-" BANV="|"
  BANTL2="." BANTR2="." BANBL2="'" BANBR2="'" BANH2="-" BANV2="|"
else
  # shellcheck disable=SC2034   # ELL: see the ASCII twin above
  EMD="—" ELL="…"
  BAR_F="▓" BAR_E="░"
  # Dashboard state cell — ONE glyph triplet serves all three of On/BoxSv/HostSv.
  # ⚫ covers NA *and* unknown, so there is no separate "unknown" glyph. The
  # Legend wraps the emoji in its own brackets (GB_L/GB_R).
  GS_YES=$'\U1F7E2' GS_NO=$'\U1F6D1' GS_NA=$'⚫' W_STATE=2 GB_L="[" GB_R="]"
  BULLET="·" ARROW_G=" 🭹🭹🭹⮞ " ARROW_M="🭹🭹⮞"
  # The three status markers — ✅ ok / 🔶 something to decide about / 🚨 blocker.
  # BORN-EMOJI ONLY (U+2705, U+1F536, U+1F6A8): each is Emoji_Presentation by
  # default, so it is two columns wide with no VS16 promotion in sight — a
  # VS16-promoted glyph (⚠️ and its class) is what breaks the width math. They
  # bring their own color, so nothing is painted onto them; the row's color
  # opens AFTER the marker.
  MK_OK=$'\U2705' MK_CAUT=$'\U1F536' MK_BAD=$'\U1F6A8'
  # Same arithmetic, different marker width: these are BORN-emoji and occupy exactly
  # two display columns, so 2 + 2 + 1 = 5.
  PF_IND="     "
  BOXTL="┌" BOXTR="┐" BOXBL="└" BOXBR="┘" BOXH="─" BOXV="│"
  # Banners come in two weights: DOUBLE for the one installer title, HEAVY for
  # the per-box titles. The light set above is the summary box's.
  BANTL="╔" BANTR="╗" BANBL="╚" BANBR="╝" BANH="═" BANV="║"
  BANTL2="┏" BANTR2="┓" BANBL2="┗" BANBR2="┛" BANH2="━" BANV2="┃"
fi

# ── COLOR ATOMS: always given their real values ─────────────────────────────
# They are charset-independent -- an SGR sequence is the same bytes whichever
# drawing it wraps -- so they are set unconditionally and REMOVED afterwards if
# escapes are off. Setting them here and blanking there is what lets
# --ansi-ascii exist at all.
  RESET=$'\e[0m'
  C_FRAME=$'\e[0;94m'   # box-drawing frames + section rules
  C_TITLE=$'\e[1;96m'   # installer title (top banner only)
  C_BTITLE=$'\e[0;96m'  # per-box banner title
  C_LABEL=$'\e[0;97m'   # section label inside the rule
  C_LABEL2=$'\e[1;97m'  # section label, intro variant (Preflight, Resource Path)
  C_SUB=$'\e[4;97m'     # underlined subtitle / table header
  C_SUB2=$'\e[4;37m'    # underlined subtitle, intro variant (Resource Path)
  C_TEXT=$'\e[0;37m'    # body + prompt text
  C_BRK=$'\e[0;32m'     # option-list brackets, default row
  # Preflight row text, one shade per marker: green behind ✅, red behind 🚨,
  # yellow behind 🔶. The marker itself is never painted (it is emoji), so each
  # of these opens the row AFTER the glyph and runs to the reset. C_OK is the
  # bright green of the pull section's [OK] tag, which is a different animal
  # from a preflight row and keeps its own bracketed drawing.
  C_OKB=$'\e[0;32m' C_OK=$'\e[0;92m'                      # preflight ✅ row
  C_BADB=$'\e[0;31m'                                      # preflight 🚨 row
  # Reset-prefixed like every other entry so no shade inherits a neighbor's
  # weight; also worn by the one QUESTION that carries the caution sign.
  C_NOTB=$'\e[0;33m'                                      # preflight 🔶 row
  # The one WARNING that rides under an option list: bold italic yellow (Jei's
  # markup). Reset-prefixed like the rest, or it would inherit the weight of
  # whatever drew last.
  C_WARNI=$'\e[0;1;3;33m'
  C_TBRK=$'\e[0;34m' C_TIDX=$'\e[0;94m'  # table [N] + option-list, other rows
  C_ARROW=$'\e[1;91m'   # sub-notice `-> arrow
  C_SUBJ=$'\e[1;97m'    # sub-notice subject
  C_HDR=$'\e[1;4;97m'   # dashboard section titles + column headers
  C_SVC=$'\e[3;37m'     # dashboard service name, and inline asides
  C_PORT=$'\e[1;93m'    # dashboard host port
  C_STAR=$'\e[1;3;97m'  # the *ComfyUI footnote
  C_EXE=$'\e[0;33m'     # a command's executable   (podman, distrobox)
  C_CMD=$'\e[0;95m'     # its verb                 (enter, start, assemble create)
  C_TGT=$'\e[0;92m'     # its target               (paths, container names)
  C_PH=$'\e[0;94m'      # the <box> placeholder inside a target
  C_EXH=$'\e[1;4;97m'   # Executing-section headers (same SGR as C_HDR)
  C_FILE=$'\e[3;37m'    # emitted file names + the closing "Wrote NOTES.md."
  C_ERR=$'\e[1;91m'     # the [ERROR] tag of a failed pull/create status line
  # The word "stop" inside the Shortcuts parenthetical — the one word in it the
  # reader has to TYPE. Its own entry rather than a borrowed one: C_ERR and
  # C_ARROW are the same bold red but mean "this failed" / "aside follows"
  # everywhere else. Deliberately NOT italic: 3;37 renders bold-bright on Jei's
  # terminal, which is why the parenthetical is colored instead of slanted.
  C_STOPW=$'\e[1;91m'   # ...and its tail, italic gray. Reset-prefixed on purpose:
  C_STOPT=$'\e[0;3;37m'  # it follows the bold red above and must not inherit it.
  # Answer PROMPTS (the "<text> [options] {:|?} " line). Deliberately a
  # different bracket color from the option LISTS above them: in a prompt the
  # bracket is punctuation around the choice, in a list it indexes the row.
  C_PBRK=$'\e[1;97m'    # prompt [ ]
  C_PDEF=$'\e[1;92m'    # prompt default option / default value
  C_PALT=$'\e[1;94m'    # prompt non-default option
  C_IN=$'\e[1;93m'      # what the user types
  # Option LIST rows: the bracket keeps the dark shade, the whole row text takes
  # the bright one (default = green, everything else = blue).
  C_OPTD=$'\e[1;92m' C_OPTN=$'\e[1;94m'
  C_CTR=$'\e[0;33m'     # box table: Container column
  C_SVCN=$'\e[1;95m'    # box table: Service column
  # Per-box summary box: C_SGRP = its "* Paths" / "* Server" group headers,
  # C_SHDR = the "+ Data Path:" row labels (body-text gray — the label says what
  # the row is, the VALUE is what the eye is looking for).
  C_SBOX=$'\e[0;36m' C_SBUL=$'\e[1;92m' C_SHDR=$'\e[0;37m' C_SVAL=$'\e[1;96m'
  C_SGRP=$'\e[1;4;94m'
  C_MOPT=$'\e[1;92m'    # mitigation line: the option applied (fuse/copy/ignore)
  C_MCAT=$'\e[1;94m'    # mitigation line: the path categories it applies to
  # Quit notice + the detected-configurations listing + inline path emphasis.
  # LEAK-PRONE BY CONSTRUCTION (fixed): "3;37" adds italic and sets the
  # foreground but clears NO weight, so re-entering it after a bold fragment on
  # the same line inherits the bold. This one re-enters twice (after "exit" and
  # after "quit"), hence the explicit leading reset. Its siblings C_SVC / C_FILE
  # are the same shape but only ever open a line or follow a RESET, so they are
  # left exactly as they are.
  C_QTXT=$'\e[0;3;37m'  # quit notice body (light gray italic)
  C_QEXIT=$'\e[1;93m'   # the word "exit" in the quit notice
  C_QKEY=$'\e[1;92m'    # the word "quit" (what the user actually types)
  C_DETH=$'\e[1;3;4;95m'  # "Previous box setup configurations detected:"
  C_DETN=$'\e[0;33m'    # box names in the detected-configurations listing
  C_SELP=$'\e[1;3;95m'  # "Select the boxes you wish to edit, modify, or rebuild."
  C_PATHB=$'\e[1;94m'   # inline emphasis, bold bright blue (paths / keywords)
  C_PATHG=$'\e[1;92m'   # inline emphasis, bold bright green (paths)
  # The three fragments Jei marked up BY NAME in his s41 move-flow examples
  # (droste-s41-move-{with,without}-base-files.txt). Each is derived from a
  # weight that already exists in this palette rather than invented, and each is
  # reset-prefixed — they open INSIDE a prompt line, after other painted
  # fragments, so without the leading 0; they would inherit whatever ran last.
  #   C_EMLBL  "<label> path", the subject of the course-of-action question:
  #            "bold, italic, bright purple". Bright purple is 95, the shade
  #            C_SELP/C_DETH already use for a line addressed AT the reader.
  #   C_EMBOX  "all boxes", in both batch questions: "bold, italic, dark
  #            yellow" — the same three attributes as C_WARNI (0;1;3;33), which
  #            is the *Warning: line rendered directly above it.
  #   C_EMPTH  "all data paths": "bold, italic" with no color named, so it
  #            keeps body text's own gray (C_TEXT is 0;37) and adds 1;3.
  C_EMLBL=$'\e[0;1;3;95m'
  C_EMBOX=$'\e[0;1;3;33m'
  C_EMPTH=$'\e[0;1;3;37m'
  # Repaint plumbing for the pull progress bar: carriage return + erase-to-EOL
  # (the bar can be wider than the status line that replaces it).
  CR=$'\r' EL=$'\e[K'
  # The emoji glyphs bring their own color, so the state cell resets to bare.
  C_GLYPH=$RESET

# ── ANSI AXIS: no escape sequences at all ───────────────────────────────────
# 🚨 DERIVED, NEVER A HAND-WRITTEN LIST. `${!C_@}` asks bash for every name that
# begins C_, so an atom added above is blanked here without anyone remembering
# to add it -- the failure this replaces is a new color that survives --ascii
# and breaks the byte contract, which no test would catch until a transcript
# moved.
# 🚨 ONLY ESCAPE SEQUENCES ARE GATED (Jei, s66): "if you are just emitting a
# standard \r or \r\n or whatever, emit that, as is. All terminals should handle
# \r and \n correctly. IFF you want something that's only relevant in ANSI mode,
# use an escape sequence."
# ⇒ EL is $'\e[K' (Erase in Line), an escape, and is dropped. CR is a bare $'\r',
# a control character every terminal handles and one the --ascii contract names
# explicitly beside tab and linefeed -- SO IT KEEPS ITS VALUE IN EVERY MODE.
# ⚠️ THAT IS WHY THE REPAINT PREDICATE MOVED. execute.sh used to ask `[[ -n $CR ]]`
# to decide whether it could repaint, which was only ever true because --ascii
# blanked CR too. It asks $ANSI now. Testing the CHARACTER would take the repaint
# path with $EL empty -- back to column 0, overwrite, never erase -- and a short
# line would leave the tail of a longer one behind it.
if [[ $ANSI -eq 0 ]]; then
  for _atom in ${!C_@}; do printf -v "$_atom" %s ""; done
  unset _atom
  RESET="" EL=""
fi
# 🚨 AND THE CHARACTER ITSELF GOES WHEN THE RUNG FORBIDS IT. Gating every call
# site is what SHOULD keep \r out of a capture; blanking the atom is what keeps a
# missed call site from putting it there anyway. Belt and braces, deliberately:
# one stray emission is an unreadable transcript nobody notices until they read it.
if [[ $ALLOW_CR -eq 0 ]]; then
  CR=""
fi
# The form/prompt painters gate on the palette the same way: one switch, two
# families of emitters (this file's atoms above; shmenu's roles below).
if [[ $ANSI -eq 1 ]]; then palette_on; else palette_off; fi

# The options themselves. --ascii was already read above; it is matched again
# here only so it does not fall through to the box list.
ARG_BOXES=""
# ⚠️ ASSIGNED HERE AND NOWHERE ELSE, AND THAT IS A LAYERING CONSTRAINT RATHER
# than a preference: a SHOUTING-CASE name assigned outside this layer is a
# droste global it may not read. So a flag assigned in dryrun.sh would become a
# name this loop may not touch. Written here and read below is the allowed
# direction — the same shape, and the same admitted wart, as ARG_BOXES directly
# above.
ARG_DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    # Already consumed by the mode pass above; accepted here so they are not
    # reported as unknown options.
    # Consumed by the cascade above; accepted here so they are not reported
    # as unknown options.
    --tty|--piped|--repaint|--no-repaint) ;;
    --full|--simple) ;;
    --unicode|--ascii|--ansi|--no-ansi) ;;
    --dry-run) ARG_DRY_RUN=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) printf '%s: unknown option: %s\n' "$UI_PROG" "$arg" >&2; usage >&2; exit 2 ;;
    *) list_add ARG_BOXES "$arg" ;;
  esac
done
# 🚨 A LINE THAT CANNOT FIT ON ONE ROW MUST NOT BE REPAINTED (Jei, s66): "if the
# progress bar can't fit, we fall back to the variant that doesn't require
# return-to-start". That variant already exists -- the append-only drawing -- so
# this is a fallback to something proven, not a new code path.
# ⚠️ EVALUATED ONCE, HERE, because it is the first point where both the tty test
# above and disp_width below are available. A terminal resized mid-run keeps the
# decision it started with, which is the same contract every other width has.
# 🚨 STRICTLY GREATER, NOT EQUAL, SO A COLUMN IS ALWAYS SPARE (Jei, s66): "let's
# not get close; we should try to have a 1-character gap". term_cols already
# reserves the last column against the wrap ambiguity, and this keeps one more
# beyond it -- so the widest frame still lands a column short of the edge even if
# a terminal counts differently than we do. The cost is that an exactly-fitting
# terminal falls back to append-only, which is correct output either way; the
# alternative is a smear on the terminal we mismeasured.
[[ $REPAINT -eq 1 && $(term_cols) -le $(disp_width) ]] && REPAINT=0

# The form layer wants the drawn width as a configuration value. The design is a
# fixed 78 columns clamped to a narrow terminal, which is exactly disp_width's
# result; width does not change mid-run (droste's own layout was decided once).
TUISH_FORM_WIDTH=$(disp_width)

USER_HOME=$(getent passwd "$(id -un)" 2>/dev/null | cut -d: -f6)
[[ -n $USER_HOME ]] || USER_HOME=$HOME
main
