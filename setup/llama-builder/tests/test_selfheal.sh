#!/usr/bin/env bash
# Test für Task 4: Self-Healing-Check (model_marker_files + model_is_native)
# Asserts (aus docs/PLAN.md):
#   Fixture: Commit M legt src/models/bienenelfe1.cpp + src/llama-arch.cpp-Eintrag an,
#   Commit T fasst nur Tests an.
#   (a) model_is_native bei vorhandenem Baum  -> exit 0  (falsch-positiv-Fall abgedeckt)
#   (b) model_is_native bei Baum OHNE Datei   -> exit 1  (falsch-negativ-Fall abgedeckt)
#   (c) model_marker_files listet src/models/bienenelfe1.cpp
set -u

SKRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKRIPT="$SKRIPT_DIR/llama-builder.sh"

if [[ ! -f "$SKRIPT" ]]; then
    echo "FAIL: $SKRIPT existiert nicht — Task 4 noch nicht implementiert."
    exit 1
fi

TMP_TEST="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST"' EXIT

# --- Fixture-Quellbaum --------------------------------------------------------
CLONE="$TMP_TEST/clone"
mkdir -p "$CLONE"
cd "$CLONE"
git init -q -b main .
git config user.email "test@llama-builder.local"
git config user.name "llama-builder-test"

# Basis: Arch-Registry ohne bienenelfe, dazu Tests
mkdir -p src include tests
cat > src/llama-arch.cpp <<'EOF'
// Miniatur-llama-arch.cpp
static const std::map<LLAMA_ARCH, const char *> LLAMA_ARCH_NAMES = {
    { LLAMA_ARCH_LLAMA, "llama" },
};
EOF
echo "#ifndef LLAMA_ARCH_H" > include/llama-arch.h
echo "test" > tests/test-arch.cpp
git add -A
git commit -q -m "Basis ohne Bienenelfe"
BASE_SHA="$(git rev-parse HEAD)"

# Commit M: Modell-Datei + Registry-Eintrag
mkdir -p src/models
cat > src/models/bienenelfe1.cpp <<'EOF'
// Bienenelfe1-Modellimplementierung
EOF
cat > src/llama-arch.cpp <<'EOF'
// Miniatur-llama-arch.cpp
static const std::map<LLAMA_ARCH, const char *> LLAMA_ARCH_NAMES = {
    { LLAMA_ARCH_LLAMA, "llama" },
    { LLAMA_ARCH_BIENENELFE1, "bienenelfe1" },
};
EOF
git add -A
git commit -q -m "model : rename Kolibri to Bienenelfe"
M_SHA="$(git rev-parse HEAD)"

# Commit T: nur Tests angefasst
echo "test2" > tests/test-neu.cpp
git add -A
git commit -q -m "tests : nur Tests"
T_SHA="$(git rev-parse HEAD)"

cd "$SKRIPT_DIR"

FEHLER=0
ok()   { echo "  OK:   $1"; }
fail() { echo "  FAIL: $1"; FEHLER=1; }

export LLAMA_BUILDER_INI="$TMP_TEST/test.ini"
printf '[build]\ndestination = CPU\n\n[models]\n' > "$LLAMA_BUILDER_INI"
export LLAMA_CLONE_DIR="$CLONE"
# shellcheck source=/dev/null
source "$SKRIPT"
set +e

# (c) model_marker_files listet die Modell-Datei
marker="$(model_marker_files "$M_SHA")"
[[ "$marker" == *"src/models/bienenelfe1.cpp"* ]] \
    && ok "(c) model_marker_files listet src/models/bienenelfe1.cpp" \
    || fail "(c) Marker-Ausgabe: '$marker'"

# (a) Baum MIT Modell (HEAD == M): model_is_native -> exit 0
git -C "$CLONE" checkout -q "$M_SHA"
model_is_native bienenelfe "$M_SHA"; rc=$?
[[ $rc -eq 0 ]] && ok "(a) Modell vorhanden -> exit 0 (nativ erkannt)" || fail "(a) Exit $rc, erwartet 0"

# (b) Baum OHNE Modell (HEAD == Basis): model_is_native -> exit 1
git -C "$CLONE" checkout -q "$BASE_SHA"
model_is_native bienenelfe "$M_SHA"; rc=$?
[[ $rc -eq 1 ]] && ok "(b) Modell fehlt -> exit 1 (nicht nativ)" || fail "(b) Exit $rc, erwartet 1"

# (d) Commit ohne Modellbezug (nur Tests): Marker = erste added-Datei, Modell nicht nativ
marker_t="$(model_marker_files "$T_SHA")"
[[ "$marker_t" == "tests/test-neu.cpp" ]] \
    && ok "(d) Commit ohne src/models-Datei -> erste added-Datei als Marker" \
    || fail "(d) Marker für T: '$marker_t'"
git -C "$CLONE" checkout -q "$BASE_SHA"
model_is_native bienenelfe "$T_SHA"; rc=$?
[[ $rc -eq 1 ]] && ok "(d) Test-Commit macht bienenelfe nicht nativ -> exit 1" || fail "(d) Exit $rc, erwartet 1"

# (e) Registry-Zweig: Modell-Datei wieder geloescht, aber Registry-Eintrag bleibt -> nativ
git -C "$CLONE" checkout -q "$M_SHA"
git -C "$CLONE" rm -q src/models/bienenelfe1.cpp
git -C "$CLONE" commit -q -m "refactor : Modell-Datei verschoben"
D_SHA="$(git -C "$CLONE" rev-parse HEAD)"
model_is_native bienenelfe "$M_SHA"; rc=$?
[[ $rc -eq 0 ]] && ok "(e) Registry-Eintrag allein -> exit 0 (ODER-Zweig greift)" || fail "(e) Exit $rc, erwartet 0"

# (f) RENAME-Commit (E2E-Fall, 17.12.: a9760f820 'rename Kolibri to Bienenelfe'):
#     git show meldet R statt A; Marker muss trotzdem die neue Datei nennen.
git -C "$CLONE" checkout -q "$M_SHA"
git -C "$CLONE" mv src/models/bienenelfe1.cpp src/models/bienenelfe2.cpp
git -C "$CLONE" commit -q -m "model : rename Bienenelfe1 to Bienenelfe2"
R_SHA="$(git -C "$CLONE" rev-parse HEAD)"
marker_r="$(model_marker_files "$R_SHA")"
[[ "$marker_r" == *"src/models/bienenelfe2.cpp"* ]] \
    && ok "(f) Rename-Commit -> Marker nennt die neue Datei" \
    || fail "(f) Marker fuer Rename-Commit: '$marker_r' (Exit-Weg war der E2E-Fehler)"

# (g) Commit ohne jegliche added-Datei (nur Modifikation): Marker leer, Registry entscheidet
git -C "$CLONE" checkout -q "$BASE_SHA"
printf '// + bienenelfe1 (nur Registry-Eintrag)\n' >> "$CLONE/src/llama-arch.cpp"
git -C "$CLONE" add -A
git -C "$CLONE" commit -q -m "arch : Registry-Eintrag ohne Modell-Datei"
G_SHA="$(git -C "$CLONE" rev-parse HEAD)"
marker_g="$(model_marker_files "$G_SHA")"; rc=$?
[[ $rc -eq 0 && -z "$marker_g" ]] && ok "(g) Commit ohne added-Dateien -> leerer Marker, exit 0" \
    || fail "(g) Marker-Ausgabe '$marker_g' Exit $rc"
model_is_native bienenelfe "$G_SHA"; rc=$?
[[ $rc -eq 0 ]] && ok "(g) leerer Marker + Registry-Treffer -> exit 0" || fail "(g) Exit $rc, erwartet 0"
# Gegenprobe mit einem Commit, der NICHT in der Historie von HEAD liegt (M und G sind
# Geschwister auf BASE): Ahnenschaft greift hier nicht, minicpm5 bleibt nicht-nativ.
model_is_native minicpm5 "$M_SHA"; rc=$?
[[ $rc -eq 1 ]] && ok "(g) leerer Marker + Registry-Fehlanzeige + nicht Ahn -> exit 1" || fail "(g) Exit $rc, erwartet 1"

# (h) Ancestry-Zweig: Commit ist Ahn von HEAD, aber spaeter wurde die Markerdatei ENTFERNT
#     und der Registry-Eintrag auch -> Datei-Check und Registry versagen, Ahnenschaft erkennt's.
git -C "$CLONE" checkout -q "$M_SHA"
git -C "$CLONE" rm -q src/models/bienenelfe1.cpp
cat > "$CLONE/src/llama-arch.cpp" <<'EOF'
static const std::map<LLAMA_ARCH, const char *> LLAMA_ARCH_NAMES = {
    { LLAMA_ARCH_LLAMA, "llama" },
};
EOF
git -C "$CLONE" add -A
git -C "$CLONE" commit -q -m "refactor : bienenelfe entfernt (M bleibt Ahn)"
A_SHA="$(git -C "$CLONE" rev-parse HEAD)"
model_is_native bienenelfe "$M_SHA"; rc=$?
[[ $rc -eq 0 ]] && ok "(h) Commit bereits in Historie -> exit 0 (Ancestry-Zweig)" || fail "(h) Exit $rc, erwartet 0"
# Gegenprobe: Commit, der NICHT in der Historie liegt, bleibt nicht-nativ
git -C "$CLONE" checkout -q "$BASE_SHA"
model_is_native bienenelfe "$M_SHA"; rc=$?
[[ $rc -eq 1 ]] && ok "(h) Commit nicht in Historie -> exit 1" || fail "(h) Exit $rc, erwartet 1"

if [[ $FEHLER -eq 0 ]]; then
    echo "PASS: test_selfheal.sh"
    exit 0
else
    echo "FAIL: test_selfheal.sh"
    exit 1
fi