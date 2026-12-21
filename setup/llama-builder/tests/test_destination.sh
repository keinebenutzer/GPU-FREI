#!/usr/bin/env bash
# Test für Task 2: Ziel-Logik (resolve_destination) von llama-builder.sh
# Asserts (aus docs/PLAN.md):
#   (a) ohne Override                       -> INI-Wert (CPU)
#   (b) mit LLAMA_DEST=GPU-CUDA             -> GPU-CUDA
#   (c) mit --destination GPU-VULKAN        -> GPU-VULKAN (CLI gewinnt gegen Env UND INI)
#   (d) mit ungültigem Wert FOO             -> Exit 2
set -u

SKRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKRIPT="$SKRIPT_DIR/llama-builder.sh"

if [[ ! -f "$SKRIPT" ]]; then
    echo "FAIL: $SKRIPT existiert nicht — Task 2 noch nicht implementiert."
    exit 1
fi

TMP_TEST="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST"' EXIT

INI="$TMP_TEST/test.ini"
cat > "$INI" <<'EOF'
[build]
destination = CPU
cuda_arch =
base_ref = master
repo_url = https://github.com/ggml-org/llama.cpp

[models]
EOF

FEHLER=0
ok()   { echo "  OK:   $1"; }
fail() { echo "  FAIL: $1"; FEHLER=1; }

export LLAMA_BUILDER_INI="$INI"
# shellcheck source=/dev/null
source "$SKRIPT"
set +e

BUILDER_ARGS=()

# (a) ohne Override -> INI-Wert
unset LLAMA_DEST
wert="$(resolve_destination)"
[[ "$wert" == "CPU" ]] && ok "(a) ohne Override -> CPU (INI)" || fail "(a) lieferte '$wert'"

# (b) Env-Override
export LLAMA_DEST=GPU-CUDA
wert="$(resolve_destination)"
[[ "$wert" == "GPU-CUDA" ]] && ok "(b) LLAMA_DEST=GPU-CUDA -> GPU-CUDA" || fail "(b) lieferte '$wert'"
unset LLAMA_DEST

# (c) CLI-Override gewinnt gegen Env und INI
export LLAMA_DEST=GPU-CUDA
BUILDER_ARGS=(--destination GPU-VULKAN)
wert="$(resolve_destination)"
[[ "$wert" == "GPU-VULKAN" ]] && ok "(c) --destination GPU-VULKAN gewinnt (CLI > Env > INI)" || fail "(c) lieferte '$wert'"
BUILDER_ARGS=()
unset LLAMA_DEST

# (d) ungültiger CLI-Wert -> Exit 2
BUILDER_ARGS=(--destination FOO)
ausgabe="$(resolve_destination 2>&1)"; rc=$?
BUILDER_ARGS=()
[[ $rc -eq 2 ]] && ok "(d) --destination FOO -> Exit 2" || fail "(d) lieferte Exit $rc (Ausgabe: $ausgabe)"
[[ "$ausgabe" == *FOO* ]] && ok "(d) Fehlermeldung nennt den ungültigen Wert" || fail "(d) Meldung nennt Wert nicht: '$ausgabe'"

# (e) ungültiger Env-Wert -> Exit 2
export LLAMA_DEST=FOO
ausgabe="$(resolve_destination 2>&1)"; rc=$?
unset LLAMA_DEST
[[ $rc -eq 2 ]] && ok "(e) LLAMA_DEST=FOO -> Exit 2" || fail "(e) lieferte Exit $rc (Ausgabe: $ausgabe)"

# (f) --destination ohne Wert -> Exit 2 (Usage)
BUILDER_ARGS=(--destination)
ausgabe="$(resolve_destination 2>&1)"; rc=$?
BUILDER_ARGS=()
[[ $rc -eq 2 ]] && ok "(f) --destination ohne Wert -> Exit 2" || fail "(f) lieferte Exit $rc (Ausgabe: $ausgabe)"

# (g) Inline-Kommentar im Wert (README/Plan-Beispiele zeigen 'destination = CPU   # ...'):
#     der Wert muss bei '#' abgeschnitten werden, sonst Exit 2.
printf '[build]\ndestination = CPU   # Kommentar im Wert\n\n[models]\n' > "$INI"
wert="$(resolve_destination)"
[[ "$wert" == "CPU" ]] && ok "(g) Inline-Kommentar im Wert wird abgeschnitten" || fail "(g) lieferte '$wert'"
printf '[build]\ndestination = GPU-CUDA ; Strichpunkt-Kommentar\n\n[models]\n' > "$INI"
wert="$(resolve_destination)"
[[ "$wert" == "GPU-CUDA" ]] && ok "(g) '-Kommentar im Wert wird abgeschnitten" || fail "(g) lieferte '$wert'"
printf '[build]\ndestination = CPU\n\n[models]\n' > "$INI"

if [[ $FEHLER -eq 0 ]]; then
    echo "PASS: test_destination.sh"
    exit 0
else
    echo "FAIL: test_destination.sh"
    exit 1
fi