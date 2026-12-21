#!/usr/bin/env bash
# llama-builder.sh — baut llama-server aus llama.cpp-Quellen mit Modell-Supports.
#
# Gesteuert durch llama-builder.ini (gleicher Name, gleicher Ordner wie dieses Skript).
# Details, INI-Format und Exit-Codes: docs/PLAN.md und README.md.
#
# Exit-Codes: 0 Erfolg · 1 allgemeiner Fehler · 2 Usage/Aufrufparameter
#             3 Resolve-/Cherry-Pick-Konflikt · 4 Build-Fehler · 5 Verifikation fehlgeschlagen

set -euo pipefail

# --- Pfade -------------------------------------------------------------------
# Standard: INI gleichnamig und gleichgerichtet wie das Skript.
# LLAMA_BUILDER_INI ist ein expliziter Test-/Spezial-Hook (überschreibt den Standard).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${LLAMA_BUILDER_INI:=$SCRIPT_DIR/llama-builder.ini}"
# Kommandozeilenargumente (main() füllt sie; Tests setzen sie direkt).
BUILDER_ARGS=()

# --- Fehlermeldung ------------------------------------------------------------
# Laute Fehlermeldung an stderr + Exit mit dem übergebenen Code (nie verschlucken).
die() {
    local code="$1"; shift
    echo "FEHLER: $*" >&2
    exit "$code"
}

# --- INI-Parser ----------------------------------------------------------------

# ini_get <sektion> <schlüssel> -> Wert (leer, wenn nicht vorhanden)
# Liest Sektionen [name], schlüsselt 'schlüssel = wert' auf, ignoriert '#'/'#'- und
# '-Zeilen sowie Leerzeilen. Auskommentierte Modellzeilen gelten als Kommentar.
ini_get() {
    local section="$1" key="$2"
    [[ -f "$LLAMA_BUILDER_INI" ]] || return 0
    awk -v sec="$section" -v key="$key" '
        /^[[:space:]]*[#;]/ { next }
        /^[[:space:]]*$/ { next }
        /^[[:space:]]*\[[^]]+\][[:space:]]*$/ {
            line = $0
            gsub(/[[:space:]]/, "", line)
            insec = (substr(line, 2, length(line) - 2) == sec)
            next
        }
        insec && index($0, "=") > 0 {
            eq = index($0, "=")
            k = substr($0, 1, eq - 1)
            v = substr($0, eq + 1)
            sub(/[[:space:]]*[#;].*$/, "", v)   # Inline-Kommentar im Wert abschneiden
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
            if (k == key) { print v; exit }
        }
    ' "$LLAMA_BUILDER_INI"
}

# ini_models_active -> aktive Einträge aus [models], eine pro Zeile: name<TAB>ref
# Auskommentierte Zeilen ('# name = ***' oder '; name = ***') werden NICHT geliefert.
ini_models_active() {
    [[ -f "$LLAMA_BUILDER_INI" ]] || die 1 "INI-Datei fehlt: $LLAMA_BUILDER_INI"
    awk '
        /^[[:space:]]*[#;]/ { next }
        /^[[:space:]]*$/ { next }
        /^[[:space:]]*\[[^]]+\][[:space:]]*$/ {
            line = $0
            gsub(/[[:space:]]/, "", line)
            insec = (substr(line, 2, length(line) - 2) == "models")
            next
        }
        insec && index($0, "=") > 0 {
            eq = index($0, "=")
            name = substr($0, 1, eq - 1)
            ref = substr($0, eq + 1)
            sub(/[[:space:]]*[#;].*$/, "", ref)   # Inline-Kommentar im Wert abschneiden
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", ref)
            if (name != "" && ref != "") printf "%s\t%s\n", name, ref
        }
    ' "$LLAMA_BUILDER_INI"
}

# ini_find_entry_by_ref <ref> -> Name des [models]-Eintrags mit genau diesem Ref
#   (aktiv ODER auskommentiert), sonst leer. Nutzerfund 17.12.: ein erneut bestellter
#   Ref darf nicht am auskommentierten Alt-Eintrag scheitern — er wird reaktiviert.
ini_find_entry_by_ref() {
    local ref="$1"
    awk -v target="$ref" '
        /^[[:space:]]*\[/ { insec = ($0 ~ /^\[models\]/); next }
        insec {
            line = $0
            sub(/^[[:space:]]*#[[:space:]]*/, "", line)
            sub(/^[[:space:]]*;[[:space:]]*/, "", line)
            if (index(line, "=") == 0) next
            eq = index(line, "=")
            name = substr(line, 1, eq - 1); r = substr(line, eq + 1)
            sub(/[[:space:]]*[#;].*$/, "", r)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", r)
            if (r == target) { print name; exit }
        }
    ' "$LLAMA_BUILDER_INI"
}

# ini_entry_used <name> -> 0 wenn ein [models]-Eintrag diesen Namen traegt
#   (aktiv oder auskommentiert) — fuer die cli-<n>-Namensvergabe.
ini_entry_used() {
    local name="$1"
    awk -v want="$name" '
        /^[[:space:]]*\[/ { insec = ($0 ~ /^\[models\]/); next }
        insec {
            line = $0
            sub(/^[[:space:]]*#[[:space:]]*/, "", line)
            sub(/^[[:space:]]*;[[:space:]]*/, "", line)
            if (index(line, "=") == 0) next
            eq = index(line, "=")
            n = substr(line, 1, eq - 1)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", n)
            if (n == want) { found = 1; exit }
        }
        END { exit found ? 0 : 1 }
    ' "$LLAMA_BUILDER_INI"
}

# ini_uncomment_model <name> -> Eintrag reaktivieren: Kommentarpraefix und alten
#   Vermerk entfernen, Zeile wird 'name = ref'.
ini_uncomment_model() {
    local name="$1"
    local tmp
    tmp="$(mktemp "$LLAMA_BUILDER_INI.XXXXXX")"
    awk -v want="$name" '
        /^[[:space:]]*\[/ { insec = ($0 ~ /^\[models\]/); print; next }
        insec {
            line = $0
            t = line
            sub(/^[[:space:]]*#[[:space:]]*/, "", t)
            sub(/^[[:space:]]*;[[:space:]]*/, "", t)
            if (index(t, "=") > 0) {
                eq = index(t, "=")
                n = substr(t, 1, eq - 1); r = substr(t, eq + 1)
                sub(/[[:space:]]*[#;].*$/, "", r)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", n)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", r)
                if (n == want) { print n " = " r; next }
            }
        }
        { print }
    ' "$LLAMA_BUILDER_INI" > "$tmp"
    mv "$tmp" "$LLAMA_BUILDER_INI"
}

# ini_models_commented — die auskommentierten [models]-Eintrage als TAB-Zeilen.
# Basis-relative Nachbau-Pflicht (Nutzerfund 17.12.): der Vermerk dokumentiert den
# Stand der DAMALS gültigen Basis (usually master). Ist die tatsächliche Basis eine
# andere (z. B. ein PR-Zweig), muss geprüft und ggf. nachgebaut werden.
ini_models_commented() {
    awk '
        /^[[:space:]]*\[/ { insec = ($0 ~ /^\[models\]/); next }
        insec && ($0 ~ /^[[:space:]]*[#;]/) {
            line = $0
            sub(/^[[:space:]]*[#;][[:space:]]*/, "", line)
            if (index(line, "=") == 0) next
            eq = index(line, "=")
            name = substr(line, 1, eq - 1)
            ref = substr(line, eq + 1)
            sub(/[[:space:]]*[#;].*$/, "", ref)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", ref)
            if (name != "" && ref != "") printf "%s\t%s\n", name, ref
        }
    ' "$LLAMA_BUILDER_INI"
}

# ini_comment_model <name> <basis_hash> <datum>
# Kommentiert den aktiven Eintrag aus und schreibt den Vermerk hin:
#   # <name> = <ref>   ; bereits im Standard (Basis <basis_hash>, <datum>)
# Atomar: erst Temp-Datei, dann mv. Andere Zeilen bleiben unangetastet.
ini_comment_model() {
    local name="$1" basis_hash="$2" datum="$3"
    local tmp
    tmp="$(mktemp "$LLAMA_BUILDER_INI.XXXXXX")"
    awk -v name="$name" -v basis="$basis_hash" -v datum="$datum" '
        BEGIN { insec = 0; done = 0 }
        /^[[:space:]]*\[[^]]+\][[:space:]]*$/ {
            line = $0
            gsub(/[[:space:]]/, "", line)
            insec = (substr(line, 2, length(line) - 2) == "models")
            print
            next
        }
        !done && insec && index($0, "=") > 0 {
            eq = index($0, "=")
            cur = substr($0, 1, eq - 1)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", cur)
            if (cur == name) {
                printf "# %s   ; bereits im Standard (Basis %s, %s)\n", $0, basis, datum
                done = 1
                next
            }
        }
        { print }
        END { if (!done) exit 7 }
    ' "$LLAMA_BUILDER_INI" > "$tmp" || {
        rm -f "$tmp"
        die 1 "ini_comment_model: Eintrag '$name' nicht (aktiv) in [models] gefunden"
    }
    mv "$tmp" "$LLAMA_BUILDER_INI"
}

# ini_add_model <name> <ref>
# Hängt einen aktiven Eintrag an [models] an. Duplikat (aktiv ODER auskommentiert)
# -> lauter Fehler, Exit 1. Atomic-Schreiben.
ini_add_model() {
    local name="$1" ref="$2"
    [[ "$name" =~ ^[a-z0-9_-]+$ ]] || die 1 "Ungültiger Modellname '$name' (erlaubt sind [a-z0-9_-])"
    if grep -Eq "^[[:space:]]*#?[[:space:]]*${name}[[:space:]]*=" "$LLAMA_BUILDER_INI"; then
        die 1 "Duplikat: Eintrag '$name' existiert bereits in [models] (aktiv oder auskommentiert)"
    fi
    local tmp
    tmp="$(mktemp "$LLAMA_BUILDER_INI.XXXXXX")"
    # Newline-Guard: haengt die INI ohne abschliessendes Newline enden, wuerde der
    # neue Eintrag an die letzte Zeile geklebt (Review-Fund: cli-1 = ...verschmolzen).
    local letztes=""
    if [[ -s "$LLAMA_BUILDER_INI" ]]; then letztes="$(tail -c 1 "$LLAMA_BUILDER_INI")"; fi
    {
        cat "$LLAMA_BUILDER_INI"
        if [[ -n "$letztes" ]]; then printf '\n'; fi
        printf '%s = %s\n' "$name" "$ref"
    } > "$tmp"
    mv "$tmp" "$LLAMA_BUILDER_INI"
}

# --- Ziel-Logik ------------------------------------------------------------------

# resolve_destination -> CPU | GPU-CUDA | GPU-VULKAN
# Priorität: CLI '--destination <wert>' > Umgebungsvariable LLAMA_DEST > INI [build] destination.
# Ungültiger Wert oder '--destination' ohne Wert -> die 2 (Usage).
resolve_destination() {
    local wert="" quelle="" i=0
    while (( i < ${#BUILDER_ARGS[@]} )); do
        if [[ "${BUILDER_ARGS[$i]}" == "--destination" ]]; then
            if (( i + 1 >= ${#BUILDER_ARGS[@]} )); then
                die 2 "--destination erwartet einen Wert (CPU | GPU-CUDA | GPU-VULKAN)"
            fi
            wert="${BUILDER_ARGS[$((i + 1))]}"
            quelle="CLI --destination"
            i=$((i + 2))
        else
            i=$((i + 1))
        fi
    done
    if [[ -z "$wert" && -n "${LLAMA_DEST:-}" ]]; then
        wert="$LLAMA_DEST"
        quelle="Umgebungsvariable LLAMA_DEST"
    fi
    if [[ -z "$wert" ]]; then
        wert="$(ini_get build destination)"
        quelle="INI [build] destination"
    fi
    case "$wert" in
        CPU|GPU-CUDA|GPU-VULKAN)
            echo "$wert"
            return 0
            ;;
    esac
    die 2 "Ungültiges Ziel: '$wert' (erlaubt: CPU | GPU-CUDA | GPU-VULKAN; Quelle: $quelle)"
}

# --- Ref-Auflösung ---------------------------------------------------------------

# resolve_ref <ref> -> voller 40-Zeichen-Commit-Hash.
#   Reine Zahl (^[0-9]+$)        -> GitHub-PR-Nummer: fetch pull/<nr>/head im Klon.
#   Hex-String (^[0-9a-f]{7,40}$) -> Commit-Hash: rev-parse.
#   Sonst                         -> die 2 (Usage).
#   Nicht auflösbar               -> die 3.
# Der Klon, auf dem aufgelöst wird, steht in LLAMA_CLONE_DIR (sync_source setzt ihn;
# Tests setzen ihn direkt). Fehlender Klon ist ein lauter Fehler, kein Rückfall.
resolve_ref() {
    local ref="$1"
    if [[ -z "${LLAMA_CLONE_DIR:-}" || ! -d "$LLAMA_CLONE_DIR/.git" ]]; then
        die 1 "resolve_ref: kein Git-Klon gesetzt (LLAMA_CLONE_DIR='${LLAMA_CLONE_DIR:-}')"
    fi
    if [[ "$ref" =~ ^[0-9]+$ ]]; then
        # PR-Nummer: den PR-Head von origin holen und auflösen.
        if ! git -C "$LLAMA_CLONE_DIR" fetch origin "pull/$ref/head:refs/remotes/origin/pr-$ref" >/dev/null 2>&1; then
            die 3 "Ref nicht auflösbar: PR-Nummer '$ref' — origin hat keinen Ref pull/$ref/head"
        fi
        local sha
        if ! sha="$(git -C "$LLAMA_CLONE_DIR" rev-parse "refs/remotes/origin/pr-$ref^{commit}" 2>/dev/null)"; then
            die 3 "Ref nicht auflösbar: PR-Ref '$ref' geholt, aber nicht als Commit erkennbar"
        fi
        echo "$sha"
    elif [[ "$ref" =~ ^[0-9a-f]{7,40}$ ]]; then
        local sha
        if ! sha="$(git -C "$LLAMA_CLONE_DIR" rev-parse "${ref}^{commit}" 2>/dev/null)"; then
            die 3 "Ref nicht auflösbar: '$ref' ist kein bekannter Commit im Klon"
        fi
        echo "$sha"
    else
        die 2 "Ref nicht erkannt: '$ref' (erlaubt: reine Zahl = PR-Nummer, oder Hex-String mit 7-40 Zeichen = Commit-Hash)"
    fi
}

# --- Self-Healing-Check -----------------------------------------------------------

# model_marker_files <commit> -> Dateipfade, die der Commit als NEU anlegt.
# Vorrangig src/models/*; legt der Commit keine src/models-Datei an, die erste
# added-Datei. --no-renames: Rename-Commits (wie a9760f820 'rename Kolibri to
# Bienenelfe') zeigen so die neue Datei als A, nicht als R. Legt der Commit
# ueberhaupt keine Datei an (nur Modifikationen), ist das Ergebnis leer (exit 0) —
# dann entscheidet die Architektur-Registry.
model_marker_files() {
    local commit="$1"
    if [[ -z "${LLAMA_CLONE_DIR:-}" || ! -d "$LLAMA_CLONE_DIR/.git" ]]; then
        die 3 "model_marker_files: kein Git-Klon gesetzt (LLAMA_CLONE_DIR='${LLAMA_CLONE_DIR:-}')"
    fi
    local added
    if ! added="$(git -C "$LLAMA_CLONE_DIR" show --no-renames --name-only --diff-filter=A --format= "$commit" 2>/dev/null | sed '/^[[:space:]]*$/d')"; then
        die 3 "model_marker_files: Commit '$commit' nicht lesbar im Klon"
    fi
    if [[ -z "$added" ]]; then
        return 0
    fi
    local models
    models="$(printf '%s\n' "$added" | grep '^src/models/' || true)"
    if [[ -n "$models" ]]; then
        printf '%s\n' "$models"
    else
        printf '%s\n' "$added" | head -n 1
    fi
}

# model_is_native <name> <commit> -> exit 0, wenn das Modell im AKTUELLEN
# Quellbaum (HEAD des Klons) bereits enthalten ist: Markerdatei des Commits
# existiert ODER der Modell-Name kommt in der Architektur-Registry
# (src/llama-arch.cpp / include/llama-arch.h) vor. Sonst exit 1.
model_is_native() {
    local name="$1" commit="$2"
    local marker_out rc
    marker_out="$(model_marker_files "$commit" 2>&1)"; rc=$?
    if (( rc != 0 )); then
        [[ -n "$marker_out" ]] && printf '%s\n' "$marker_out" >&2
        die 3 "model_is_native: Marker fuer Commit '$commit' nicht bestimmbar"
    fi
    local marker
    if [[ -n "$marker_out" ]]; then
        while IFS= read -r marker; do
            [[ -z "$marker" ]] && continue
            if [[ -f "$LLAMA_CLONE_DIR/$marker" ]]; then
                return 0
            fi
        done <<< "$marker_out"
    fi
    local reg
    for reg in src/llama-arch.cpp include/llama-arch.h; do
        if [[ -f "$LLAMA_CLONE_DIR/$reg" ]] && grep -qi -- "$name" "$LLAMA_CLONE_DIR/$reg"; then
            return 0
        fi
    done
    # Dritter Zweig: der Support-Commit liegt bereits in der Historie des ausgecheckten
    # Baums (Markerdatei spaeter entfernt/umbenannt, Registry ohne Namen) -> nativ.
    if git -C "$LLAMA_CLONE_DIR" merge-base --is-ancestor "$commit" HEAD >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

# --- Clone / Checkout / Build / Verifikation --------------------------------------

# sync_source <clone_dir> -> klont repo_url (aus INI [build]) nach clone_dir,
# falls dort noch kein Klon; sonst git fetch origin.
sync_source() {
    local clone_dir="$1"
    local repo_url
    repo_url="$(ini_get build repo_url)"
    [[ -n "$repo_url" ]] || die 1 "sync_source: INI [build] repo_url ist leer"
    if [[ -d "$clone_dir/.git" ]]; then
        echo "llama-builder: Klon '$clone_dir' aktualisiert (git fetch origin)"
        git -C "$clone_dir" fetch origin || die 1 "sync_source: git fetch in '$clone_dir' fehlgeschlagen"
    elif [[ -d "$clone_dir" && -n "$(ls -A "$clone_dir" 2>/dev/null)" ]]; then
        die 1 "sync_source: '$clone_dir' existiert, ist aber kein Git-Klon"
    else
        echo "llama-builder: Kloniere '$repo_url' nach '$clone_dir'"
        git clone "$repo_url" "$clone_dir" || die 1 "sync_source: Klonen von '$repo_url' fehlgeschlagen"
    fi
}

# checkout_ref <clone_dir> <commit> -> Checkout mit --force, DANACH Pflicht-Pruefung
# git rev-parse HEAD == aufgeloester Commit. Kern des llama_commit_build.py-Bug-Fixes:
# nie blind HEAD kompilieren.
checkout_ref() {
    local clone_dir="$1" commit="$2"
    local aufloesung
    if ! aufloesung="$(git -C "$clone_dir" rev-parse "${commit}^{commit}" 2>/dev/null)"; then
        die 3 "checkout_ref: Commit '$commit' nicht im Klon '$clone_dir'"
    fi
    git -C "$clone_dir" checkout --force "$aufloesung" >/dev/null 2>&1 \
        || die 3 "checkout_ref: Checkout von '$commit' fehlgeschlagen"
    local head
    head="$(git -C "$clone_dir" rev-parse HEAD)"
    if [[ "$head" != "$aufloesung" ]]; then
        die 3 "checkout_ref: HEAD zeigt auf '$head', erwartet '$aufloesung' — Build-Commit-Garantie verletzt"
    fi
}

# --- Merge-Status von PRs (Nutzerfund 18.12.: PR #31306 war squash-merged — der
#     rohe PR-Head ist nicht das, was gemerged wurde, und eine Zahl traegt keinen
#     Namen, also war die 'bereits enthalten'-Pruefung blind. Semantik: der
#     GitHub-Merge-Status wird VOR jedem Merge-Versuch gefragt und laut gemeldet.
#     Unerreichbar -> lauterer Hinweis, dann normaler Verlauf. Kein stiller Rueckfall.
#     Testnaht: LLAMA_BUILDER_PR_JSON_CMD (Kommando, das den PR-JSON liefert).
pr_info_json() {
    local nr="$1" out
    if [[ -n "${LLAMA_BUILDER_PR_JSON_CMD:-}" ]]; then
        out="$(eval "$LLAMA_BUILDER_PR_JSON_CMD" "$nr" 2>/dev/null)" || return 1
        [[ -z "$out" ]] && return 1
        printf '%s\n' "$out"
        return 0
    fi
    out="$(curl -fs --max-time 20 "https://api.github.com/repos/ggml-org/llama.cpp/pulls/$nr" 2>/dev/null)" || return 1
    [[ -z "$out" ]] && return 1
    printf '%s\n' "$out"
}

pr_json_field() {
    printf '%s' "$1" | grep -oE "\"$2\"[[:space:]]*:[[:space:]]*(\"[^\"]*\"|true|false|null|[0-9]+)" | head -1 | sed -E 's/^"[0-9a-z_]+"[[:space:]]*:[[:space:]]*//; s/^"//; s/"$//'
}

# apply_model <clone_dir> <name> <ref>
# Modell bereits nativ im Quellbaum -> ueberspringen (Meldung, Rueckgabe 0).
# PR-Nummer  -> ZUERST Merge-Status pruefen (siehe oben): merged -> lauter No-op
#              mit Nennung des GitHub-Merge-Commits. Sonst: den GANZEN PR-Zweig
#              mergen (Three-Way ab Verzweigungspunkt; Cherry-pick nur des Heads
#              wuerde Mehr-Commit-PRs beschneiden). Echter Merge-Konflikt ->
#              PR-Zweig direkt als Basis bauen (der Zweig ist in sich konsistent),
#              laut angekuendigt — keine Sackgasse, kein stiller Rueckfall.
# Commit-Hash -> cherry-pick --no-edit. Konflikt -> die 3 (Klon zurueckgesetzt).
apply_model() {
    local clone_dir="$1" name="$2" ref="$3" tree_dirty="${4:-0}"
    local commit
    if [[ "$ref" =~ ^[0-9]+$ ]]; then
        local jstate
        if jstate="$(pr_info_json "$ref")"; then
            if [[ "$(pr_json_field "$jstate" merged)" == "true" ]]; then
                echo "llama-builder: PR #$ref IST MERGED ($(pr_json_field "$jstate" merged_at), GitHub-Merge $(pr_json_field "$jstate" merge_commit_sha)) — Inhalt ist bereits in master. Kein Auftrag, uebersprungen. Fuer die 'bereits enthalten'-Pruefung Modellnamen in der INI verwenden, keine Zahlen."
                return 0
            fi
            echo "llama-builder: PR #$ref: nicht merged (GitHub-Status $(pr_json_field "$jstate" state)) — regulärer Merge-Versuch."
        else
            echo "llama-builder: PR #$ref: Merge-State nicht bestimmbar (API nicht erreichbar) — wie bisher normaler Merge-Versuch."
        fi
    fi
    commit="$(resolve_ref "$ref")"
    if model_is_native "$name" "$commit"; then
        echo "llama-builder: Modell '$name' ist bereits nativ enthalten — uebersprungen."
        return 0
    fi
    if [[ "$ref" =~ ^[0-9]+$ ]]; then
        local prref="refs/remotes/origin/pr-$ref"
        echo "llama-builder: Merge PR #$ref (vollstaendiger Zweig, Head $commit)"
        if git -C "$clone_dir" merge --no-edit "$prref" >/dev/null 2>&1; then
            return 0
        fi
        git -C "$clone_dir" merge --abort >/dev/null 2>&1 || true
        local datum_pr
        datum_pr="$(git -C "$clone_dir" show -s --format=%ci "$commit" 2>/dev/null | cut -d' ' -f1)"
        if [[ "$tree_dirty" == "0" ]]; then
            echo "llama-builder: ACHTUNG — Merge-Konflikt von PR #$ref gegen die Basis. Baue PR-Zweig direkt (PR-Head $commit, Stand $datum_pr): der Zweig ist in sich konsistent; juengere Aenderungen der Basis fehlen darin."
            checkout_ref "$clone_dir" "$commit"
            return 0
        fi
        # Baum enthaelt bereits andere Arbeit (z. B. einen früheren PR). Ein Sprung
        # auf den PR-Zweig wuerde sie still verlieren (Nutzerfund 17.12.: zwei
        # konfliktbehaftete PRs sind nicht stapelbar). Deshalb: Cherry-pick der
        # PR-Commits auf den bestehenden Baum; nichts -> lauter Abbruch, Baum bleibt.
        echo "llama-builder: Merge-Konflikt von PR #$ref, aber der Baum traegt bereits andere Arbeit — versuche Cherry-pick der PR-Commits (Stand $datum_pr)."
        local pc
        for pc in $(git -C "$clone_dir" rev-list --reverse "$prref"); do
            git -C "$clone_dir" merge-base --is-ancestor "$pc" HEAD 2>/dev/null && continue
            if ! git -C "$clone_dir" cherry-pick --no-edit "$pc" >/dev/null 2>&1; then
                git -C "$clone_dir" cherry-pick --abort >/dev/null 2>&1 || true
                die 3 "apply_model: PR #$ref ist mit der bereits eingearbeiteten Arbeit UNVEREINBAR (Cherry-Pick-Konflikt bei ${pc:0:9}). Der Baum bleibt, wie er ist — PR #$ref wurde NICHT uebernommen. Eintrag '$name' in der INI korrigieren oder auskommentieren; diese Unvereinbarkeit laesst sich automatisch nicht loesen."
            fi
        done
        return 0
    fi
    echo "llama-builder: Cherry-picke Modell-Support '$name' ($commit)"
    if ! git -C "$clone_dir" cherry-pick --no-edit "$commit" >/dev/null 2>&1; then
        git -C "$clone_dir" cherry-pick --abort >/dev/null 2>&1 || true
        die 3 "apply_model: Cherry-Pick-Konflikt bei Modell '$name' (Commit $commit) — Klon zurueckgesetzt. Eintrag '$name' in der INI korrigieren oder auskommentieren, sonst wiederholt jeder Lauf den Konflikt."
    fi
}

# build <clone_dir> <dest> <cuda_arch>
# cmake-Konfiguration + Build des Ziels llama-server. Ziel-Mapping — jedes Backend
# wird JEDES Mal explizit ON/OFF gesetzt, damit beim Zielwechsel kein Flag aus dem
# CMake-Cache uebrig bleibt (Review-Fund: GPU-CUDA -> GPU-VULKAN liesse CUDA=ON stehen):
#   CPU        -> -DGGML_CUDA=OFF -DGGML_VULKAN=OFF
#   GPU-CUDA   -> -DGGML_CUDA=ON  -DGGML_VULKAN=OFF (+ -DCMAKE_CUDA_ARCHITECTURES)
#   GPU-VULKAN -> -DGGML_CUDA=OFF -DGGML_VULKAN=ON
# Build-Ordner: <clone_dir>/build. Build-Fehler -> die 4.
build() {
    local clone_dir="$1" dest="$2" cuda_arch="$3"
    local extra=()
    case "$dest" in
        CPU)        extra=(-DGGML_CUDA=OFF -DGGML_VULKAN=OFF) ;;
        GPU-CUDA)   extra=(-DGGML_CUDA=ON -DGGML_VULKAN=OFF)
                    [[ -n "$cuda_arch" ]] && extra+=("-DCMAKE_CUDA_ARCHITECTURES=$cuda_arch") ;;
        GPU-VULKAN) extra=(-DGGML_CUDA=OFF -DGGML_VULKAN=ON) ;;
        *)          die 2 "build: unbekanntes Ziel '$dest' (CPU | GPU-CUDA | GPU-VULKAN)" ;;
    esac
    local jobs
    jobs="$(nproc 2>/dev/null || echo 2)"
    echo "llama-builder: Konfiguriere CMake ($dest), baue llama-server ($jobs Jobs)"
    cmake -S "$clone_dir" -B "$clone_dir/build" -DCMAKE_BUILD_TYPE=Release "${extra[@]}" \
        || die 4 "build: cmake-Konfiguration fehlgeschlagen ($dest)"
    cmake --build "$clone_dir/build" --config Release --target llama-server -j "$jobs" \
        || die 4 "build: Kompilierung fehlgeschlagen ($dest)"
}

# verify_build <clone_dir> <erwarteter_commit>
# 'llama-server --version' muss den erwarteten Commit melden (Praefix-Vergleich,
# die Versionszeile traegt einen Kurz-Hash). Abweichung -> die 5.
# Binary-Pfade: llama.cpp legt unter build/bin/ ab (E2E-Beweis auf der Testmaschine), generische
# cmake-Layouts direkt unter build/. Beide werden geprueft; keines gefunden -> laut.
# Das gefundene Binary steht danach in VERIFIED_BINARY.
VERIFIED_BINARY=""
verify_build() {
    local clone_dir="$1" expected="$2"
    local binary="" candidate
    for candidate in "$clone_dir/build/bin/llama-server" "$clone_dir/build/llama-server"; do
        if [[ -x "$candidate" ]]; then
            binary="$candidate"
            break
        fi
    done
    if [[ -z "$binary" ]]; then
        die 5 "verify_build: llama-server nicht gefunden (weder '$clone_dir/build/bin/llama-server' noch '$clone_dir/build/llama-server')"
    fi
    VERIFIED_BINARY="$binary"
    local version
    # Ganze Ausgabe einsammeln (kein head-Pipeline: SIGPIPE/pipefail-Exit 141 bei
    # mehrzeiliger Version, Review-Fund), dann den Commit-Hash darin suchen.
    if ! version="$("$binary" --version 2>&1)"; then
        die 5 "verify_build: '$binary' --version fehlgeschlagen"
    fi
    local gemeldet=""
    gemeldet="$(printf '%s\n' "$version" | sed -n 's/.*commit \([0-9a-f]\{7,40\}\).*/\1/p')"
    gemeldet="${gemeldet%%$'\n'*}"   # erste Trefferzeile (pipefail-sicher, kein head)
    if [[ -z "$gemeldet" ]]; then
        die 5 "verify_build: Versionszeile nennt keinen Commit: '$version'"
    fi
    if [[ "${expected:0:${#gemeldet}}" != "$gemeldet" ]]; then
        die 5 "verify_build: Build meldet Commit '$gemeldet', erwartet '$expected' — Verifikation fehlgeschlagen"
    fi
    echo "llama-builder: Verifikation ok: llama-server meldet Commit $gemeldet (erwartet $expected)"
}

# --- Hauptablauf ------------------------------------------------------------------

main() {
    BUILDER_ARGS=("$@")

    # (1)+(2) Ziel ermitteln (CLI > Env > INI; ungueltig -> Exit 2)
    local dest cuda_arch base_ref clone_dir datum
    dest="$(resolve_destination)"
    base_ref="$(ini_get build base_ref)"
    [[ -n "$base_ref" ]] || die 2 "INI [build] base_ref ist leer"
    cuda_arch="$(ini_get build cuda_arch)"
    clone_dir="${LLAMA_CLONE_DIR:-$SCRIPT_DIR/llama.cpp}"
    LLAMA_CLONE_DIR="$clone_dir"
    datum="$(date +%Y-%m-%d)"

    # (3) Quelle holen und Basis-Ref fest auschecken (HEAD-Garantie in checkout_ref).
    # Branch-Refs werden gegen origin aufgeloest (sync_source hat gerade fetched):
    # der lokale Ast kann vom Klonzeitpunkt stale sein (Review-Fund Kritisch 1).
    sync_source "$clone_dir"
    local base_commit
    if ! base_commit="$(git -C "$clone_dir" rev-parse "origin/${base_ref}^{commit}" 2>/dev/null)"; then
        if ! base_commit="$(git -C "$clone_dir" rev-parse "${base_ref}^{commit}" 2>/dev/null)"; then
            die 3 "base_ref '$base_ref' ist im Klon nicht aufloesbar (weder origin/$base_ref noch lokal)"
        fi
    fi
    checkout_ref "$clone_dir" "$base_commit"

    # tree_dirty: 1, wenn HEAD nicht mehr die Basis traegt (es wurde schon Arbeit
    # eingearbeitet). apply_model braucht das, um einen Baum mit bereits
    # eingearbeiteter Arbeit nicht durch einen Sprung auf einen PR-Zweig zu
    # verlieren (Nutzerfund 17.12.: zwei unvereinbare PRs).
    tree_dirty() {
        [[ "$(git -C "$clone_dir" rev-parse HEAD)" != "$base_commit" ]] && echo 1 || echo 0
    }

    # (4) Alle AKTIVEN INI-Modelle abarbeiten: nativ -> auskommentieren, sonst einbauen
    local uebersprungen=() angewendet=()
    local zeile name ref commit
    while IFS=$'\t' read -r name ref; do
        [[ -z "$name" ]] && continue
        commit="$(resolve_ref "$ref")"
        if model_is_native "$name" "$commit"; then
            ini_comment_model "$name" "${base_commit:0:9}" "$datum"
            echo "llama-builder: Modell '$name' bereits im Standard — INI-Eintrag auskommentiert."
            uebersprungen+=("$name")
        else
            apply_model "$clone_dir" "$name" "$ref" "$(tree_dirty)"
            angewendet+=("$name")
        fi
    done < <(ini_models_active)

    # (5) CLI-Refs (Positional-Argumente, nicht --destination und dessen Wert):
    #     als 'cli-<n>' in die INI aufnehmen, dann wie in (4) behandeln.
    local n=0 arg i=0 skip_next=0
    while (( i < ${#BUILDER_ARGS[@]} )); do
        arg="${BUILDER_ARGS[$i]}"
        if [[ "$arg" == "--destination" ]]; then
            i=$((i + 2))
            continue
        fi
        if [[ "$arg" == --* ]]; then
            die 2 "Unbekannte Option: '$arg' (unterstuetzt: --destination <wert>; Positional-Argumente = Modell-Refs)"
        fi
        # Ref zuerst validieren: ein Usage-Fehler darf die Zustandsdatei nicht versehren
        # (Review-Fund: ini_add_model vor resolve_ref hinterliess 'cli-1 = xyz!' dauerhaft).
        # '|| return $?' noetig: ein die in der Befehls-Substitution verlaesst nur diese;
        # ohne Rueckgabe wuerde main mit leerem commit weiterlaufen (set +e im Aufrufer).
        commit="$(resolve_ref "$arg")" || return $?
        # Ref bereits eingetragen (aktiv oder auskommentiert)? -> Eintrag wiederverwenden
        # und reaktivieren (Nutzerfund: auskommentierter Alt-Eintrag blockierte den
        # erneut bestellten Befehl). Sonst: naechster freier cli-<n>-Name.
        local mname
        mname="$(ini_find_entry_by_ref "$arg")"
        if [[ -n "$mname" ]]; then
            ini_uncomment_model "$mname"
            echo "llama-builder: CLI-Ref '$arg' trifft bestehenden Eintrag '$mname' — reaktiviert."
        else
            n=$((n + 1))
            while ini_entry_used "cli-$n"; do n=$((n + 1)); done
            mname="cli-$n"
            ini_add_model "$mname" "$arg"
        fi
        if model_is_native "$mname" "$commit"; then
            ini_comment_model "$mname" "${base_commit:0:9}" "$datum"
            echo "llama-builder: CLI-Modell '$mname' bereits im Standard — INI-Eintrag auskommentiert."
            uebersprungen+=("$mname")
        else
            apply_model "$clone_dir" "$mname" "$arg" "$(tree_dirty)"
            angewendet+=("$mname")
        fi
        i=$((i + 1))
    done

    # (6) Basis-relative Nachbau-Pflicht fuer auskommentierte Eintrage: Der
    #     Vermerk dokumentiert die DAMALIGE Basis. Ist die aktuelle Basis eine
    #     andere (z. B. ein PR-Zweig), wird gegen sie geprueft und nachgebaut.
    #     Nicht aufloesbare Refs sind Doku-Zeilen: laut uebersprungen, nichts
    #     wird geaendert. Der Kommentar bleibt stehen.
    local cname ccommit cres
    while IFS=$'\t' read -r cname ccommit; do
        [[ -z "$cname" ]] && continue
        if [[ "$ccommit" =~ ^[0-9]+$ ]]; then
            cres="$(resolve_ref "$ccommit")" || {
                echo "llama-builder: Doku-Zeile '$cname' (PR $ccommit): Ref nicht aufloesbar — uebersprungen."
                continue
            }
        else
            cres="$(git -C "$clone_dir" rev-parse "${ccommit}^{commit}" 2>/dev/null)" || {
                echo "llama-builder: Doku-Zeile '$cname' (Ref $ccommit): nicht im Klon aufloesbar — uebersprungen (Dokumentation, kein Auftrag)."
                continue
            }
        fi
        if model_is_native "$cname" "$cres"; then
            continue
        fi
        echo "llama-builder: Modell '$cname' auf der AKTUELLEN Basis nicht enthalten — nachgebaut (Kommentar bleibt; 'bereits im Standard' beschreibt eine fruehere Basis)."
        apply_model "$clone_dir" "$cname" "$ccommit" "$(tree_dirty)"
        angewendet+=("$cname")
    done < <(ini_models_commented)

    # (7) Bauen und gegen den finalen HEAD verifizieren
    build "$clone_dir" "$dest" "$cuda_arch"
    local final_commit
    final_commit="$(git -C "$clone_dir" rev-parse HEAD)"
    verify_build "$clone_dir" "$final_commit"

    # (7) Erfolgsmeldung
    echo "llama-builder: FERTIG"
    echo "  Build:   ${VERIFIED_BINARY:-$clone_dir/build/llama-server}"
    echo "  Commit:  $final_commit"
    echo "  Ziel:    $dest"
    echo "  uebersprungen (nativ): $(IFS=', '; echo "${uebersprungen[*]:-keine}")"
    echo "  angewendet (cherry-pick): $(IFS=', '; echo "${angewendet[*]:-keine}")"
}

# --- Skript wurde aufgerufen (nicht gesourct): Hauptablauf starten --------------
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi