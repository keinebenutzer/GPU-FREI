#!/usr/bin/env bash
# Test für Task 6: Hauptablauf main() — INI-Auskommentieren + CLI-Ref-Aufnahme
# Asserts (aus docs/PLAN.md):
#   Fixture-INI mit einem AKTIVEN + einem AUSKOMMENTIERTEN Eintrag;
#   simulierter Quellbaum, in dem das aktive Modell nativ ist.
#   -> Der aktive Eintrag ist nach dem Lauf auskommentiert mit
#      '; bereits im Standard (Basis <hash>, <datum>)'-Vermerk.
#   -> Die bereits auskommentierte Zeile bleibt unangetastet.
#   -> Ein CLI-Ref wird als neuer Eintrag 'cli-1' in der INI aufgenommen;
#      nicht nativ -> cherry-pick (neue SHA im HEAD, Modell-Datei vorhanden).
set -u

SKRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKRIPT="$SKRIPT_DIR/llama-builder.sh"

if [[ ! -f "$SKRIPT" ]]; then
    echo "FAIL: $SKRIPT existiert nicht — Task 6 noch nicht implementiert."
    exit 1
fi

TMP_TEST="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST"' EXIT

# --- Fixture-Quellbaum ---------------------------------------------------------
# B: Basis mit urmodell-Unterstuetzung  <- base_ref (urmodell ist hier nativ)
# M: bienenelfe-Unterstuetzung auf B    <- CLI-Ref (in B nicht nativ)
BARE="$TMP_TEST/bare.git"
CLONE="$TMP_TEST/clone"
git init --bare -q "$BARE"
git clone -q "$BARE" "$CLONE" 2>/dev/null
cd "$CLONE"
git config user.email "test@llama-builder.local"
git config user.name "llama-builder-test"
mkdir -p src src/models tests
cat > src/llama-arch.cpp <<'EOF'
static const std::map<LLAMA_ARCH, const char *> LLAMA_ARCH_NAMES = {
    { LLAMA_ARCH_URMODELL, "urmodell" },
};
EOF
cat > src/models/urmodell.cpp <<'EOF'
// urmodell
EOF
echo "test" > tests/test-arch.cpp
git add -A
git commit -q -m "Basis mit urmodell"
BASE_SHA="$(git rev-parse HEAD)"

cat >> src/llama-arch.cpp <<'EOF'
// + bienenelfe1
EOF
cat > src/models/bienenelfe1.cpp <<'EOF'
// bienenelfe1
EOF
git add -A
git commit -q -m "model : bienenelfe1"
M_SHA="$(git rev-parse HEAD)"
git branch -M main
git push -q origin main
cd "$SKRIPT_DIR"

# --- Fixture-INI ---------------------------------------------------------------
INI="$TMP_TEST/llama-builder.ini"
cat > "$INI" <<EOF
[build]
destination = CPU
cuda_arch =
base_ref = $BASE_SHA
repo_url = $CLONE

[models]
# altmodell = deadbeef0   ; bereits im Standard (Basis 111111111, 2020-01-01)
urmodell = $BASE_SHA
EOF

FEHLER=0
ok()   { echo "  OK:   $1"; }
fail() { echo "  FAIL: $1"; FEHLER=1; }

export LLAMA_BUILDER_INI="$INI"
export LLAMA_CLONE_DIR="$CLONE"
# shellcheck source=/dev/null
source "$SKRIPT"
set +e

# Build-Naehe: echtes cmake ist hier nicht gefordert — Fake-llama-server,
# der den aktuellen HEAD meldet (verify_build prueft trotzdem scharf).
build() {
    local clone_dir="$1"
    local head
    head="$(git -C "$clone_dir" rev-parse HEAD)"
    mkdir -p "$clone_dir/build"
    {
        echo '#!/usr/bin/env bash'
        echo "echo \"version: test (build 1, commit ${head:0:9})\""
    } > "$clone_dir/build/llama-server"
    chmod +x "$clone_dir/build/llama-server"
}

# --- Hauptablauf: ein CLI-Ref (M, nicht nativ) ---------------------------------
# main() in Subshells: ein die/exit in main darf den Test-Shell nicht mitreissen.
HAUPT_OUT="$TMP_TEST/haupt.out"
( main "$M_SHA" ) > "$HAUPT_OUT" 2>&1
rc=$?
[[ $rc -eq 0 ]] && ok "main() -> Exit 0" || { fail "main() Exit $rc"; sed 's/^/    | /' "$HAUPT_OUT"; }

# (1) aktiver nativer Eintrag wurde auskommentiert + Vermerk
grep -Eq '^# urmodell = [0-9a-f]+ +; bereits im Standard \(Basis [0-9a-f]{9}, [0-9]{4}-[0-9]{2}-[0-9]{2}\)$' "$INI" \
    && ok "nativer Eintrag 'urmodell' auskommentiert mit Vermerk" \
    || fail "urmodell-Zeile: $(grep 'urmodell' "$INI")"

# (2) bereits auskommentierte Zeile unangetastet
grep -q '^# altmodell = deadbeef0   ; bereits im Standard (Basis 111111111, 2020-01-01)$' "$INI" \
    && ok "vorhandene Kommentarzeile unangetastet" \
    || fail "altmodell-Zeile veraendert: $(grep 'altmodell' "$INI")"
grep -qE "altmodell.*uebersprungen" "$HAUPT_OUT" \
    && ok "(2) nicht aufloesbarer Doku-Ref wird laut uebersprungen (kein Abbruch)" \
    || fail "(2) keine Doku-Uebersprungen-Meldung"

# (3) CLI-Ref als neuer Eintrag cli-1 aufgenommen (Ref steht unveraendert in der INI)
grep -q "^cli-1 = $M_SHA$" "$INI" \
    && ok "CLI-Ref als Eintrag 'cli-1' aufgenommen" \
    || fail "cli-1 fehlt in der INI: $(grep cli "$INI")"

# (4) cherry-pick war wirksam: HEAD ist ein neuer Commit (nicht Basis), Datei vorhanden
head_ist="$(git -C "$CLONE" rev-parse HEAD)"
[[ "$head_ist" != "$BASE_SHA" ]] && ok "HEAD nach Cherry-pick != Basis (neuer Build-Commit)" \
    || fail "HEAD immer noch Basis"
[[ -f "$CLONE/src/models/bienenelfe1.cpp" ]] && ok "Modell-Datei nach Cherry-pick vorhanden" || fail "bienenelfe1.cpp fehlt"

# (5) Erfolgsmeldung nennt finalen HEAD-Commit, Build-Pfad und Listen
grep -qE "Commit: +$head_ist" "$HAUPT_OUT" && ok "Erfolgsmeldung nennt finalen Commit" \
    || fail "Meldung ohne finalen Commit: $(cat "$HAUPT_OUT")"
grep -q "urmodell" "$HAUPT_OUT" && ok "Meldung nennt uebersprungenes Modell urmodell" \
    || fail "Meldung ohne urmodell: $(cat "$HAUPT_OUT")"

# (6) Zweiter Lauf ohne CLI-Ref: urmodell bleibt auskommentiert, Exit 0
( main ) > "$TMP_TEST/haupt2.out" 2>&1
rc=$?
[[ $rc -eq 0 ]] && ok "zweiter main()-Lauf (ohne CLI) -> Exit 0" || { fail "zweiter Lauf Exit $rc"; sed 's/^/    | /' "$TMP_TEST/haupt2.out"; }
grep -q '^# urmodell = ' "$INI" && ok "urmodell bleibt auskommentiert" || fail "urmodell wieder aktiv?"

# (7) Gleicher CLI-Ref erneut: kein Duplikat-Fehler mehr — Eintrag wird
#     wiederverwendet (Nutzerfund 17.12.: erneutes Bestellen ist legitim).
( main "$M_SHA" ) > "$TMP_TEST/haupt3.out" 2>&1
rc=$?
[[ $rc -eq 0 ]] && ok "CLI-Ref erneut bestellt -> Exit 0 (Wiederverwendung)" || fail "Erneut-Lauf Exit $rc, erwartet 0"

# (8) Ungueltiger CLI-Ref: Exit 2 UND die INI bleibt unveraendert
#     (Review-Fund: ini_add_model vor resolve_ref hinterliess 'cli-1 = xyz!' dauerhaft).
#     Frische INI noetig: (7) hat bereits ein cli-1 hinterlassen (Duplikat-Fehler statt Usage).
cat > "$INI" <<EOF
[build]
destination = CPU
cuda_arch =
base_ref = $BASE_SHA
repo_url = $CLONE

[models]
EOF
cp "$INI" "$TMP_TEST/ini.vorher"
( main "xyz!" ) > "$TMP_TEST/haupt4.out" 2>&1
rc=$?
[[ $rc -eq 2 ]] && ok "(8) ungueltiger CLI-Ref -> Exit 2" || fail "(8) Exit $rc, erwartet 2"
if diff -q "$INI" "$TMP_TEST/ini.vorher" >/dev/null; then
    ok "(8) INI nach Usage-Fehler unveraendert"
else
    fail "(8) INI durch Usage-Fehler veraendert: $(diff "$TMP_TEST/ini.vorher" "$INI" | tail -3)"
fi

# (9) base_ref = Branch-Name: loest sich gegen die AKTUELLE origin-Spitze (nach fetch),
#     nicht gegen den lokalen Ast vom Klonzeitpunkt (Review-Fund Kritisch 1: zweiter
#     Lauf baute still stale-master).
INI2="$TMP_TEST/ini2.ini"
cat > "$INI2" <<EOF
[build]
destination = CPU
cuda_arch =
base_ref = main
repo_url = $CLONE

[models]
EOF
git -C "$CLONE" checkout -q main
echo "origin weiter" > "$CLONE/neu.txt"
git -C "$CLONE" add neu.txt
git -C "$CLONE" commit -q -m "origin/main laeuft weiter"
NEU_SHA="$(git -C "$CLONE" rev-parse HEAD)"
git -C "$CLONE" push -q origin main
git -C "$CLONE" reset -q --hard "$BASE_SHA"   # lokaler main bleibt stale
export LLAMA_BUILDER_INI="$INI2"
( main ) > "$TMP_TEST/haupt5.out" 2>&1
rc=$?
head_ist="$(git -C "$CLONE" rev-parse HEAD)"
[[ $rc -eq 0 ]] && ok "(9) main mit base_ref=main -> Exit 0" || { fail "(9) Exit $rc"; sed 's/^/    | /' "$TMP_TEST/haupt5.out"; }
[[ "$head_ist" == "$NEU_SHA" ]] && ok "(9) Build-Basis = aktuelle origin-Spitze" \
    || fail "(9) HEAD '$head_ist' != origin-Tip '$NEU_SHA' (local stale gewonnen?)"

# (10) Cherry-Pick-KONFLIKT: Exit 3, Klon sauber (kein CHERRY_PICK_HEAD), und die
#      Meldung nennt den INI-Eintrag zum Korrigieren (sonst wiederholt jeder Lauf
#      den Konflikt — der Eintrag bleibt aktiv; Nutzerfund mit PR 32767).
git -C "$CLONE" checkout -q main
printf '// + urmodell2\n' >> "$CLONE/src/llama-arch.cpp"
git -C "$CLONE" add -A
git -C "$CLONE" commit -q -m "K: andert llama-arch am EOF"
K_SHA="$(git -C "$CLONE" rev-parse HEAD)"
git -C "$CLONE" checkout -q -b seite "$BASE_SHA"
printf '// + urmodell3\n' >> "$CLONE/src/llama-arch.cpp"
git -C "$CLONE" add -A
git -C "$CLONE" commit -q -m "C: konfligierender EOF-Anhang"
C_SHA="$(git -C "$CLONE" rev-parse HEAD)"
INI3="$TMP_TEST/ini3.ini"
cat > "$INI3" <<EOF
[build]
destination = CPU
cuda_arch =
base_ref = $K_SHA
repo_url = $CLONE

[models]
EOF
export LLAMA_BUILDER_INI="$INI3"
( main "$C_SHA" ) > "$TMP_TEST/haupt6.out" 2>&1
rc=$?
[[ $rc -eq 3 ]] && ok "(10) Cherry-Pick-Konflikt -> Exit 3" || { fail "(10) Exit $rc, erwartet 3"; sed 's/^/    | /' "$TMP_TEST/haupt6.out"; }
grep -q "cli-1" "$TMP_TEST/haupt6.out" && ok "(10) Meldung nennt den Eintrag 'cli-1'" \
    || fail "(10) Meldung nennt keinen Eintrag: $(tail -2 "$TMP_TEST/haupt6.out")"
grep -qE "auskommentieren|korrigieren" "$TMP_TEST/haupt6.out" && ok "(10) Meldung erklaert die INI-Korrektur" \
    || fail "(10) Meldung ohne Korrektur-Hinweis: $(tail -2 "$TMP_TEST/haupt6.out")"
[[ ! -f "$CLONE/.git/CHERRY_PICK_HEAD" ]] && ok "(10) Klon sauber: kein CHERRY_PICK_HEAD" || fail "(10) Klon im Cherry-Pick-State gefangen"
[[ -z "$(git -C "$CLONE" status --porcelain)" ]] && ok "(10) Arbeitsbaum nach Konflikt sauber" || fail "(10) Arbeitsbaum dreckig: $(git -C "$CLONE" status --porcelain | head -3)"

# (11) Gleicher CLI-Ref erneut bestellt, Eintrag aber auskommentiert
#      (Nutzerfund 17.12.: '# cli-1 = 32767' aus dem frueheren Konflikt blockierte
#      den erneut gerufenen Befehl mit Duplikat-Fehler). Erwartung: Reaktivieren
#      und verarbeiten, kein Duplikat-Fehler.
git -C "$CLONE" checkout -q -b deltaseite "$BASE_SHA"
cat > "$CLONE/src/models/deltamodell.cpp" <<'EOF'
// deltamodell
EOF
git -C "$CLONE" add -A
git -C "$CLONE" commit -q -m "D: neues Modell, konfliktfrei auf K"
D_SHA="$(git -C "$CLONE" rev-parse HEAD)"
INI4="$TMP_TEST/ini4.ini"
cat > "$INI4" <<EOF
[build]
destination = CPU
cuda_arch =
base_ref = $K_SHA
repo_url = $CLONE

[models]
# cli-1 = $D_SHA   ; alter Stand von gestern
EOF
export LLAMA_BUILDER_INI="$INI4"
( main "$D_SHA" ) > "$TMP_TEST/haupt7.out" 2>&1
rc=$?
[[ $rc -eq 0 ]] && ok "(11) erneut bestellter Ref (auskommentiert) -> Exit 0" || { fail "(11) Exit $rc"; sed 's/^/    | /' "$TMP_TEST/haupt7.out"; }
grep -qE "^cli-1 = $D_SHA$" "$INI4" && ok "(11) Eintrag reaktiviert (aktive Zeile, alter Vermerk weg)" \
    || fail "(11) cli-1-Zeile: $(grep 'cli-1' "$INI4")"
[[ -f "$CLONE/src/models/deltamodell.cpp" ]] && ok "(11) Modell nach Reaktivierung eingebaut" || fail "(11) deltamodell.cpp fehlt"

# (12) Neuer Ref, Name cli-1 bereits belegt -> naechster freier Name cli-2
INI5="$TMP_TEST/ini5.ini"
cat > "$INI5" <<EOF
[build]
destination = CPU
cuda_arch =
base_ref = $K_SHA
repo_url = $CLONE

[models]
cli-1 = $D_SHA
EOF
export LLAMA_BUILDER_INI="$INI5"
( main "$D_SHA" ) > "$TMP_TEST/haupt8.out" 2>&1
rc=$?
[[ $rc -eq 0 ]] && ok "(12) gleicher Ref erneut -> Exit 0 (Reaktivierung)" || { fail "(12) Exit $rc"; sed 's/^/    | /' "$TMP_TEST/haupt8.out"; }
grep -qE "^# cli-1 = $D_SHA +; bereits im Standard" "$INI5" \
    && ok "(12) Modell bereits im Baum -> Eintrag mit Vermerk ausgeloest" \
    || fail "(12) INI: $(grep cli "$INI5")"
grep -q "cli-2" "$INI5" && fail "(12) cli-2 angelegt, obwohl Ref-Treffer" || ok "(12) kein cli-2 angelegt (Ref-Treffer)"

# (14) Basis-Relative Selbstheilung (Nutzerfund 17.12.: Binary aus PR-Zweig konnte
#      Bienenelfe nicht laden — 'bereits im Standard' gilt nur relativ zu master).
#      Erwartung: alle Eintrage (aktiv ODER auskommentiert) werden gegen die
#      tatsächlich ausgecheckte Basis geprueft; was auf dieser Basis fehlt, wird
#      nachgebaut. Der Kommentar bleibt als Doku stehen.
INI6="$TMP_TEST/ini6.ini"
cat > "$INI6" <<EOF
[build]
destination = CPU
cuda_arch =
base_ref = $BASE_SHA
repo_url = $CLONE

[models]
# bienenelfe = $M_SHA   ; bereits im Standard (Basis $BASE_SHA, 2026-12-17)
EOF
export LLAMA_BUILDER_INI="$INI6"
( main ) > "$TMP_TEST/haupt10.out" 2>&1
rc=$?
[[ $rc -eq 0 ]] && ok "(14) Base = alter Stand, kommentierter Modell-Commit wird nachgebaut -> Exit 0" \
    || { fail "(14) Exit $rc"; sed 's/^/    | /' "$TMP_TEST/haupt10.out"; }
[[ -f "$CLONE/src/models/bienenelfe1.cpp" ]] && ok "(14) Bienenelfe auf alter Basis nachgebaut" || fail "(14) bienenelfe1.cpp fehlt — Basis-Relativitaet nicht eingehalten"
grep -qE "^# bienenelfe = $M_SHA" "$INI6" && ok "(14) Kommentar bleibt als Doku stehen" || fail "(14) Kommentar entfernt: $(grep bienenelfe "$INI6")"
grep -qE "nachgebaut" "$TMP_TEST/haupt10.out" && ok "(14) Meldung sagt 'nachgebaut' (basis-relativ)" || fail "(14) keine nachbau-Meldung"

if [[ $FEHLER -eq 0 ]]; then
    echo "PASS: test_ini_comment.sh"
    exit 0
else
    echo "FAIL: test_ini_comment.sh"
    exit 1
fi