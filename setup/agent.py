#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["httpx"]
# ///

import datetime
import html
import json
import os
import re
import sys
import httpx

HOST = "http://127.0.0.1"
LLAMA_URL = f"{HOST}:9931/v1/chat/completions"
SEARCH_URL = f"{HOST}:8888/search"

DOMAIN = "open-meteo.com"
GEO_URL = f"https://geocoding-api.{DOMAIN}/v1/search"
WEATHER_URL = f"https://api.{DOMAIN}/v1/forecast"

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
    """Liefert (Text für das Modell, Liste der gefundenen URLs)."""
    q = clean_query(query)
    print(f"🔎 Suche nach: '{q}'...")
    try:
        r = httpx.get(SEARCH_URL, params={"q": q}, timeout=12.0)
        data = r.json()
        results = (data.get("results", data) if isinstance(data, dict) else data)[:4]
        if not results:
            print("⚠️  0 Treffer.")
            return "Keine Suchergebnisse gefunden.", []
        print(f"✅ {len(results)} Treffer gefunden.")
        links = [{"title": i.get("title", ""), "url": i.get("url", "")} for i in results if i.get("url")]
        text = "\n\n".join(
            f"Titel: {i.get('title', '')}\nURL: {i.get('url', '')}\nInhalt: {i.get('snippet') or i.get('content') or i.get('description', '')}"
            for i in results
        )
        return text, links
    except Exception as e:
        return f"Fehler bei der Suche: {e}", []

def get_weather(city: str) -> str:
    print(f"🌤️  Rufe Wetterdaten für '{city}' ab...")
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

def main():
    messages = [build_system_message()]
    print("🐝 Bienenelfe-Agent (TUI) bereit! (Befehle: 'clear' für Reset, 'exit' zum Beenden)\n")

    while True:
        try:
            user_input = input("Du: ").strip()
        except (EOFError, KeyboardInterrupt):
            break

        if not user_input or user_input.lower() in {"exit", "quit"}:
            break
        if user_input.lower() == "clear":
            messages = [build_system_message()]
            print("🧹 Gesprächsverlauf geleert.\n")
            continue

        messages.append({"role": "user", "content": user_input})
        links = []

        for step in range(2):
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
                        result = get_weather(args["city"])
                    elif fn == "read_website":
                        url = args.get("url", "")
                        print(f"📄 Lese Seite: {url}")
                        title, text = fetch_website(url)
                        if title:
                            print(f"   Titel: {title}")
                        print(text[:2000] if text else "   (Seite leer oder nicht lesbar)")
                        result = text[:1500] if text else "Seite leer oder nicht lesbar."
                    else:
                        result, found = web_search(args["query"])
                        links.extend(found)
                    messages.append({"role": "tool", "tool_call_id": call["id"], "content": result})
            else:
                print(f"\n🐝 Bienenelfe:\n{msg['content']}\n")
                if links:
                    print("🔗 Gefundene Webseiten (im Terminal anklickbar):")
                    for l in links:
                        print(f"   {l['url']}" + (f"  — {l['title']}" if l["title"] else ""))
                    print()
                break
        else:
            # Nach 2 Suchrunden: Antwort aus den bisherigen Treffern erzwingen
            messages.append({"role": "user", "content": "Fasse jetzt bitte basierend auf den bisherigen Suchergebnissen deine Antwort für mich zusammen."})
            final_resp = httpx.post(LLAMA_URL, json={
                "messages": messages,
                "temperature": 0.6,
                "top_p": 0.99,
                "top_k": 128
            }, timeout=180.0).json()
            answer = final_resp["choices"][0]["message"]["content"]
            messages.append({"role": "assistant", "content": answer})
            print(f"\n🐝 Bienenelfe:\n{answer}\n")
            if links:
                print("🔗 Gefundene Webseiten (im Terminal anklickbar):")
                for l in links:
                    print(f"   {l['url']}" + (f"  — {l['title']}" if l["title"] else ""))
                print()

if __name__ == "__main__":
    main()
