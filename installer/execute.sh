# ── Executing-section output ─────────────────────────────────────────────────
# Every line the Executing section prints comes from one of these four helpers,
# and NOTHING a tool writes reaches the screen: podman's and distrobox's own
# chatter is captured to a log (see step_log) and only its tail is shown, and
# only on failure. The section is the one place the installer speaks while
# something slow is happening, so it stays a fixed, readable shape.

# Underlined bright-white group header; the blank line above it is part of it.
if test -n "${_tuish_execute_loaded:-}"; then return 0; fi
_tuish_execute_loaded=1

tuish_need ui contract

exec_hdr() { printf '\n  %s%s%s\n' "$C_EXH" "$1" "$RESET"; }

# One emitted file name, italic light gray.
exec_file() { printf '  %s%s%s\n' "$C_FILE" "$1" "$RESET"; }

# Width of the name column in [OK]/[ERROR] status lines: the longest name of
# the WHOLE Executing section plus a three-space gap, clamped so the tag still
# lands inside the terminal (a name longer than that simply pushes the tag
# right). Three, not five: it pulls the image lines back under 60 columns
# (Jei s34), and one width for every group aligns Creating Boxes with Pulling
# Images instead of letting each group find its own column.
STATUS_W=0
status_width() {   # name...
  local n max=0 w avail
  for n in "$@"; do [[ ${#n} -gt $max ]] && max=${#n}; done
  w=$(( max + 3 ))
  avail=$(( $(disp_width) - 2 - 7 ))    # indent + "[ERROR]"
  [[ $w -gt $avail ]] && w=$avail
  [[ $w -lt 1 ]] && w=1
  STATUS_W=$w
  return 0
}

# WHERE THE IN-PROGRESS TEXT SITS. It used to start in the tag column, so a
# frame like "removing old (999s)" ran 15 columns PAST the end of [OK] (Jei,
# live test). It now starts TICK_BACK columns left of the tag, which keeps the
# widest realistic frame inside the tag's own right edge:
#   tag column      = 2 + STATUS_W          ("  " indent + the name column)
#   [OK] ends at      2 + STATUS_W + 4      ([ERROR] is 3 wider)
#   widest frame    = "removing old (999s)" = 19
#   22 back         ⇒ ends 2 + STATUS_W - 3, i.e. 7 short of [OK]'s end.
# Two guards keep that true for every real name and terminal:
#   FLOOR — never left of the name + one space (the pad would stop working and
#           the frame would push RIGHT instead). Of the real names only
#           "droste-finetuning-halo-server..." (32) reaches it, and only by 2
#           columns: that one line ticks 20 back rather than 22.
#   CAP   — never so far right that the frame could pass [OK]'s end anyway (a
#           narrow terminal clamps STATUS_W, which moves the tag left).
# The column is the same for every phase (only the CAP looks at the text), so
# the phase words line up with each other as well as under the tag.
TICK_BACK=22
TICK_PHASE="removing old"    # the widest phase word: it sizes the shared column
tick_col() {   # phase elapsed → column, relative to the two-space indent
  local need col room floor
  need=$(( ${#1} + ${#2} + 4 ))          # "<phase> (<el>s)"
  col=$(( STATUS_W - TICK_BACK ))
  room=$(( STATUS_W + 4 - need ))        # right edge of the [OK] tag
  [[ $col -gt $room ]] && col=$room
  floor=$(( ${#STATUS_NAME} + 1 ))
  [[ $col -lt $floor ]] && col=$floor
  [[ $col -lt 0 ]] && col=0
  printf '%s' "$col"
}

# A STATUS LINE HAS A LIFETIME, not just an ending: it opens the moment the
# work starts (so a slow step can never be mistaken for a hang), is repainted
# while the work runs, and is completed in place by the [OK]/[ERROR] tag.
#
#   status_start <name>          "  <name>...            "   (no newline)
#   run_step <phase> <log> cmd…  "  <name>...   creating (7s)"  ~1/s
#   status_ok/status_err <name>  "  <name>...            [OK]"
#
# In --ascii there is no repaint plumbing (CR/EL are empty), so the line is
# closed at each transition instead: one line per phase as it begins, then the
# completion line. Never a per-second frame there — that would spam a log.
STATUS_OPEN=0     # 1 = a partial (unterminated) status line is on screen
STATUS_NAME=""    # what that line names, for the repaints
STATUS_COL=0      # how far that partial line was padded (the ticker column)

# The open line stops at the TICKER column, not the tag column: in --ascii
# there is no way back, so whatever prints next (a phase word, or the padding
# up to the tag) has to start from a column that leaves room for it.
status_start() {   # name
  STATUS_NAME=$1
  STATUS_COL=$(tick_col "$TICK_PHASE" "")
  printf '  %s%-*s%s' "$C_TEXT" "$STATUS_COL" "$1" "$RESET"
  STATUS_OPEN=1
  return 0
}

# The head of a completed line: repainted from column 0 when the terminal can
# do that; otherwise the open line is simply padded the rest of the way to the
# tag column (or drawn whole, when nothing opened it).
status_head() {   # name
  local n
  # 🚨 THE PREDICATE IS THE MODE, NOT THE CHARACTER (s66). This used to read
  # `[[ -n $CR ]]`, which worked only while --ascii blanked CR along with the
  # escapes. It does not any more: \r is a control character the ASCII contract
  # explicitly permits, so it keeps its value and only the ESCAPES are dropped.
  # Testing CR here would now take the repaint path with $EL empty -- back to
  # column 0, overwrite, never erase -- and a shorter line would leave the tail
  # of the longer one behind it. Ask about the capability instead.
  # 🚨 AND THE CAPABILITY IS $REPAINT, NOT $ANSI (s66). Redrawing needs only \r,
  # which every terminal handles -- measured on a deliberately limited xterm. What
  # it really needs is a LIVE TERMINAL to redraw on, which is what REPAINT asks.
  if [[ $REPAINT -eq 1 ]]; then
    printf '%s  %s%-*s%s' "$CR" "$C_TEXT" "$STATUS_W" "$1" "$RESET"
  elif [[ $STATUS_OPEN -eq 1 ]]; then
    n=$(( STATUS_W - STATUS_COL )); [[ $n -lt 1 ]] && n=1
    printf '%*s' "$n" ""
  else
    printf '  %s%-*s%s' "$C_TEXT" "$STATUS_W" "$1" "$RESET"
  fi
  STATUS_OPEN=0
  return 0
}

# erase_tail — wipe whatever the widest earlier frame left to the right.
# 🚨 TWO MECHANISMS, BECAUSE ONLY ONE OF THEM IS AN ESCAPE. With escapes we send
# $EL ($'\e[K', Erase in Line). Without them we SPACE-PAD to the widest frame
# written since this line opened, which erases exactly as well and costs only
# printable characters -- so a non-ANSI terminal repaints properly instead of
# falling back to append-only. ⭐ Jei's observation (s66): the erase is a
# convenience of ANSI, not a requirement of repainting.
# ⚠️ STATUS_MAXW IS TRACKED, NOT GUESSED. The ticker only ever grows (the elapsed
# count gains digits) while the COMPLETED line is shorter, so the tail to wipe is
# the difference between the two -- and nothing else knows that number.
STATUS_MAXW=0
erase_tail() {   # width-just-written
  local n
  if [[ -n $EL ]]; then printf '%s' "$EL"; return 0; fi
  n=$(( STATUS_MAXW - $1 ))
  [[ $n -gt 0 ]] && printf '%*s' "$n" ""
  STATUS_MAXW=0
  return 0
}
status_ok() {   # name
  status_head "$1"
  # 2 indent + STATUS_W name + 4 for "[OK]" is what this line occupies.
  printf '%s[%s%s%s]%s' "$C_OKB" "$C_OK" "OK" "$C_OKB" "$RESET"
  erase_tail $(( 2 + STATUS_W + 4 ))
  printf '\n'
}

# Failure: the tag, then the LAST THREE captured lines (enough to name the
# cause), then where the whole capture lives. Raw tool output is never streamed.
status_err() {   # name log-path
  local name=$1 log=$2 line
  status_head "$name"
  printf '%s[%s%s%s]%s' "$C_BADB" "$C_ERR" "ERROR" "$C_BADB" "$RESET"
  erase_tail $(( 2 + STATUS_W + 7 ))
  printf '\n'
  while IFS= read -r line; do
    [[ -z $line ]] && continue
    printf '    %s%s%s\n' "$C_TEXT" "$line" "$RESET"
  done < <(tail -n 3 "$log" 2>/dev/null)
  printf '  %sfull log: %s%s\n' "$C_FILE" "$(emit_spelled "$log")" "$RESET"
  return 0
}

# ONE slow child, run under a live "<phase> (Ns)" ticker.
#   run_step <phase> <log> <command…>   → the command's exit status
# The child's stdout AND stderr go to <log> exactly as they did when these
# commands ran in the foreground; only the parent paints. Creation has no byte
# stream to measure, so the ticker says what is happening and how long it has
# been happening rather than pretending to know a percentage.
#
# Poll at 4 Hz, repaint at 1 Hz: the repaint rate is what the reader wants, the
# poll rate is how quickly the [OK] lands once the child is done. A step that
# finishes inside the first second never paints a frame at all — the completion
# simply overwrites the line status_start opened.
run_step() {   # phase log command...
  local phase=$1 log=$2 pid rc=0 t0 el shown=-1 col _w
  shift 2
  # 🚨 NOTHING IS RUN THROUGH HERE IN A DRY RUN. Every phase that drives a step
  # describes itself and returns before reaching one, so this is unreachable —
  # and it is guarded anyway, because "unreachable" is a property of today's
  # callers and this function executes an ARBITRARY command with the caller's
  # privileges. ⭐ It is also what lets check-installer-dryrun.sh see that the
  # two `>>"$log"` redirects below cannot fire: the log comes in as a PARAMETER,
  # so the checker cannot trace it back to step_log's /dev/null the way it can
  # everywhere else.
  # ⚠️ SILENT ON PURPOSE: the phase above already printed its own WOULD DO line,
  # and a second one here would describe the same action twice in the installer's
  # own vocabulary ("creating", "stopping") rather than the user's.
  dry::on && return 0
  if [[ $REPAINT -eq 0 ]]; then
    # cannot redraw in place: announce the phase on its own line, no ticker. Same column as
    # the repainting mode uses, so the two read alike.
    col=$(tick_col "$phase" "")
    if [[ $STATUS_OPEN -eq 1 ]]; then
      # status_start already padded to that column: the phase lands on it.
      printf '%s%s%s\n' "$C_SVC" "$phase" "$RESET"
      STATUS_OPEN=0
    else
      printf '  %s%-*s%s%s%s%s\n' "$C_TEXT" "$col" "$STATUS_NAME" "$RESET" \
        "$C_SVC" "$phase" "$RESET"
    fi
    "$@" >>"$log" 2>&1 || rc=$?
    return $rc
  fi
  "$@" >>"$log" 2>&1 &
  pid=$!
  t0=$SECONDS
  while kill -0 "$pid" 2>/dev/null; do
    el=$(( SECONDS - t0 ))
    if [[ $el -gt $shown ]]; then
      shown=$el
      col=$(tick_col "$phase" "$el")
      # Record how wide this frame is BEFORE drawing it: erase_tail pads the
      # completed line out to the widest frame, and only this loop knows it.
      # 2 indent + padded name + a space + the phase word + " (Ns)".
      _w=$(( 2 + col + 1 + ${#phase} + 3 + ${#el} ))
      [[ $_w -gt $STATUS_MAXW ]] && STATUS_MAXW=$_w
      printf '%s  %s%-*s%s%s%s (%ss)%s' "$CR" "$C_TEXT" "$col" "$STATUS_NAME" \
        "$RESET" "$C_SVC" "$phase" "$el" "$EL"
    fi
    sleep 0.25
  done
  wait "$pid" || rc=$?
  return $rc
}

# Per-step capture file in `sys_logs` under step_log_root — the elected data
# base if there is one, else the data root while $DROSTE_CONFIG sits inside the
# XDG config tree, else $DROSTE_CONFIG itself. ⚠️ IT WAS "$EMIT_DIR/logs" AND
# THAT BECAME WRONG THE DAY THE ROOTS SPLIT: with a default config root of
# ~/.config/droste it spelled ~/.config/droste/logs, and logs are not config.
# ⭐ `sys_logs`, NOT `logs`: a box's own serve log is <program>/logs/<box>-serve.log,
# and two droste-owned directories both called `logs` is a question the path
# itself should answer. The rule and its reasons live on step_log_root in the
# contract section; this is only its first caller.
# Falls back to the temp dir if that directory cannot be made, so a failed pull
# still has somewhere to say why.
# The log is the installer's OWN artifact and is opened by a dozen writers, so
# this hands back a RESOLVED path — the one place a stored spelling is
# deliberately left behind. emit_spelled puts the user's spelling of that root
# back on the front for the one line that shows one.
step_log() {   # step name → path
  local d
  # 🚨 /dev/null UNDER A DRY RUN, AND THIS IS THE ONE PLACE THE RULE WOULD HAVE
  # LEAKED. This directory is under a root the USER named or the basedir spec
  # chose — not invisible /tmp scratch — so a dry run that created it would
  # leave files
  # exactly where the user would notice, on a run that promised to change
  # nothing. ⭐ Handing back /dev/null rather than adding a carve-out keeps every
  # caller unchanged: `: > "$log"`, `>>"$log"` and `tail` all behave, and the
  # checker never has to learn about an exempt writer. A list of exemptions is
  # what rots; there is no list.
  # ⚠️ Nothing is lost by it: a dry run runs no step, so there is no output a
  # step log could have captured.
  if dry::on; then printf '/dev/null'; return 0; fi
  d=$(fs_path "$(step_log_root)")/sys_logs
  mkdir -p "$d" 2>/dev/null || d=${TMPDIR:-/tmp}
  printf '%s/%s-%s.log' "$d" "$1" "$2"
}

# ⚠️ THE NAME PREDATES THE SPLIT: it says "emit" because the step logs used to
# live under the emit dir, and its one caller has always been the failed-step
# line that shows a log path. Renaming it is a rename, and a rename never rides
# along with a behavior change — so the body follows step_log_root and the name
# waits for a commit of its own.
emit_spelled() {   # resolved path under the step-log root → the user's spelling
  local p=$1 real root
  root=$(step_log_root)
  real=$(fs_path "$root")
  if [[ $p == "$real"/* ]]; then printf '%s/%s' "$root" "${p#"$real"/}"
  else printf '%s' "$p"; fi
}

