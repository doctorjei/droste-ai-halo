# ── list — record lists for strings that may contain spaces ──────────────────
# POSIX sh has no indexed arrays. Two shapes replace them, both shmenu's own:
#
#   WORD LISTS — validated identifiers (box names): a plain space-separated
#   string. No helper; the idioms are
#       append   L="${L:+$L }$x"        iterate  for b in $L; do …
#       empty    [ -z "$L" ]            member   case " $L " in *" $x "*) …
#
#   RECORD LISTS — paths, file lines, raw argv: ONE string of records, each
#   terminated by RS (\036), form.sh's _tuish_q_recs idiom. Robust to spaces,
#   newlines and glob characters; no eval on the value, no IFS, no subshell.
#   Iterate with the strip loop (advance BEFORE the body, so `continue` works):
#       rest=$L
#       while [ -n "$rest" ]; do
#         item=${rest%%"$LIST_RS"*}; rest=${rest#*"$LIST_RS"}
#         …
#       done
#   Empty is [ -z "$L" ]. An empty RECORD is legal ("" followed by RS).
if test -n "${_tuish_list_loaded:-}"; then return 0; fi
_tuish_list_loaded=1

tuish_need ui

LIST_RS=$(printf '\036')

# list_add NAME VALUE — append one record to the record list in $NAME.
# 🚨 A VALUE HOLDING THE SEPARATOR WOULD SPLIT INTO TWO RECORDS, SILENTLY. It is
# refused loudly instead (form.sh refuses its separators the same way): no real
# path or argument carries \036, so the only way here is a value that is wrong.
list_add () {  # name value
  case "$2" in
    *"$LIST_RS"*) die "refusing a value that contains the record separator (\\036): $2" ;;
  esac
  eval "$1=\"\${$1}\$2\$LIST_RS\""
}
