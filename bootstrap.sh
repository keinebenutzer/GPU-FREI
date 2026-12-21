#!/usr/bin/env bash
# bootstrap.sh — Einstiegspunkt des GPU_FREI-Setups auf nacktem Linux Mint / Ubuntu 24.04.
#
# Auf einem frisch installierten Mint ist git nicht vorinstalliert; der eine
# Startbefehl ist deshalb ein curl-Abruf dieses Skripts vom Repo-Rohling (im
# README als Platzhalter <ROH-URL> notiert). Das Skript:
#   1. prüft curl (auf Mint/Ubuntu vorhanden)
#   2. installiert fehlendes git via sudo apt-get install -y git
#   3. klont die als Argument übergebene Repo-URL (Ziel: Ordnername aus der URL)
#   4. führt das geklonte setup.sh aus (Argumente werden durchgereicht)
#
# Aufruf: bash bootstrap.sh <repo-url> [zusätzliche Argumente für setup.sh]
# Modus:  GPU_FREI_DRYRUN=1 gibt geplante Befehle nur aus (wie setup.sh).
#
# Exit-Codes: 0 Erfolg · 1 Laufzeit-Defekt · 2 Eingabefehler
set -euo pipefail

REPO_URL="${1:-}"
if [[ -z "$REPO_URL" ]]; then
  echo "FEHLER: Repo-URL fehlt." >&2
  echo "Benutzung: bash bootstrap.sh <repo-url>" >&2
  echo "(Die Repo-URL steht im README als Platzhalter <ROH-URL>.)" >&2
  exit 2
fi
shift

DRYRUN=0
if [[ -n "${GPU_FREI_DRYRUN:-}" ]]; then
  if [[ "$GPU_FREI_DRYRUN" == "1" ]]; then
    DRYRUN=1
  else
    echo "FEHLER: GPU_FREI_DRYRUN muss 1 sein (war: $GPU_FREI_DRYRUN)" >&2
    exit 2
  fi
fi

# Zielordner aus der URL ableiten (ohne .git-Endung).
REPO_NAME="$(basename "$REPO_URL")"
REPO_NAME="${REPO_NAME%.git}"
if [[ -z "$REPO_NAME" ]]; then
  echo "FEHLER: Repo-Name aus URL nicht ableitbar: $REPO_URL" >&2
  exit 2
fi
if [[ -e "$REPO_NAME" ]]; then
  echo "FEHLER: Ziel «$REPO_NAME» existiert bereits — Überschreiben ist nicht vorgesehen." >&2
  echo "Bitte aufräumen oder umbenennen und erneut versuchen." >&2
  exit 1
fi

# --------------------------------------------------------------- DRYRUN-Pfad
if [[ $DRYRUN -eq 1 ]]; then
  echo "[DRYRUN] curl-Prüfung"
  if command -v git >/dev/null 2>&1; then
    echo "git bereits vorhanden"
  else
    echo "[DRYRUN] sudo apt-get install -y git"
  fi
  echo "[DRYRUN] git clone $REPO_URL $REPO_NAME"
  if [[ $# -gt 0 ]]; then
    echo "[DRYRUN] cd $REPO_NAME && ./setup.sh $*"
  else
    echo "[DRYRUN] cd $REPO_NAME && ./setup.sh"
  fi
  echo "DRYRUN abgeschlossen — es wurde nichts installiert, geklont oder ausgeführt."
  exit 0
fi

# ------------------------------------------------------------- 1. curl-Prüfung
if ! command -v curl >/dev/null 2>&1; then
  echo "FEHLER: curl fehlt. Auf Linux Mint/Ubuntu ist curl vorinstalliert;" >&2
  echo "bitte installieren (z. B. sudo apt-get install -y curl)." >&2
  exit 1
fi

# ------------------------------------------------- 2. git installieren, falls
if ! command -v git >/dev/null 2>&1; then
  if [[ $EUID -eq 0 ]]; then
    apt-get install -y git
  else
    if ! command -v sudo >/dev/null 2>&1; then
      echo "FEHLER: git fehlt und sudo ist nicht verfügbar — bitte git selbst installieren." >&2
      exit 1
    fi
    sudo apt-get install -y git
  fi
fi

# -------------------------------------------------------------- 3. Repo klonen
git clone "$REPO_URL" "$REPO_NAME"
cd "$REPO_NAME"

# ---------------------------------------------------------- 4. setup.sh führen
if [[ ! -f setup.sh ]]; then
  echo "FEHLER: setup.sh fehlt im geklonten Repo." >&2
  exit 1
fi
exec ./setup.sh "$@"