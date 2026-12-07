# ── Image pull: podman REST API + one aggregated progress bar ────────────────
# `podman pull` draws its per-layer bars only on a tty, so ANY capture or filter
# of the CLI destroys exactly the progress that matters on multi-GB ROCm layers
# (and the old `grep -Ev 'skipped: already exists'` filter matched the tty
# wording, which is not what a piped pull emits — so it dropped nothing while
# silencing everything). The API reports byte counts regardless of tty: bring up
# a transient service, POST the Docker-compat /images/create, and aggregate the
# JSON stream into ONE line per image.
if test -n "${_tuish_pull_loaded:-}"; then return 0; fi
_tuish_pull_loaded=1

tuish_need ui execute

PULL_SOCK=""
PULL_SVC_PID=""

# ── What a dry run may say about the registry, and what it may not ──────────
# Three readers of ONE query, all of them dry-run-only: the size of the pull, the
# digests the registry resolved, and the verdict on the copy already here.
# ⚠️ THE SUBJECT IS `py/pull_manifest.py … digests`, ITS SECOND OUTPUT SHAPE —
# a mode the real pull path never asks for, precisely so that path keeps reading
# the bare blob map it always read. Nothing below may be called from it.
# 🚨 AND EVERY FAILURE STAYS SILENT, on the 8s budget the query already had. A
# registry in a mood must not fail a dry run and must not hang one; the answer is
# then "not compared", which is a true sentence, and never "behind", which would
# not be.

# " (4.7 GB)" from the blob map py/pull_manifest.py already returns, or "" when
# it returned nothing. ⚠️ IT IS THE DOWNLOAD SIZE, NOT THE ON-DISK SIZE: layers
# are compressed in the registry and are not once unpacked, so the sentence says
# "pull", which is the number this is true of.
dry_pull_size() {   # dry-manifest-json → " (N.N GB)" or ""
  local n
  n=$(printf '%s' "$1" | python3 -c '
import json, sys
try:
    b = json.load(sys.stdin)["blobs"]
    t = sum(v for v in b.values() if isinstance(v, int))
except Exception:
    sys.exit(0)
if t <= 0:
    sys.exit(0)
for unit in ("bytes", "KB", "MB", "GB"):
    if t < 1024 or unit == "GB":
        break
    t /= 1024.0
sys.stdout.write("%.1f %s" % (t, unit) if unit != "bytes" else "%d bytes" % t)
' 2>/dev/null) || n=""
  [[ -n $n ]] && printf ' (%s)' "$n"
  return 0
}

# The registry-side digests, one per line, or nothing at all.
dry_pull_digests() {   # dry-manifest-json → sha256:… per line
  printf '%s' "$1" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)["digests"]
except Exception:
    sys.exit(0)
for x in d:
    if isinstance(x, str) and x:
        sys.stdout.write(x + "\n")
' 2>/dev/null || :
  return 0
}

# ── Is the copy on this machine current? (the one piece of §7.2 that was named
#    rather than faked until s84) ────────────────────────────────────────────
# 🚨 THE ANSWER IS THREE-WAY, AND THE THIRD VALUE IS THE WHOLE POINT. "Behind" is
# a claim about the user's disk that sends them into a multi-GB download, so it
# is said only when BOTH sides produced a digest and none of them matched.
# Anything else — the registry did not answer, the runtime reports no digest, the
# image is not here — is NOT COMPARED, which is what this said before it could
# compare at all. ⭐ A false "your copy is behind" is exactly the overclaim §0 of
# the plan forbids, and the failure mode is silent: nothing breaks, the user just
# re-downloads what they already had.
# ⭐ IT ASKS FOR EVERY DIGEST THE LOCAL COPY REPORTS AND ACCEPTS A MATCH ON ANY OF
# THEM. A multi-arch repo resolves to an INDEX digest and to this machine's
# SUB-MANIFEST digest; `.Digest` and `RepoDigests` are two different answers a
# runtime may hold, and which one is recorded is not ours to predict. Matching on
# any is right because the question is "did this copy come from what the tag
# names now", and any single agreement answers it yes.
# ⚠️ `image inspect` IS A READ and must stay unwrapped — a rehearsal that cannot
# look at the world cannot rehearse. It is also the only podman call here: this
# never pulls, and it never asks the registry a second time.
dry_local_current() {   # img dry-manifest-json → 0 current, 1 behind, 2 not compared
  local raw tok want bag=""
  raw=$("$RUNTIME" image inspect --format \
        '{{.Digest}}{{range .RepoDigests}} {{.}}{{end}}' "$1" 2>/dev/null) || raw=""
  # RepoDigests are spelled `repo@sha256:…` and .Digest is the bare digest, so
  # the tail after an @ is the token in both cases.
  for tok in $raw; do
    case "$tok" in *sha256:*) bag="$bag ${tok##*@}" ;; esac
  done
  [[ -n $bag ]] || return 2
  want=$(dry_pull_digests "$2")
  [[ -n $want ]] || return 2
  while IFS= read -r tok; do
    if [[ -n $tok && " $bag " == *" $tok "* ]]; then return 0; fi
  done <<<"$want"
  return 1
}

pull_service_stop() {
  # Nothing to stop and no socket to remove: pull_service_start never ran. The
  # emptiness tests below already made this true, but saying it outright is what
  # lets the checker see it — an invariant only a human can follow is one the
  # next edit breaks silently.
  dry::on && return 0
  [[ -n $PULL_SVC_PID ]] && kill "$PULL_SVC_PID" 2>/dev/null
  [[ -n $PULL_SOCK ]] && rm -f "$PULL_SOCK" 2>/dev/null
  PULL_SVC_PID="" PULL_SOCK=""
  return 0
}

# Unique socket per run, in the runtime dir (never /tmp when we can help it).
pull_service_start() {   # log → 0 once the socket is live
  local log=$1 i
  # The API service exists ONLY to carry a pull's byte stream, and a dry run
  # performs no pull — so it starts no service and creates no socket. Returning
  # success is right: the caller reads this as "the pull mechanism is available",
  # and a dry run that reported it broken would send the user chasing a failure
  # that is not there.
  dry::on && return 0
  PULL_SOCK=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/droste-pull-$$.sock
  rm -f "$PULL_SOCK" 2>/dev/null || :
  "${RUNTIME:-podman}" system service --time=0 "unix://$PULL_SOCK" >>"$log" 2>&1 &
  PULL_SVC_PID=$!
  trap pull_service_stop EXIT
  for (( i = 0; i < 100; i = i + 1 )); do
    [[ -S $PULL_SOCK ]] && return 0
    # A service that died says so above this line, in its own words.
    if ! kill -0 "$PULL_SVC_PID" 2>/dev/null; then
      printf 'the API service exited before creating %s\n' "$PULL_SOCK" >>"$log"
      pull_service_stop
      return 1
    fi
    sleep 0.1
  done
  printf 'no API socket at %s after 10s\n' "$PULL_SOCK" >>"$log"
  pull_service_stop
  return 1
}

# Where the denominator comes from. A layer exists to the aggregator only once
# its first "Downloading" event arrives, and podman pulls about six of them at a
# time, so a total summed from what has been announced so far climbs every time
# another layer starts — the percentage sags backwards while the bytes go
# forwards. The stream never says how big the image is; the registry does. Ask
# it first and the total is known before the first byte lands.
#
# This runs on stdlib urllib alone: preflight promises bash, curl and python3
# and nothing else, so no skopeo, no jq, no second HTTP client. Every failure is
# deliberately silent — empty output means "no manifest", which the aggregator
# reads as "keep estimating" rather than as a reason to fail a pull that would
# otherwise have worked. The whole errand is on an 8s budget for the same
# reason: a registry that is slow to answer must not delay the download.
_pull_manifest_py() {
  cat <<'PY'
#@embed py/pull_manifest.py
PY
}

# The aggregator. Reads the /images/create JSON stream on stdin, sums every
# layer's progressDetail, and repaints ONE line; cached ("Already exists")
# layers count as complete and print nothing of their own. It leaves the cursor
# on that line WITHOUT a newline — the caller's status line overwrites it.
#
# The blob map from _pull_manifest_py arrives as a seventh argument and decides
# which of two modes it runs in: with one, the total is fixed for the life of
# the pull and the percentage only ever climbs; without one (or after the map
# turns out not to describe this stream), it falls back to the running sum and
# says so by printing the total with a "~".
#
# In --ascii there is no cursor to move, so the same two modes are drawn
# APPEND-ONLY instead (Jei's s39 spec): a header line, then either one "#" per
# percent across two 50-mark rows, or — when the manifest came back empty — one
# dot per elapsed minute, each row closing with its own (elapsed, bytes). That
# block stands in for the caller's status line, so it reports back the column it
# stopped on and the caller pads from there to the [OK] tag.
_pull_progress_py() {
  cat <<'PY'
#@embed py/pull_progress.py
PY
}

pull_image() {   # box → 0 on success (draws the bar; caller draws the status)
  local box=$1 img repo tag short log manifest colf stf col cur rc=0 st
  img="${IMAGE_PREFIX}${box}${IMAGE_SUFFIX}"
  repo=${img%:*} tag=${img##*:}
  # The bar is labelled with the image, not with the registry and owner that
  # every one of these images shares: the tail reserves 25 columns now that it
  # has to fit both a fixed total and an estimated one, and on an 80-column
  # terminal the difference between the full ref and this is the difference
  # between a bar and no bar. Stripping through the last slash keeps that true
  # for any prefix. The ref in full is in the step log, which is where anyone
  # asking WHICH registry is already looking.
  short=${repo##*/}
  log=$(step_log pull "$box")
  : > "$log"
  # 🏁 A DRY RUN NEVER PULLS — IT QUERIES (Jei, s79, amending his own earlier
  # "pull only if needed" minutes later: "could we avoid pulling an image
  # entirely with a dry run?"). A pull writes ~14 GB, which is exactly the
  # surprise this flag exists to prevent; the manifest answers existence and
  # size for a few KB of HTTP.
  # ⭐ THE QUERY IS THE ONE ALREADY IN THIS FILE. py/pull_manifest.py resolves the
  # index, picks this machine's architecture and hands back digest→size for every
  # blob — which is a pull size, summed. Building a second manifest reader beside
  # it is the mistake s78 and s79 each made once.
  # ✅ AND IT ANSWERS THE LOCAL-COPY QUESTION TOO, AS OF s84 — the last piece of
  # §7.2, which until then was NAMED rather than faked. The helper prints the
  # resolved digests when asked for them (`digests`, a mode the real pull path
  # never passes), and they are compared against every digest this machine's copy
  # reports. ⚠️ THE COMPARISON REFUSES TO GUESS: it says "behind" only when both
  # sides produced a digest and none agreed, and "not compared" otherwise — a
  # false "your copy is behind" is a multi-GB download nobody needed, which is the
  # overclaim §0 forbids. → plans/installer-dry-run-s75.md §7.2.
  if dry::on; then
    manifest=$(python3 -c "$(_pull_manifest_py)" "$repo" "$tag" digests 2>/dev/null) \
      || manifest=""
    if [[ -n $manifest ]]; then
      dry::would "pull $img$(dry_pull_size "$manifest")"
    else
      dry::would "pull $img (the registry did not answer, so its size is unknown)"
    fi
    if [[ -n ${RUNTIME:-} ]] && "$RUNTIME" image exists "$img" 2>/dev/null; then
      cur=0; dry_local_current "$img" "$manifest" || cur=$?
      case $cur in
        0) dry::sim "a copy of $img as already present locally (it appears current)" ;;
        1) dry::sim "a copy of $img as already present locally (it appears to be behind the registry, so a real pull would fetch a newer image)" ;;
        *) dry::sim "a copy of $img as already present locally (not compared with the registry)" ;;
      esac
    fi
    return 0
  fi
  # Ask the registry how big this image is before asking podman to fetch it, so
  # the bar has a denominator that does not move. It is allowed to come back
  # empty (offline, private repo, a registry in a mood) — that is the estimating
  # mode, not an error — so its complaint goes to the log and its exit status is
  # ignored here as it is there.
  manifest=$(python3 -c "$(_pull_manifest_py)" "$repo" "$tag" 2>>"$log") \
    || manifest=""
  # Where the --ascii block reports the column it stopped on. Beside the step
  # log because that path is already per-box and already disposable.
  colf="$log.col"
  # 🚨 SIMPLE TAKES THE TEXT BAR, NOT NO BAR -- the spec allows either ("better to
  # eliminate it, but if that is gonna be a big refactor, just the text version is
  # fine") and L4 chooses text, for the population that asks for --simple: it is
  # the piping/logging one, and a multi-GB pull that prints NOTHING for ten minutes
  # is the worst reading of "simple" available. The append-only drawing is already
  # what a default simple run gets, since simple arises from --no-repaint.
  # ⚠️ SIMPLE WINS OVER REPAINT HERE, and that is not the cascade being violated:
  # the drawn bar is a DRAWING, which is level 3's subject, while level 2 only says
  # whether \r MAY be used. So --repaint --simple gets the text form -- permission
  # to redraw is not a reason to draw something simple mode has removed.
  PULL_PLAIN=$(( 1 - REPAINT ))
  [[ $SIMPLE -eq 1 ]] && PULL_PLAIN=1
  # Where curl leaves its exit status. A pipeline reports only its LAST stage,
  # and the aggregator exits 0 on a stream that was cut off after some progress
  # arrived — so a dropped connection is caught by curl's status or not at all.
  # The stream cannot be buffered first (it IS the progress bar), so the status
  # comes out through this file instead. Same rule as before: the aggregator's
  # failure wins, curl's counts only when the aggregator succeeded.
  stf="$log.rc"
  rm -f "$colf" "$stf"
  # -N (--no-buffer): without it curl hands the JSON stream over in ~16 KB
  # blocks, so the aggregator below repaints in lurches no matter how often the
  # API reports. It is the whole "the bar only moves every few seconds" fix.
  { st=0
    curl -fsS -N --unix-socket "$PULL_SOCK" -X POST \
         "http://d/v1.40/images/create?fromImage=$repo&tag=$tag" 2>>"$log" \
      || st=$?
    printf '%s\n' "$st" > "$stf"; } \
    | python3 -c "$(_pull_progress_py)" \
        "$short..." "$(disp_width)" "$BAR_F" "$BAR_E" "$PULL_PLAIN" "$manifest" \
        "$short..." "$STATUS_W" "$colf" \
        2>>"$log" \
    || rc=$?
  if [[ $rc -eq 0 ]]; then
    read -r rc 2>/dev/null < "$stf" || rc=1
  fi
  rm -f "$stf"
  # --ascii drew its own block in place of the status line the caller would have
  # opened, and left the cursor mid-row: hand the tag the column it stopped on
  # (as a name-column offset, which is what status_head pads from) so [OK] still
  # lands in the tag column. No file means nothing was drawn — leave the line
  # closed and let status_head draw the head itself.
  # 🚨 KEYED TO REPAINT, NOT TO ESCAPES (s66). The append-only drawing exists
  # because the bar cannot be redrawn in place -- which is what $REPAINT answers.
  # Asking $ANSI got the right answer only while the two moved together; a
  # terminal with no escapes can still repaint with \r, and a pipe cannot repaint
  # even when escapes are allowed. The no-repaint case gets the simple ASCII bar.
  if [[ $REPAINT -eq 0 && -s $colf ]] && read -r col < "$colf"; then
    STATUS_COL=$(( col - 2 )); [[ $STATUS_COL -lt 0 ]] && STATUS_COL=0
    STATUS_NAME="$short..."
    STATUS_OPEN=1
  fi
  rm -f "$colf"
  return $rc
}

