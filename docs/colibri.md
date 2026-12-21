# colibri als Engine für große MoE (characterisiert, 14.12.2026)

**colibri** (`~/Machen/colibri`, v2.4.0, by justvugg, Website justvugg.github.io/colibri):
„Tiny engine, immense model." Pure C, eine Datei pro Modellfamilie, **kein GPU nötig**.
Läuft **sehr große Mixture-of-Experts-Modelle** (Hundertmillarden Parameter):Aktteil bleibt
in RAM, die restlichen Experts werden bei Bedarf **from disk gestreamt**.

- **13 Engines:** GLM-5.2/5.3 (auch Mistral-Large-4), GLM-5.3-Flash, Inkling, Kimi K3 (K3.1 Pro),
  DeepSeek V4 Flash / V4.1 Flash, MiMo-V2.6 Flash (Pro), Qwen3.8-Flash-Next (auch Qwen4-35B-A3B),
  Qwen3.6 (auch Qwen3-Coder, dichte Qwen3.8-27B, Flint, Muse Spark Open, LFM3-VL), OLMoE.
  Bild: Qwen-Image-2.1. Decision: Laya, GLiNER2.5-Decide, Clef (auf Qwen3.6-Engine).
- Läuft aus bereits veröffentlichten **GGUF**-Dateien (as-published), on CPU, onGPU via Vulkan,
  on NVIDIA via CUDA.
- **Anforderungen:** mindestens **8 GB RAM** (16 GB+ besser), **22 GB freier Disk** für das
  kleinste Modell, Internetverbindung. GPU optional.
- Beispiel-Run (README): `coli chat` → GLM-5.2 · 744B MoE · int4 · streaming CPU, ready in 32s,
  resident 9.9 GB.

## Einordnung für das GPU-frei-Ziel
- colibri ist eine **Alternative-Engine** (like llama.cpp), spezialisiert auf **große MoE via
  Disk-Streaming** — nicht ein Drop-in für das aktuelle Bienenelfe-Setup.
- Für den alten Test-Laptop (7,6 GB RAM): **grenzwertig** (braucht 8 GB+). Disk-Streaming ist langsam.
- **Ebenen-Abgrenzung:** colibri = Engine/Inferenz; PicoClaw/agent-web = Harness/Agent.
  Nicht austauschbar — für den alten Rechner braucht man einen Engine + optional einen Harness.