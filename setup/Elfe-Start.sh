#!/bin/bash
# PATH um ~/.local/bin ergaenzen: uv/rustup-Bootstrap liegt dort; nicht-interaktive
# Startumgebungen (SSH, manche Launcher) haben es nicht im PATH — sonst stirbt der
# Agent sofort ('/usr/bin/env: uv: No such file or directory', E2E-Fund Dell 20.12.).
export PATH="$HOME/.local/bin:$PATH"

PID_FILE="/tmp/elfe.pid"

# === Wenn Bienenelfe schon läuft -> Sauber beenden (TOGGLE STOP) ===
if [ -f "$PID_FILE" ]; then
    OLD_PID=$(cat "$PID_FILE")
    if kill -0 "$OLD_PID" 2>/dev/null; then
        notify-send -i system-shutdown "🐝 Bienenelfe" "Wird beendet und RAM wird freigegeben..." 2>/dev/null
        # Beendet den Hauptprozess samt aller Kindprozesse (llama-server, suche, agent)
        pkill -TERM -P "$OLD_PID" 2>/dev/null
        kill -TERM "$OLD_PID" 2>/dev/null
        rm -f "$PID_FILE"
        notify-send -i emblem-default "🐝 Bienenelfe" "Beendet! Arbeitsspeicher ist wieder frei." 2>/dev/null
        exit 0
    fi
    rm -f "$PID_FILE"
fi

# === Pfade & Ports konfigurieren ===
if [ -x "$HOME/Machen/llama-cpu/build-cpu/bin/llama-server" ]; then
    LLAMA_BIN="$HOME/Machen/llama-cpu/build-cpu/bin/llama-server"
else
    LLAMA_BIN="$HOME/Machen/llama-cpu/llama-server"
fi

SEARCH_BIN="$HOME/Machen/metasearch-rust/target/release/metadata-search-engine-rs"
AGENT_SCRIPT="$HOME/Machen/agent-web.py"
MODELS_DIR="$HOME/models"

LLAMA_PORT=9931
SEARCH_PORT=8888
# ELFEN_LLM aus .bashrc lesen (falls env leer - .bashrc wird im Doppelklick/non-interactive nicht automatic gelesen)
if [ -z "${ELFEN_LLM:-}" ] && [ -f "$HOME/.bashrc" ]; then
    ELFEN_LLM=$(sed -nE 's/^[[:space:]]*export[[:space:]]+ELFEN_LLM="?([^"]*)"?[[:space:]]*$/\1/p' "$HOME/.bashrc" | tail -1)
fi
MODEL_INPUT="${ELFEN_LLM:-Aleph-Alpha/Bienenelfe-Mini-GGUF:IQ3_XXS}"

# Eigene PID merken
echo $$ > "$PID_FILE"

# Aufräum-Funktion bei Strg+C oder Stop-Klick
cleanup() {
    [ -n "$AGENT_PID" ] && kill "$AGENT_PID" 2>/dev/null
    [ -n "$LLAMA_PID" ] && kill "$LLAMA_PID" 2>/dev/null
    [ -n "$SEARCH_PID" ] && kill "$SEARCH_PID" 2>/dev/null
    rm -f "$PID_FILE"
    wait 2>/dev/null
}
trap cleanup EXIT INT TERM

# Entscheiden: Lokale GGUF-Datei (-m) oder Hugging Face (-hf)
if [ -f "$MODEL_INPUT" ]; then
    MODEL_ARGS=(-m "$MODEL_INPUT")
elif [ -f "$MODELS_DIR/$MODEL_INPUT" ]; then
    MODEL_ARGS=(-m "$MODELS_DIR/$MODEL_INPUT")
else
    MODEL_ARGS=(-hf "$MODEL_INPUT")
fi

notify-send -i system-run "🐝 Bienenelfe startet..." "Modell wird in den Speicher geladen (dauert ca. 10 Sek.)" 2>/dev/null

# 1. Rust-Suchmaschine starten
PORT=$SEARCH_PORT ENGINES="duckduckgo" MAX_RESULTS=5 CACHE_TTL_MS=300000 \
    "$SEARCH_BIN" > /tmp/elfe-search.log 2>&1 &
SEARCH_PID=$!

# 2. llama-server starten
"$LLAMA_BIN" \
    "${MODEL_ARGS[@]}" \
    --jinja -ngl 0 \
    -c 8192 \
    --parallel 1 \
    --port "$LLAMA_PORT" \
    --temp 0.6 --top-p 0.99 --top-k 128 \
    --reasoning-budget 128 \
    > /tmp/elfe-llama.log 2>&1 &
LLAMA_PID=$!

# 3. Warten, bis llama-server bereit ist
until curl -s "http://127.0.0.1:${LLAMA_PORT}/health" | grep -q '"status":"ok"'; do
    if ! kill -0 "$LLAMA_PID" 2>/dev/null; then
        notify-send -i dialog-error "🐝 Bienenelfe Fehler" "Server konnte nicht starten. Prüfe /tmp/elfe-llama.log" 2>/dev/null
        exit 1
    fi
    sleep 1
done

# 4. Web-Agent im Hintergrund starten & Browser öffnen.
#    uv-Check (E2E-Fund Dell 20.12.): ohne uv (Shebang '#!/usr/bin/env -S uv run
#    --script') stirbt der Agent sofort und wuerde per cleanup die ganze Stack-Kette
#    mitreißen. Lieber Agent aussetzen lassen — Engine und Suche laufen weiter.
if command -v uv >/dev/null 2>&1; then
    "$AGENT_SCRIPT" > /tmp/elfe-agent.log 2>&1 &
    AGENT_PID=$!
    sleep 1
else
    echo "FEHLER: uv nicht gefunden — Setup-Lauf pruefen. Agent-Start uebersprungen; Engine und Suche laufen weiter." >&2
fi

notify-send -i emblem-default "🐝 Bienenelfe ist bereit!" "Öffne Browser... (Erneuter Klick auf Starter beendet alles)" 2>/dev/null

if command -v falkon >/dev/null 2>&1; then
    falkon "http://localhost" >/dev/null 2>&1 &
else
    xdg-open "http://localhost" >/dev/null 2>&1 &
fi

# Skript am Leben halten, bis Stop-Klick erfolgt. Laeuft der Agent nicht (uv fehlt),
# auf die Engine warten, damit Engine/Suche nicht beim Skript-Ende mitgerissen werden.
if [ -n "${AGENT_PID:-}" ]; then
    wait "$AGENT_PID"
else
    wait "$LLAMA_PID"
fi
