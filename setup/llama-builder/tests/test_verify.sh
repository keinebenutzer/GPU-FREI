#!/usr/bin/env bash
# Test für Task 5: checkout_ref + verify_build
# Asserts (aus docs/PLAN.md):
#   checkout_ref:  (a) korrekter Commit -> HEAD == Commit, exit 0
#                  (b) fremder Commit (nicht im Klon) -> Exit 3
#                  (c) HEAD-Pruefung: Klon zeigt nach Checkout exakt auf den
#                      aufgelosten Commit (Kern des llama_commit_build.py-Bug-Fixes)
#   verify_build:  Fake-llama-server mit 'version: x (build N, commit <hash>)';
#                  Match -> exit 0, Mismatch -> Exit 5
set -u

SKRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKRIPT="$SKRIPT_DIR/llama-builder.sh"

if [[ ! -f "$SKRIPT" ]]; then
    echo "FAIL: $SKRIPT existiert nicht — Task 5 noch nicht implementiert."
    exit 1
fi

TMP_TEST="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST"' EXIT

# --- Fixture: Bare-Repo (origin) + Klon mit zwei Commits ----------------------
BARE="$TMP_TEST/bare.git"
CLONE="$TMP_TEST/clone"
git init --bare -q "$BARE"
git clone -q "$BARE" "$CLONE" 2>/dev/null
cd "$CLONE"
git config user.email "test@llama-builder.local"
git config user.name "llama-builder-test"
echo "Basis" > basis.txt
git add basis.txt
git commit -q -m "Basiscommit"
BASE_SHA="$(git rev-parse HEAD)"
echo "Zweiter" > zweit.txt
git add zweit.txt
git commit -q -m "Zweiter Commit"
HEAD_SHA="$(git rev-parse HEAD)"
git branch -M main
git push -q origin main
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

# (a) checkout_ref auf den Basis-Commit
checkout_ref "$CLONE" "$BASE_SHA"; rc=$?
[[ $rc -eq 0 ]] && ok "(a) checkout_ref Basis-Commit -> exit 0" || fail "(a) Exit $rc"

# (c) HEAD zeigt exakt auf den aufgelosten Commit
ist="$(git -C "$CLONE" rev-parse HEAD)"
[[ "$ist" == "$BASE_SHA" ]] && ok "(c) HEAD == aufgelöster Commit (Kern des Bug-Fixes)" || fail "(c) HEAD '$ist' != '$BASE_SHA'"

# (b) fremder Commit (gueltige Form, nicht im Klon) -> Exit 3
ausgabe="$(checkout_ref "$CLONE" "deadbeef$(printf '0%.0s' {1..32})" 2>&1)"; rc=$?
[[ $rc -eq 3 ]] && ok "(b) unbekannter Commit -> Exit 3" || fail "(b) Exit $rc (Ausgabe: $ausgabe)"

# (d) checkout_ref mit Kurz-Hash: HEAD-Pruefung gegen den vollen aufgelosten Hash
git -C "$CLONE" checkout -q "$HEAD_SHA"
checkout_ref "$CLONE" "${BASE_SHA:0:7}"; rc=$?
ist="$(git -C "$CLONE" rev-parse HEAD)"
[[ $rc -eq 0 && "$ist" == "$BASE_SHA" ]] && ok "(d) Kurz-Hash-Checkout -> HEAD == voller Hash" || fail "(d) Exit $rc, HEAD '$ist'"

# --- verify_build mit Fake-llama-server ---------------------------------------
mkdir -p "$CLONE/build"
FAKE="$CLONE/build/llama-server"

# (e) Match: gemeldeter Commit ist Praefix des erwarteten
cat > "$FAKE" <<EOF
#!/usr/bin/env bash
echo "version: 1.1.1-dev (build 13178, commit ${BASE_SHA:0:9})"
EOF
chmod +x "$FAKE"
ausgabe="$(verify_build "$CLONE" "$BASE_SHA" 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "(e) verify_build Match -> exit 0" || fail "(e) Exit $rc (Ausgabe: $ausgabe)"

# (f) Mismatch: anderer Commit -> Exit 5
cat > "$FAKE" <<EOF
#!/usr/bin/env bash
echo "version: 1.1.1-dev (build 13178, commit ${HEAD_SHA:0:9})"
EOF
chmod +x "$FAKE"
ausgabe="$(verify_build "$CLONE" "$BASE_SHA" 2>&1)"; rc=$?
[[ $rc -eq 5 ]] && ok "(f) verify_build Mismatch -> Exit 5" || fail "(f) Exit $rc (Ausgabe: $ausgabe)"
[[ "$ausgabe" == *"erwartet"* ]] && ok "(f) Mismatch-Meldung ist laut (nennt erwartet)" || fail "(f) Meldung: '$ausgabe'"

# (g) Fake ohne Commit-Angabe -> Exit 5
cat > "$FAKE" <<'EOF'
#!/usr/bin/env bash
echo "version: kaputt (build 0)"
EOF
chmod +x "$FAKE"
ausgabe="$(verify_build "$CLONE" "$BASE_SHA" 2>&1)"; rc=$?
[[ $rc -eq 5 ]] && ok "(g) keine Commit-Angabe -> Exit 5" || fail "(g) Exit $rc (Ausgabe: $ausgabe)"

# (h) fehlende llama-server-Datei -> Exit 5
rm -f "$FAKE"
ausgabe="$(verify_build "$CLONE" "$BASE_SHA" 2>&1)"; rc=$?
[[ $rc -eq 5 ]] && ok "(h) llama-server fehlt -> Exit 5" || fail "(h) Exit $rc (Ausgabe: $ausgabe)"

# (i) echtes llama.cpp-Layout: Binary liegt unter build/bin/llama-server
#    (E2E-Fund, 17.12.2026: Build erfolgreich, Pfad-Annahme war zu eng)
mkdir -p "$CLONE/build/bin"
cat > "$CLONE/build/bin/llama-server" <<EOF
#!/usr/bin/env bash
echo "version: 1.2.0 (build 13235, commit ${BASE_SHA:0:9})"
EOF
chmod +x "$CLONE/build/bin/llama-server"
ausgabe="$(verify_build "$CLONE" "$BASE_SHA" 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "(i) build/bin/llama-server (llama.cpp-Layout) -> exit 0" || fail "(i) Exit $rc (Ausgabe: $ausgabe)"
rm -f "$CLONE/build/bin/llama-server"

# (j) mehrzeilige --version-Ausgabe mit Commit in Zeile 2:
#     Review-Fund: 'head -n 1' unter pipefail -> SIGPIPE/Exit 141, plus Commit nicht in Zeile 1.
cat > "$FAKE" <<EOF
#!/usr/bin/env bash
echo "llama-server version: 1.2.0 (build 13235)"
echo "ggml version: 0.11.0 (commit ${BASE_SHA:0:9})"
echo "built with gcc"
EOF
chmod +x "$FAKE"
ausgabe="$(verify_build "$CLONE" "$BASE_SHA" 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "(j) mehrzeilige Version, Commit in Zeile 2 -> exit 0" || fail "(j) Exit $rc (Ausgabe: $ausgabe)"

if [[ $FEHLER -eq 0 ]]; then
    echo "PASS: test_verify.sh"
    exit 0
else
    echo "FAIL: test_verify.sh"
    exit 1
fi