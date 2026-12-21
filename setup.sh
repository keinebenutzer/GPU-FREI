#!/usr/bin/env bash
# setup.sh — GPU_FREI Setup-Assistent (Task 3 des GPU_FREI-Setups).
#
# Ablauf (Spec 2026-12-20 + Task-3-Brief):
#   1. Hardware-Erkennung (setup/hwcheck.py --json) oder FIXTURE-Datei lesen,
#      Tabelle drucken (eine Zeile pro Karte: Name, VRAM total/frei bzw. GTT,
#      Compute/Arch; dann RAM, CPU-Kerne, AVX2)
#   2. Routing-Vorschlag (setup/route.py --json) zeigen — ALLE Hinweise
#      ungekürzt und sichtbar (Controller-Ruling)
#   3. Bei spur=verweis_mini_strata oder spur=stopp: laut mit Begründung
#      beenden (Exit 0), OHNE etwas zu installieren
#   4. Bestätigung per read -r; bei „n" Auswahlmenü der zulässigen Spuren
#   5. apt-Bootstrap (Paketliste exakt wie in den Global Constraints)
#   6. rustup/uv nur bei Bedarf (rust für metasearch, uv für den Agent)
#   7. Schritte 5)–8) der Spec: Engine-Bau (Task 4 — vendorierter llama-builder)
#      sowie Suche/Agenten/Proxy/Desktop/Bericht (Task 5 — implementiert:
#      metasearch-Bau von GitHub, Agenten nach ~/Machen, lighttpd-Proxy mit
#      Port-80-Konfliktabfrage, ~/.local/bin/Elfe-Start + Desktop-Eintrag,
#      Abschlussbericht „was läuft wo“)
#
# Modi (Umgebungsvariablen/Optionen):
#   GPU_FREI_DRYRUN=1   geplante Befehle nur ausgeben; nichts ausführen,
#                       nichts installieren, keine .gpu_frei_plan.json schreiben
#   FIXTURE=<datei>     Erkennungs-dict aus dieser JSON-Datei nehmen statt
#                       Live-Erkennung (für Tests)
#   --yes-fixture       Fixture-Modus + automatische Bestätigung (braucht
#                       FIXTURE; einziger nicht-interaktiver Weg)
#
# Exit-Codes:
#   0  Erfolg — auch der geplante Abschluss bei verweis_mini_strata/stopp
#      bzw. dem Nutzer-Abbruch im Spur-Menü
#   1  Laufzeit-Defekt (Erkennung, Routing, Befehlsausführung, nicht
#      implementierter Schritt)
#   2  Eingabefehler (Argumente, FIXTURE kaputt, --yes-fixture ohne FIXTURE)
#   3  Kein TTY und keine Auto-Bestätigung — „interaktiv starten"
set -euo pipefail

SKRIPT_VERZEICHNIS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Paketliste wie in den Global Constraints des Projektplans — ergänzt um
# libclang-dev (E2E-Fund Beweismaschine 20.12.: der metasearch-Bindgen von
# btls-sys braucht libclang + Resource-Header fuer BoringSSL) und libssl-dev
# (E2E-Fund Beweismaschine 20.12.: llama-server braucht OpenSSL-Header fuer den
# -hf-Download; llama.cpp aktiviert LLAMA_OPENSSL automatisch, wenn sie da sind).
PAKETE="build-essential libclang-dev libssl-dev cmake ninja-build git libvulkan-dev glslang-tools vulkan-tools pciutils python3-venv lighttpd libnotify-bin"

abort() { echo "FEHLER: $*" >&2; exit 1; }
# Eingabefehler (Argumente/Modi/FIXTURE) laut Exit-Code-Vertrag mit 2 beenden —
# Laufzeit-/Engine-Fehler bleiben bei abort() mit 1.
abort_eingabe() { echo "FEHLER: $*" >&2; exit 2; }

benutzung() {
  cat <<'EOF'
Benutzung: ./setup.sh [--yes-fixture]

Modi (Umgebungsvariablen):
  GPU_FREI_DRYRUN=1   geplante Befehle nur ausgeben (nichts ausführen/schreiben)
  FIXTURE=<datei>     Erkennungs-dict aus JSON-Datei statt Live-Erkennung

Optionen:
  --yes-fixture   Fixture-Modus + Auto-Bestätigung (braucht FIXTURE)
  --help          diese Hilfe

Exit-Codes: 0 Erfolg/geplanter Abschluss · 1 Laufzeit-Defekt ·
            2 Eingabefehler · 3 kein TTY („interaktiv starten")
EOF
}

# ------------------------------------------------------------------ Eingaben
AUTO_BESTAETIGT=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes-fixture) AUTO_BESTAETIGT=1 ;;
    --help) benutzung; exit 0 ;;
    *) echo "FEHLER: Unbekanntes Argument: $1" >&2; benutzung >&2; exit 2 ;;
  esac
  shift
done

DRYRUN=0
if [[ -n "${GPU_FREI_DRYRUN:-}" ]]; then
  if [[ "$GPU_FREI_DRYRUN" == "1" ]]; then
    DRYRUN=1
  else
    abort_eingabe "GPU_FREI_DRYRUN muss 1 sein (war: $GPU_FREI_DRYRUN)."
  fi
fi

FIXTURE="${FIXTURE:-}"
if [[ $AUTO_BESTAETIGT -eq 1 && -z "$FIXTURE" ]]; then
  abort_eingabe "--yes-fixture braucht FIXTURE=<datei> (Test-Modus ohne TTY)."
fi

# Kein TTY und keine Auto-Bestätigung -> lauter Abbruch, keine stillen Defaults.
if [[ $AUTO_BESTAETIGT -eq 0 && ! -t 0 ]]; then
  echo "FEHLER: Kein interaktives Terminal erkannt." >&2
  echo "Der Setup-Assistent muss interaktiv starten: ./setup.sh direkt im Terminal ausführen." >&2
  echo "(Nicht-interaktiv nur im Test-Modus: FIXTURE=<datei> ./setup.sh --yes-fixture)" >&2
  exit 3
fi

if ! command -v python3 >/dev/null 2>&1; then
  abort "python3 fehlt — auf Linux Mint/Ubuntu vorinstalliert; bitte installieren (z. B. sudo apt-get install -y python3)."
fi

# ------------------------------------------------------- Temp-Dateien + Helfer
HW_TMP="$(mktemp)"
PLAN_TMP="$(mktemp)"
trap 'rm -f "$HW_TMP" "$PLAN_TMP"' EXIT

pruefe_json_objekt() {  # $1 = Datei; bricht laut ab, wenn kein JSON-Objekt
  python3 - "$1" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        daten = json.load(f)
except Exception as exc:
    print(f"Kein gültiges JSON: {exc}", file=sys.stderr)
    sys.exit(1)
if not isinstance(daten, dict):
    print("Kein JSON-Objekt erwartet (Erkennungs-dict von hwcheck.py).", file=sys.stderr)
    sys.exit(1)
PY
}

tabelle_drucken() {  # $1 = Erkennungs-JSON-Datei
  python3 - "$1" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    hw = json.load(f)
print("Hardware-Tabelle:")
for g in hw.get("nvidia", []):
    frei = f"{g['free_gb']:.1f} GB frei" if g.get("free_gb") is not None else "frei: unbekannt"
    print(f"  NVIDIA {g.get('name', '?')}: VRAM {g.get('vram_gb', 0):.1f} GB, {frei}, "
          f"Compute/Arch {g.get('arch', '?')}, Treiber {g.get('driver', '?')}")
for g in hw.get("amd", []):
    uma = " (UMA)" if g.get("uma") else ""
    print(f"  AMD {g.get('name', '?')}: VRAM {g.get('vram_gb', 0):.1f} GB, "
          f"GTT {g.get('gtt_gb', 0):.1f} GB, Arch {g.get('arch', '?')}{uma}")
for r in hw.get("drm_andere", []):
    print(f"  DRM-Gerät {r.get('vendor_id', 0):#06x}:{r.get('device_id', 0):#04x} "
          f"{r.get('name', '?')} — VRAM nicht erfasst")
if not (hw.get("nvidia") or hw.get("amd") or hw.get("drm_andere")):
    print("  Keine Grafikkarte erkannt.")
print(f"RAM: {hw.get('ram_gb', 0):.1f} GB")
c = hw.get("cpu", {})
avx = "ja" if c.get("avx2") else "nein"
print(f"CPU: {c.get('model', 'unbekannt')} — {c.get('cores', 0)} Kerne, AVX2: {avx}")
PY
}

plan_feld() {  # $1 = Feldname; Wert aus der temporären Plan-Datei
  python3 -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    p = json.load(f)
v = p[sys.argv[2]]
print("" if v is None else v)' "$PLAN_TMP" "$1"
}

vorschlag_zeigen() {  # $1 = Überschrift, $2 = Plan-JSON-Datei
  echo ""
  echo "$1"
  python3 - "$2" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    p = json.load(f)
ziel = p["destination"] if p["destination"] else "— (nichts bauen)"
print(f"  Spur: {p['spur']}")
print(f"  Ziel: {ziel}")
print(f"  Quant: {p['quant']}   ctx: {p['ctx']}   ngl: {p['ngl']}")
for h in p.get("hinweise", []):
    print(f"Hinweis: {h}")
PY
}

# ---------------------------------------------------- 1. Hardware-Erkennung
if [[ -n "$FIXTURE" ]]; then
  if [[ ! -f "$FIXTURE" ]]; then
    abort_eingabe "FIXTURE-Datei fehlt: $FIXTURE"
  fi
  if ! pruefe_json_objekt "$FIXTURE"; then
    abort_eingabe "FIXTURE ist kein gültiges Erkennungs-dict: $FIXTURE"
  fi
  cp "$FIXTURE" "$HW_TMP"
  echo "Erkennungs-dict aus FIXTURE genommen: $FIXTURE (Live-Erkennung übersprungen)"
else
  echo "Hardware-Erkennung läuft (setup/hwcheck.py --json) ..."
  if ! python3 "$SKRIPT_VERZEICHNIS/setup/hwcheck.py" --json > "$HW_TMP"; then
    abort "Hardware-Erkennung (setup/hwcheck.py) ist fehlgeschlagen (siehe Ausgabe oben)."
  fi
  if ! pruefe_json_objekt "$HW_TMP"; then
    abort "Erkennungs-Ergebnis ist kein gültiges JSON-Objekt."
  fi
fi

echo ""
tabelle_drucken "$HW_TMP"

# ---------------------------------------------------------------- 2. Routing
if ! python3 "$SKRIPT_VERZEICHNIS/setup/route.py" --json < "$HW_TMP" > "$PLAN_TMP"; then
  abort "Routing (setup/route.py) ist fehlgeschlagen (siehe Ausgabe oben)."
fi

vorschlag_zeigen "Routing-Vorschlag (setup/route.py):" "$PLAN_TMP"

SPUR="$(plan_feld spur)"
DESTINATION="$(plan_feld destination)"
QUANT="$(plan_feld quant)"
CTX="$(plan_feld ctx)"
NGL="$(plan_feld ngl)"

# ------------------------------- 3. Geplantes Ende ohne Installation (Ruling)
if [[ "$SPUR" == "verweis_mini_strata" || "$SPUR" == "stopp" ]]; then
  echo ""
  if [[ "$SPUR" == "verweis_mini_strata" ]]; then
    echo "ERGEBNIS: Verweis auf mini_strata — diese Maschine hat ab 4 GB VRAM eine"
    echo "zuständige Alternative; GPU_FREI baut hier nichts (Begründung: Hinweise oben)."
  else
    echo "ERGEBNIS: Stopp — die Maschine erfüllt die Mindestanforderungen nicht"
    echo "(Begründung: Hinweise oben)."
  fi
  echo "Es wurde nichts installiert. Ende des Assistenten."
  exit 0
fi

# ------------------------------------------------------------ 4. Bestätigung
bestaetigen() {
  local antwort
  while true; do
    printf 'Vorschlag übernehmen? [J/n] '
    if ! read -r antwort; then
      echo "" >&2
      abort_eingabe "Eingabe-Ende — Abbruch (Bestätigungsfrage; es wurde nichts installiert)."
    fi
    case "${antwort,,}" in
      j|ja|y|yes|"") return 0 ;;
      n|nein) return 1 ;;
      *) echo "Bitte nur J (übernehmen) oder n (Spur wählen) antworten." ;;
    esac
  done
}

spur_setzen() {  # $1 = Spur, $2 = Destination
  local spur="$1" dest="$2" ctx ngl
  local alte_klasse="gpu" neue_klasse="gpu"
  if [[ "$SPUR" == "cpu" ]]; then alte_klasse="cpu"; fi
  if [[ "$spur" == "cpu" ]]; then neue_klasse="cpu"; fi

  if [[ "$alte_klasse" == "$neue_klasse" ]]; then
    ctx="$CTX"; ngl="$NGL"        # route-Werte gelten weiterhin
  elif [[ "$spur" == "cpu" ]]; then
    ctx=4096; ngl=0               # konservativ für CPU-Betrieb
  else
    ctx=4096; ngl=20              # konservativer Teil-Offload für GPU-Betrieb
  fi

  python3 - "$PLAN_TMP" "$spur" "$dest" "$ctx" "$ngl" <<'PY'
import json, sys
pfad, spur, dest, ctx, ngl = sys.argv[1:6]
with open(pfad, encoding="utf-8") as f:
    p = json.load(f)
p["spur"], p["destination"], p["ctx"], p["ngl"] = spur, dest, int(ctx), int(ngl)
with open(pfad, "w", encoding="utf-8") as f:
    json.dump(p, f, ensure_ascii=False, indent=2)
PY

  echo "Übernommen: Spur $spur, Ziel $dest, quant $QUANT, ctx $ctx, ngl $ngl."
  if [[ "$alte_klasse" != "$neue_klasse" ]]; then
    echo "Hinweis: ctx/ngl wurden für die neue Spur konservativ gesetzt (Spur-Wechsel)."
  fi
  SPUR="$spur"; DESTINATION="$dest"; CTX="$ctx"; NGL="$ngl"
  vorschlag_zeigen "Finaler Plan:" "$PLAN_TMP"
}

spur_waehlen() {
  local hat_gpu hat_cuda wahl
  hat_gpu="$(python3 -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    hw = json.load(f)
print(1 if (hw.get("nvidia") or hw.get("amd") or hw.get("drm_andere")) else 0)' "$HW_TMP")"
  # cuda nur zulässig, wenn das Routing sie auch zulässt: NVIDIA-Karte UND
  # nvidia-smi ansprechbar (route.py: `if nvidia and smi_da`). Ohne Treiber
  # bietet das Routing die CUDA-Spur nicht an — das Menü auch nicht.
  hat_cuda="$(python3 -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    hw = json.load(f)
print(1 if (hw.get("nvidia") and hw.get("nvidia_smi_da")) else 0)' "$HW_TMP")"

  echo ""
  echo "Zulässige Spuren für diese Maschine:"
  echo "  1) cpu     — CPU-Bau"
  if [[ "$hat_gpu" == "1" ]]; then
    echo "  2) vulkan  — GPU-VULKAN-Bau"
  fi
  if [[ "$hat_cuda" == "1" ]]; then
    echo "  3) cuda    — GPU-CUDA-Bau"
  fi
  echo "  0) abbrechen"

  while true; do
    printf 'Spur wählen (Nummer): '
    if ! read -r wahl; then
      echo "" >&2
      abort_eingabe "Eingabe-Ende — Abbruch (Spurauswahl; es wurde nichts installiert)."
    fi
    case "$wahl" in
      1) spur_setzen "cpu" "CPU"; return ;;
      2)
        if [[ "$hat_gpu" != "1" ]]; then
          echo "vulkan ist für diese Maschine nicht zulässig (keine GPU erkannt)."
          continue
        fi
        spur_setzen "vulkan" "GPU-VULKAN"; return ;;
      3)
        if [[ "$hat_cuda" != "1" ]]; then
          echo "cuda ist für diese Maschine nicht zulässig (nur mit NVIDIA-Karte und"
          echo "Treiber — nvidia-smi nicht ansprechbar; siehe Hinweis oben)."
          continue
        fi
        spur_setzen "cuda" "GPU-CUDA"; return ;;
      0)
        echo "Abbruch vom Nutzer — es wurde nichts installiert."
        exit 0 ;;
      *)
        echo "Ungültige Auswahl — bitte eine Nummer aus der Liste." ;;
    esac
  done
}

if [[ $AUTO_BESTAETIGT -eq 1 ]]; then
  echo ""
  echo "Auto-Bestätigung (--yes-fixture): Der Vorschlag wird übernommen."
elif bestaetigen; then
  echo "Vorschlag übernommen: Spur $SPUR."
else
  spur_waehlen
fi

# ------------------------------------------- Plan-Datei für die Folgeschritte
if [[ $DRYRUN -eq 0 ]]; then
  cp "$PLAN_TMP" "$SKRIPT_VERZEICHNIS/.gpu_frei_plan.json"
  echo "Plan geschrieben: $SKRIPT_VERZEICHNIS/.gpu_frei_plan.json"
fi

# --------------------------------------------------------------- 5. apt-Setup
ausfuehren() {  # $@ = Befehl; DRYRUN gibt ihn nur aus
  if [[ $DRYRUN -eq 1 ]]; then
    echo "[DRYRUN] $*"
  else
    echo "+ $*"
    "$@"
  fi
}

schritt_apt_bootstrap() {
  echo ""
  echo "=== Schritt: apt-Bootstrap ==="
  if [[ $EUID -eq 0 ]]; then
    ausfuehren apt-get install -y $PAKETE
  else
    if ! command -v sudo >/dev/null 2>&1; then
      abort "sudo fehlt — der apt-Bootstrap braucht sudo (oder als root ausführen)."
    fi
    ausfuehren sudo apt-get install -y $PAKETE
  fi
}

schritt_werkzeuge() {
  echo ""
  echo "=== Schritt: rustup/uv (nur bei Bedarf) ==="
  if command -v cargo >/dev/null 2>&1 || command -v rustup >/dev/null 2>&1; then
    echo "rust/cargo bereits vorhanden — rustup-Installation übersprungen."
  elif [[ $DRYRUN -eq 1 ]]; then
    echo "[DRYRUN] curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y"
  else
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
  fi
  if command -v uv >/dev/null 2>&1; then
    echo "uv bereits vorhanden — Installation übersprungen."
  elif [[ $DRYRUN -eq 1 ]]; then
    echo "[DRYRUN] curl -LsSf https://astral.sh/uv/install.sh | sh"
  else
    curl -LsSf https://astral.sh/uv/install.sh | sh
  fi
}

# ------------------------- 7. Delegation an die Schritt-Funktionen aus Task 4/5
# --- Task 4: Engine-Bau (llama-builder) ----------------------------------------
# Der vendorierte llama-builder-Snapshot (setup/llama-builder/, Master 8080113)
# baut die Engine. Arbeitsordner für INI, Klon und Build ist ~/Machen/llama-
# builder — der Builder wird aus dem Repo heraus mit den LLAMA_BUILDER_INI-/
# LLAMA_CLONE_DIR-Hooks dorthin gelenkt, damit im Repo keine Build-Artefakte
# entstehen. Die INI entsteht aus dem Routing-Plan (.gpu_frei_plan.json / die
# Plan-Variablen): destination aus dem Plan, base_ref=master, Modelliste
# Bienenelfe (Support-Hash aus der vendored INI — einzige Quelle, keine Dopplung).
ENGINE_ARBEITS_PFAD="$HOME/Machen/llama-builder"
ENGINE_INI_PFAD="$ENGINE_ARBEITS_PFAD/llama-builder.ini"
ENGINE_KLON_PFAD="$ENGINE_ARBEITS_PFAD/llama.cpp"

# gpu-unlock-Hinweis (cuda-Zweig): BLEIBT LEER — Recherchebeleg in
# docs/gpu-unlock.md (20.12.2026): kein Kandidat nützt Karten der Klasse
# <=2 GB (Kepler/Maxwell); ohne Beleg kein Hinweis im Setup.
GPU_FREI_GPU_UNLOCK_HINWEIS=""

engine_ini_erzeugen() {  # $1 = Zieldatei oder '-' (stdout); $2 = destination aus dem Plan
  python3 - "$SKRIPT_VERZEICHNIS/setup/llama-builder/llama-builder.ini" "$1" "$2" <<'PY'
import re, sys
quelle, ziel_pfad, destination = sys.argv[1:4]

# Aktiven bienenelfe-Eintrag aus der vendored INI lesen (einzige Quelle für den
# Support-Commit-Hash) und repo_url übernehmen (Default: llama.cpp-Master).
hash_wert = None
repo_url = "https://github.com/ggml-org/llama.cpp"
abschnitt = None
with open(quelle, encoding="utf-8") as f:
    for zeile in f:
        stripped = zeile.strip()
        if stripped.startswith("["):
            abschnitt = stripped
            continue
        if abschnitt == "[build]":
            m = re.match(r"^repo_url\s*=\s*(\S+)", stripped)
            if m:
                repo_url = m.group(1)
        elif abschnitt == "[models]" and not stripped.startswith(("#", ";")):
            m = re.match(r"^bienenelfe\s*=\s*([0-9a-fA-F]{7,40})\s*$", stripped)
            if m:
                hash_wert = m.group(1)

if hash_wert is None:
    print("FEHLER: In der vendored llama-builder.ini fehlt der aktive Eintrag "
          "'bienenelfe = <commit-hash>' — ist die INI-Kopie defekt?", file=sys.stderr)
    sys.exit(1)

inhalt = (
    "# llama-builder.ini — erzeugt von setup.sh (GPU_FREI) aus dem Routing-Plan.\n"
    "# destination: aus dem Plan; base_ref: master; Modelliste: Bienenelfe.\n"
    "# Der Builder pflegt diese Datei selbst (Self-Healing); setup.sh erzeugt sie\n"
    "# bei jedem Lauf neu aus dem Plan.\n"
    "\n"
    "[build]\n"
    f"destination = {destination}\n"
    "cuda_arch =\n"
    "base_ref = master\n"
    f"repo_url = {repo_url}\n"
    "\n"
    "[models]\n"
    "# Bienenelfe-Support-Commit in llama.cpp — übernommen aus der vendored\n"
    "# llama-builder.ini (einzige Quelle für den Hash).\n"
    f"bienenelfe = {hash_wert}\n"
)
if ziel_pfad == "-":
    sys.stdout.write(inhalt)
else:
    with open(ziel_pfad, "w", encoding="utf-8") as f:
        f.write(inhalt)
PY
}

schritt_engine() {
  echo ""
  echo "=== Schritt: Engine-Bau (llama-builder) ==="
  local ziel="$DESTINATION"
  local builder_pfad="$SKRIPT_VERZEICHNIS/setup/llama-builder/llama-builder.sh"

  if [[ -z "$ziel" ]]; then
    abort "Engine-Schritt: kein Ziel im Plan (destination ist leer)."
  fi
  if [[ ! -f "$builder_pfad" ]]; then
    abort "Vendorierter llama-builder fehlt: $builder_pfad"
  fi

  echo "Plan: Spur $SPUR, Ziel $ziel, quant $QUANT (ctx $CTX, ngl $NGL)."
  echo "Quant und Modelldatei holt später Elfe-Start (Task 5) — hier wird nur die Engine gebaut."

  # INI aus dem Plan: im Echtlauf nach ~/Machen/llama-builder schreiben,
  # im DRYRUN-Modus nur ausgeben (keinerlei Seiteneffekte).
  if [[ $DRYRUN -eq 1 ]]; then
    echo "Geplante INI ($ENGINE_INI_PFAD):"
    echo "--- INI ---"
    engine_ini_erzeugen "-" "$ziel" || abort "INI-Erzeugung ist fehlgeschlagen (siehe Meldung oben)."
    echo "--- ENDE INI ---"
  else
    mkdir -p "$ENGINE_ARBEITS_PFAD" || abort "Arbeitsordner fehlt/kann nicht angelegt werden: $ENGINE_ARBEITS_PFAD"
    engine_ini_erzeugen "$ENGINE_INI_PFAD" "$ziel" || abort "INI-Erzeugung ist fehlgeschlagen (siehe Meldung oben)."
    echo "INI geschrieben: $ENGINE_INI_PFAD"
  fi

  # cuda OHNE nvcc: laute Meldung + Angebot der Notlösung llama_update.sh —
  # explizite Nutzerwahl, NIE automatisch (Controller-Ruling).
  local cuda_ohne_nvcc=0
  if [[ "$ziel" == "GPU-CUDA" ]]; then
    if command -v nvcc >/dev/null 2>&1; then
      echo "nvcc gefunden: $(command -v nvcc) — CUDA-Quellbau möglich."
    else
      cuda_ohne_nvcc=1
      echo ""
      echo "LAUTE MELDUNG: CUDA-Ziel gewählt, aber nvcc (CUDA-Toolkit) ist nicht installiert."
      echo "Der CUDA-Quellbau (llama-builder) braucht nvcc — ohne geht GPU-CUDA nicht."
      echo "Notlösung: llama_update.sh hält das fertig gebaute CUDA-Binary der offiziellen"
      echo "llama.cpp-Releases bereit (kein Toolkit nötig). Die Nutzung ist eine EXPLIZITE"
      echo "NUTZERWAHL — das Setup wechselt nie automatisch auf die Notlösung."
      if [[ $DRYRUN -eq 1 ]]; then
        echo "[DRYRUN] Frage: llama_update.sh als Notlösung ausführen? [j/N]"
        echo "(Im Echtlauf entscheidet die Antwort: bei j läuft llama_update.sh statt des"
        echo "Quellbaus, bei n endet das Setup mit lauter Meldung.)"
      elif [[ $AUTO_BESTAETIGT -eq 1 ]]; then
        abort "nvcc fehlt und die Angebotsfrage ist im Fixture-Modus (--yes-fixture) nicht interaktiv beantwortbar — Abbruch (Notlösung niemals automatisch)."
      else
        local antwort
        printf 'llama_update.sh als Notlösung ausführen? [j/N] '
        if ! read -r antwort; then
          echo "" >&2
          abort_eingabe "Eingabe-Ende — Abbruch (Notlösung niemals automatisch)."
        fi
        case "${antwort,,}" in
          j|ja|y|yes)
            local lu_pfad="" kandidat
            for kandidat in \
                "$(command -v llama_update.sh 2>/dev/null || true)" \
                "$SKRIPT_VERZEICHNIS/setup/llama_update.sh" \
                "$HOME/Machen/llama_update.sh"; do
              if [[ -n "$kandidat" && -x "$kandidat" ]]; then lu_pfad="$kandidat"; break; fi
            done
            if [[ -z "$lu_pfad" ]]; then
              abort "llama_update.sh wurde nicht gefunden (PATH, setup/, ~/Machen) — die Notlösung steht nicht bereit. CUDA-Toolkit nachrüsten oder llama_update.sh bereitstellen."
            fi
            echo "+ $lu_pfad"
            if ! "$lu_pfad"; then
              abort "llama_update.sh (Notlösung) ist fehlgeschlagen (siehe Ausgabe oben)."
            fi
            ;;
          *)
            echo "Notlösung abgelehnt — GPU-CUDA ist ohne nvcc nicht baubar."
            echo "Ausweg: Setup erneut starten und eine andere Spur wählen, oder das CUDA-Toolkit installieren."
            abort "Engine-Schritt abgebrochen (CUDA ohne nvcc, ohne Notlösung)."
            ;;
        esac
      fi
    fi
  fi

  # Builder-Aufruf. Bei cuda ohne nvcc entfällt er (Echtlauf: die Notlösung
  # lieferte das Binary bzw. das Setup ist abgebrochen; DRYRUN: das Angebot
  # steht oben — der weitere Verlauf hängt an der Nutzerantwort).
  if [[ $cuda_ohne_nvcc -eq 1 ]]; then
    if [[ $DRYRUN -eq 1 ]]; then
      echo "llama-builder wird nicht aufgerufen — der cuda-Zweig endet im Angebot oben."
    else
      echo "Notlösung angenommen: das Engine-Binary kommt von llama_update.sh — llama-builder läuft nicht."
    fi
  elif [[ $DRYRUN -eq 1 ]]; then
    echo "[DRYRUN] LLAMA_BUILDER_INI=$ENGINE_INI_PFAD LLAMA_CLONE_DIR=$ENGINE_KLON_PFAD"
    ausfuehren "$builder_pfad" --destination "$ziel"
  else
    echo "+ LLAMA_BUILDER_INI=$ENGINE_INI_PFAD LLAMA_CLONE_DIR=$ENGINE_KLON_PFAD $builder_pfad --destination $ziel"
    if ! env LLAMA_BUILDER_INI="$ENGINE_INI_PFAD" LLAMA_CLONE_DIR="$ENGINE_KLON_PFAD" "$builder_pfad" --destination "$ziel"; then
      abort "llama-builder ist fehlgeschlagen (Exit-Codes: 1 allgemeiner Fehler, 2 Usage, 3 Resolve-/Cherry-Pick-Konflikt, 4 Build-Fehler, 5 Verifikation fehlgeschlagen)."
    fi
  fi

  # cuda-Zweig: NVIDIA-Sonderpfade (VRAM-Sparen + gpu-unlock-Hinweis).
  if [[ "$ziel" == "GPU-CUDA" ]]; then
    echo ""
    echo "VRAM-Sparen (NVIDIA): Die GSP-Firmware reserviert auf manchen Karten GPU-Speicher;"
    echo "das vendorierte Skript schaltet die Reserve ab (interaktiv, mit Sicherheitsabfrage):"
    echo "  $SKRIPT_VERZEICHNIS/setup/NVIDIA-speicher_fresser.sh"
    if [[ $DRYRUN -eq 1 ]]; then
      echo "[DRYRUN] Frage: NVIDIA-speicher_fresser.sh jetzt ausführen? [j/N]"
    elif [[ $AUTO_BESTAETIGT -eq 1 ]]; then
      echo "Fixture-Modus: Das VRAM-Spar-Skript wurde nicht ausgeführt (keine Frage möglich) — bei Bedarf setup/NVIDIA-speicher_fresser.sh manuell laufen lassen."
    else
      local antwort
      printf 'NVIDIA-speicher_fresser.sh jetzt ausführen? [j/N] '
      if read -r antwort; then
        case "${antwort,,}" in
          j|ja|y|yes)
            if bash "$SKRIPT_VERZEICHNIS/setup/NVIDIA-speicher_fresser.sh"; then
              echo "VRAM-Spar-Skript durchgelaufen."
            else
              echo "Hinweis: Das VRAM-Spar-Skript endete mit Fehler-/Nicht-Null-Exit (siehe Ausgabe oben) — der Engine-Bau ist davon nicht betroffen."
            fi
            ;;
          *) echo "VRAM-Sparen übersprungen." ;;
        esac
      else
        echo "" >&2
        abort_eingabe "Eingabe-Ende — Abbruch (Frage zum VRAM-Sparen wurde nicht beantwortet)."
      fi
    fi
    if [[ -n "$GPU_FREI_GPU_UNLOCK_HINWEIS" ]]; then
      echo "Hinweis: $GPU_FREI_GPU_UNLOCK_HINWEIS"
    fi
  fi
}

# ------------------------------------------------- 7b. Task 5: Stack-Schritte
# Suche (metasearch), Agenten, lighttpd-Proxy, Elfe-Start + Desktop-Eintrag und
# der Abschlussbericht. Ports/Pfade sind Setzung (Spec): Engine :9931, Suche
# :8888, Agent-Web :8090, lighttpd-Proxy :80. Bei einem Port-80-Konflikt wird
# laut gefragt (Beleger nennen, Alternativ-Port anbieten) — NIE still umstellen.
METASEARCH_URL="https://github.com/MikeLuu99/metasearch-rust.git"
METASEARCH_PFAD="$HOME/Machen/metasearch-rust"
METASEARCH_BIN="$METASEARCH_PFAD/target/release/metadata-search-engine-rs"
ELFE_START_VORLAGE="$SKRIPT_VERZEICHNIS/setup/Elfe-Start.sh"
ELFE_START_ZIEL="$HOME/.local/bin/Elfe-Start"
DESKTOP_VORLAGE="$SKRIPT_VERZEICHNIS/setup/Schreibtisch-Verknuepfung.desktop"
LIGHTTPD_CONF_VORLAGE="$SKRIPT_VERZEICHNIS/setup/lighttpd-99-bienenelfe.conf"
LIGHTTPD_CONF_ZIEL="/etc/lighttpd/conf-enabled/lighttpd-99-bienenelfe.conf"
# Wo lighty-enable-mod das aktivierte mod_proxy ablegt (Debian/Ubuntu: Symlink
# nach conf-available). E2E-Fund Dell 20.12.: 'lighty-enable-mod proxy' liefert
# Exit 2 ('already enabled'), wenn das Modul schon aktiv ist — lighttpd_aktivieren
# prüft deshalb vorher. Env-Override ist der Test-Hook der Testsuite
# (Fall (l4)/(l5)); ohne Override gilt der Systempfad.
LIGHTTPD_PROXY_CONF="${LIGHTTPD_PROXY_CONF:-/etc/lighttpd/conf-enabled/10-proxy.conf}"

# Ergebnisse des Proxy-Schritts — werden von schritt_agenten gesetzt und im
# Abschlussbericht ausgewertet: LIGHTTPD_PORT = 80 | Alternativ-Port | "" (aus)
LIGHTTPD_PORT="80"
PROXY_BERICHT="Port 80"
BROWSER_URL="http://localhost"
DESKTOP_EINTRAG_PFAD=""

desktop_verzeichnis() {
  # Ruling: Pfad per 'xdg-user-dir DESKTOP' ermitteln (deutsches Xfce liefert
  # ~/Schreibtisch), Fallback ~/Desktop — kein Raten an der Desktop-Umgebung.
  if command -v xdg-user-dir >/dev/null 2>&1; then
    local pfad
    pfad="$(xdg-user-dir DESKTOP 2>/dev/null || true)"
    if [[ -n "$pfad" ]]; then
      printf '%s' "$pfad"
      return 0
    fi
  fi
  printf '%s' "$HOME/Desktop"
}

port80_beleg() {
  # Liest (nur lesend) die lauschenden Sockets und liefert die Beschreibung
  # des Belegers von Port 80 — oder leer, wenn Port 80 frei ist. Nicht prüfbar
  # (ss fehlt): laute Warnung + leere Antwort. Testbar über einen PATH-Stub.
  if ! command -v ss >/dev/null 2>&1; then
    echo "Hinweis: ss (iproute2) nicht gefunden — Port-80-Prüfung nicht möglich." >&2
    return 0
  fi
  local beleg_re='users:\(\("([^"]+)",pid=([0-9]+)'
  local zeilen beschreibung="" zeile
  zeilen="$(ss -ltnp 2>/dev/null | awk '$4 ~ /:80$/')"
  if [[ -z "$zeilen" ]]; then
    return 0
  fi
  while IFS= read -r zeile; do
    if [[ "$zeile" =~ $beleg_re ]]; then
      beschreibung+="${BASH_REMATCH[1]} (pid ${BASH_REMATCH[2]}); "
    fi
  done <<< "$zeilen"
  if [[ -z "$beschreibung" ]]; then
    beschreibung="unbekannt (Prozessdetails nur mit root sichtbar); "
  fi
  printf '%s' "${beschreibung%; }"
}

port80_beleg_ist_eigener_lighttpd() {
  # E2E-Fund (Beweismaschine 20.12.): der apt-Bootstrap startet lighttpd beim
  # Installieren automatisch und belegt :80 mit der Default-Conf. Dieser EIGENE
  # Dienst gilt NICHT als Konflikt — der Setup-Schritt startet ihn gleich mit
  # der eigenen Conf neu. Ohne root zeigt 'ss -tlnp' keine users(), deshalb
  # pgrep -x lighttpd + systemctl is-active als Zusatzcheck (funktioniert ohne
  # root; sudo -n wird ergänzt, wo erlaubt — die Prüfung hängt nicht an root).
  if ! command -v pgrep >/dev/null 2>&1; then
    return 1
  fi
  pgrep -x lighttpd >/dev/null 2>&1 || return 1
  if command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active lighttpd >/dev/null 2>&1; then
      return 0
    fi
    if command -v sudo >/dev/null 2>&1 && sudo -n systemctl is-active lighttpd >/dev/null 2>&1; then
      return 0
    fi
    return 1
  fi
  return 0
}

alternativ_port_fragen() {
  # Interaktiv: Alternativ-Port für lighttpd (max. 3 Versuche). Leer-Eingabe
  # oder drei Fehleingaben = Proxy aus (Rückgabe leer) — immer laut.
  # stdin-EOF (geschlossen/leer) = Abbruch: Rückgabe 2, der Aufrufer endet
  # laut mit Exit 2 ("Eingabe-Ende — Abbruch") — niemals endlos warten oder
  # leer weiterlaufen (E2E-Fund Beweismaschine: 60 min auf Tippeingabe).
  # WICHTIG: Der Prompt geht nach stderr — die Rückgabe (der Port) ist die
  # einzige stdout-Ausgabe, damit er per $(...) sauber aufgefangen wird.
  local versuch antwort
  for versuch in 1 2 3; do
    printf 'Welchen Alternativ-Port soll lighttpd stattdessen nutzen? (Zahl = Port; leer = lighttpd-Proxy überspringen) ' >&2
    if ! read -r antwort; then
      echo "" >&2
      echo "Eingabe-Ende — Abbruch." >&2
      return 2
    fi
    if [[ -z "$antwort" ]]; then
      return 0
    fi
    if [[ "$antwort" =~ ^[1-9][0-9]*$ ]] && (( 10#$antwort <= 65535 )) && (( 10#$antwort != 80 )) && [[ " 9931 8888 8090 " != *" $antwort "* ]]; then
      printf '%s' "$antwort"
      return 0
    fi
    echo "FEHLER: '$antwort' ist kein gültiger Alternativ-Port (1-65535, nicht 80 und nicht 9931/8888/8090 — die Ports des eigenen Stacks)." >&2
  done
  echo "Drei Fehleingaben — lighttpd-Proxy wird übersprungen." >&2
  return 0
}

lighttpd_aktivieren() {  # $1 = Lausch-Port (80 oder Nutzer-Port)
  local port="$1"

  if [[ $DRYRUN -eq 1 ]]; then
    echo "[DRYRUN] sudo lighty-enable-mod proxy   # mod_proxy für proxy.server (Ubuntu/Mint laden es nicht von Haus aus)"
    echo "[DRYRUN] sudo cp $LIGHTTPD_CONF_VORLAGE -> $LIGHTTPD_CONF_ZIEL"
    if [[ "$port" != "80" ]]; then
      echo "[DRYRUN]   … plus Zeile 'server.port := $port' (Nutzerwahl wegen Port-80-Konflikt)"
    fi
    echo "[DRYRUN] sudo systemctl restart lighttpd"
    echo "[DRYRUN] systemctl is-active lighttpd"
    return
  fi

  # --- Echtlauf ---
  command -v lighttpd >/dev/null 2>&1 || abort "lighttpd ist nicht installiert — apt-Bootstrap prüfen (Paketliste enthält lighttpd)."
  local sudo_prefix=()
  if [[ $EUID -ne 0 ]]; then
    command -v sudo >/dev/null 2>&1 || abort "sudo fehlt — die lighttpd-Aktivierung braucht sudo (oder als root ausführen)."
    sudo_prefix=(sudo)
  fi
  local enable_mod=""
  if command -v lighty-enable-mod >/dev/null 2>&1; then
    enable_mod="$(command -v lighty-enable-mod)"
  elif [[ -x /usr/sbin/lighty-enable-mod ]]; then
    enable_mod="/usr/sbin/lighty-enable-mod"
  else
    abort "lighty-enable-mod fehlt — lighttpd-Paket prüfen."
  fi

  # mod_proxy aktivieren: Ubuntu/Mint-Standard trägt proxy.server NUR mit dem
  # Modul (die Standard-server.modules-Liste enthält mod_proxy nicht).
  # E2E-Fund Dell 20.12.: lighty-enable-mod liefert bei bereits aktivem Modul
  # Exit 2 ('already enabled') — unter set -euo pipefail wäre der zweite und
  # jeder weitere Lauf genau hier tot (Elfe-Start-Installation + Bericht
  # blieben aus). Darum vorher prüfen und überspringen. KEIN '|| true' (würde
  # echte Fehler verstecken) — ein echter Fehlschlag endet laut im Abbruch.
  if [[ -e "$LIGHTTPD_PROXY_CONF" ]]; then
    echo "mod_proxy bereits aktiv — überspringen."
  elif ausfuehren "${sudo_prefix[@]}" "$enable_mod" proxy; then
    echo "mod_proxy aktiviert."
  else
    abort "lighty-enable-mod proxy ist fehlgeschlagen — Ausgabe oben prüfen (das Modul war nicht bereits aktiv; der Fehler wird nicht verschluckt)."
  fi

  # Conf-Ziel bauen: Vorlage + (bei Alternativ-Port) Port-Override. Ubuntu/Mint
  # setzen server.port=80 in /etc/lighttpd/lighttpd.conf; conf-enabled wird vor
  # dem IPv6-Include eingebunden — 'server.port := N' gilt daher auch für IPv6.
  local conf_tmp
  conf_tmp="$(mktemp)"
  cat "$LIGHTTPD_CONF_VORLAGE" > "$conf_tmp"
  if [[ "$port" != "80" ]]; then
    printf '\n# Port-80-Konflikt: lighttpd lauscht statt :80 auf Port %s (Nutzerwahl im Setup).\nserver.port := %s\n' "$port" "$port" >> "$conf_tmp"
  fi
  ausfuehren "${sudo_prefix[@]}" mkdir -p /etc/lighttpd/conf-enabled
  ausfuehren "${sudo_prefix[@]}" cp "$conf_tmp" "$LIGHTTPD_CONF_ZIEL"
  rm -f "$conf_tmp"
  ausfuehren "${sudo_prefix[@]}" systemctl restart lighttpd

  # Dienstprüfung: wenn lighttpd nach dem Neustart nicht aktiv ist, laut abbrechen.
  local zustand
  zustand="$(systemctl is-active lighttpd 2>/dev/null || true)"
  [[ "$zustand" == "active" ]] || abort "lighttpd ist nach dem Neustart nicht aktiv (Zustand: ${zustand:-unbekannt}) — prüfen: systemctl status lighttpd · /var/log/lighttpd/error.log · journalctl -u lighttpd."
  echo "lighttpd aktiv — Proxy lauscht auf Port $port."
}

elfe_start_verdrahten() {  # $1=ngl $2=ctx $3=quant $4=browser-url; schreibt $ELFE_START_ZIEL
  python3 - "$ELFE_START_VORLAGE" "$ELFE_START_ZIEL" "$1" "$2" "$3" "$4" <<'PY'
import sys

seed_pfad, ziel_pfad, ngl, ctx, quant, browser_url = sys.argv[1:7]

with open(seed_pfad, encoding="utf-8") as f:
    text = f.read()

def ersetze(alt, neu):
    global text
    if text.count(alt) != 1:
        sys.exit(f"Erwarteter Block nicht (exakt einmal) gefunden: {alt[:70]!r}")
    text = text.replace(alt, neu)

# 1) Engine-Pfad: der Setup-Engine-Schritt baut nach ~/Machen/llama-builder;
#    die älteren llama-cpu-Pfade der Vorlage bleiben als Fallback erhalten.
#    Fehlt alles, meldet das Skript laut statt still zu scheitern.
ersetze(
'''if [ -x "$HOME/Machen/llama-cpu/build-cpu/bin/llama-server" ]; then
    LLAMA_BIN="$HOME/Machen/llama-cpu/build-cpu/bin/llama-server"
else
    LLAMA_BIN="$HOME/Machen/llama-cpu/llama-server"
fi''',
'''# Engine-Pfad: vom llama-builder gebaut (Setup-Engine-Schritt); die älteren
# llama-cpu-Pfade bleiben als Fallback erhalten.
if [ -x "$HOME/Machen/llama-builder/llama.cpp/build/bin/llama-server" ]; then
    LLAMA_BIN="$HOME/Machen/llama-builder/llama.cpp/build/bin/llama-server"
elif [ -x "$HOME/Machen/llama-builder/llama.cpp/build/llama-server" ]; then
    LLAMA_BIN="$HOME/Machen/llama-builder/llama.cpp/build/llama-server"
elif [ -x "$HOME/Machen/llama-cpu/build-cpu/bin/llama-server" ]; then
    LLAMA_BIN="$HOME/Machen/llama-cpu/build-cpu/bin/llama-server"
elif [ -x "$HOME/Machen/llama-cpu/llama-server" ]; then
    LLAMA_BIN="$HOME/Machen/llama-cpu/llama-server"
else
    echo "FEHLER: llama-server nicht gefunden — Engine-Bau prüfen (~/Machen/llama-builder/llama.cpp/build/bin/llama-server)." >&2
    exit 1
fi''')

# 2) ctx/ngl/quant aus dem Plan (Setzung des Setups).
ersetze("--jinja -ngl 0 \\", f"--jinja -ngl {ngl} \\")
ersetze("    -c 8192 \\", f"    -c {ctx} \\")
# Modell-Ladepfad: Quant-Format <repo>:<quant> — der aktuelle llama.cpp-Master
# matcht das ':'-Feld von -hf gegen QUANTS, nicht gegen Dateinamen (E2E-Fund
# Dell 20.12.: ':Bienenelfe-Mini-IQ3_XXS.gguf' -> 'no GGUF files found',
# ':IQ3_XXS' laedt aus dem Cache). Quant aus dem Plan -> ':<quant>'.
ersetze(
    'MODEL_INPUT="${ELFEN_LLM:-Aleph-Alpha/Bienenelfe-Mini-GGUF:IQ3_XXS}"',
    'MODEL_INPUT="${ELFEN_LLM:-Aleph-Alpha/Bienenelfe-Mini-GGUF:' + quant + '}"')

# 3) Browser öffnen: Systemstandard via xdg-settings, sonst Fallback-Kette
#    brave > epiphany > firefox > midori > falkon > chromium, zuletzt xdg-open
#    — keine harte Bindung an einen einzelnen Browser (Controller-Ruling).
ersetze(
'''if command -v falkon >/dev/null 2>&1; then
    falkon "http://localhost" >/dev/null 2>&1 &
else
    xdg-open "http://localhost" >/dev/null 2>&1 &
fi''',
'''# Browser öffnen: Systemstandard (xdg-settings), sonst Fallback-Kette,
# zuletzt xdg-open.
BROWSER_URL="''' + browser_url + '''"
browser_start() {
    local kdb kandidat
    if command -v xdg-settings >/dev/null 2>&1; then
        kdb="$(xdg-settings get default-web-browser 2>/dev/null || true)"
        kdb="${kdb%.desktop}"
        for kandidat in "$kdb" "${kdb}-browser"; do
            if [ -n "$kandidat" ] && command -v "$kandidat" >/dev/null 2>&1; then
                "$kandidat" "$BROWSER_URL" >/dev/null 2>&1 &
                return 0
            fi
        done
    fi
    for kandidat in brave epiphany firefox midori falkon chromium; do
        if command -v "$kandidat" >/dev/null 2>&1; then
            "$kandidat" "$BROWSER_URL" >/dev/null 2>&1 &
            return 0
        fi
    done
    if command -v xdg-open >/dev/null 2>&1; then
        xdg-open "$BROWSER_URL" >/dev/null 2>&1 &
    fi
}
browser_start''')

with open(ziel_pfad, "w", encoding="utf-8") as f:
    f.write(text)
print(f"Elfe-Start verdrahtet: ctx={ctx} ngl={ngl} quant={quant} Browser={browser_url}")
PY
}

schritt_suche() {
  echo ""
  echo "=== Schritt: metasearch (Suchdienst, Port 8888) ==="
  # rustup legt cargo nach ~/.cargo/bin — für diesen Lauf in den PATH aufnehmen.
  if [[ -d "$HOME/.cargo/bin" ]]; then
    export PATH="$HOME/.cargo/bin:$PATH"
  fi
  if [[ $DRYRUN -eq 1 ]]; then
    echo "[DRYRUN] git clone $METASEARCH_URL $METASEARCH_PFAD"
    echo "[DRYRUN] cargo build --release   # im Ordner $METASEARCH_PFAD"
    echo "[DRYRUN] Prüfen: $METASEARCH_BIN"
    return
  fi
  mkdir -p "$HOME/Machen" || abort "~/Machen nicht anlegbar."
  if [[ -d "$METASEARCH_PFAD/.git" ]]; then
    echo "metasearch-Klon vorhanden — git pull --ff-only:"
    git -C "$METASEARCH_PFAD" pull --ff-only || abort "git pull in $METASEARCH_PFAD fehlgeschlagen (lokale Änderungen/Konflikte?). Bitte manuell prüfen."
  elif [[ -e "$METASEARCH_PFAD" ]]; then
    abort "$METASEARCH_PFAD existiert, ist aber kein git-Klon — bitte manuell aufräumen."
  else
    git clone "$METASEARCH_URL" "$METASEARCH_PFAD" || abort "git clone $METASEARCH_URL fehlgeschlagen."
  fi
  command -v cargo >/dev/null 2>&1 || abort "cargo nicht gefunden — rustup-Installation (Schritt 'rustup/uv') prüfen; ~/.cargo/bin im PATH?"
  ausfuehren cargo build --release --manifest-path "$METASEARCH_PFAD/Cargo.toml"
  [[ -x "$METASEARCH_BIN" ]] || abort "metasearch-Binary fehlt nach dem Bau: $METASEARCH_BIN"
  echo "metasearch gebaut: $METASEARCH_BIN"
}

schritt_agenten() {
  echo ""
  echo "=== Schritt: Agenten, Proxy, Desktop ==="

  # --- 1) Agent-Dateien + Seele nach ~/Machen ---
  # PEP-723: agent-web.py/agent.py tragen Inline-Abhängigkeiten; uv löst sie
  # beim ersten Start auf — kein uv sync im Setup nötig.
  if [[ $DRYRUN -eq 1 ]]; then
    echo "[DRYRUN] Agent-Dateien (agent-web.py, agent.py, seelen.md) nach ~/Machen kopieren (agent-web.py/agent.py: chmod +x)"
    echo "[DRYRUN] ~/models anlegen (Modelldatei-Ordner für Elfe-Start)"
  else
    mkdir -p "$HOME/Machen" "$HOME/models" || abort "~/Machen oder ~/models nicht anlegbar."
    local datei
    for datei in agent-web.py agent.py seelen.md; do
      [[ -f "$SKRIPT_VERZEICHNIS/setup/$datei" ]] || abort "Agent-Datei fehlt im Repo: setup/$datei"
      cp "$SKRIPT_VERZEICHNIS/setup/$datei" "$HOME/Machen/$datei" || abort "Kopieren nach ~/Machen/$datei fehlgeschlagen."
    done
    chmod +x "$HOME/Machen/agent-web.py" "$HOME/Machen/agent.py"
    echo "Agent-Dateien kopiert: ~/Machen/{agent-web.py,agent.py,seelen.md}"
  fi

  # --- 2) Port-80-Lage + lighttpd-Aktivierung ---
  local beleg
  beleg="$(port80_beleg)"
  if [[ -z "$beleg" ]]; then
    LIGHTTPD_PORT="80"
    PROXY_BERICHT="Port 80"
  elif port80_beleg_ist_eigener_lighttpd; then
    # Eigener lighttpd-Dienst aus dem apt-Bootstrap (der Paket-Installation
    # startet den Dienst automatisch und legt :80 mit der Default-Conf zu):
    # KEIN Konflikt — aktivieren + mit der eigenen Conf neu starten, keine
    # Frage (E2E-Fund Beweismaschine 20.12.).
    LIGHTTPD_PORT="80"
    PROXY_BERICHT="Port 80 (eigener lighttpd-Dienst — Neustart mit Setup-Conf)"
    echo ""
    echo "Port 80 wird vom eigenen lighttpd-Dienst belegt (apt-Bootstrap, Default-Conf) — kein Konflikt:"
    echo "das Setup startet lighttpd gleich mit seiner eigenen Conf neu. Keine Frage nach einem Alternativ-Port."
  else
    echo ""
    echo "LAUTE MELDUNG: Port 80 ist belegt — Beleger: $beleg"
    echo "lighttpd kann nicht lauschend auf Port 80 starten. Es wird NICHT still umgestellt."
    LIGHTTPD_PORT=""
    if [[ $DRYRUN -eq 1 ]]; then
      PROXY_BERICHT="Port 80 belegt ($beleg) — Frage nach Alternativ-Port steht (DRYRUN)"
      echo "[DRYRUN] Frage: Welchen Alternativ-Port soll lighttpd stattdessen nutzen? (Zahl = lighttpd auf diesem Port; leer = lighttpd-Proxy überspringen)"
      echo "(Im Echtlauf entscheidet die Antwort — bis dahin passiert nichts, keine stille Umschaltung.)"
      BROWSER_URL="http://localhost"
      echo "(Die Browser-URL wird im Echtlauf nach der Port-80-Entscheidung gesetzt.)"
    elif [[ $AUTO_BESTAETIGT -eq 1 ]]; then
      # Fixture-Modus: stdin geschlossen/leer — die Frage ist nicht zu
      # beantworten. Laut mit Exit 2 abbrechen (Eingabefehler-Vertrag),
      # niemals endlos warten oder leer weiterlaufen.
      abort_eingabe "Port-80-Konflikt ($beleg) — die Frage nach dem Alternativ-Port ist im Fixture-Modus (--yes-fixture, stdin geschlossen: Eingabe-Ende) nicht interaktiv beantwortbar. Abbruch — interaktiv ausführen oder Port 80 freigeben."
    else
      PROXY_BERICHT="aus (Port 80 belegt: $beleg — kein Alternativ-Port gewählt)"
      local wahl rc
      wahl="$(alternativ_port_fragen)"
      rc=$?
      if [[ $rc -eq 2 ]]; then
        abort_eingabe "Eingabe-Ende — Abbruch (Frage nach dem Alternativ-Port wurde nicht beantwortet)."
      fi
      # Sicherheitsnetz: nur eine reine Zahl ist ein gültiger Alternativ-Port.
      [[ "$wahl" =~ ^[0-9]+$ ]] || wahl=""
      if [[ -n "$wahl" ]]; then
        LIGHTTPD_PORT="$wahl"
        PROXY_BERICHT="Alternativ-Port $LIGHTTPD_PORT (Port 80 belegt: $beleg)"
        BROWSER_URL="http://localhost:$LIGHTTPD_PORT"
      else
        BROWSER_URL="http://localhost:8090"
        echo "Proxy bleibt aus — der Browser öffnet agent-web direkt auf Port 8090."
      fi
    fi
  fi
  if [[ -n "$LIGHTTPD_PORT" ]]; then
    lighttpd_aktivieren "$LIGHTTPD_PORT"
  fi

  # --- 3) Elfe-Start (Stack-Toggle) nach ~/.local/bin, verdrahtet aus dem Plan ---
  # (BROWSER_URL wurde in Schritt 2 in jedem Zweig gesetzt: frei/Port 80 ->
  #  http://localhost, Alternativ-Port -> http://localhost:N, Proxy aus -> :8090)
  if [[ $DRYRUN -eq 1 ]]; then
    echo "[DRYRUN] Elfe-Start nach $ELFE_START_ZIEL schreiben + chmod +x: $ELFE_START_VORLAGE übernehmen; ctx=$CTX ngl=$NGL quant=$QUANT verdrahten; -hf-Ziel: Aleph-Alpha/Bienenelfe-Mini-GGUF:$QUANT; Engine-Pfad ~/Machen/llama-builder/llama.cpp/build/bin/llama-server; Browser: $BROWSER_URL"
  else
    [[ -f "$ELFE_START_VORLAGE" ]] || abort "Elfe-Start-Vorlage fehlt: $ELFE_START_VORLAGE"
    mkdir -p "$(dirname "$ELFE_START_ZIEL")" || abort "$(dirname "$ELFE_START_ZIEL") nicht anlegbar."
    elfe_start_verdrahten "$NGL" "$CTX" "$QUANT" "$BROWSER_URL" || abort "Elfe-Start-Verdrahtung fehlgeschlagen (Vorlage geändert? Meldung oben prüfen)."
    chmod +x "$ELFE_START_ZIEL"
    echo "Elfe-Start installiert: $ELFE_START_ZIEL (ctx=$CTX ngl=$NGL quant=$QUANT)"
  fi

  # --- 4) Desktop-Eintrag (neutrale Repo-Vorlage, Exec-Pfad eingesetzt) ---
  local desk
  desk="$(desktop_verzeichnis)"
  DESKTOP_EINTRAG_PFAD="$desk/Bienenelfe-STARTER.desktop"
  if [[ $DRYRUN -eq 1 ]]; then
    echo "[DRYRUN] Desktop-Eintrag: $DESKTOP_EINTRAG_PFAD aus setup/Schreibtisch-Verknuepfung.desktop anlegen (Exec=$ELFE_START_ZIEL; chmod +x)"
  else
    [[ -f "$DESKTOP_VORLAGE" ]] || abort "Desktop-Vorlage fehlt: $DESKTOP_VORLAGE"
    mkdir -p "$desk" || abort "Desktop-Verzeichnis nicht anlegbar: $desk"
    python3 - "$DESKTOP_VORLAGE" "$DESKTOP_EINTRAG_PFAD" "$ELFE_START_ZIEL" <<'PY' || abort "Desktop-Eintrag konnte nicht erzeugt werden (Meldung oben)."
import sys
vorlage, ziel, elfe_start = sys.argv[1:4]
with open(vorlage, encoding="utf-8") as f:
    text = f.read()
if text.count("__ELFE_START_PFAD__") != 1:
    sys.exit("Platzhalter __ELFE_START_PFAD__ fehlt (oder doppelt) in der Desktop-Vorlage.")
with open(ziel, "w", encoding="utf-8") as f:
    f.write(text.replace("__ELFE_START_PFAD__", elfe_start))
PY
    chmod +x "$DESKTOP_EINTRAG_PFAD"
    echo "Desktop-Eintrag angelegt: $DESKTOP_EINTRAG_PFAD"
  fi
}

schritt_bericht() {
  echo ""
  echo "=== Schritt: Abschlussbericht ==="
  # Das Setup startet den Stack NICHT selbst (Ruling) — Engine-Toggle ist der
  # Desktop-Knopf. Der Bericht zeigt nur, was nach dem Setup wo läuft.
  local proxy_zeile
  if [[ -n "$LIGHTTPD_PORT" && "$LIGHTTPD_PORT" != "80" ]]; then
    proxy_zeile="Port $LIGHTTPD_PORT -> Agent-Web :8090 (Conf: $LIGHTTPD_CONF_ZIEL) — $PROXY_BERICHT"
  elif [[ -n "$LIGHTTPD_PORT" ]]; then
    proxy_zeile="Port $LIGHTTPD_PORT -> Agent-Web :8090 (Conf: $LIGHTTPD_CONF_ZIEL)"
  else
    proxy_zeile="$PROXY_BERICHT"
  fi
  if [[ $DRYRUN -eq 1 ]]; then
    echo "(geplanter Abschlussbericht — DRYRUN)"
  fi
  cat <<EOF
Was läuft wo — nach dem Setup bereit (das Setup startet NICHTS selbst;
Start/Stop erfolgt über den Desktop-Knopf):

  Engine (llama-server)  Port 9931  $HOME/Machen/llama-builder/llama.cpp/build/bin/llama-server  Log: /tmp/elfe-llama.log
  Suche (metasearch)     Port 8888  $METASEARCH_BIN  Log: /tmp/elfe-search.log
  Agent-Web              Port 8090  $HOME/Machen/agent-web.py  Log: /tmp/elfe-agent.log
  Proxy (lighttpd)       $proxy_zeile
  Start/Stop             Desktop-Knopf ${DESKTOP_EINTRAG_PFAD:-(Desktop-Eintrag, Pfad siehe Schritt Agenten)} -> $ELFE_START_ZIEL
  Modell                 Aleph-Alpha/Bienenelfe-Mini-GGUF:$QUANT — wird beim ersten Start durch Elfe-Start besorgt (Download per -hf oder lokale Datei in ~/models)

Plan: Spur $SPUR, Ziel $DESTINATION, quant $QUANT, ctx $CTX, ngl $NGL.
EOF
  if [[ $DRYRUN -eq 0 ]]; then
    if [[ -n "$LIGHTTPD_PORT" ]]; then
      echo "lighttpd-Dienststatus: $(systemctl is-active lighttpd 2>/dev/null || true)"
    else
      echo "lighttpd-Dienst: nicht aktiviert (Proxy aus — siehe Zeile 'Proxy' oben)."
    fi
  fi
}

# ------------------------------------------------------------------- Ablaufen
schritt_apt_bootstrap
schritt_werkzeuge
schritt_engine
schritt_suche
schritt_agenten
schritt_bericht

if [[ $DRYRUN -eq 1 ]]; then
  echo ""
  echo "DRYRUN abgeschlossen — es wurde nichts ausgeführt, installiert oder geschrieben."
else
  echo ""
  echo "Setup abgeschlossen."
fi