# PicoClaw als Harness — Evaluierung (Spike, 14.12.2026)

**Was PicoClaw ist** (offizielles Repo `github.com/sipeed/picoclaw`, MIT):
Go-Binary, <10 MB RAM (neuere Builds 10–20 MB+), <1 s Boot sogar auf 0,6-GHz-Einkern,
ein Binary über RISC-V/ARM/MIPS/x86. Bringt MCP, Vision-Pipeline, Smart-Routing, Web-Tools.
Lokale Modelle über Ollama/vLLM bzw. **jede OpenAI-kompatible API**.passendes Offline-Modell:
**PicoLM** (1B Parameter) für dieselben $10-Boards.

⚠️ **Fake-Domains:** Es gibt viele Fake-Domains (`.ai/.org/.com/.net`). Einzige offiziellen
Quellen: **picoclaw.io** und **sipeed.com**, Repo `github.com/sipeed/picoclaw`.
PicoClaw hat keine Tokens/Krypto — alles auf pump.fun & Co. ist Scam. Nur aus dem offiziellen Repo bauen.

## Spike-Ergebnis (gegen den laufenden llama-server :9931)
- Vorgebautes Binary `picoclaw_Linux_x86_64.tar.gz` v0.3.1 geladen, Checksum verifiziert
  (`86f0fe84aa55279352edbe13adfca484a03bcf189e2030b25e34628089069c3f`).
- `picoclaw onboard` → Config `~/.picoclaw/config.json`.
- `picoclaw model add -b http://127.0.0.1:9931/v1 -k dummy -m <Bienenelfe-ID> -n elfe`
  → Default-Modell `elfe` zeigt auf den lokalen llama-server (OpenAI-kompatibel, kein Key nötig).
- **Test `picoclaw agent -m "17*4?"`** → „17 * 4 = 68" korrekt durch das lokale Modell.
  Wall-Zeit 49 s, aber PicoClaw-Eigen-CPU nur 0,049 s → **rein LLM-gebunden**, Harness-Overhead winzig.
- **Footprint gemessen:** `picoclaw gateway` **~31 MB RSS**. Gateway-Health-Port intern :18790.

## Verdict
- **Als Harness: VALIDATED.** Läuft gegen den lokalen llama-server, negligible eigener Overhead
  (~0,05 s CPU gegen 49 s Wall = LLM ist der Engpass, nicht der Harness), korrekte Antworten.
- **Footprint ~31 MB** — die <10-MB-Behauptung gilt für den aktuellen Build nicht (Repo räumt
  10–20 MB+ ein). Trotzdem 99 % leichter als OpenClaw (>1 GB) und leichter als der Python-Stack.
- **Aber:** PicoClaw beschleunigt die Inferenz nicht. Die 15 t/s kommen vom Modell (CPU).
  Auf schwächerer Hardware wird das Modell noch länger/RAM-hungriger sein.
- **Synergie:** PicoClaw kann auf den bestehenden llama-server (:9931) zeigen — dubehält
  Bienenelfe Mini und tauscht nur den Harness. Alternativ PicoLM (1B) für voll Offline (langsam).

## Empfehlung
Als Agent-Harness auf dem alten Micro-PC ein sinnvoller, resourcearmer Kandidat — besonders
in Kombination mit dem laufenden llama-server oder PicoLM. Der Gewinn ist ein leichterer Harness,
nicht schnellere Inferenz. Speed kommt vom Engine/Modell (siehe cpu-engines.md).

## Integration in „unsere Seite" (konservativ, 14.12.2026)
- **agent-web bleibt unverändert** (er spricht direkt `:9931/v1/chat/completions` = Bienenelfe;
  Seele + Reintext-URL-Linkify + metasearch werken gut — nicht brechen).
- **PicoClaw ist parallel nutzbar:** Binary `~/Machen/picoclaw-spike/picoclaw`, Config
  `~/.picoclaw/config.json` (Default-Modell `elfe` → `:9931`). Nutzung:
  `./picoclaw agent -m "frage"` (CLI) oder `./picoclaw gateway` (HTTP-API, Health :18790).
- **Voll-Einbindung (PicoClaw ALS Seiten-Agent statt agent-web)** ist eine Nutzer-Entscheidung:
  würde Seele/Linkify/metasearch ersetzen bzw. neu verdrahten müssen. Bewusst NICHT autonome
  Umstellung (brechen des funktionierenden Sets).