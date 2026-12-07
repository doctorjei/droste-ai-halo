# ── Shared path/naming/cache/state/filesystem helpers ────────────────────────
# Extracted VERBATIM from relocate, existing, report and interview to break the
# cross-fragment dependency cycles among those four: each reached into one of the
# others for a path or a name, so none stood on its own. They land here because
# this fragment is assembled after ui (fs_path, disp_width) and contract
# (factory_root), and before every caller — cfg, existing, interview, relocate,
# report, emit and ladder all follow state, which follows this file.

# ── Path roots ───────────────────────────────────────────────────────────────
if test -n "${_tuish_paths_loaded:-}"; then return 0; fi
_tuish_paths_loaded=1

tuish_need contract ui

data_root()   { printf '%s' "${DATA_ROOT:-$(factory_root data)}"; }
pcache_root() { printf '%s' "${PCACHE_ROOT:-$(factory_root pcache)}"; }

# ── Path naming ──────────────────────────────────────────────────────────────
# Where General Setup's roots PUT this label. Deliberately ignores a modify
# box's recorded path: the recorded value's job is to SEED the General Setup
# questions (family_base), not to override the answer given there. Letting it
# do both is what silently discarded a freshly typed base — the user was asked
# where the family goes, answered, and the box stayed where it was.
#
# ⭐ THE LEAF IS THE LABEL, FULL STOP (s79). It used to go through leaf_dir, which
# existed for exactly one translation — the `data` label into a `program`
# directory — while both of that label's user-facing strings already said
# "Program Data". Renaming the label to `program` deleted the translation rather
# than maintaining it, which is what "do not let internal and external language
# diverge" buys in practice.
path_derived() {  # box label → derived path
  local box=$1 label=$2 root
  if [[ $label == pcache ]]; then
    printf '%s/%s' "$(pcache_root)" "$box"
  elif [[ $label == program ]]; then
    printf '%s/%s/%s' "$(data_root)" "$box" "$label"
  else
    # Every data-family bind hangs off THIS BOX'S DIRECTORY, as a SIBLING of the
    # others (s41: the old nesting was an oversight). That directory is the
    # PARENT of the program dir once one has been settled this run — so a
    # program path typed somewhere unexpected still takes config, input and
    # output along with it, which is what the old code did back when they lived
    # inside it.
    if assoc_has PATHS "${box}_program"; then
      root=$(assoc_get PATHS "${box}_program")
      root=${root%/*}
    else
      root=$(data_root)/$box
    fi
    printf '%s/%s' "$root" "$label"
  fi
}

# The DEFAULT a per-box prompt offers: a modify box's recorded path, else the
# derived placement. Only ever a prompt default — an auto-placed family takes
# path_derived instead, so an answer always beats a memory.
#
# Both branches hand back a spelling somebody chose: the recorded branch the
# user's own, the derived one the data root's (path_derived hangs the box off a
# root that was itself typed, accepted, or — when the election was declined —
# spelled by factory_root). Nothing here needs a display conversion, and nothing
# here may be handed to the filesystem without fs_path.
path_default() {  # box label → default path (existing value > family base)
  local box=$1 label=$2
  if [[ "$(assoc_get ACTION "$box")" == modify ]] && assoc_has EXD_PATH "${box}_${label}"; then
    printf '%s' "$(assoc_get EXD_PATH "${box}_${label}")"
    return 0
  fi
  path_derived "$box" "$label"
}

dest_to_label() {  # box dest → label ("" if unknown)
  local box=$1 dest=$2 pair
  # /opt/program-cache is the PER-BOX cache root (s38 taxonomy) and /opt/caches
  # the SHARED compute one — one letter apart on the container side, and two
  # different host roots. An ini written before s38 has no /opt/program-cache
  # bind at all; that is not an error, it just means nothing seeds `pcache`.
  #
  # 🚨 TWO DESTS MAP TO `program`, AND THAT IS READ-TOLERANTLY BY DESIGN (s79).
  # The box's program volume was mounted at /opt/data until the config surface
  # moved out of it; the HOST side of that bind did not move at all (it has been
  # spelled `<base>/<box>/program` since s41), so an old ini's /opt/data line
  # names exactly the directory this run calls `program`. Reading it as anything
  # else would lose the box's model tree, its custom nodes and its ds4 sessions.
  # ⚠️ /opt/config is the NEW per-box root and an ini written before it has none
  # — which is exactly the shape report_retired_configs reads, so an unseeded
  # `config` is a fact this parser must hand on rather than paper over.
  case "$dest" in
    /opt/program|/opt/data) printf 'program'; return 0 ;;
    /opt/config) printf 'config'; return 0 ;;
    /opt/program-cache) printf 'pcache'; return 0 ;;
    /opt/models) printf 'models'; return 0 ;;
    /opt/caches) printf 'caches'; return 0 ;;
    */.cache/huggingface) printf 'hf'; return 0 ;;
  esac
  for pair in $(assoc_get BOX_EXTRA_BINDS "$box"); do
    if [[ ${pair#*:} == "$dest" ]]; then printf '%s' "${pair%%:*}"; return 0; fi
  done
  printf ''
}

# Where a box's config files USED TO live: the box's program bind, which an ini
# written before s79 records as the `/opt/data` volume. Used only to DETECT and
# REPORT a config left behind — nothing here moves or deletes anything.
# ⭐ EXD_PATH, NEVER PATHS: the question is where the PREVIOUS run put them, and
# PATHS holds where THIS run will. On a fresh box there is no answer and there is
# nothing to have been left behind, which is the same thing.
box_retired_cfg_dir() {  # box → path ("" when no previous run recorded one)
  printf '%s' "$(assoc_get EXD_PATH "${1}_program")"
}

# The label as the note says it out loud, DERIVED from BIND_TITLE: a leaf is
# named once (contract.sh) and its mid-sentence form is that name, lowercased.
# "pcache" is this script's word for them, not the reader's.
#
# ⚠️ THE ARMS BELOW ARE THE EXCEPTIONS, and they are listed so they READ as
# exceptions rather than as three more copies of a name:
#   pcache  has no title at all — its prompt is written out (BIND_PROMPT), so
#           there is nothing to lowercase and the word is given here.
#   input   "input files" / "output files" name a CATEGORY at a prompt and read
#   output  as clutter in a sentence ("Input for comfyui will be moved to …").
# Anything else is its title in lower case, and a leaf with no title is a bug
# that `set -u` reports rather than papering over with the label.
leaf_word() {  # label → display word
  local title
  case "$1" in
    pcache) printf 'program cache'; return 0 ;;
    input)  printf 'input';         return 0 ;;
    output) printf 'output';        return 0 ;;
  esac
  title=$(assoc_get BIND_TITLE "$1")
  printf '%s' "${title,,}"
}

# ── Cache/overlay checks ─────────────────────────────────────────────────────
# Is there anything in this box's program-cache dir that the clear would actually
# remove? NOT dir_has_content: a root holding nothing but a retired venv upper has
# plenty in it and nothing to clear, and asking about it would be the
# consent-that-does-nothing this project forbids.
stale_pcache() {  # box dir → 0 when the clear has something to do
  local box=$1 d=$2 p
  [[ -n $d ]] || return 1
  d=$(fs_path "$d")
  [[ -d $d ]] || return 1
  for p in "$d"/* "$d"/.[!.]* "$d"/..?*; do
    [[ -e $p || -L $p ]] || continue
    if retired_upper_entry "$box" pcache "${p##*/}"; then continue; fi
    return 0
  done
  return 1
}

# Does ANY box this run is about to configure have one? Asked at the path each
# box would take by default, since this runs before the per-box path questions;
# a box that is being KEPT is frozen and is not asked about here or anywhere.
stale_any() {
  local box
  for box in $CONFIGURE; do
    stale_pcache "$box" "$(path_default "$box" pcache)" && return 0
  done
  return 1
}

# Is this top-level entry of <label>'s root something a RETIRED placement left
# there — i.e. an overlay upper that has since moved to a root of its own?
# ⭐ DERIVED FROM THE TWO TABLES AND NOTHING ELSE: OVERLAY_UPPER_WAS says which
# label an upper used to hang off, BOX_OVERLAY_UPPERS says where under its
# CURRENT root it sits, and the upper's own directory is the first component of
# that relative path (`venv/lib/python*/site-packages` → `venv`).
# ⚠️ The overlay's `.work` sibling is deliberately NOT protected: the kernel needs
# one beside the upper, resolve::overlay makes a fresh one at every start, and it
# is free regen in the strict sense even when the upper beside it is not.
retired_upper_entry() {  # box label name → 0 when a retired upper is called that
  local box=$1 label=$2 name=$3 pair up
  for pair in $(assoc_get BOX_OVERLAY_UPPERS "$box"); do
    up=${pair%%:*}
    # `if`, not `[[ … ]] &&`: a false test as the last command of a loop body is
    # the status of the whole loop, and this script runs under `set -e`.
    if [[ $(assoc_get OVERLAY_UPPER_WAS "$up") != "$label" ]]; then continue; fi
    pair=${pair#*:}
    if [[ ${pair%%/*} == "$name" ]]; then return 0; fi
  done
  return 1
}

# ── Box state ────────────────────────────────────────────────────────────────
box_ctr()   { printf 'droste-%s-halo' "$1"; }

box_state() {  # box → ACTIVE|STOPPED|none|UNKNOWN
  local box=$1 state="" asked=0
  if [[ -n $RUNTIME ]]; then
    # Distinguish "asked, nothing there" from "could not ask": with no runtime, or
    # a query that errored, `none` would claim the box does not exist when the
    # truth is we have no way to tell. Only a successful query earns `none`.
    # The query is captured on its own, NOT piped into head: a pipeline's status
    # is its last stage's, so `ps | head` would report head's success over a
    # failed query and earn `none` for exactly the case this guards.
    if state=$("$RUNTIME" ps -a --filter "name=^$(box_ctr "$box")\$" \
               --format '{{.State}}' 2>/dev/null); then
      asked=1
      state=$(printf '%s\n' "$state" | head -n1)
    else
      state=""
    fi
  fi
  if [[ -z $state ]]; then
    if assoc_has SESSION_STATE "$box"; then
      printf '%s' "$(assoc_get SESSION_STATE "$box")"
    elif assoc_has EX_CTR "$box"; then
      [[ "$(assoc_get EX_CTR "$box")" == running ]] && printf 'ACTIVE' || printf 'STOPPED'
    elif [[ $asked -eq 1 ]]; then
      printf 'none'
    else
      printf 'UNKNOWN'
    fi
  else
    [[ $state == running ]] && printf 'ACTIVE' || printf 'STOPPED'
  fi
}

# ── Filesystem / prose ───────────────────────────────────────────────────────
probe_fstype() {  # dir → FSTYPE
  local d
  d=$(fs_path "$1")     # findmnt takes a path, not a spelling
  if [[ -n "${DROSTE_SETUP_FSTYPE:-}" ]]; then
    FSTYPE=$DROSTE_SETUP_FSTYPE
    return 0
  fi
  while [[ ! -e $d && $d != / ]]; do d=$(dirname "$d"); done
  FSTYPE=$(findmnt -n -o FSTYPE --target "$d" 2>/dev/null) \
    || FSTYPE=$(stat -f -c %T "$d" 2>/dev/null) || FSTYPE=unknown
  [[ -z $FSTYPE ]] && FSTYPE=unknown
  return 0
}

# One continuous block of prose, word-wrapped to the screen and indented two.
# The color is a parameter because two voices use this same block: body text
# for the Data Mapping explainer, and the quieter question-text gray for a note
# that stands immediately above a prompt (nobase_note's voice).
prose() {   # text [color]
  local w line col=${2:-$C_TEXT}
  w=$(( $(disp_width) - 2 ))
  while IFS= read -r line; do
    printf '  %s%s%s\n' "$col" "$line" "$RESET"
  done < <(printf '%s\n' "$1" | fold -s -w "$w" | sed 's/[[:space:]]*$//')
  return 0
}
