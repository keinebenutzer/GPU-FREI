#!/usr/bin/env bash
# Test für build(): Ziel-Mapping der cmake-Flags (Review-Fund: build() war ungetestet,
# und Zielwechsel konnte GGML_CUDA=ON im Cache lassen, weil nur die neue Flag gesetzt wurde).
# cmake wird im Test durch eine Funktion verdeckt, die ihre Argumente aufzeichnet.
set -u

SKRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKRIPT="$SKRIPT_DIR/llama-builder.sh"

if [[ ! -f "$SKRIPT" ]]; then
    echo "FAIL: $SKRIPT existiert nicht."
    exit 1
fi

TMP_TEST="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST"' EXIT

FEHLER=0
ok()   { echo "  OK:   $1"; }
fail() { echo "  FAIL: $1"; FEHLER=1; }

export LLAMA_BUILDER_INI="$TMP_TEST/test.ini"
printf '[build]\ndestination = CPU\n\n[models]\n' > "$LLAMA_BUILDER_INI"
# shellcheck source=/dev/null
source "$SKRIPT"
set +e

# cmake-Attrappe: zeichnet jede Konfiguration (Zeile 1: cmake -S ...) auf
CMAKE_LOG="$TMP_TEST/cmake.log"
cmake() {
    printf '%s\n' "$*" >> "$CMAKE_LOG"
    return 0
}

flags_fuer() {  # $1=dest $2=cuda_arch
    : > "$CMAKE_LOG"
    build "$TMP_TEST/clone" "$1" "$2" >/dev/null 2>&1
    head -n 1 "$CMAKE_LOG"
}

f="$(flags_fuer CPU "")"
[[ "$f" == *"-DGGML_CUDA=OFF"* && "$f" == *"-DGGML_VULKAN=OFF"* ]] \
    && ok "CPU: CUDA=OFF und VULKAN=OFF" || fail "CPU-Flags: $f"

f="$(flags_fuer GPU-CUDA "")"
[[ "$f" == *"-DGGML_CUDA=ON"* && "$f" == *"-DGGML_VULKAN=OFF"* ]] \
    && ok "GPU-CUDA: CUDA=ON, VULKAN explizit OFF (Cache-wechselsicher)" || fail "GPU-CUDA-Flags: $f"

f="$(flags_fuer GPU-CUDA 86)"
[[ "$f" == *"-DCMAKE_CUDA_ARCHITECTURES=86"* ]] \
    && ok "GPU-CUDA + cuda_arch=86: Arch-Flag gesetzt" || fail "GPU-CUDA+arch-Flags: $f"

f="$(flags_fuer GPU-VULKAN "")"
[[ "$f" == *"-DGGML_VULKAN=ON"* && "$f" == *"-DGGML_CUDA=OFF"* ]] \
    && ok "GPU-VULKAN: VULKAN=ON, CUDA explizit OFF" || fail "GPU-VULKAN-Flags: $f"

if [[ $FEHLER -eq 0 ]]; then
    echo "PASS: test_build_mapping.sh"
    exit 0
else
    echo "FAIL: test_build_mapping.sh"
    exit 1
fi