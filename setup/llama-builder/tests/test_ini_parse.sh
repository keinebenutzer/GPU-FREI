#!/usr/bin/env bash
# Test für Task 1: INI-Parser + Basisgerüst von llama-builder.sh
# Asserts (aus docs/PLAN.md):
#   - ini_get build destination liefert CPU
#   - ini_models_active liefert nur aktive Zeilen (name<TAB>ref), auskommentierte nicht
#   - nach ini_comment_model ist die Zeile auskommentiert, mit Vermerk
#   - ini_add_model bei Duplikat -> Exit 1
set -u

SKRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKRIPT="$SKRIPT_DIR/llama-builder.sh"

if [[ ! -f "$SKRIPT" ]]; then
    echo "FAIL: $SKRIPT existiert nicht — Task 1 noch nicht implementiert."
    exit 1
fi

TMP_TEST="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST"' EXIT

INI="$TMP_TEST/test.ini"
cat > "$INI" <<'EOF'
# Test-INI für test_ini_parse.sh
[build]
destination = CPU
cuda_arch =
base_ref = master
repo_url = https://github.com/ggml-org/llama.cpp

[models]
# auskommentierte Vorlage
# bienenelfe = a9760f8203f648e68aa1abcbcad3529857278070   ; bereits im Standard (Basis d7461c9a3, 2026-12-17)
minicpm5 = e18d1b21505423004e48b85403e3c699407e97c1
nanbeige = b77d646751d01c0962bc203b6809e9d94f7d50b7
EOF

FEHLER=0
ok()   { echo "  OK:   $1"; }
fail() { echo "  FAIL: $1"; FEHLER=1; }

# Test-Hook: LLAMA_BUILDER_INI zeigt auf die Test-INI (Standard bleibt: Name wie Skript, gleicher Ordner)
export LLAMA_BUILDER_INI="$INI"
# shellcheck source=/dev/null
source "$SKRIPT"
set +e  # nach dem Sourcing: Test entscheidet selbst, welche Kommandos fehlschlagen dürfen

# 1) ini_get
wert="$(ini_get build destination)"
[[ "$wert" == "CPU" ]] && ok "ini_get build destination == CPU" || fail "ini_get build destination lieferte '$wert'"

wert="$(ini_get build schluessel_gibt_es_nicht)"
[[ -z "$wert" ]] && ok "ini_get unbekannter Schlüssel == leer" || fail "unbekannter Schlüssel lieferte '$wert'"

wert="$(ini_get sektion_gibt_es_nicht schluessel)"
[[ -z "$wert" ]] && ok "ini_get unbekannte Sektion == leer" || fail "unbekannte Sektion lieferte '$wert'"

# 2) ini_models_active: nur aktive Zeilen, Format name<TAB>ref
aktiv="$(ini_models_active)"
erwartet=$'minicpm5\te18d1b21505423004e48b85403e3c699407e97c1\nnanbeige\tb77d646751d01c0962bc203b6809e9d94f7d50b7'
[[ "$aktiv" == "$erwartet" ]] && ok "ini_models_active liefert nur aktive Zeilen (name<TAB>ref)" \
    || fail "ini_models_active lieferte '$aktiv'"

# 3) ini_comment_model: auskommentieren + Vermerk, andere Zeilen unangetastet
ini_comment_model minicpm5 d7461c9a3 2026-12-17
zeile="$(grep 'minicpm5' "$INI" | head -1)"
if [[ "$zeile" == \#* && "$zeile" == *"minicpm5 = e18d1b21505423004e48b85403e3c699407e97c1"* \
      && "$zeile" == *"bereits im Standard"* && "$zeile" == *"d7461c9a3"* && "$zeile" == *"2026-12-17"* ]]; then
    ok "ini_comment_model commentiert aus und schreibt Vermerk"
else
    fail "ini_comment_model-Ergebnis: '$zeile'"
fi
grep -q '^nanbeige = b77d646751d01c0962bc203b6809e9d94f7d50b7$' "$INI" \
    && ok "andere Einträge unangetastet" || fail "nanbeige-Zeile wurde verändert"
aktiv2="$(ini_models_active)"
[[ "$aktiv2" == *minicpm5* ]] && fail "auskommentierte Zeile gilt weiter als aktiv" \
    || ok "auskommentierte Zeile nicht mehr als aktiv gelistet"
# Die ursprüngliche auskommentierte Vorlage (bienenelfe) muss unangetastet bleiben
grep -q '^# bienenelfe = a9760f8203f648e68aa1abcbcad3529857278070' "$INI" \
    && ok "vorhandene Kommentarzeile unangetastet" || fail "Kommentarzeile wurde verändert"

# 4) ini_add_model: neu anlegen + Duplikat-Fehler (Exit 1)
ini_add_model testmodell 1234567
grep -q '^testmodell = 1234567$' "$INI" && ok "ini_add_model fügt aktiven Eintrag hinzu" \
    || fail "ini_add_model hat keinen Eintrag hinzugefügt"
ausgabe="$(ini_add_model testmodell 9999999 2>&1)"; rc=$?
[[ $rc -eq 1 ]] && ok "ini_add_model Duplikat -> Exit 1" || fail "Duplikat lieferte Exit $rc (Ausgabe: $ausgabe)"
[[ "$ausgabe" == *testmodell* ]] && ok "Duplikat-Fehler ist laut (nennt den Namen)" \
    || fail "Duplikat-Fehler nicht laut: '$ausgabe'"

# 5) Newline-Guard: INI ohne abschliessendes Newline (die ausgelieferte INI sah so aus)
printf '[build]\ndestination = CPU\n\n[models]\nnanbeige = b77d646751d01c0962bc203b6809e9d94f7d50b7' > "$INI"
ini_add_model cli-1 32767
grep -q '^cli-1 = 32767$' "$INI" && ok "Newline-Guard: cli-1 steht auf eigener Zeile" \
    || fail "INI ohne Newline beschaedigt: $(grep cli-1 "$INI")"
aktiv3="$(ini_models_active)"
[[ "$aktiv3" == $'nanbeige\tb77d646751d01c0962bc203b6809e9d94f7d50b7\ncli-1\t32767' ]] \
    && ok "Newline-Guard: beide Refs sauber geparst" \
    || fail "ini_models_active nach Anhaengen: '$aktiv3'"

# 6) Inline-Kommentar im Modellwert: 'name = ref # Kommentar' -> ref ohne Kommentar
printf '[build]\ndestination = CPU\n\n[models]\nminicpm5 = e18d1b215 # Kommentar\n' > "$INI"
aktiv4="$(ini_models_active)"
[[ "$aktiv4" == $'minicpm5\te18d1b215' ]] && ok "Inline-Kommentar im Modellwert abgeschnitten" \
    || fail "Modellwert mit Kommentar: '$aktiv4'"

if [[ $FEHLER -eq 0 ]]; then
    echo "PASS: test_ini_parse.sh"
    exit 0
else
    echo "FAIL: test_ini_parse.sh"
    exit 1
fi