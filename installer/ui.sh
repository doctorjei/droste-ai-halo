# ── Usage ────────────────────────────────────────────────────────────────────
# The delimiter is UNQUOTED so the typography atoms below expand; the block has
# no other $, backtick or escaped character, so nothing else expands with them
# (its \t / \n / \r are literal two-character spellings, not escapes).
if test -n "${_tuish_ui_loaded:-}"; then return 0; fi
_tuish_ui_loaded=1

tuish_need form

usage() {
  cat <<EOF
Usage: droste-setup.sh [OPTIONS] [BOX ...]

Interactive setup for the droste *-halo AI boxes (Strix Halo / gfx1151).
ONE container per box (droste-<box>-halo), entered with distrobox and
served with podman. Guides binds, ports, serve-at-box-start and
serve-at-host-boot, and filesystem gotchas; writes per-box recreation
records (<box>-halo.ini) plus a NOTES.md, and can pull images, create
boxes, record your port and startup answers in each box's own
<box>.cfg, and start servers.

BOX      comfyui llama vllm ds4 finetuning   (default: interactive menu)

Options:
Rendering: five choices, each defaulting from the one above it, so naming one
pulls a coherent set with it. \r, \n, \t, \v and form feed are emitted in every
mode; only \r is withheld without --repaint.
  --tty | --piped          the sink. Detected; --piped when output is redirected
  --repaint | --no-repaint may a line be redrawn in place. tty ⇒ repaint
  --full | --simple        drawn layout, or plain markers. repaint ⇒ full
  --unicode | --ascii      charset. full ⇒ unicode
  --ansi | --no-ansi       escape sequences. unicode ⇒ ansi
Defaults end to end: piped is --ascii --no-ansi; a terminal is --unicode --ansi.
Any flag given is honored exactly, whatever the sink.
  --dry-run  ask every question, change nothing. No file is written, moved or
             deleted, no box is created, started or stopped, and NO IMAGE IS
             PULLED - the registry is queried instead, so you are told what a
             pull would fetch and how big it is without fetching it.
  -h, --help show this help

Safe to re-run: existing setups are detected and never clobbered.
EOF
}

# ═════════════════════════════════════════════════════════════════════════════
# THE UI LAYER — everything from here down to the State section
# ═════════════════════════════════════════════════════════════════════════════
# Three sections stand together as ONE layer: Output / display helpers, Path
# fitting, and Prompt plumbing. It is the drawing and the asking, and nothing
# else. It ends where the State section begins.
#
# THE RULE, and it is a rule rather than a habit:
#
#   1. Nothing in here may name a box, a bind, an emit dir, an action, or any
#      other global belonging to this program. The layer's inputs are its
#      arguments plus the four UI_* values set at the top of the file — the
#      third, UI_MKDIR, arrived in s80 and is the NAME of the routine that
#      creates a directory, because that is the one thing this layer DOES to
#      the world and a host may need to intercept it (droste's does, for
#      `--dry-run`); the fourth, UI_DIR_EXISTS, arrived in s84 and is the NAME
#      of the routine that answers whether a directory is THERE, because a host
#      that models the create must be able to answer for what it modelled; its
#      outputs are the globals it defines itself (ASCII, the palette, ANS and
#      its ANS_* siblings). It does not read droste's model, ever.
#   2. Nothing in here may call a function defined below it. Calls go one way
#      — the program calls into the layer, the layer never calls back out.
#   3. Within the layer the same asymmetry holds one level down: the PROMPT
#      half calls the DISPLAY half freely, and the display half never calls a
#      prompt function. A drawing routine that stops to ask a question is a
#      drawing routine that cannot be lifted out on its own.
#
# WHY IT IS WRITTEN DOWN. All three properties were already TRUE before anyone
# stated them — measured, not designed: zero outward calls, zero project
# globals once ask_port moved down to per-box configuration, zero calls from
# the display half into the prompt half. That is not luck in a file this size,
# it is someone's taste, and taste is exactly the kind of thing that erodes one
# reasonable-looking edit at a time. Jei's ask is that this drawing stay clean
# enough to drop into another project of his; what would cost him that option
# is not the absence of a published interface, it is a single line reaching for
# a box name because the box name happened to be in scope. Nobody would notice
# the day it happened.
#
# The check that once asserted all three is retired — the drawing is now shmenu,
# a separate toolkit, so the lift the rules existed to preserve has happened.
#
# TWO THINGS THE RULE DOES NOT COVER, named here so nobody has to discover
# them and conclude the rule is a fiction. The layer's top-level code — the
# --ascii pre-pass and the option loop — calls usage(), which is written ABOVE
# the layer: rule 2 forbids reaching DOWN, and reaching up to the help text a
# host program supplies is how the layer gets one. And ARG_BOXES, the option
# loop's leftovers, is spelled in droste's vocabulary while being an ordinary
# "whatever was not an option" list; it is written here and read below, which
# is the allowed direction, so only its NAME is a wart.
#
# WHAT IS DELIBERATELY NOT CLAIMED. This is a LAYER, not a library. Callers
# reach into its palette variables and format inline far more often than they
# call its atoms, and the palette's names are semantic to droste's own screens
# (C_SVCN, C_PORT, C_SBOX). Extracting the layer is a small job; extracting
# something a stranger could program against is a much larger one, and is not
# what these three rules buy. They buy the option.

say()  { printf '%s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" | fold -s -w "$(disp_width)"; }
die()  { printf '%s: %s\n' "$UI_PROG" "$*" >&2; exit 1; }
wrap() { printf '%s\n' "$*" | fold -s -w "$(disp_width)"; }

section() {   # ── Name ──────... divider, 78 cols.  name [intro]
  # "intro" = the opening sections (Preflight, Resource Path), which Jei drew
  # with a bolder label than the rest.
  # The rule is drawn to disp_width (78 by design, clamped on a narrow
  # terminal); TUISH_FORM_WIDTH is set from it once, below.
  tuish_section "$1" "${2:-}"
}

# One combined SGR ("1;4;97") rather than color-then-attributes: three separate
# codes render identically but cost three sequences instead of one.
hdr() { tuish_hdr "$1"; }

# One selectable menu option row: "  [x]rest<pad>tail". The option that is the
# CURRENT DEFAULT wears the green [default] colors; every other option wears
# the blue index colors.
#
# The letter's CASE is set here, not by the caller: capital when it is the
# current default, lowercase otherwise -- the [Y/n] convention, and the same
# rule ask_choice's own "[d/s/B]" hint follows. Callers used to hard-code it,
# which pinned each group's INITIAL default (K, F, B, A) capital forever, so a
# moved default left the rows contradicting the hint one line below them. Case
# is display-only: ask_choice lowercases both sides before validating.
# Padding is emitted only when there is a tail.
#
# Color: the brackets keep the dark shade (green when this row is the current
# default, blue otherwise) and EVERYTHING else on the row — letter, rest, pad,
# tail — takes the matching bright one, so a row reads as one object.
opt_row() {   # letter rest tail column-width is-default
  local ltr=$1 rest=$2 tail=$3 cw=$4 isdef=$5 brk txt pad=0
  if [[ $isdef -eq 1 ]]; then
    brk=$C_BRK txt=$C_OPTD ltr=${ltr^^}
  else
    brk=$C_TBRK txt=$C_OPTN ltr=${ltr,,}
  fi
  if [[ -n $tail ]]; then
    pad=$(( cw - ${#rest} - 3 )); [[ $pad -lt 1 ]] && pad=1
  fi
  printf '  %s[%s%s%s]%s%s%*s%s%s\n' \
    "$brk" "$txt" "$ltr" "$brk" "$txt" "$rest" "$pad" "" "$tail" "$RESET"
}

# 1 when $1 is the default letter of an ask_choice letters string ($2 = that
# string; its first character is the default, by ask_choice's own contract).
isdef() { [[ $1 == "${2:0:1}" ]] && printf 1 || printf 0; }

# PROMPT STRUCTURE (installer-wide, Jei s33):
#     <prompt text> [options] {':'|'?'} <one trailing space>
# The terminal punctuation sits AFTER the options cluster — ':' closes a value
# prompt, '?' a yes/no one — and the prompt text itself never ends in '?'.
# y/n options are always listed y-first with the DEFAULT capitalised.
#
# The cluster itself is shmenu's (prompt.sh); these wrappers only translate
# droste's argument shapes into its OPTIONS/DEFAULT_ENTRY pair.

# Indented red `-> sub-notice (secondary information about the answer above),
# set off from the next prompt by a blank line. Drawn here rather than by
# form.sh's tuish_subnote: droste's row puts three spaces before the arrow
# (two indent + one separator), and that byte has been in the transcript since
# the rework.
subnote() { printf '  %s `-> %s%s%s\n\n' "$C_ARROW" "$C_TEXT" "$1" "$RESET"; }

# Preflight rows, one marker each — ✅ this is fine / 🔶 a possible blocker, or
# something the reader has to decide about / 🚨 a definite blocker. A preflight
# problem is reported here rather than through warn(), and only one of them ends
# the run (pf_session); the markers say which rows the reader must act on
# without making the run stop to say it.
#
# The rows are shmenu's (form.sh): same two-space indent, same backend markers,
# same text-role shading; pf_note is the caution row.
pf_ok()   { tuish_status_ok "$1"; }
pf_bad()  { tuish_status_bad "$1"; }
pf_note() { tuish_status_note "$1"; }

# Follow-on detail under a preflight row — body-text gray, with any command emph()'d
# inside the string.
# ⚠️ THE INDENT IS MODE-DEPENDENT AND MUST BE (s45). It used to be a hardcoded four
# spaces, inherited from linger_fallback_note() rather than measured against the row it
# hangs under, so it landed one column left of the parent text in terminal mode and
# THREE left in --ascii (the ASCII markers are `[ok]`/`[!!]`, four columns wide, while
# the emoji are two). PF_IND is set beside the markers themselves, which is the only
# place that knows how wide they are.
pf_hint() { tuish_status_hint "$1"; }

# A titled box drawn with the banner glyphs (ASCII in --ascii mode).
# banner text [bold] [min-inner-width]  — titles are all-ASCII.
# Two weights: the ONE installer title is DOUBLE-ruled, each per-box title HEAVY.
# BANNER_W (shmenu's TUISH_BANNER_W) is the outer width of the last banner drawn;
# emit.sh's summary box reads it to match its width to the banner above it.
BANNER_W=0
banner() {   # text [bold] [min-inner-width]
  tuish_banner "$1" "${2:-}" "${3:-0}"
  BANNER_W=$TUISH_BANNER_W
}

# Jei's colored droste mark, the same art the in-box toolbox banners draw
# (droste-ai-halo commit 198f3f9), re-indented to sit above the installer title.
# It is ANSI + private-use box glyphs by construction, so --ascii skips it.
logo_header() {
  # FOUR FORMS, TWO QUESTIONS: the CHARSET level picks which art (unicode or ASCII),
  # and the ANSI level picks whether that art carries color. Every combination is a
  # real mode, so every combination gets its own string.
  # ⭐ THE PLAIN FORMS ARE THE COLORED ONES WITH THE ESCAPES REMOVED, and that was
  # verified rather than assumed: escape-stripping each colored art gives its plain
  # twin byte for byte. Editing one art means editing its twin.
  # 🚨 THE ESCAPES HERE ARE GATED BY THE BRANCH, NOT BY AN ATOM, and that is the whole
  # reason a --no-ansi run is now clean. The color atoms are blanked when ANSI is off,
  # but this art never used them -- it carried raw SGR codes unconditionally, so
  # `--unicode --no-ansi` PRINTED `^[[1;97m` at the user instead of dropping the color.
  # A gradient has no role names to atomize; selecting the string is the honest gate.
  printf '\n'
  # LEVEL 3 IS ASKED FIRST, because it decides whether there is a drawing at all;
  # the charset and color questions below only decide how a drawing is made.
  if [[ $SIMPLE -eq 1 ]]; then
    printf '  %s*** Droste Project ***%s\n' "$C_LABEL2" "$RESET"
    return 0
  fi
  if [[ $GLYPH_ASCII -eq 1 ]]; then
    if [[ $ANSI -eq 1 ]]; then
      # Jei's palette: box gradient per line, the . and * accents bold bright
      # yellow, and the two horizontal rules deliberately NOT bold -- bold breaks
      # those glyphs.
      printf '%s\n' \
        $'\033[1;0m \033[1;97m .\033[1;96m--\033[1;94m--\033[1;34m----. \033[0;90m_____\033[0;37m______\033[0;97m________\033[0;37m______\033[0m' \
        $'\033[1;0m \033[1;96m |_|\033[1;93m.\033[1;94m|\033[1;34m    | \033[1;90m ~--\033[1;37m.  ._ \033[1;97m _  __ _\033[1;37m|_  _\033[0m' \
        $'\033[1;0m \033[1;94m |---\' \033[1;93m*  \033[1;34m| \033[1;90m | \033[1;37m  | | \033[1;97m`/ \\\'--.\033[1;37m |  /_\033[1;90m\\\033[0m' \
        $'\033[1;0m \033[1;34m |        | \033[1;90m.|\033[1;37m   | |\033[1;97m  \\_/.__\033[1;37m/ |/ \\\033[1;90m_.\033[0m' \
        $'\033[1;0m \033[1;34m `--------\' \033[1;90m ~--\'\033[0;37m -\033[0;97m--------\033[0;37m------\033[0;90m----\033[0m'
      return 0
    fi
    # 🚨 --ascii --no-ansi GETS A LOGO, WHERE IT USED TO GET NOTHING (s66). The mark is
    # the first thing the installer draws, and returning early opened the run on a bare
    # prompt. ⚠️ NO ESCAPES IN THIS BRANCH: the mode's contract is printable ASCII.
    printf '%s\n' \
      '  .--------. _________________________' \
      '  |_|.|    |  ~--.  ._  _  __ _|_  _' \
      "  |---' *  |  |   | | \`/ \\'--. |  /_\\" \
      '  |        | .|   | |  \_/.__/ |/ \_.' \
      "  \`--------'  ~--' -------------------"
    return 0
  fi
  if [[ $ANSI -eq 0 ]]; then
    printf '%s\n' \
      '  ╔═╤═╤════╗ 🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺🭺' \
      '  ╟─┘★│    ║  █🮂🮂🭕🭏            🭋' \
      '  ╟───┘ 🟊  ║  █   █ 🭩🬂🭗🭄🮂🭏 🭄🮀🭧🭢🬨🬂🭗🭂🮀🭍' \
      '  ║        ║  █  🭊🭠 🭞  🭕▂🭠 ▄ 🭨🭬🭦🭩🭛🭓🬭🬽' \
      '  ╚════════╝ `🮃🮃🮃🭘🭷🭷🭷🭷🭷🭷🭷🭷🭷🭣🬂🭘🭷🭷🭷🭷🭷🭷🭷🭷'
    return 0
  fi
  printf '%s\n' \
    $' \033[1;97m ╔\033[1;96m═╤\033[1;94m═╤\033[0;34m════╗ \033[1;90m🭺🭺🭺🭺🭺\033[0;37m🭺🭺🭺🭺🭺🭺\033[1;97m🭺🭺🭺🭺🭺🭺🭺🭺\033[0;37m🭺🭺🭺🭺🭺🭺\033[1;90m' \
    $' \033[1;96m ╟─┘\033[1;93m★\033[0;94m│\033[0;34m    ║ \033[1;90m █🮂🮂\033[0;37m🭕🭏    \033[1;97m        \033[0;37m🭋' \
    $' \033[1;94m ╟───┘ \033[0;34m\033[1;93m🟊  \033[0;34m║ \033[1;90m █ \033[0;37m  █ 🭩🬂\033[1;97m🭗🭄🮂🭏 🭄🮀🭧\033[0;37m🭢🬨🬂🭗🭂🮀\033[1;90m🭍' \
    $' \033[0;34m ║ \033[0;34m\033[0;34m\033[0;34m       ║ \033[1;90m █\033[0;37m  🭊🭠 🭞\033[1;97m  🭕▂🭠 ▄ \033[0;37m🭨🭬🭦🭩🭛🭓\033[1;90m🬭🬽' \
    $' \033[0;34m\033[0;34m\033[0;34m\033[0;34m ╚════════╝ \033[1;90m`\033[0;37m🮃🮃🮃🭘🭷🭷\033[1;97m🭷🭷🭷🭷🭷🭷🭷🭣\033[0;37m🬂🭘🭷🭷🭷🭷\033[1;90m🭷🭷🭷🭷\033[0m'
  return 0
}

# "[a, b, c]" — light-gray brackets and separators, the names in $1's color.
name_list() {   # color name...
  local col=$1 n out="" first=1
  shift
  for n in "$@"; do
    [[ $first -eq 1 ]] || out+="$C_TEXT, "
    first=0
    out+="$col$n"
  done
  printf '%s[%s%s]%s' "$C_TEXT" "$out" "$C_TEXT" "$RESET"
}

# Inline emphasis inside a prompt: the fragment takes the named color and the
# prompt's body color is restored after it (ask_raw opened the line in C_TEXT).
emph()  { printf '%s%s%s' "$C_PATHB" "$1" "$C_TEXT"; }
emphg() { printf '%s%s%s' "$C_PATHG" "$1" "$C_TEXT"; }
# The same thing in a color the caller names — for the marked-up fragments that
# have one entry each rather than one shared "emphasis" shade. Restoring C_TEXT
# (0;37, reset-prefixed) is what CLEARS the bold and the italic again: the hint
# cluster that follows opens on C_PBRK (1;97), which sets no reset of its own,
# so an unrestored italic would slant the "[Y/n]?" too.
emphc() { printf '%s%s%s' "$1" "$2" "$C_TEXT"; }

# Underlined subtitle printed under a section divider (blank line, then indent).
# "intro" = the Resource Path subtitle, drawn a shade dimmer in the mockup.
sub() {   # text [intro]
  tuish_sub "$1" "${2:-}"
}

# A SUBHEADER inside a section — bold, bright white, underlined (the heavier
# cousin of sub()). It groups a run of questions that share a subject:
# "Networking" / "Storage Paths" in General Setup, "Networking" / "<Box> Paths"
# in a per-box Box Settings section.
subhdr() { tuish_subhdr "$1"; }

# An EXPLAINER above a run of prompts: sub()'s placement (blank line, indent
# two) in the quit notice's voice — light gray italic. Unlike droste's old
# verbatim print, the layer wraps it to the drawn width.
explain() { tuish_explain "$1"; }

# Pad a cell whose DISPLAY width may differ from its byte length (emoji).
pad_cell() {   # text display-width column-width
  local text=$1 dw=$2 cw=$3 n
  n=$(( cw - dw )); [[ $n -lt 1 ]] && n=1
  printf '%s%*s' "$text" "$n" ""
}

# Same as pad_cell, but styles the WORDS only — the padding stays plain.
# UNDERLINE is the one attribute in this palette that renders on blanks (a bold
# space is a space; a colored space is a space), which is why this variant, and
# only this variant, spends a RESET before the padding.
pad_cell_u() {   # text display-width column-width
  local text=$1 dw=$2 cw=$3 n
  n=$(( cw - dw )); [[ $n -lt 1 ]] && n=1
  printf '%s%s%s%*s' "$C_HDR" "$text" "$RESET" "$n" ""
}

# Responsive output width, one column under the terminal so nothing ever touches
# the right edge. 59 is the floor (a phone) — narrower than that we accept
# wrapping rather than eliding, because the command lines below the table are
# copy-paste payload and a truncated command is worse than a wrapped one.
#
# `tput cols` FIRST, not COLUMNS: bash only maintains COLUMNS in an interactive
# shell with checkwinsize, so in the documented `curl … | bash` path it is always
# unset and a COLUMNS-only reading would silently pin the width to the fallback
# forever. COLUMNS still wins when explicitly exported, which is how the tests
# drive this.
term_width() {
  local w=${COLUMNS:-}
  [[ -z $w ]] && w=$(tput cols 2>/dev/null || echo 80)
  # ⚠️ [[:digit:]], not [0-9]: the range collates in the caller's locale, so an
  # exported COLUMNS of `１` passed this guard and then broke `$(( w - 1 ))`.
  case "$w" in ''|*[![:digit:]]*) w=80 ;; esac
  w=$(( 10#$w - 1 )); [[ $w -lt 59 ]] && w=59
  printf '%s' "$w"
}

# THE DRAWN WIDTH of everything this script prints: the design is 78 columns
# and it does NOT stretch — a wide terminal shows the same shape as an 80-column
# one, because these blocks are read as a fixed layout, not as flowed text. A
# NARROW terminal clamps down to it, which is what keeps a 60-column phone from
# ragged-wrapping every table row. Every budget, pad and elision below measures
# against this, never against the raw terminal.
DESIGN_W=78
disp_width() {
  local w
  w=$(term_width)
  [[ $w -gt $DESIGN_W ]] && w=$DESIGN_W
  printf '%s' "$w"
}

# term_cols — THE REAL USABLE WIDTH, with no design clamp and no floor.
# 🚨 term_width() LIES ON PURPOSE, AND THAT IS FINE FOR LAYOUT BUT NOT FOR THIS.
# It floors at 59 so a 40-column phone still gets a legible fixed layout rather
# than a ragged one; static text drawn too wide merely wraps, and wrapping is
# survivable when the line is drawn once. A REPAINTED line is different: \r
# returns to the start of the current PHYSICAL row, so once a frame wraps the
# rows above it are unreachable and every later frame smears onto them. Deciding
# whether to repaint therefore needs the honest number, not the floored one.
# ⚠️ KEEPS THE -1. Terminals disagree about whether writing INTO the last column
# wraps or whether the next character does; staying one short is correct either way.
term_cols() {
  local w=${COLUMNS:-}
  [[ -z $w ]] && w=$(tput cols 2>/dev/null || echo 80)
  # ⚠️ [[:digit:]], not [0-9] — see term_width; same guard, same reason.
  case "$w" in ''|*[![:digit:]]*) w=80 ;; esac
  w=$(( 10#$w - 1 )); [[ $w -lt 1 ]] && w=1
  printf '%s' "$w"
}

# Clip a plain (non-path) string to a column budget, marking the cut with the
# same three literal dots fit_path uses. Paths keep their own shrinker, which
# protects their shape; this is for prose cells like the box-table description.
clip() {   # text width
  local t=$1 w=$2
  if [[ ${#t} -le $w ]]; then printf '%s' "$t"; return 0; fi
  if [[ $w -lt 4 ]]; then printf '%.*s' "$w" "$t"; return 0; fi
  _fp_cut "$t" $(( w - 3 ))
}

# (home_disp, which compressed $HOME → ~ for display, is GONE as of s39. Every
# path this installer shows is now shown as the person who chose it wrote it —
# typed, read back out of their ini, or inherited from the root it hangs off —
# and a factory default is spelled with a literal ~ to begin with. There is
# nothing left for a re-speller to do, and keeping one would only offer a way
# to put the bug back.)

# ── Path fitting ─────────────────────────────────────────────────────────────
# Shrink a path to a cell budget, surrendering detail in this order (the LAST
# item surrendered is the most protected):
#   4. inner directories — revealed a character at a time from BOTH ends
#   3. the rest of the leaf filename
#   2. ~, the level below it, and the leaf's PARENT directory
#   1. the leaf's first 8 characters — held while anything else remains
# Tier 2 outranks tier 3, so a squeezed path keeps its SHAPE (where the file
# lives) even at the cost of a blunter filename. It is CONDITIONAL: a path that
# already fits is left alone. Abbreviation is three literal dots, never "…",
# because the ellipsis character is tofu on some of the terminals this runs on.
# Widths are character counts: these are filesystem paths, all narrow.
FP_LEAF_MIN=8
_FP_HEAD="" _FP_D1="" _FP_PARENT="" _FP_LEAF="" _FP_INNER="" _FP_BUDGET=0

# Truncate to n characters and append "..." — stripping any separator left
# stranded against it first, since "vllm_config." + "..." reads as four dots.
_fp_cut() {   # text n
  local s=${1:0:$2}
  while [[ -n $s && $s == *[-._\ ] ]]; do s=${s%?}; done
  printf '%s...' "$s"
}

# One candidate rendering. leaf_k/inner_n of -1 mean "whole", inner_n of 0 means
# "replaced by ...", and keep_d1/keep_parent are the two tier-2 components.
_fp_render() {   # leaf_k inner_n keep_d1 keep_parent
  local lk=$1 inn=$2 kd1=$3 kp=$4 ls mid="" l r parts=()
  if [[ $lk -lt 0 ]]; then ls=$_FP_LEAF; else ls=$(_fp_cut "$_FP_LEAF" "$lk"); fi
  if [[ -n $_FP_INNER ]]; then
    if [[ $inn -lt 0 ]]; then mid=$_FP_INNER
    elif [[ $inn -eq 0 ]]; then mid="..."
    else
      l=$(( (inn + 1) / 2 )); r=$(( inn - l ))
      mid="${_FP_INNER:0:l}..."
      [[ $r -gt 0 ]] && mid+="${_FP_INNER: -r}"
    fi
  fi
  parts=("$_FP_HEAD")
  [[ $kd1 -eq 1 ]] && parts+=("$_FP_D1")
  if [[ -n $mid ]]; then parts+=("$mid")
  elif [[ $kd1 -eq 0 ]]; then parts+=("...")   # never let the head abut the parent
  fi
  [[ $kp -eq 1 ]] && parts+=("$_FP_PARENT")
  parts+=("$ls")
  local IFS=/
  printf '%s' "${parts[*]}"
}

# The richest rendering that fits for one tier-2 configuration: buy back the
# leaf first (tier 3), then the inner directories (tier 4). Returns 1 when even
# the bluntest rendering of this configuration is too wide.
_fp_best() {   # keep_d1 keep_parent
  local kd1=$1 kp=$2 lk cand out k n
  cand=$(_fp_render "$FP_LEAF_MIN" 0 "$kd1" "$kp")
  [[ ${#cand} -le $_FP_BUDGET ]] || return 1
  lk=$FP_LEAF_MIN
  cand=$(_fp_render -1 0 "$kd1" "$kp")
  if [[ ${#cand} -le $_FP_BUDGET ]]; then
    lk=-1
  else
    for (( k = ${#_FP_LEAF} - 1; k >= FP_LEAF_MIN; k = k - 1 )); do
      cand=$(_fp_render "$k" 0 "$kd1" "$kp")
      if [[ ${#cand} -le $_FP_BUDGET ]]; then lk=$k; break; fi
    done
  fi
  # Re-maximize the inner directories against the leaf we just settled on: an
  # earlier draft kept the first fit and wasted up to five cells.
  out=$(_fp_render "$lk" 0 "$kd1" "$kp")
  cand=$(_fp_render "$lk" -1 "$kd1" "$kp")
  if [[ ${#cand} -le $_FP_BUDGET ]]; then
    out=$cand
  else
    for (( n = ${#_FP_INNER}; n >= 1; n = n - 1 )); do
      cand=$(_fp_render "$lk" "$n" "$kd1" "$kp")
      if [[ ${#cand} -le $_FP_BUDGET ]]; then out=$cand; break; fi
    done
  fi
  printf '%s' "$out"
}

fit_path() {   # path budget → path shrunk to fit
  local p=$1 comps=() n m i cand
  # Tier-2 configurations, richest first: keep ~/<level>/…/<parent>, then drop
  # the level below ~, then drop the leaf's parent too.
  local kd1s=(1 0 0) kps=(1 1 0)
  _FP_BUDGET=$2
  if [[ ${#p} -le $_FP_BUDGET ]]; then printf '%s' "$p"; return 0; fi
  IFS=/ read -r -a comps <<<"$p"
  n=${#comps[@]}
  m=$(( _FP_BUDGET - 3 )); [[ $m -lt 1 ]] && m=1
  if [[ $n -lt 4 ]]; then _fp_cut "$p" "$m"; return 0; fi
  _FP_HEAD=${comps[0]} _FP_D1=${comps[1]}
  _FP_PARENT=${comps[n - 2]} _FP_LEAF=${comps[n - 1]}
  _FP_INNER=$(IFS=/; printf '%s' "${comps[*]:2:n - 4}")
  for (( i = 0; i < 3; i = i + 1 )); do
    if cand=$(_fp_best "${kd1s[i]}" "${kps[i]}"); then
      printf '%s' "$cand"; return 0
    fi
  done
  _fp_cut "$_FP_LEAF" "$m"
}

# Shrink the PAYLOAD of a "label: payload" note (the label is the part that says
# what to do, so it is never touched). Notes with no label shrink whole.
fit_note() {   # note budget → note
  local note=$1 budget=$2 label=""
  [[ -z $note ]] && { printf ''; return 0; }
  if [[ $note == *": "* ]]; then label="${note%%: *}: "; note=${note#"$label"}; fi
  printf '%s' "$label"
  fit_path "$note" "$(( budget - ${#label} ))"
}

# A BARE WORD IS A HOME-RELATIVE PATH, NEVER A CWD-RELATIVE ONE. The installer
# is documented as `curl … | bash`, so its cwd is wherever the user happened to
# be standing — a repo checkout, /tmp, anywhere. Resolving "droste2" against
# that quietly created (and mkdir -p'd) a directory in a stranger's working
# directory; resolving it against $HOME puts it where every default the
# installer offers already lives. `./foo` lands there too: the leading ./ is the
# quit-escape marker (see quit_notice), not a request for the cwd.
#
# A SYMLINK IS AN ANSWER, NOT A DETOUR. `realpath -m` used to resolve the whole
# spelling down to its physical target, so answering ~/models (a link to
# /mnt/fast/models today, /mnt/bigger/models next month) stored the target and
# froze the choice into every ini, unit and NOTES line. The link is a level of
# indirection the user is keeping deliberately, so what they typed is what is
# stored — -s (--no-symlinks) keeps the tidy-up LEXICAL. Anything needing
# the physical path resolves it for itself, transiently: findmnt --target in
# probe_fstype follows the link at probe time, and the kernel follows it at
# mkdir / mount time (so a re-pointed link takes effect at the next box start,
# which is the whole point of keeping it).
#
# AND A ~ IS AN ANSWER TOO (Jei s39). This used to expand ~ in the same breath,
# which meant a stored path could never say ~ again — the installer showed a
# spelling the user had never typed, and on a host whose $HOME is reached by an
# unusual name it showed one that appeared nowhere in their files. The two jobs
# are separate and only one of them belongs to STORAGE:
#
#   "A relative path is different from a symbolic path. We can't deal in
#    relative paths, so they have to be made absolute. But ~/foo and /srv are
#    both absolute in terms of resolvability within a given context." — Jei
#
# So: relatives are absolutized HERE, at input, because they are unresolvable
# without a cwd the installer refuses to guess (a bare word means $HOME, per the
# note above) — and after that the absolute form IS what the user typed. A ~
# spelling is already resolvable, so it is left exactly as written; fs_path
# resolves it, transiently, for the kernel and for the volume= lines podman
# binds. Nothing stores or displays the result of that.
abs_path() {  # absolutize (relative → $HOME) + lexical normalize; ~ kept as ~
  local p=$1 q tail
  # shellcheck disable=SC2088  # matching a LITERAL leading ~ is the point
  case "$p" in
    "~"|"~/") printf '~'; return 0 ;;
    # The tail is normalized as if it were rooted, then the ~ is put back:
    # `realpath` has no idea what a ~ is and would read it as a directory name
    # in the CWD, which is the one place this installer never resolves against.
    "~/"*) tail=${p#\~/}; p=/$tail ;;
    /*) : ;;
    *) p=$HOME/$p ;;
  esac
  # Collapse ., .., //  without requiring the path to exist AND without walking
  # any link. Assigned only on success: a host with no realpath(1) would
  # otherwise get an EMPTY path out of a substitution that failed.
  if q=$(realpath -m -s -- "$p" 2>/dev/null); then p=$q; fi
  # shellcheck disable=SC2088  # putting the LITERAL ~ back is the point
  case "$1" in
    # "~/.." normalizes its tail down to "/", which as a tail means the home
    # directory itself — the bare ~ spelling, not a trailing slash fs_path
    # would then have to special-case.
    "~/"*) if [[ $p == / ]]; then printf '~'; else printf '~%s' "$p"; fi ;;
    *)     printf '%s' "$p" ;;
  esac
}

# The transient other half: the path to hand the KERNEL (and podman). Called at
# the filesystem boundary and nowhere else — every mkdir, test, glob, redirect
# and volume= source goes through it, and its result is never stored, never
# compared against a stored value and never printed.
fs_path() {  # stored spelling → resolved path
  local p=$1
  # shellcheck disable=SC2088  # matching a LITERAL leading ~ is the point
  case "$p" in
    "~") printf '%s' "$HOME" ;;
    "~/"*) printf '%s/%s' "$HOME" "${p#\~/}" ;;
    *) printf '%s' "$p" ;;
  esac
}

# Do two spellings name the SAME directory? Walking symlinks is precisely what
# abs_path refuses to do when STORING a path (a link is an answer, not a
# detour), but a comparison is transient and has to see through them — the same
# license probe_fstype's `findmnt --target` takes. Falls back to a literal
# compare on a host with no realpath(1).
#
# EVERY MACHINE DECISION IS SPELLING-INDEPENDENT: this is what lets ~/foo and
# /srv/foo be recognized as one directory (they are, whatever the ini says), so
# a difference in spelling can change what is DISPLAYED and nothing else.
same_dir() {  # a b → 0 when both spellings resolve to one directory
  local a b
  a=$(fs_path "$1"); b=$(fs_path "$2")
  a=$(realpath -m -- "$a" 2>/dev/null) || a=$(fs_path "$1")
  b=$(realpath -m -- "$b" 2>/dev/null) || b=$(fs_path "$2")
  [[ $a == "$b" ]]
}

# same_dir's containment half, and it resolves both sides for exactly the same
# reason: "is this directory under that one" is a machine decision, so it cannot
# depend on how either side was spelled.
#
# 🚨 A BARE PREFIX TEST IS WRONG AND LOOKS RIGHT. `[[ $c == "$p"* ]]` calls
# /foo/barbaz a child of /foo/bar, because a string prefix knows nothing about
# where a path COMPONENT ends. The separator is therefore part of the pattern —
# `"$p"/*` — which can only match at a component boundary, and the two spellings
# are normalized first so a stray `..` or `//` cannot smuggle one past it.
#
# ⭐ A DIRECTORY IS WITHIN ITSELF HERE, DELIBERATELY. The callers ask "does this
# belong to that tree", and a tree contains its own root; a caller that wants the
# strict reading has same_dir to subtract with.
#
# ⚠️ THE `${p%/}` IS FOR ONE PATH AND IT IS NOT HYPOTHETICAL: realpath normalizes
# every trailing slash away EXCEPT the root's own, so an unstripped p of "/" would
# build the pattern "//*" and report that nothing on the filesystem is under /.
# The `:-/` puts it back for the equality arm, which still has to see "/".
path_within() {  # child parent → 0 when child IS parent or lies under it
  local c p
  c=$(fs_path "$1"); p=$(fs_path "$2")
  c=$(realpath -m -- "$c" 2>/dev/null) || c=$(fs_path "$1")
  p=$(realpath -m -- "$p" 2>/dev/null) || p=$(fs_path "$2")
  p=${p%/}
  [[ $c == "${p:-/}" || $c == "$p"/* ]]
}

# ── Prompt plumbing (shmenu prompt layer: /dev/tty, or the scripted-input hook)
# Prompts are drawn and read by src/prompt.sh. This half owns the fd they read
# from and droste's decisions around them (silent re-prompts, the quit word,
# and the answer→register map).
ASK_FD=""
SCRIPTED=0
init_input() {
  # One read of the hook, through its NAME (see UI_INPUT_VAR at the top): the
  # value is used three times and the name once, in the message, so a caller
  # that spells the hook differently gets an error that names ITS variable.
  local src=${!UI_INPUT_VAR-}
  if [[ -n "$src" ]]; then
    [[ -r "$src" ]] || die "cannot read $UI_INPUT_VAR=$src"
    exec {ASK_FD}<"$src"
    SCRIPTED=1
    # stdin has no terminal echo, so the prompt layer writes each line read
    # into the transcript. That is what makes a scripted capture byte-comparable
    # to the runthrough it is checked against — every answer, including one
    # that was rejected and re-asked.
    TUISH_PROMPT_ECHO=1
  else
    if ! exec {ASK_FD}</dev/tty; then
      die "no controlling terminal for prompts (this installer is interactive)"
    fi
    # Line editing (arrows, Delete, TAB completion, bracketed paste) was
    # readline's, reached through `read -e`. It is a shmenu backend that has
    # not landed yet (deferred: the readline/dialog backends); this line
    # backend reads the line unchanged, which is the terminal's own canonical
    # editing and nothing more.
  fi
}

# QUIT ANYWHERE. Every prompt goes through _ui_prompt / _ui_text / _ui_path, so
# ONE check covers ask_yn / ask_choice / ask_path_as / ask_port / the box
# selection. It is armed by the notice printed after Preflight (nothing is
# prompted before that), and it matches the RAW answer only — a user who really
# does want a directory called "quit" writes "./quit", which abs_path
# absolutizes (to $HOME/quit — never to the cwd) and this test never sees.
QUIT_ARMED=0
quit_now() {
  printf '\n  %sExiting %s %s no further changes made.%s\n\n' \
    "$C_TEXT" "$UI_PROG" "$EMD" "$RESET"
  exit 0
}

# The notice itself: body light gray italic, "exit" bold bright yellow, "quit"
# (the word you actually type) bold bright green.
quit_notice() {
  printf '\n  %sTo %s%s%s at any time, enter %s%s%s at the prompt.%s\n' \
    "$C_QTXT" "$C_QEXIT" "exit" "$C_QTXT" "$C_QKEY" "quit" "$C_QTXT" "$RESET"
  QUIT_ARMED=1
  return 0
}

# The prompt layer returns four outcomes; these three helpers are the one place
# that maps them onto droste's registers and its two extra rules: a rejected
# answer is re-asked in silence (droste's transcript never carried a message),
# and the word "quit" is honored only after quit_notice has armed it — before
# that it is an ordinary answer, exactly as it always was.
_ui_prompt_die() {
  printf '%s\n' "$RESET"
  die "prompt input exhausted"
}

_ui_prompt() {  # text options suffix default-entry
  while :; do
    if tuish_prompt "$1" "$2" "$3" "$4" 1 '' <&"$ASK_FD"; then
      :
    else
      _ui_prompt_die
    fi
    if [[ $TUISH_PROMPT_RESULT == quit ]]; then
      [[ $QUIT_ARMED -eq 1 ]] && quit_now
      # Unarmed: "quit" is not an option word yet, so it is just invalid input
      # (this is ask_choice/ask_yn's old behavior); ask again.
      continue
    fi
    return 0
  done
}

_ui_text() {  # prompt [default]
  if tuish_ask_text "$1" "${2-}" <&"$ASK_FD"; then
    :
  else
    _ui_prompt_die
  fi
  if [[ $TUISH_PROMPT_RESULT == quit ]]; then
    [[ $QUIT_ARMED -eq 1 ]] && quit_now
    # Unarmed: the word is an ordinary text answer (a directory may be named
    # "quit"; ask_path_as_raw's abs_path then puts it under $HOME).
    TUISH_PROMPT_TEXT=$TUISH_PROMPT_ANSWER
    TUISH_PROMPT_RESULT=text
  fi
  return 0
}

_ui_path() {  # prompt [default]
  if tuish_ask_path "$1" "${2-}" <&"$ASK_FD"; then
    :
  else
    _ui_prompt_die
  fi
  if [[ $TUISH_PROMPT_RESULT == quit ]]; then
    [[ $QUIT_ARMED -eq 1 ]] && quit_now
    TUISH_PROMPT_TEXT=$TUISH_PROMPT_ANSWER
    TUISH_PROMPT_RESULT=text
  fi
  return 0
}

ANS=""
ask_text() {  # "prompt label" default → ANS (default taken on an empty line)
  _ui_text "$1" "${2-}"
  ANS=$TUISH_PROMPT_TEXT
  return 0
}

ANS_YN=0
ask_yn() {  # question default(Y|N)  → ANS_YN=1/0   (renders "... [Y/n]? ")
  case "${2:-Y}" in
    [Yy]*) _ui_def=0 ;;
    *)     _ui_def=1 ;;
  esac
  _ui_prompt "$1" yn '? ' "$_ui_def"
  case "$TUISH_PROMPT_CHOICE" in y) ANS_YN=1 ;; *) ANS_YN=0 ;; esac
  return 0
}

# The same question with a CAUTION SIGN and a clause in front of it: the sign
# (unpainted — it brings its own color), then the reason the question is being
# asked in the preflight note's yellow, then the question itself in body text.
# The lead is printed here, ahead of the prompt, and the prompt's own indent is
# suppressed for this one call so the line continues after it.
ask_yn_caution() {  # clause question default(Y|N) → ANS_YN
  printf '  %s %s%s%s' "$MK_CAUT" "$C_NOTB" "$1" "$C_TEXT"
  _ui_saved_indent=$TUISH_PROMPT_INDENT
  TUISH_PROMPT_INDENT=''
  case "${3:-Y}" in
    [Yy]*) _ui_def=0 ;;
    *)     _ui_def=1 ;;
  esac
  _ui_prompt " $2" yn '? ' "$_ui_def"
  TUISH_PROMPT_INDENT=$_ui_saved_indent
  case "$TUISH_PROMPT_CHOICE" in y) ANS_YN=1 ;; *) ANS_YN=0 ;; esac
  return 0
}

# The three-way question. Answers: a bare letter, the whole word, or empty for
# the default. ANS_3 is always one of y|n|c.
ANS_3=""
ask_ync() {  # "label" default(y|n|c) → ANS_3
  case "${2:-n}" in
    y*) _ui_def=0 ;;
    n*) _ui_def=1 ;;
    *)  _ui_def=2 ;;
  esac
  _ui_prompt "$1:" 'y:es n:o c:ase-by-case' '? ' "$_ui_def"
  ANS_3=$TUISH_PROMPT_CHOICE
  return 0
}

# The caller writes the cluster into the prompt text (display order and the
# capitalised default letter are part of its wording); this splits it back out
# so the prompt layer can render exactly that cluster from OPTIONS + default.
# `letters` names the accepted keys, its FIRST character the default.
ANS_CH=""
_ui_choice_spec() {  # prompt letters → _ui_q_text / _ui_q_keys / _ui_q_def
  local q=$1 letters=$2 keys text inner tail dflt lc tok i def ok ifs
  ifs=$IFS
  keys=$(printf '%s' "$letters" | tr 'A-Z' 'a-z')
  text=$q
  def=0
  ok=1
  case $q in
    *' ['*']') ;;
    *) ok=0 ;;
  esac
  if [[ $ok -eq 1 ]]; then
    tail=${q##*' ['}
    inner=${tail%']'}
    case $inner in *'/'*) ;; *) ok=0 ;; esac
    case $inner in *']'*) ok=0 ;; esac
    IFS=/
    if [[ $ok -eq 1 ]]; then
      for tok in $inner; do
        case $tok in ?) ;; *) ok=0 ;; esac
      done
    fi
    if [[ $ok -eq 1 ]]; then
      dflt=$(printf '%s' "${letters%"${letters#?}"}" | tr 'A-Z' 'a-z')
      text=${q%' ['*}
      keys=''
      def=0
      i=0
      for tok in $inner; do
        lc=$(printf '%s' "$tok" | tr 'A-Z' 'a-z')
        keys=$keys$lc
        [[ $lc == "$dflt" ]] && def=$i
        i=$((i + 1))
      done
    fi
  fi
  IFS=$ifs
  _ui_q_text=$text
  _ui_q_keys=$keys
  _ui_q_def=$def
  return 0
}

ask_choice() {  # prompt letters(first=default) → ANS_CH (lower)
  _ui_choice_spec "$1" "$2"
  _ui_prompt "$_ui_q_text" "$_ui_q_keys" ': ' "$_ui_q_def"
  ANS_CH=$TUISH_PROMPT_CHOICE
  return 0
}

# The caller supplies the FULL prompt label; the prompt layer appends the
# "[default]: " suffix. The old "-> /absolute/path" echo under the answer is
# gone (Jei s32): the path is repeated in the summary box, and the echo doubled
# every prompt.
#
# ONE FORM, SHOWN AS WRITTEN. The default is printed exactly as it is held —
# there is no display conversion left to do, because nothing on the way in
# rewrote the user's spelling (abs_path only settles what a relative answer
# means). A default that says ~/models says ~/models; one that says
# /srv/models says /srv/models; and a factory default is the installer's own
# construction, spelled ~ because that is how the installer would write it.
ANS_PATH=""
ask_path_as_raw() {  # "prompt label" default → ANS_PATH (absolute-or-~; NOT created)
  _ui_path "$1" "${2-}"
  ANS=$TUISH_PROMPT_TEXT
  ANS_PATH=$(abs_path "$ANS")
  return 0
}

# No silent mkdir, ever: an existing dir is accepted as-is; a missing one is
# confirmed first. The confirmation can be answered ONCE for the whole run —
# immediately after the FIRST create, "Do this for all new paths?" turns every
# later missing directory into a silent mkdir.
CREATE_ALL=0
CREATE_ASKED=0
# The DISCLOSURE the confirmation makes is the stored spelling itself, and it
# needs no exception: a relative answer was already absolutized on the way in
# (that is the one class of answer whose spelling would have hidden where it
# lands), and every other answer is shown back the way it was written.
#
# ⚠️ THE EXISTENCE TEST GOES THROUGH THE HOST'S NAME TOO, and for the same reason
# the create does: a host that intercepts UI_MKDIR has a model of what it made,
# and a bare `[[ -d $real ]]` here cannot see it — so the second question about
# one path would re-ask where the first one already answered. UI_DIR_EXISTS is
# handed BOTH spellings, in UI_MKDIR's order; a host with nothing to model points
# it at something that runs `[[ -d $2 ]]`.
ensure_dir() {   # path → 0 when it exists (or was created), 1 otherwise
  local p=$1 yn real
  real=$(fs_path "$p")
  "$UI_DIR_EXISTS" "$p" "$real" && return 0
  if [[ $CREATE_ALL -eq 1 ]]; then
    # ⚠️ THROUGH THE HOST'S NAME, NOT A bare `mkdir`, and not a call to anything
    # of droste's either — rule 2 above forbids the layer calling out, and this
    # is the one action in here a host may need to intercept. UI_MKDIR is a
    # declared input like UI_PROG; a host that has nothing to intercept points it
    # at something that runs `mkdir -p`.
    "$UI_MKDIR" "$p" "$real" && return 0
    warn "could not create $p"
    return 1
  fi
  ask_yn "Create $p" Y
  yn=$ANS_YN
  # Offered once, and only after a YES: "do this for all" is meaningless as a
  # follow-up to a refusal (the path is about to be re-asked).
  if [[ $CREATE_ASKED -eq 0 && $yn -eq 1 ]]; then
    CREATE_ASKED=1
    ask_yn "Do this for all new paths" Y
    [[ $ANS_YN -eq 1 ]] && CREATE_ALL=1
  fi
  if [[ $yn -eq 1 ]]; then
    "$UI_MKDIR" "$p" "$real" && return 0
    warn "could not create $p $EMD pick another location"
  fi
  return 1
}

ask_path_as() {  # "prompt label" default → ANS_PATH (existing dir, or confirm-create, else re-ask)
  while :; do
    ask_path_as_raw "$1" "$2"
    ensure_dir "$ANS_PATH" && return 0
  done
}

# The OPTIONAL twin of ask_path_as (s38): the default is the WORD "None", not a
# path, so an empty answer leaves the bind switched off and anything else is a
# path, confirmed/created exactly like a required one. It replaces the old
# "bind X? [y/N]" toggle plus its follow-up path prompt — one prompt, one
# answer. The literal word is matched BEFORE abs_path, which would otherwise
# turn a typed "None" into a directory called $HOME/None.
ANS_OPT_PATH=""
ask_path_or_none() {  # "prompt label" default("" = none) → ANS_OPT_PATH ("" = none)
  local label=$1 shown=${2:-None} ans
  while :; do
    _ui_text "$label" "$shown"
    ans=$TUISH_PROMPT_TEXT
    case "$(printf '%s' "$ans" | tr 'A-Z' 'a-z')" in
      none) ANS_OPT_PATH=""; return 0 ;;
    esac
    ANS_PATH=$(abs_path "$ans")
    if ensure_dir "$ANS_PATH"; then
      ANS_OPT_PATH=$ANS_PATH
      return 0
    fi
  done
}

