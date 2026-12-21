#!/usr/bin/env bash
# Test für Task 3: Ref-Auflösung (resolve_ref) von llama-builder.sh
# Asserts (aus docs/PLAN.md):
#   (a) voller Hash     -> voller Hash zurück
#   (b) Kurz-Hash (7)   -> voller Hash
#   (c) reine Zahl      -> PR-Pfad (git fetch pull/<nr>/head), Fixture liefert Fake-PR-Ref
#   (d) Unsinn 'xyz!'   -> Exit 2
#   (e) nicht existierender Hash -> Exit 3
#   (f) PR-Nummer ohne passenden Ref -> Exit 3
set -u

SKRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKRIPT="$SKRIPT_DIR/llama-builder.sh"

if [[ ! -f "$SKRIPT" ]]; then
    echo "FAIL: $SKRIPT existiert nicht — Task 3 noch nicht implementiert."
    exit 1
fi

TMP_TEST="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST"' EXIT

# --- Fixture: Bare-Repo (als 'origin') + Klon + Fake-PR-Ref -------------------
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
git branch -M main
git push -q origin main

# Fake-PR: ein zweiter Commit, der wie ein PR-Head aussieht (refs/pull/42/head)
echo "PR-Inhalt" > pr.txt
git add pr.txt
git commit -q -m "PR-Commit 42"
PR_SHA="$(git rev-parse HEAD)"
git push -q origin "HEAD:refs/pull/42/head"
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

# (a) voller Hash
wert="$(resolve_ref "$PR_SHA")"
[[ "$wert" == "$PR_SHA" ]] && ok "(a) voller Hash -> voller Hash" || fail "(a) '$wert' != '$PR_SHA'"

# (b) Kurz-Hash (7 Zeichen)
wert="$(resolve_ref "${PR_SHA:0:7}")"
[[ "$wert" == "$PR_SHA" ]] && ok "(b) Kurz-Hash (7) -> voller Hash" || fail "(b) '$wert' != '$PR_SHA'"

# (c) reine Zahl -> PR-Pfad über origin (refs/pull/42/head)
wert="$(resolve_ref 42)"
[[ "$wert" == "$PR_SHA" ]] && ok "(c) PR-Nummer 42 -> Commit des PR-Heads" || fail "(c) '$wert' != '$PR_SHA'"

# (d) Unsinn -> Exit 2
ausgabe="$(resolve_ref 'xyz!' 2>&1)"; rc=$?
[[ $rc -eq 2 ]] && ok "(d) 'xyz!' -> Exit 2" || fail "(d) Exit $rc (Ausgabe: $ausgabe)"

# (e) nicht existierender Hash (gültige Form, unbekannt) -> Exit 3
ausgabe="$(resolve_ref "deadbeef$(printf '0%.0s' {1..32})" 2>&1)"; rc=$?
[[ $rc -eq 3 ]] && ok "(e) unbekannter Hash -> Exit 3" || fail "(e) Exit $rc (Ausgabe: $ausgabe)"

# (f) PR-Nummer ohne passenden Ref -> Exit 3
ausgabe="$(resolve_ref 99999 2>&1)"; rc=$?
[[ $rc -eq 3 ]] && ok "(f) PR 99999 ohne Ref -> Exit 3" || fail "(f) Exit $rc (Ausgabe: $ausgabe)"

# (g) Kurz-Hash der Basis -> voller Basis-Hash (Regression: rev-parse-Pfad)
wert="$(resolve_ref "${BASE_SHA:0:7}")"
[[ "$wert" == "$BASE_SHA" ]] && ok "(g) Kurz-Hash der Basis -> voller Hash" || fail "(g) '$wert' != '$BASE_SHA'"

if [[ $FEHLER -eq 0 ]]; then
    echo "PASS: test_ref_resolve.sh"
    exit 0
else
    echo "FAIL: test_ref_resolve.sh"
    exit 1
fi