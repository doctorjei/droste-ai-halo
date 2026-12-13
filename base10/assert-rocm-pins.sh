#!/usr/bin/env bash
# assert-rocm-pins.sh (base10/) — fail the BUILD if the ROCm stack is not exactly the pin,
# INCLUDING the per-arch device wheels.
#
# This is base/resolve/assert-rocm-pins.sh extended for the ROCm 10 wheel layout, and it is
# baked at the SAME in-image path (/opt/resources/resolve/assert-rocm-pins.sh) with the SAME
# calling convention, so a box converted onto the base10 images keeps its existing calls
# (`assert-rocm-pins.sh torch`, `... torch torchvision torchaudio`) and gets the new checks.
# Read the base/ copy's header for WHY the guard exists; it is not repeated here.
#
# WHAT IS NEW, AND THE FAILURE IT CLOSES. From ROCm 10 the GPU kernels ship in SEPARATE
# device wheels chosen by an install extra (`rocm[device-gfx1151]`, `torch[device-gfx1151]`).
# Install torch at the pinned version WITHOUT the extra and the version check passes, torch
# imports, reports a HIP build — and has no gfx1151 kernels. (Measured with uv against the
# index: `torch==2.14.0+rocm10.1.0` alone resolves no amd-torch-device-* wheel at all.)
# So each package now asserts its device wheels too, at the exact pin:
#   rocm         rocm, rocm-sdk-core, rocm-sdk-libraries,
#                rocm-sdk-device-$GFX_TARGET                    == ROCM_PIN
#   devel        rocm-sdk-devel                                 == ROCM_PIN
#   torch        torch, amd-torch-device-$GFX_TARGET,
#                amd-torch-device-$GFX_FAMILY                   == TORCH_VERSION
#   torchvision  torchvision, amd-torchvision-device-$GFX_TARGET == TORCHVISION_VERSION
#   torchaudio   torchaudio                                     == TORCHAUDIO_VERSION
#                (torchaudio publishes no device extra — none on the index, none in its
#                Requires-Dist — so there is nothing more to assert for it)
# Distribution names and versions are read from the wheels' own METADATA on the index (s97).
#
# `rocm` IS ALWAYS CHECKED, whatever is named: every image built from base10 carries the
# ROCm stack, and a later layer evicting the device wheel is the same quiet failure one
# level down. Naming it explicitly is allowed (that is how the runtime base asks for the
# ROCm stack alone) and is not checked twice.
#
# Usage: assert-rocm-pins.sh [package ...]   (package: rocm devel torch torchvision torchaudio)
#        no package named = torch torchvision torchaudio (as base/'s guard), plus rocm.
# Named packages MUST be installed and MUST match. Absent is a failure, not a skip.
set -euo pipefail

PINS=/etc/droste/rocm-version.env
[ -r "$PINS" ] || { printf 'assert-rocm-pins: %s not readable\n' "$PINS" >&2; exit 1; }
# shellcheck disable=SC1090
. "$PINS"

# ── The pin table ────────────────────────────────────────────────────────────
# One "distribution=version" word per line for each package. An empty pin field
# yields an empty version, which the loop below reports as "no pin recorded".
dists_for() {
    case "$1" in
        rocm)
            printf '%s\n' "rocm=${ROCM_PIN:-}" "rocm-sdk-core=${ROCM_PIN:-}" \
                "rocm-sdk-libraries=${ROCM_PIN:-}" \
                "rocm-sdk-device-${GFX_TARGET:-UNSET}=${ROCM_PIN:-}" ;;
        devel)
            printf '%s\n' "rocm-sdk-devel=${ROCM_PIN:-}" ;;
        torch)
            printf '%s\n' "torch=${TORCH_VERSION:-}" \
                "amd-torch-device-${GFX_TARGET:-UNSET}=${TORCH_VERSION:-}" \
                "amd-torch-device-${GFX_FAMILY:-UNSET}=${TORCH_VERSION:-}" ;;
        torchvision)
            printf '%s\n' "torchvision=${TORCHVISION_VERSION:-}" \
                "amd-torchvision-device-${GFX_TARGET:-UNSET}=${TORCHVISION_VERSION:-}" ;;
        torchaudio)
            printf '%s\n' "torchaudio=${TORCHAUDIO_VERSION:-}" ;;
        *)
            return 1 ;;
    esac
}

installed_for() {
    python3 - "$1" <<'PY' 2>/dev/null || true
import sys
try:
    import importlib.metadata as m
    print(m.version(sys.argv[1]))
except Exception:
    pass
PY
}

# ── Assert ───────────────────────────────────────────────────────────────────
[ "$#" -gt 0 ] || set -- torch torchvision torchaudio
rc=0
for pkg in rocm "$@"; do
    case "$pkg" in rocm) [ "${seen_rocm:-}" ] && continue; seen_rocm=1 ;; esac
    if ! table=$(dists_for "$pkg"); then
        printf 'assert-rocm-pins: unknown package %s (known: rocm devel torch torchvision torchaudio)\n' "$pkg" >&2
        rc=1
        continue
    fi
    while IFS='=' read -r dist want; do
        if [ -z "$want" ]; then
            printf 'assert-rocm-pins: no pin recorded for %s in %s\n' "$dist" "$PINS" >&2
            rc=1
            continue
        fi
        got=$(installed_for "$dist")
        if [ -z "$got" ]; then
            printf 'assert-rocm-pins: FAIL %s is NOT INSTALLED (pin: %s)\n' "$dist" "$want" >&2
            case "$dist" in *-device-*)
                printf 'assert-rocm-pins:      the device wheel carries the GPU kernels; it comes\n' >&2
                printf 'assert-rocm-pins:      from the [device-%s] install extra.\n' "${GFX_TARGET:-}" >&2 ;;
            esac
            rc=1
        elif [ "$got" != "$want" ]; then
            printf 'assert-rocm-pins: FAIL %s is %s, pin is %s\n' "$dist" "$got" "$want" >&2
            printf 'assert-rocm-pins:      something replaced the ROCm build. A wheel\n' >&2
            printf 'assert-rocm-pins:      without +rocm is a CPU/CUDA build: no GPU.\n' >&2
            rc=1
        else
            printf 'assert-rocm-pins: ok   %s %s\n' "$dist" "$got"
        fi
    done <<<"$table"
done
exit "$rc"
