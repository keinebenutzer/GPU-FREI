# Elfe-Start: Model-Erkennung fixiert (2026-12-15)

## Bug
`Elfe-Start` entschied per `ELFEN_LLM` (env), ob ein Modell per `-hf` (Hugging Face)
oder `-m` (lokal unter `~/models`) geladen wird.

**Zwei Fehler:**
1. `.bashrc` bricht für nicht-interaktive Shells ab (Zeile 5-9 `case $- in *i*) return`).
   Der Doppelklick-Starter läuft non-interaktiv → `.bashrc` wird NICHT gelesen →
   `ELFEN_LLM` ist LEER → fallback auf HF-Default. Ein lokales Modell wurde nie genutzt.
2. `.bashrc` hatte ZWEI `export ELFEN_LLM=`-Zeilen (Zeile 123 Bienenelfe-IQ3_XXS,
   Zeile 124 Qwen3.5-HF-ID) — die letzte (124) überschrieb die erste. Auch interaktiv
   war `ELFEN_LLM` damit eine HF-ID, nie ein lokales Modell.

## Fix
- `.bashrc`: eine einzige `export ELFEN_LLM="Bienenelfe-Mini-FREI-Q4_K_M.gguf"`
  (lokales FREI-Q4-Modell). Die conflicting-Zeile wurde entfernt.
- `Elfe-Start`: liest `ELFEN_LLM` jetzt zuverlaessig aus `.bashrc` (sed), falls env leer —
  funktioniert damit auch im Doppelklick/non-interactive-Kontext:
  ```bash
  if [ -z "${ELFEN_LLM:-}" ] && [ -f "$HOME/.bashrc" ]; then
      ELFEN_LLM=$(sed -nE 's/^[[:space:]]*export[[:space:]]+ELFEN_LLM="?([^"]*)"?[[:space:]]*$/\1/p' "$HOME/.bashrc" | tail -1)
  fi
  ```

## Verifikation (2026-12-15)
- Non-interactive-Simulation (Doppelklick, `ELFEN_LLM` leer): liest
  `Bienenelfe-Mini-FREI-Q4_K_M.gguf` aus `.bashrc` → `MODEL_ARGS=(-m ~/models/Bienenelfe-Mini-FREI-Q4_K_M.gguf)` **[LOKAL ok]**.
- Interaktiv (Terminal): `ELFEN_LLM=Bienenelfe-Mini-FREI-Q4_K_M.gguf`.
- Detektions-Logik selbst war korrekt (Fall B: lokaler Name in `~/models` → `-m`);
  der Bug war nur, dass `ELFEN_LLM` in der echten Laufzeit leer war.

## FREI-Q4-Modell (Task 3)
`Bienenelfe-Mini-FREI-Q4_K_M.gguf` (7.999.028.704 Bytes, sha256 `10c7fe597ec34d77…`)
vom Build-Rechner ins `~/models/` des Zielrechners rsynced + verifiziert
(Groesse + sha256 identisch). Die falsche nicht-FREI-Datei
(`Bienenelfe-Mini-Q4_K_M.gguf`) wurde entfernt.

## llama-server-Binary (Separat-Befund) — GELÖST
`~/Machen/llama-cpu/build-cpu/bin/llama-server` war geloescht (Der laufende Stack
haelt die alte Inode + laeuft weiter, men konnte nicht neu starten).
Rebuild via `cmake --build build-cpu --target llama-server` (per ssh auf dem Zielrechner;
erster Versuch lief falsch lokal im Container — korrigiert). **DONE 15.12.2026:**
Binary wieder da, 30872 Bytes, `version 1.1.1-dev (build 13178, commit d7461c9a3)`.
Stack kann mit dem FREI-Q4-Modell neu starten (per Doppelklick-Toggle).

