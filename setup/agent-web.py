#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["httpx", "fastapi", "uvicorn"]
# ///

import datetime
import html
import json
import os
import re
import sys
import httpx
import uvicorn
from fastapi import FastAPI
from fastapi.responses import HTMLResponse
from pydantic import BaseModel


import re as _re
from html import escape as _esc

_URL_RE = _re.compile(r"https?://[^\s<>\"']+")
_DOMAIN_RE = _re.compile(r"\b[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9-]+)*\.[a-z]{2,}\b", _re.I)

def _anchor(kind, val):
    href = val if kind == "url" else "https://" + val
    return '<a href="' + _esc(href, quote=True) + '" target="_blank" rel="noopener">' + _esc(val) + '</a>'

def linkify(text):
    """Macht nackte URLs und Domain-Tokens zu klickbaren <a>-Links (neuer Tab).
    Rest wird HTML-escapt (keine Injection). Zwei-Pass mit Platzhaltern."""
    marks = []
    t = _URL_RE.sub(lambda m: (marks.append(("url", m.group(0))), "\x00" + str(len(marks) - 1) + "\x00")[-1], text)
    t = _DOMAIN_RE.sub(lambda m: (marks.append(("domain", m.group(0))), "\x00" + str(len(marks) - 1) + "\x00")[-1], t)
    t = _esc(t)
    return _re.sub(r"\x00(\d+)\x00", lambda m: _anchor(*marks[int(m.group(1))]), t)

HOST = "http://127.0.0.1"
LLAMA_URL = f"{HOST}:9931/v1/chat/completions"
SEARCH_URL = f"{HOST}:8888/search"

DOMAIN = "open-meteo.com"
GEO_URL = f"https://geocoding-api.{DOMAIN}/v1/search"
WEATHER_URL = f"https://api.{DOMAIN}/v1/forecast"

app = FastAPI()

# --- Seele (Persönlichkeit) aus seelen.md next to the script ---
SOUL_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "seelen.md")
DEFAULT_SOUL = "Du bist ein freundlicher, geduldiger deutscher Assistent."
MONATE = ["Januar", "Februar", "März", "April", "Mai", "Juni",
          "Juli", "August", "September", "Oktober", "November", "Dezember"]

def load_soul() -> str:
    """Liest seelen.md; bei Fehler laute Warnung + Standard-Persönlichkeit (keine stille Kette)."""
    try:
        with open(SOUL_PATH, encoding="utf-8") as f:
            soul = f.read().strip()
        if soul:
            return soul
        print("⚠️ seelen.md ist leer — Standard-Persönlichkeit wird genutzt.", file=sys.stderr)
    except FileNotFoundError:
        print(f"⚠️ seelen.md nicht gefunden ({SOUL_PATH}) — Standard-Persönlichkeit wird genutzt.", file=sys.stderr)
    except Exception as e:
        print(f"⚠️ seelen.md nicht lesbar ({e}) — Standard-Persönlichkeit wird genutzt.", file=sys.stderr)
    return DEFAULT_SOUL

def build_system_message() -> dict:
    t = datetime.date.today()
    datum = f"{t.day}. {MONATE[t.month - 1]} {t.year}"
    content = (
        load_soul()
        + "\n\n---\nSystemhinweis: "
        + f"Heute ist {datum}. "
        + "Nutze get_weather für Wetterfragen, web_search für aktuelle Infos und Webseiten, "
        + "read_website für den Reintext einer genannten Seiten-Adresse. "
        + "Antworte klar und ohne Fachchinesisch."
    )
    return {"role": "system", "content": content}

messages = [build_system_message()]

TOOLS = [
    {
        "type": "function",
        "function": {
            "name": "web_search",
            "description": "Sucht im Internet nach Fakten, Geschäften, Veranstaltungen und Webseiten.",
            "parameters": {
                "type": "object",
                "properties": {"query": {"type": "string", "description": "Suchbegriff, z. B. 'Internetseite Stadt Frankfurt am Main'"}},
                "required": ["query"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "get_weather",
            "description": "Ruft das aktuelle Wetter für eine Stadt ab.",
            "parameters": {
                "type": "object",
                "properties": {"city": {"type": "string", "description": "Name der Stadt"}},
                "required": ["city"]
            }
        }
    },
    {
        "type": "function",
        "function": {
            "name": "read_website",
            "description": "Lädt eine Webseite und liefert ihren Text als Reintext. Nutze es, wenn der Nutzer eine Seiten-Adresse (URL) nennt.",
            "parameters": {
                "type": "object",
                "properties": {"url": {"type": "string", "description": "Vollständige Seiten-Adresse, z.B. https://example.com"}},
                "required": ["url"]
            }
        }
    }
]

# Füll- und Frage-Wörter, die den Suchbegriff nur verunreinigen — Nutzwörter bleiben erhalten.
FILLER = {
    "wie", "lautet", "die", "der", "das", "den", "dem", "ist", "sind", "war", "was", "wer",
    "eine", "einen", "einer", "ein", "bitte", "kannst", "könntest", "möchtest", "mir", "ich",
    "zeige", "zeig", "finde", "suche", "info", "informationen",
}

def clean_query(query: str) -> str:
    # Frage-/Füll-Wörter entfernen, Duplikate raus, auf 8 Nutzwörter begrenzen.
    seen, words = set(), []
    for w in query.split():
        lw = w.lower().strip(",.")
        if lw in FILLER:
            continue
        if lw not in seen:
            seen.add(lw)
            words.append(w)
    return " ".join(words[:8])

def web_search(query: str):
    """Liefert (Text für das Modell, Liste der Klick-Links)."""
    q = clean_query(query)
    try:
        r = httpx.get(SEARCH_URL, params={"q": q}, timeout=12.0)
        data = r.json()
        results = (data.get("results", data) if isinstance(data, dict) else data)[:4]
        if not results:
            return "Keine Suchergebnisse gefunden.", []
        links = [{"title": i.get("title", ""), "url": i.get("url", "")} for i in results if i.get("url")]
        text = "\n\n".join(
            f"Titel: {i.get('title', '')}\nURL: {i.get('url', '')}\nInhalt: {i.get('snippet') or i.get('content') or i.get('description', '')}"
            for i in results
        )
        return text, links
    except Exception as e:
        return f"Fehler bei der Suche: {e}", []

def get_weather(city: str) -> str:
    try:
        geo = httpx.get(GEO_URL, params={"name": city, "count": 1, "language": "de"}, timeout=8.0).json()
        if not geo.get("results"):
            return f"Stadt '{city}' nicht gefunden."
        loc = geo["results"][0]
        w = httpx.get(WEATHER_URL, params={
            "latitude": loc["latitude"],
            "longitude": loc["longitude"],
            "current": "temperature_2m,apparent_temperature,precipitation,wind_speed_10m",
            "timezone": "Europe/Berlin"
        }, timeout=8.0).json()["current"]
        return (f"Aktuelles Wetter in {loc['name']}: {w['temperature_2m']}°C "
                f"(gefühlt {w['apparent_temperature']}°C), Niederschlag: {w['precipitation']} mm, "
                f"Wind: {w['wind_speed_10m']} km/h.")
    except Exception as e:
        return f"Wetter-Abruf fehlgeschlagen: {e}"

def fetch_website(url: str):
    """Lädt eine Seite und liefert (titel, Reintext)."""
    try:
        r = httpx.get(url, timeout=15.0, follow_redirects=True,
                      headers={"User-Agent": "Mozilla/5.0 (Bienenelfe-AssistentLAN)"})
        raw = r.text
        title = ""
        m = re.search(r"<title[^>]*>(.*?)</title>", raw, re.IGNORECASE | re.DOTALL)
        if m:
            title = html.unescape(m.group(1)).strip()
        text = re.sub(r"(?is)<(script|style|noscript)[^>]*>.*?</\1>", " ", raw)
        text = re.sub(r"(?s)<[^>]+>", " ", text)
        text = html.unescape(text)
        text = re.sub(r"[ \t\r\f\v]+", " ", text)
        text = re.sub(r" ?\n ?", "\n", text)
        text = re.sub(r"\n{3,}", "\n\n", text).strip()
        return title, text
    except Exception as e:
        return "", f"Fehler beim Laden der Seite: {e}"

HTML_PAGE = """<!DOCTYPE html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Bienenelfe Assistent</title>
<style>
  body { font-family: sans-serif; background: #f4f6f8; margin: 0; display: flex; flex-direction: column; height: 100vh; color: #222; }
  header { background: #2c3e50; color: #fff; padding: 14px 20px; display: flex; justify-content: space-between; align-items: center; }
  header h1 { margin: 0; font-size: 1.2rem; }
  button.reset { background: #e67e22; border: none; color: #fff; padding: 8px 14px; border-radius: 6px; cursor: pointer; font-size: 0.95rem; }
  #chat { flex: 1; overflow-y: auto; padding: 20px; max-width: 800px; width: 100%; margin: 0 auto; box-sizing: border-box; }
  .msg { padding: 14px 18px; border-radius: 12px; margin-bottom: 14px; line-height: 1.5; font-size: 1.05rem; white-space: pre-wrap; }
  .user { background: #3498db; color: #fff; margin-left: 15%; }
  .bot { background: #fff; border: 1px solid #ddd; margin-right: 15%; box-shadow: 0 1px 3px rgba(0,0,0,0.05); }
  .meta { font-size: 0.85rem; color: #666; margin-bottom: 6px; font-style: italic; }
  .page { background: #fbfbfd; border: 1px solid #ddd; margin-right: 15%; }
  .page-text { font-family: monospace; font-size: 0.9rem; background: #f0f2f5; border: 1px solid #e0e0e0; border-radius: 8px; padding: 10px; margin-top: 8px; max-height: 400px; overflow-y: auto; white-space: pre-wrap; }
  .links { margin-top: 10px; display: flex; flex-direction: column; gap: 6px; }
  .links a { color: #2472c8; text-decoration: none; font-size: 0.98rem; }
  .links a:hover { text-decoration: underline; }
  footer { background: #fff; border-top: 1px solid #ddd; padding: 14px; }
  form { max-width: 800px; margin: 0 auto; display: flex; gap: 10px; }
  input { flex: 1; padding: 12px; font-size: 1.05rem; border: 1px solid #ccc; border-radius: 8px; }
  button.send { background: #27ae60; color: #fff; border: none; padding: 12px 22px; font-size: 1.05rem; border-radius: 8px; cursor: pointer; }
  button:disabled { background: #95a5a6; cursor: wait; }
</style>
</head>
<body>
<header>
  <h1>🐝 Bienenelfe – Dein persönlicher Assistent</h1>
  <button class="reset" onclick="resetChat()">Neues Gespräch</button>
</header>
<div id="chat">
  <div class="msg bot">Hallo! Wie kann ich dir heute helfen? Ich kann für dich im Internet nachschauen, das aktuelle Wetter prüfen oder dir eine Webseite als Reintext anzeigen — gefundene Seiten kannst du dann direkt anklicken.</div>
</div>
<footer>
  <form id="form">
    <input id="input" type="text" placeholder="Schreibe hier deine Frage oder eine Webseiten-Adresse..." autocomplete="off" required>
    <button class="send" id="btn" type="submit">Senden</button>
  </form>
</footer>
<script>
const chat = document.getElementById('chat');
const form = document.getElementById('form');
const input = document.getElementById('input');
const btn = document.getElementById('btn');

// Setzt Text an. Macht jede http(s)-Adresse UND nackte Domain (z.B. "frankfurt.de")
// zu einem Klick-Link (neuer Tab). Nackte Domains bekommen https:// vorangestellt.
// Zwei-Pass mit Platzhaltern, damit nichts doppelt verschachtelt wird.
function appendRich(container, text) {
  const marks = [];
  // Pass 1: echte URLs mit Schema
  let t = text.replace(/https?:\/\/[^\s<>"'*]+/g, (u) => {
    marks.push(['url', u]);
    return '\u0000' + (marks.length - 1) + '\u0000';
  });
  // Pass 2: nackte Domain-Tokens (endet auf 2+-Buchstaben-TLD), kein Schema
  t = t.replace(/\b[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9-]+)*\.[a-z]{2,}\b/gi, (m) => {
    marks.push(['domain', m]);
    return '\u0000' + (marks.length - 1) + '\u0000';
  });
  // Platzhalter in echte <a>-Elemente verwandeln
  let last = 0;
  const re = /\u0000(\d+)\u0000/g;
  let m;
  while ((m = re.exec(t)) !== null) {
    if (m.index > last) container.appendChild(document.createTextNode(t.slice(last, m.index)));
    const [kind, val] = marks[+m[1]];
    const href = kind === 'url' ? val : 'https://' + val;
    const a = document.createElement('a');
    a.href = href; a.target = '_blank'; a.rel = 'noopener'; a.textContent = val;
    container.appendChild(a);
    last = re.lastIndex;
  }
  if (last < t.length) container.appendChild(document.createTextNode(t.slice(last)));
}

function addMsg(text, cls, meta, html) {
  const div = document.createElement('div');
  div.className = 'msg ' + cls;
  if (meta) {
    const m = document.createElement('div');
    m.className = 'meta';
    m.textContent = meta;
    div.appendChild(m);
  }
  const body = document.createElement('div');
  if (html) { body.innerHTML = text; } else { appendRich(body, text); }
  div.appendChild(body);
  chat.appendChild(div);
  chat.scrollTop = chat.scrollHeight;
  return div;
}

// Gefundene Webseiten als Klick-Links (neuer Tab) unter der Antwort.
function addLinks(links) {
  if (!links || !links.length) return;
  const div = document.createElement('div');
  div.className = 'msg bot';
  const head = document.createElement('div');
  head.className = 'meta';
  head.textContent = '🔗 Gefundene Webseiten (anklicken öffnet einen neuen Tab):';
  const box = document.createElement('div');
  box.className = 'links';
  for (const l of links) {
    const a = document.createElement('a');
    a.href = l.url; a.target = '_blank'; a.rel = 'noopener';
    a.textContent = (l.title ? l.title + ' — ' : '') + l.url;
    box.appendChild(a);
  }
  div.appendChild(head);
  div.appendChild(box);
  chat.appendChild(div);
  chat.scrollTop = chat.scrollHeight;
}

function addPage(page) {
  const div = document.createElement('div');
  div.className = 'msg page';
  const head = document.createElement('div');
  head.className = 'meta';
  head.textContent = '📄 Webseite (Reinext)' + (page.title ? ': ' + page.title : '');
  const urlLine = document.createElement('div');
  urlLine.className = 'meta';
  urlLine.textContent = page.url;
  const body = document.createElement('div');
  body.className = 'page-text';
  body.textContent = page.text;
  div.appendChild(head);
  div.appendChild(urlLine);
  div.appendChild(body);
  chat.appendChild(div);
  chat.scrollTop = chat.scrollHeight;
}

async function resetChat() {
  await fetch('/api/reset', { method: 'POST' });
  chat.innerHTML = '<div class="msg bot">Gespräch wurde zurückgesetzt. Was möchtest du wissen?</div>';
}

form.onsubmit = async (e) => {
  e.preventDefault();
  const q = input.value.trim();
  if (!q) return;
  input.value = '';
  addMsg(q, 'user');
  const wait = addMsg('Ich denke nach und suche bei Bedarf im Internet...', 'bot');
  input.disabled = true; btn.disabled = true;

  try {
    const res = await fetch('/api/chat', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ message: q })
    });
    const data = await res.json();
    wait.remove();
    addMsg(data.reply, 'bot', data.actions ? '🔍 ' + data.actions : '', true);
    addLinks(data.links);
    if (data.pages && data.pages.length) {
      for (const p of data.pages) addPage(p);
    }
  } catch (err) {
    wait.textContent = 'Entschuldigung, es gab ein Verbindungsproblem.';
  }
  input.disabled = false; btn.disabled = false; input.focus();
};
</script>
</body>
</html>
"""

class ChatReq(BaseModel):
    message: str

@app.get("/", response_class=HTMLResponse)
def index():
    return HTML_PAGE

@app.post("/api/reset")
def reset():
    global messages
    messages = [build_system_message()]
    return {"ok": True}

@app.post("/api/chat")
def chat_api(req: ChatReq):
    global messages
    messages.append({"role": "user", "content": req.message})
    actions = []
    pages = []
    links = []

    for _ in range(2):
        resp = httpx.post(LLAMA_URL, json={
            "messages": messages,
            "tools": TOOLS,
            "temperature": 0.6,
            "top_p": 0.99,
            "top_k": 128
        }, timeout=180.0).json()
        msg = resp["choices"][0]["message"]
        messages.append(msg)

        if msg.get("tool_calls"):
            for call in msg["tool_calls"]:
                fn = call["function"]["name"]
                args = json.loads(call["function"]["arguments"])
                if fn == "get_weather":
                    actions.append(f"Wetter für {args['city']} geprüft")
                    res = get_weather(args["city"])
                elif fn == "read_website":
                    url = args.get("url", "")
                    actions.append(f"Webseite gelesen: {url}")
                    title, text = fetch_website(url)
                    if text:
                        pages.append({"url": url, "title": title, "text": text[:8000]})
                    res = text[:1500] if text else "Seite leer oder nicht lesbar."
                else:
                    actions.append(f"Im Internet gesucht: {args['query']}")
                    res, found = web_search(args["query"])
                    links.extend(found)
                messages.append({"role": "tool", "tool_call_id": call["id"], "content": res})
        else:
            return {"reply": linkify(msg["content"]), "actions": " | ".join(actions), "pages": pages, "links": links}

    messages.append({"role": "user", "content": "Fasse jetzt bitte basierend auf den bisherigen Suchergebnissen deine Antwort zusammen."})
    final_resp = httpx.post(LLAMA_URL, json={
        "messages": messages,
        "temperature": 0.6,
        "top_p": 0.99,
        "top_k": 128
    }, timeout=180.0).json()
    answer = final_resp["choices"][0]["message"]["content"]
    messages.append({"role": "assistant", "content": answer})
    return {"reply": linkify(answer), "actions": " | ".join(actions), "pages": pages, "links": links}

if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=8090, log_level="warning")
