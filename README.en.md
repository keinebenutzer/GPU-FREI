# GPU-FREI — modern AI on weak computers

[Deutsch](README.md) · **English**

A setup-driven project that turns old PCs and laptops (no GPU, or ≤ 2 GB VRAM)
into a local AI workstation: a language model in the browser, web search, and a
chat assistant with its own "soul" — everything local, one double-click to start.

**Target systems:** freshly installed **Linux Mint 22** or **Ubuntu 24.04**
(apt, sudo), internet access. You install GPU drivers yourself — the setup only
detects what is there and never blocks you unnecessarily.

> **Class boundary:** GPU-FREI targets machines with **up to 2 GB VRAM** (and
> CPU-only boxes). From 4 GB VRAM the machine belongs to
> [mini_strata](https://github.com/keinebenutzer/mini_strata) — the setup checks
> this and only points there, installing nothing.

## What gets installed

| Component | Purpose | Port |
|---|---|---|
| **llama.cpp** (built locally) | engine for the language model | 9931 |
| **Bienenelfe-Mini** (GGUF, IQ3_XXS) | the model (~1 GB, fetched on first start) | — |
| **metasearch-rust** (built locally) | web search for the agent | 8888 |
| **agent-web.py** | browser chat assistant with a "soul" (`seelen.md`) | 8090 |
| **agent.py** | the same agent as a terminal UI | — |
| **lighttpd** | proxy: one browser click on port 80 | 80 |
| **desktop button** | `Bienenelfe-STARTER` starts/stops everything | — |

## How the setup works

1. **Hardware check** (`setup/hwcheck.py`): GPUs, VRAM, RAM, CPU cores, AVX2 —
   works even without installed NVIDIA drivers (PCI IDs are always readable).
2. **Routing** (`setup/route.py`): picks the lane — **CPU**, **Vulkan** (strong
   iGPU) or **CUDA** (NVIDIA driver present). Weak iGPUs are deliberately routed
   to CPU (measured: Intel HD 630 Vulkan 8 t/s vs. 15 t/s CPU). Context size by
   RAM (≥ 8 GB → 8192, 4–8 GB → 4096, below that it aborts with a reason).
3. **Packages** via apt (build-essential, cmake, libssl-dev, libclang-dev,
   lighttpd …), rustup + uv for the Rust/Python steps.
4. **Engine build** via the bundled `setup/llama-builder` (asks for the target
   CPU/Vulkan/CUDA, verifies the binary). Compiling is the standard path; a
   prebuilt-binary script is only an emergency fallback.
5. **Search service, agents, proxy, desktop button** — each failing loudly when
   something is missing.

The wizard asks before changing anything; `--yes` accepts the recommendations.
`GPU_FREI_DRYRUN=1 ./setup.sh` prints every planned command without running it.

## Installation

Bare Mint has no git, so the entry point is a one-liner:

```bash
curl -fsSL https://raw.githubusercontent.com/keinebenutzer/GPU-FREI/main/bootstrap.sh | bash -s -- https://github.com/keinebenutzer/GPU-FREI.git
```

With git:

```bash
git clone https://github.com/keinebenutzer/GPU-FREI.git && cd GPU-FREI && ./setup.sh
```

After setup: double-click **Bienenelfe-STARTER** on the desktop, then open
`http://localhost/` in your browser. The agent answers locally; web search is built in.

## Proven

Full field test on a **Dell OptiPlex 5070 Micro** (i5-6500T, 4 cores, 15 GB RAM,
Intel HD 530 with no usable GPU path): complete setup run, engine loads
Bienenelfe-Mini IQ3_XXS, search returns real hits, chat over port 80 answers in
11–13 s (thinking budget 128 tokens), and the stop button leaves no orphan
processes. Repeat runs included (port and module conflicts handled).

Second machine passed: **Fujitsu n720** (i3-3217U without AVX2, 7.6 GB RAM,
driverless Kepler GT 720M) — installed by hand straight from this repository;
slow but functional. Exactly what this class is for.

> Cold-start note: after the first button press the web agent may need up to
> ~1 minute on very weak CPUs; until then port 80 briefly returns 503. The
> engine and search are ready sooner.

## Model choice

The class standard is **IQ3_XXS** (`Aleph-Alpha/Bienenelfe-Mini-GGUF:IQ3_XXS`).
Q4_K_M only makes sense if explicitly chosen. The model is fetched automatically
on first start (llama.cpp `-hf`, quant format) or taken from `~/models`.

## Test it yourself

```bash
bash tests/test_setup.sh        # 80 cases: wizard, routing, ports, aborts
python3 -m pytest tests/        # 55 cases: hwcheck + route
```

## License

MIT (see [LICENSE](LICENSE)). Third-party parts: Bienenelfe-Mini (Aleph-Alpha),
llama.cpp, metasearch-rust, lighttpd — under their respective licenses.
