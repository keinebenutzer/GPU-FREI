#!/usr/bin/env bash
# Test fuer PR-Integration (Nutzerfund 17.12.: das Kernszenario ist der NICHT
# enthaltene Commit — offene PRs. Cherry-pick des PR-Heads verliert bei
# Mehr-Commit-PRs die fruheren Commits und konfliktaelt grundlos.)
# Strategie: PR-Branch vollstaendig mergen (Three-Way ab Verzweigungspunkt).
# Bei echtem Konflikt: PR-Zweig DIREKT als Basis bauen (in sich konsistent),
# laut angekuendigt — kein stiller Rueckfall, kein Exit-3-Sackgasse.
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

# --- Fixture: bare + clone, PR #7 mit ZWEI Commits ------------------------------
BARE="$TMP_TEST/bare.git"
CLONE="$TMP_TEST/clone"
git init --bare -q "$BARE"
git clone -q "$BARE" "$CLONE" 2>/dev/null
cd "$CLONE"
git config user.email "test@llama-builder.local"
git config user.name "llama-builder-test"
mkdir -p src src/models
cat > src/llama-arch.cpp <<'EOF'
static const std::map<LLAMA_ARCH, const char *> LLAMA_ARCH_NAMES = {
    { LLAMA_ARCH_URMODELL, "urmodell" },
};
EOF
cat > src/models/urmodell.cpp <<'EOF'
// urmodell
EOF
git add -A
git commit -q -m "Basis"
BASE_SHA="$(git rev-parse HEAD)"
git branch -M main
git push -q origin main

# PR-Zweig: Commit P1 (Modell-Datei) + P2 (Registry-Zeile) — PR mit 2 Commits
git checkout -q -b pr7
cat > src/models/gigamodell.cpp <<'EOF'
// gigamodell
EOF
git add -A
git commit -q -m "gigamodell : add model file"
printf '// + gigamodell\n' >> src/llama-arch.cpp
git add -A
git commit -q -m "gigamodell : registry line"
P1_SHA="$(git rev-parse HEAD~1)"
P2_SHA="$(git rev-parse HEAD)"
git push -q origin HEAD:refs/pull/7/head
git checkout -q main
cd "$SKRIPT_DIR"

export LLAMA_BUILDER_INI="$TMP_TEST/test.ini"
printf '[build]\ndestination = CPU\n\n[models]\n' > "$LLAMA_BUILDER_INI"
export LLAMA_CLONE_DIR="$CLONE"
# shellcheck source=/dev/null
source "$SKRIPT"
set +e

# Funktionsnaht fuer alle Asserts in dieser Datei: bleibt netzfrei.
# Default-Annahme wie bisher: PRs 7/8 sind open (nicht merged).
mkdir -p "$TMP_TEST/json"
printf '%s' '{"number":7,"state":"open","merged":false,"merge_commit_sha":null,"merged_at":null}' > "$TMP_TEST/json/7.json"
printf '%s' '{"number":8,"state":"open","merged":false,"merge_commit_sha":null,"merged_at":null}' > "$TMP_TEST/json/8.json"
pr_json_fix() { local n="${1:-7}"; cat "$TMP_TEST/json/$n.json"; }
export LLAMA_BUILDER_PR_JSON_CMD="pr_json_fix"

# (a) Zwei-Commit-PR auf unveraenderter Basis: MERGE bringt BEIDE Commits.
out="$(apply_model "$CLONE" gigamodell 7 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "(a) PR #7 (2 Commits) -> Exit 0" || { fail "(a) Exit $rc"; printf '%s\n' "$out" | sed 's/^/    | /'; }
[[ -f "$CLONE/src/models/gigamodell.cpp" ]] && ok "(a) Modell-Datei aus PR vorhanden" || fail "(a) gigamodell.cpp fehlt"
grep -q gigamodell "$CLONE/src/llama-arch.cpp" && ok "(a) Registry-Zeile aus ZWEITEM Commit vorhanden" \
    || fail "(a) Registry-Zeile fehlt — Cherry-pick des Heads verliert Commits"
[[ "$(git -C "$CLONE" rev-parse HEAD)" != "$BASE_SHA" ]] && ok "(a) HEAD bewegt (Merge)" || fail "(a) HEAD noch Basis"

# (b) Konfliktfall: master veraendert dieselbe Stelle -> Merge scheitert,
#     Strategie = PR-Zweig direkt bauen, laut angekuendigt, Exit 0.
#     main zuruecksetzen: (a) hat den PR bereits in die Historie gemergt
#     (Ahnenschaftsfalle — ohne Reset waere der PR hier 'bereits nativ').
git -C "$CLONE" checkout -q main
git -C "$CLONE" reset -q --hard "$BASE_SHA"
printf '// + urmodell2\n' >> "$CLONE/src/llama-arch.cpp"
git -C "$CLONE" add -A
git -C "$CLONE" commit -q -m "master: EOF-Konkurrent"
git -C "$CLONE" push -q -f origin main
out="$(apply_model "$CLONE" gigamodell2 7 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && ok "(b) Konflikt-PR -> Exit 0 (PR-Zweig als Basis)" || { fail "(b) Exit $rc"; printf '%s\n' "$out" | sed 's/^/    | /'; }
head_ist="$(git -C "$CLONE" rev-parse HEAD)"
[[ "$head_ist" == "$P2_SHA" ]] && ok "(b) HEAD = PR-Head (in sich konsistenter Zweig gebaut)" \
    || fail "(b) HEAD '$head_ist' != PR-Head '$P2_SHA'"
grep -qE "PR-Zweig direkt|PR-Branch" <<<"$out" && ok "(b) Ankundigung 'PR-Zweig direkt' in der Ausgabe" \
    || fail "(b) keine Ankundigung: $(printf '%s\n' "$out" | tail -2)"
grep -qE "Konflikt" <<<"$out" && ok "(b) Konflikt wird genannt (kein stiller Rueckfall)" || fail "(b) Konflikt nicht genannt"
[[ -f "$CLONE/src/models/gigamodell.cpp" ]] && ok "(b) Modell-Datei im PR-Zweig-Bau vorhanden" || fail "(b) gigamodell.cpp fehlt im PR-Zweig"

# (c) Selbstheilung ueber den ganzen PR-Diff: nach (b) ist gigamodell nativ
#     (Datei existiert im ausgecheckten Baum) -> dritter PR-Lauf ueberspringt.
out="$(apply_model "$CLONE" gigamodell 7 2>&1)"; rc=$?
[[ $rc -eq 0 ]] && grep -q "bereits nativ" <<<"$out" && ok "(c) PR nach Integration -> 'bereits nativ'" \
    || fail "(c) Exit $rc / Ausgabe: $(printf '%s\n' "$out" | tail -2)"

# (d) Zwei unvereinbare PRs: der erste ist bereits im Baum, der zweite konfliktet
#     gegen ihn -> Exit 3, Baum bleibt beim ersten. KEIN stiller Sprung auf den
#     zweiten PR-Zweig (Nutzerfund 17.12.: das war die Luecke, die Bienenelfe
#     aus dem GPU-Bau vertrieben haette).
git -C "$CLONE" checkout -q -b pr8 "$BASE_SHA"
printf '// + gigamodell3\n' >> "$CLONE/src/llama-arch.cpp"
git -C "$CLONE" add -A
git -C "$CLONE" commit -q -m "gigamodell3 : gleicher Platz wie PR #7"
git -C "$CLONE" push -q origin HEAD:refs/pull/8/head
git -C "$CLONE" checkout -q "$P2_SHA"   # zurueck zum Stand des ersten PR — sonst waere pr8 selbst HEAD (Ahnen-Falle)
out="$(apply_model "$CLONE" gigamodell3 8 1 2>&1)"; rc=$?
[[ $rc -eq 3 ]] && ok "(d) unvereinbarer PR -> Exit 3 (lauter Abbruch)" || fail "(d) Exit $rc: $(printf '%s\n' "$out" | tail -2)"
grep -qE "UNVEREINBAR" <<<"$out" && ok "(d) Meldung nennt die Unvereinbarkeit" || fail "(d) Meldung fehlt: $out"
[[ "$(git -C "$CLONE" rev-parse HEAD)" == "$P2_SHA" ]] && ok "(d) Baum bleibt beim ersten PR (Head)" || fail "(d) Baumgesprung: $(git -C "$CLONE" rev-parse HEAD)"
grep -q gigamodell "$CLONE/src/llama-arch.cpp" && ! grep -q gigamodell3 "$CLONE/src/llama-arch.cpp" \
    && ok "(d) erster PR erhalten, zweiter nicht uebernommen" || fail "(d) Bauminhalt falsch"

# (e)-(g) Nutzerfund 18.12.: PR #31306 war squash-merged — der Tool versuchte, den
#     ROHEN Head auf master zu mergen (der Head ist nicht das, was gemerged wurde),
#     fiel auf den alten Zweig, und die Namens-Selbstheilung war blind, weil eine
#     Zahl keinen Namen traegt. Semantik: der Merge-Status WIRD GEFRAGE (GitHub-API,
#     Testnaht LLAMA_BUILDER_PR_JSON_CMD); merged -> lauter No-op mit Nennung des
#     Merge-Commits. Nicht merged -> Status genannt, normaler Merge-Versuch wie bisher.
#     Nicht erreichbar -> lauterer Hinweis, normaler Verlauf bleibt. Kein stiller Rueckfall.
if declare -f pr_info_json >/dev/null; then
    # (e) merged-PR: lauterer No-op, kein git-Aktion, HEAD bleibt Basis.
    printf '%s' '{"number":9,"state":"closed","merged":true,"merge_commit_sha":"deadbeef0","merged_at":"2026-11-02T17:37:28Z"}' > "$TMP_TEST/json/9.json"
    git -C "$CLONE" checkout -q main
    git -C "$CLONE" reset -q --hard "$BASE_SHA"
    out="$(apply_model "$CLONE" gloessmodell 9 2>&1)"; rc=$?
    [[ $rc -eq 0 ]] && ok "(e) merged-PR -> Exit 0" || { fail "(e) Exit $rc"; printf '%s\n' "$out" | sed 's/^/    | /'; }
    grep -q "IST MERGED" <<<"$out" && ok "(e) Meldung nennt den Merge-Status" || fail "(e) keine Merge-Meldung: $(printf '%s\n' "$out" | tail -2)"
    grep -q "deadbeef0" <<<"$out" && ok "(e) Merge-Commit genannt" || fail "(e) Merge-Commit nicht genannt"
    [[ "$(git -C "$CLONE" rev-parse HEAD)" == "$BASE_SHA" ]] && ok "(e) kein Merge-Versuch (HEAD bleibt Basis)" || fail "(e) HEAD bewegt: $(git -C "$CLONE" rev-parse HEAD)"
    [[ ! -f "$CLONE/src/models/gloessmodell.cpp" ]] && ok "(e) nichts eingebaut (No-op)" || fail "(e) Tree veraendert"

    # (f) nicht merged (offener PR): Status genannt, wie bisher normaler Merge.
    printf '%s' '{"number":10,"state":"open","merged":false,"merge_commit_sha":null,"merged_at":null}' > "$TMP_TEST/json/10.json"
    git -C "$CLONE" checkout -q main
    git -C "$CLONE" reset -q --hard "$BASE_SHA"
    git -C "$CLONE" checkout -q -b pr10 "$BASE_SHA"
    printf '// gloessmodell2\n' > "$CLONE/src/models/gloessmodell2.cpp"
    git -C "$CLONE" add -A; git -C "$CLONE" commit -q -m "gloessmodell2"
    git -C "$CLONE" push -q origin HEAD:refs/pull/10/head
    git -C "$CLONE" checkout -q main
    out="$(apply_model "$CLONE" gloessmodell2 10 2>&1)"; rc=$?
    [[ $rc -eq 0 ]] && ok "(f) offener PR -> normaler Merge, Exit 0" || { fail "(f) Exit $rc"; printf '%s\n' "$out" | sed 's/^/    | /'; }
    grep -qE "nicht merged" <<<"$out" && ok "(f) Status genannt, Merge-Versuch folgt" || fail "(f) Status-Meldung fehlt: $(printf '%s\n' "$out" | tail -2)"
    [[ -f "$CLONE/src/models/gloessmodell2.cpp" ]] && ok "(f) PR wie bisher integriert" || fail "(f) Integration fehlt"

    # (g) nicht erreichbar: lauterer Hinweis, normaler Verlauf bleibt.
    export LLAMA_BUILDER_PR_JSON_CMD="false"
    git -C "$CLONE" checkout -q main
    git -C "$CLONE" reset -q --hard "$BASE_SHA"
    git -C "$CLONE" checkout -q -b pr11 "$BASE_SHA"
    printf '// gloessmodell3\n' > "$CLONE/src/models/gloessmodell2.cpp"
    git -C "$CLONE" add -A; git -C "$CLONE" commit -q -m "gloessmodell3"
    git -C "$CLONE" push -q origin HEAD:refs/pull/11/head
    git -C "$CLONE" checkout -q main
    out="$(apply_model "$CLONE" gloessmodell3 11 2>&1)"; rc=$?
    [[ $rc -eq 0 ]] && ok "(g) offline -> Exit 0 (normaler Weg)" || { fail "(g) Exit $rc"; printf '%s\n' "$out" | sed 's/^/    | /'; }
    grep -q "nicht bestimmbar" <<<"$out" && ok "(g) lauterer Hinweis auf Unerreichbarkeit" || fail "(g) Hinweis fehlt: $(printf '%s\n' "$out" | tail -2)"
    [[ -f "$CLONE/src/models/gloessmodell2.cpp" ]] && ok "(g) PR wie bisher integriert (offline)" || fail "(g) Integration fehlt"
    # (h) Pretty-JSON (GitHub antwortet mit Leerzeichen nach dem Doppelpunkt):
    #     Felder müssen trotz Spaces parsebar sein.
    printf '%s' '{
  "number": 12,
  "state": "closed",
  "merged": true,
  "merge_commit_sha": "cafebabe1",
  "merged_at": "2026-11-02T17:37:28Z"
}' > "$TMP_TEST/json/12.json"
    j="$(pr_info_json 12)"
    [[ "$(pr_json_field "$j" merged)" == "true" ]] && ok "(h) pretty-JSON: merged lesbar" || fail "(h) merged nicht lesbar: [$(pr_json_field "$j" merged)]"
    [[ "$(pr_json_field "$j" merge_commit_sha)" == "cafebabe1" ]] && ok "(h) pretty-JSON: merge_sha lesbar" || fail "(h) merge_sha nicht lesbar"
    [[ "$(pr_json_field "$j" state)" == "closed" ]] && ok "(h) pretty-JSON: state lesbar" || fail "(h) state nicht lesbar"

    unset LLAMA_BUILDER_PR_JSON_CMD
else
    echo "  FAIL: pr_info_json existiert noch nicht — RED"
    exit 1
fi

if [[ $FEHLER -eq 0 ]]; then
    echo "PASS: test_pr_merge.sh"
    exit 0
else
    echo "FAIL: test_pr_merge.sh"
    exit 1
fi
