# GPU-FREI — die moderne KI-Welt auf schwachen Rechnern

**Deutsch** · [English](README.en.md)

Ein setup-getriebenes Projekt, das alte PCs und Laptops (ohne GPU oder mit ≤ 2 GB VRAM)
in einen lokalen KI-Arbeitsplatz verwandelt: Sprachmodell im Browser, Websuche,
Chat-Assistent mit eigener „Seele“ — alles lokal, ein Doppelklick zum Starten.

**Anforderungsprofil:** frisch installiertes **Linux Mint 22** oder **Ubuntu 24.04**
(apt, sudo), Internetzugang. GPU-Treiber installierst du selbst — das Setup erkennt
nur, was da ist, und blockiert nie unnötig.

> **Klassengrenze:** GPU-FREI ist für Rechner **bis 2 GB VRAM** (und CPU-only).
> Ab 4 GB VRAM gehört die Maschine zu [mini_strata](https://github.com/keinebenutzer/mini_strata) —
> das Setup prüft das und verweist dann nur, ohne etwas zu installieren.

## Was installiert wird

| Komponente | Zweck | Port |
|---|---|---|
| **llama.cpp** (lokal gebaut) | Engine für das Sprachmodell | 9931 |
| **Bienenelfe-Mini** (GGUF, IQ3_XXS) | das Modell (~1 GB, beim ersten Start geladen) | — |
| **metasearch-rust** (lokal gebaut) | Websuche für den Agenten | 8888 |
| **agent-web.py** | Chat-Assistent im Browser, mit „Seele“ (`seelen.md`) | 8090 |
| **agent.py** | derselbe Agent als Terminal-UI | — |
| **lighttpd** | Proxy: ein Klick im Browser auf Port 80 | 80 |
| **Desktop-Knopf** | `Bienenelfe-STARTER` startet/stoppt alles per Doppelklick | — |

## So funktioniert das Setup

1. **Hardware-Prüfung** (`setup/hwcheck.py`): Grafikkarten, VRAM, RAM, CPU-Kerne, AVX2 —
   auch ohne installierte NVIDIA-Treiber (PCI-IDs lesen immer).
2. **Routing** (`setup/route.py`): entscheidet die Spur — **CPU**, **Vulkan** (starke iGPU)
   oder **CUDA** (NVIDIA-Treiber vorhanden). Schwache iGPUs werden bewusst auf CPU geroutet
   (gemessen: Intel HD 630 Vulkan 8 t/s vs. 15 t/s CPU). Kontextgröße nach RAM
   (≥ 8 GB → 8192, 4–8 GB → 4096, darunter Abbruch mit Grund).
3. **Pakete** via apt (build-essential, cmake, libssl-dev, libclang-dev, lighttpd …),
   rustup + uv für die Rust-/Python-Schritte.
4. **Engine-Bau** über den mitgelieferten `setup/llama-builder` (fragt das Ziel CPU/Vulkan/CUDA ab,
   verifiziert das Binary). Kompilieren ist der Standardweg; ein Fertigbinary-Skript ist nur Notlösung.
5. **Suchdienst, Agenten, Proxy, Desktop-Knopf** — jeweils mit lauten Fehlern, wenn etwas fehlt.

Der Wizard stellt Fragen, bevor er etwas ändert; `--yes` übernimmt die Empfehlungen.
`GPU_FREI_DRYRUN=1 ./setup.sh` zeigt alle geplanten Befehle, ohne sie auszuführen.

## Installation

Auf nacktem Mint fehlt git — der Einstieg ist deshalb ein Einzeiler:

```bash
curl -fsSL https://raw.githubusercontent.com/keinebenutzer/GPU-FREI/main/bootstrap.sh | bash -s -- https://github.com/keinebenutzer/GPU-FREI.git
```

Mit git:

```bash
git clone https://github.com/keinebenutzer/GPU-FREI.git && cd GPU-FREI && ./setup.sh
```

Nach dem Setup: Doppelklick auf **Bienenelfe-STARTER** auf dem Desktop, dann im Browser
`http://localhost/` öffnen. Der Agent antwortet lokal; Websuche ist eingebaut.

## Bewiesen

Vollständiger Feldtest auf einem **Dell OptiPlex 5070 Micro** (i5-6500T, 4 Kerne,
15 GB RAM, Intel HD 530 ohne nutzbaren GPU-Pfad): Setup-Durchlauf, Engine lädt
Bienenelfe-Mini IQ3_XXS, Suche liefert echte Treffer, Chat über Port 80 beantwortet
Aufgaben korrekt, der Stop-Knopf hinterlässt keine Prozess-Waisen.
Wiederholungsläufe inklusive (Port- und Modul-Konflikte behandelt).

## Modellwahl

Klassenstandard ist **IQ3_XXS** (`Aleph-Alpha/Bienenelfe-Mini-GGUF:IQ3_XXS`).
Q4_K_M ist nur auf ausdrückliche Wahl sinnvoll. Das Modell wird beim ersten Start
automatisch geladen (llama.cpp `-hf`, Quant-Format) oder aus `~/models` übernommen.

## Selbst testen

```bash
bash tests/test_setup.sh        # 80 Fälle: Wizard, Routing, Ports, Abbrüche
python3 -m pytest tests/        # 55 Fälle: hwcheck + route
```

## Lizenz

noch offen (wird nachgereicht). Fremde Bestandteile: Bienenelfe-Mini (Aleph-Alpha),
llama.cpp, metasearch-rust, lighttpd — jeweils deren Lizenzen.
