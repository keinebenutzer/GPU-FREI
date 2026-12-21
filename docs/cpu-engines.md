# andere CPU-only-LLM-Engines auf GitHub (Stand 12/2026)

Recherchebefund — **als Behauptungen, ungeprüft** (vor Commitment live testen).
Diese Engines behaupten deutlich höhere CPU-Durchsatz als llama.cpp:

- **openset-llm** (`github.com/opensetlabs/openset-llm`): 27B (PrismML Bonsai-2-27B, 5.95 GB)
  bei **17–20 t/s** auf CPU-only mit 8 Cores / 8 GB RAM, „~4× schnellster getesteter Engine".
  AVX-512 fast path, sonst 256-bit-Kernels. OpenAI-kompatibel.
- **janas** (`github.com/prabanta-dev/janas`): **37 t/s** Qwen3-Next-80B (48 GB) auf 32-GB-Laptop,
  24 ohne Drafts vs 2.8 für llama.cpp; reading 62 vs 16 t/s. Pure C, CPU or GPU.
- **qwen3.8-flash-next-in-c** (`github.com/shyringo/qwen3.8-flash-next-in-c`): ~10 t/s exact batch
  auf Single-Laptop-CPU,自动 8-GB-RAM-Pfad. Native C, kein GPU/Python. Native OpenAI-kompatible
  API mit function tools.
- **bitnet.c** (`github.com/artalis-io/bitnet.c`): minimal, zero-dependency, pure C11, CPU-first
  NEON/AVX2, 20+ GGUF quant formats.
- **project-zero** (`github.com/shifulegend/project-zero`): CPU-optimierter LLM-Engine (C).
- **ds4-8gb-cpu** (`github.com/baker27727/ds4-8gb-cpu`): DeepSeek V4 Flash CPU/NVMe research fork,
  78.62 GiB GGUF validiert auf 7.7 GiB RAM, CPU-only, demand paging.
- **kimi-k3-in-c** (`github.com/FareedKhan-dev/kimi-k3-in-c`): 2.78T Kimi K3 auf Single-CPU in
  8.24 GB RAM, portable C99, kein BLAS/framework/GPU.
- **Raul-Novo/cpu-llm-inference**: kleiner Transformer-Engine in C, GGUF→RAM, kein GPU/VRAM.
- **dlroqa/Lightweight** / **fernandojcardenas/llm-inference-cpp**: CPU-only-Engines mit
  OpenAI-kompatibler API + GGUF-Management.

## Einordnung
- Die **Speed kommt vom Engine**, nicht vom Harness. Für schnellere CPU-Inferenz auf dem alten
  Rechner ist der Hebel ein dieser Engines bzw. ein kleineres Modell — nicht PicoClaw.
- Viele sind Research-Forks / Ein-Modell-Engines, Reifegrad varyiert. **Vor Commitment testen**
  (Build + Messung gegen ein eigenes GGUF), nicht den Claims glauben.
- Kandidaten-Check für den Test-Laptop (7,6 GB RAM): openset-llm (8-GB-Pfad) wäre der naheliegendste Test.