# Messwerte (Test-Laptop, stand 14.12.2026)

## Engine: Bienenelfe-Mini IQ3_XXS auf CPU
- Modell: `Aleph-Alpha/Bienenelfe-Mini-GGUF:IQ3_XXS`, llama.cpp `-ngl 0 -c 8192 --parallel 1`.
- **Decode ~15 t/s** (Nutzerangabe; llama-Log tg-Werte ~14,5–18 t/s).
- Prompt-Eval ~82–102 t/s. RAM des llama-server: im GB-Bereich (MoE-Aktivteil + KV).
- Kontext 8192, parallel 1 (RAM-Sparen).

## Harness-Footprints (gemessen)
- **PicoClaw 0.3.1** (Go-Binary, `picoclaw gateway`): **~31 MB RSS** (gemessen via ps).
  - README behauptet <10 MB; aktuelle Builds 10–20 MB+ (vom Repo selbst eingeräumt) — gemessen 31 MB.
  - Eigene CPU-Zeit winzig: 0,049 s user gegen 49 s Wall-Zeit bei einem Model-Call → rein LLM-gebunden.
- **agent-web.py** (Python FastAPI + uvicorn + httpx): leichter als ein voller Web-Stack, aber
  schwergewichtiger als PicoClaw. Läuft im uv-venv (Python 3.12).

## Stack-Verhalten
- `Elfe-Start` ist ein Toggle: zweiter Aufruf beendet llama + metasearch + agent-web + Browser
  (Cleanup-Trap). Waisen-Regel: vor jedem Start `pgrep -af llama-server` + GPU-/RAM-Check.
- metasearch: nur `duckduckgo` aktiv (yahoo/startpage/brave im Failure-Cooldown, HTTP 307).

## openset-llm 4b auf dem Test-Laptop (gemessen, Spike 14.12.2026)
- Installiert per `install.sh --prebuilt --no-mtp --model 4b` (vorgebaut, kein Compiler; MTP-Head
  skipppbar, weil System-numpy/pyyaml ohne sudo nicht installierbar).
- Modell: Ternary-Bonsai-2-4B-PTQ1_0 (906 MB), Engine-RSS **~1,1 GB** (passt neben dem Stack).
- **tg = 13,85–13,95 t/s** (Decode, speculation off), Prompt-Eval ~31 t/s.
- **=> NICHT schneller als Bienenelfe Mini (15 t/s).** Der openset-llm-Speedvorteil (56–65 tok/s)
  gilt nur auf 8-Core + AVX-512 + MIT MTP-Head — der Test-Laptop hat 4-Core, nur AVX2 (0.7x-Pfad), kein MTP.
- **Fazit: auf dem Test-Laptop kein echter Speed-Gewinn.** Hardware limitiert. Current Bienenelfe-Setup bleibt.

## Vulkan-Bau auf dem Test-Laptop (Nutzer, 15.12.2026)
- Nutzer hat llama.cpp mit Vulkan-Unterstützung gebaut (`build-vulkan/bin/llama-server`,
  gleiche Version 1.1.1-dev build 13178). GPU: **Intel HD Graphics 630** (integriert, schwach;
  `/dev/dri/renderD128` vorhanden).
- **Ergebnis: nur 8 t/s** — langsamer als der CPU-Pfad (~15 t/s beim Bienenelfe Mini).
- **Fazit:** Auf dem Test-Laptop ist **CPU (`-ngl 0`) schneller als Vulkan.** Die integrierte HD-630 +
  Vulkan-Overhead bringt fuer ein kleines MoE-Modell keinen Gewinn. Der "GPU-light/Vulkan"-
  Ansatz trägt auf dem Test-Laptop nicht — CPU bleibt beste ressourcenschonende Wahl. (VShared-Memory-
  Vulkan kann auf anderen Rechnern mit besserer GPU sinnvoll sein, hier aber nicht.)

## llama.cpp-mach-Fork / Majorana-1 auf dem Test-Laptop (gemessen, 15.12.2026)
- Fork `SyzygyResearch/llama.cpp-mach` (Trellis-Codec fuer Mach-1/Mach-2/Majorana-1), CPU-Build via `~/Machen/machen-cpu.sh` (GGML_CUDA=OFF, NATIVE=ON), Modell Majorana-1.gguf 5,71 GB (Inkling-2-Mini 26B, arch `inkling2_loop`, sha-Hoehe 5708831072 B = HF-Angabe).
- Serve :9931, `-ngl 0 -c 8192 --jinja --temp 1.0 --top-p 0.95 --top-k 20`: **Prefill 0,22 t/s** (30 Tokens / 137 s), **Decode 0,05 t/s** (81 Tokens / 1580 s = 19,75 s/Token; Load 4,0 auf 4 Kernen).
- **=> Dead End auf dem Test-Laptop:** 26B-Trellis-Decode auf 4xAVX2 ist ~300x langsamer als Bienenelfe (15 t/s). Wert des Forks liegt in der CUDA-Passage (Ampere-tuned Fusion-Kernels), nicht auf schwacher CPU-Hardware. Nach dem Test: Bienenelfe-FREI-Q4 wieder auf :9931 (Restore-Pfad `~/Machen/llama-cpu/bienenelfe-q4_9931_neustart.sh`, health 200).

## sudo-Status auf dem Test-Laptop (berichtigt, 15.12.2026)
- Handoff 14.12 sagte „kein passwortloses sudo" — gemessen 15.12: `sudo -n id -u` = 0 (exit 0, passwordlos funktioniert). `python3-numpy` (1.26.4) und pyyaml per apt installierbar.
- **=> Der MTP-Blocker fuer openset-llm entfaellt** („nur mit System-numpy/pyyaml (sudo) — auf dem Test-Laptop nicht möglich" gilt nicht mehr): MTP-Test (Speculative-Decode, gleicher 4b-Charakter) ist machbar und der einzige noch ungetestete Hebel, der 15 t/s mit Qualitaet schlagen koennte.

## Hinweis
Die 15 t/s sind das **Modell-Tempo auf CPU** — der eigentliche Engpass auf schwacher Hardware.
Der Harness (PicoClaw/agent-web) beschleunigt die Inferenz nicht; Speed kommt vom Engine/Modell.
## Reasoning-Budget 128 (gemessen, Dell-Testrechner)
- Ohne Budget: Denk-Vorspann unbounded — erste Chat-Antwort teils ueber Minuten unsichtbar.
- Mit `--reasoning-budget 128` (llama.cpp-Flag, vom Setup gesetzt): einfache Chat-Antworten
  ueber Port 80 in **11–13 s** (i5-6500T CPU, IQ3_XXS).

## Zweitmaschine Fujitsu n720 (Selbstinstallation, 21.12.2026)
- Hardware: i3-3217U (kein AVX2), 7,6 GB RAM, Kepler GT 720M (treiberlos, korrekt als
  unbrauchbar erkannt — CPU-Spur, ctx 4096).
- Installation direkt aus diesem Repo per curl-Bootstrap-Einzeiler: **erfolgreich**.
  Sehr langsam, aber es funktioniert — genau der Zweck der Klasse.
- Kaltstart-Hinweis: nach dem ersten Knopfdruck kann der Web-Agent auf schwacher CPU
  ~1 Minute brauchen; bis dahin zeigt Port 80 503. Engine und Suche sind vorher bereit.
