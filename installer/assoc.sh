# ── assoc — the dynamic-variable "map" shim (shmenu's idiom, factored once) ──
# POSIX sh has no associative arrays; shmenu emulates them with eval-prefixed
# scalar variables (palette.sh's `_palette_ov_$role`, ord.sh's `_tuish_chr_N`).
# This is that idiom, extracted so droste's 37 `declare -A` maps share one
# implementation instead of 37 copies of the same eval.
#
# SAFETY, MEASURED NOT ASSUMED. The KEY becomes part of a variable NAME, so it
# is whitelisted to [a-zA-Z0-9_]; anything else returns 1 rather than eval'ing
# garbage. The VALUE is assigned and read back LITERALLY — eval never re-
# evaluates its contents. Verified in bash and dash: spaces, `;`, `$( )`,
# `$HOME`, backticks, quotes, `%` and `-n` all survive the round-trip, and a
# planted `$(touch /tmp/… )` creates nothing.
#
#   assoc_set MAP KEY VALUE   store; rc 0 / 1 (bad key)
#   assoc_get MAP KEY         print the value ('' when unset); rc 0 / 1
#   assoc_has MAP KEY         rc 0 when the key holds a non-empty value
#   assoc_keys MAP            print the map's keys, space-delimited ('' when none)
#
# MAP is always a literal identifier at the call site (BOX_NAME, ACTION, …).
# KEY is a box name, or a "box:label" spelling with `:` / `-` encoded to `_`.
if test -n "${_tuish_assoc_loaded:-}"; then return 0; fi
_tuish_assoc_loaded=1

assoc_set () {  # map key value
  case "$2" in ''|*[!a-zA-Z0-9_]*) return 1;; esac
  eval "$1_$2=\$3"
  # Register the key for enumeration (assoc_keys): a per-map, space-delimited
  # list, deduped, so a key re-set is not enumerated twice. palette.sh's
  # `_palette_names` idiom, per-map because the map name is a parameter.
  eval "_assoc_reg=\"\${_assoc_keys_$1:-}\""
  case " $_assoc_reg " in
    *" $2 "*) ;;
    *) _assoc_reg="$_assoc_reg $2"; eval "_assoc_keys_$1=\"\$_assoc_reg\"" ;;
  esac
  return 0
}

assoc_keys () {  # map → prints its keys, space-delimited ('' when none)
  eval "printf '%s' \"\${_assoc_keys_$1:-}\""
}

assoc_get () {  # map key → prints value ('' when unset)
  case "$2" in ''|*[!a-zA-Z0-9_]*) return 1;; esac
  eval "printf '%s' \"\${$1_$2:-}\""
  return 0
}

assoc_has () {  # map key → rc 0 when the key holds a non-empty value
  case "$2" in ''|*[!a-zA-Z0-9_]*) return 1;; esac
  eval "test -n \"\${$1_$2:-}\""
}
