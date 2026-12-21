#!/usr/bin/env python3
# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""route.py — Routing-Tabelle des GPU_FREI-Setups (Task 2).

Reine Funktion: route(hw) entscheidet aus dem Erkennungs-dict von
hwcheck.detect() (Task 1), welche Spur gebaut wird — ohne jeden I/O-Aufruf
(allein die json-CLI liest stdin):

    python3 setup/route.py --json < hw.json
    python3 setup/hwcheck.py --json | python3 setup/route.py --json

    route(hw) -> {"spur": ..., "destination": ..., "quant": ..., "ctx": ...,
                  "ngl": ..., "hinweise": [...]}

spur:        "cpu" | "vulkan" | "cuda" | "verweis_mini_strata" | "stopp"
destination: llama-builder-INI-Wert "CPU" | "GPU-VULKAN" | "GPU-CUDA" | None

Regeln (Spec 2026-12-20 + Task-2-Brief, Zahlen wörtlich):
- RAM-Untergrenze: ram_gb < 4 -> "stopp" (laut, mit Begründung). Maschinengate
  VOR der VRAM-Klassengrenze: der gesamte Stack (Engine, Suche, Agent) braucht
  RAM, egal wo das Modell läuft (Interpretationsentscheid, im Report belegt).
- Klassengrenze: größte Karte >= 4 GB dedizierter VRAM -> "verweis_mini_strata",
  nichts bauen; 2–4 GB -> bauen + mini_strata-Alternative-Hinweis; unter 2 GB
  Kernklasse ohne Hinweis. Bei UMA-Einträgen zählt nur das BIOS-Carve-out
  (dedicated_gb) — der geteilte Pool ist Systemspeicher und wird über die
  RAM-Regeln gewürdigt (keine Doppelzählung).
- NVIDIA mit Treiber -> CUDA; NVIDIA ohne Treiber -> lauter Treiberverwalter-
  Hinweis, spur NICHT cuda, andere nutzbare Spur sofort anbieten (Blockade-
  Verbot aus dem Review Focus); AMD/Intel-Arc oder starke iGPU -> Vulkan;
  schwache iGPU oder keine GPU -> CPU.
- Quant: immer IQ3_XXS (Q4_K_M nur, wenn der Nutzer es später ausdrücklich
  wählt — hier nicht implementiert, YAGNI).
- ctx: CPU-Pfad nach RAM (>= 8 GB: 8192, 4–8 GB: 4096); GPU-Pfad: 4096.
- ngl: voller Offload (NGL_VOLL_OFFLOAD) nur, wenn verfügbare VRAM >= 1.8 GB
  (IQ3_XXS + KV-Marge), sonst Teil-Offload 20 (im Brief festgeschrieben);
  CPU-Pfad: 0.
"""
from __future__ import annotations

import json
import sys

# ------------------------------------------------------- Festgeschriebene Werte
QUANT = "IQ3_XXS"                # Quant-Regel: immer IQ3_XXS
RAM_STOP_GB = 4.0                # < 4 GB RAM -> lauter Stopp
VERWEIS_AB_GB = 4.0              # >= 4 GB dedizierte VRAM -> Verweis auf mini_strata
BAND_UNTEN_GB = 2.0              # 2–4 GB -> bauen + mini_strata-Alternative-Hinweis
CTX_CPU_GROSS = 8192             # CPU-Pfad, RAM >= 8 GB
CTX_CPU_KLEIN = 4096             # CPU-Pfad, 4–8 GB RAM
CTX_GPU = 4096                   # GPU-Pfad (cuda/vulkan): kleiner Kontext für schwache Hardware
NGL_VOLL_OFFLOAD = 99            # "alle Schichten" — gängige Konvention in llama.cpp-Skripten
NGL_TEIL_OFFLOAD = 20            # Teil-Offload, im Brief festgeschrieben
VOLLOFF_SCHWELLE_GB = 1.8        # IQ3_XXS + KV-Marge passen erst ab dieser freien VRAM

VENDOR_INTEL = 0x8086
VENDOR_AMD = 0x1002
VENDOR_NVIDIA = 0x10DE

# Kleine pci/name-Tabelle für die iGPU-Einordnung (Task-2-Brief).
# Namenssignale führen; unbekannte Geräte gelten als schwach ("nicht eingeordnet").
STARKE_NAME_MUSTER = {
    VENDOR_INTEL: ("arc",),                 # Intel Arc A-Serie
    VENDOR_AMD: ("gfx110", "gfx115"),       # RDNA3 (Radeon-780M-Klasse) und neuer
}
SCHWACHE_INTEL_MUSTER = ("hd graphics", "uhd", "iris")   # 600er-Generation und ähnlich
BEKANNTE_SCHWACHE_INTEL_IDS = {(VENDOR_INTEL, 0x5917)}  # HD Graphics 630 (Kaby Lake)


def starke_igpu(vendor_id: int, device_id: int, name: str) -> bool:
    """Ist diese (integrierte) Grafikkomponente stark genug für einen GPU-Bau?

    Kleiner pci/name-Tabelle nach Task-2-Brief:
    - Intel Arc A-Serie (Namenssignal 'arc') -> stark;
    - AMD gfx110x/gfx115x (Namenssignal im Namen) -> stark;
    - Intel UHD/Iris der 600er-Generation sowie alles Unbekannte -> schwach.

    device_id ist derzeit nur als Reserve für eine spätere pci-ID-Tabelle
    vorgesehen; die Einordnung folgt dem Namen (hwcheck liefert ihn aus
    sysfs/lspci). Unbekannte iGPU = schwach, mit Hinweis 'nicht eingeordnet'.
    """
    n = (name or "").lower()
    for muster in STARKE_NAME_MUSTER.get(vendor_id, ()):
        if muster in n:
            return True
    return False


def _intel_ist_bekannt_schwach(device_id: int, name: str) -> bool:
    """Intel-iGPU bekannt schwach (600er-Generation)? Unterteilt den Hinweis in
    'Vulkan gemessen langsamer' (Referenzmessung vorhanden) vs. 'nicht eingeordnet'."""
    n = (name or "").lower()
    if any(m in n for m in SCHWACHE_INTEL_MUSTER):
        return True
    return (VENDOR_INTEL, device_id) in BEKANNTE_SCHWACHE_INTEL_IDS


def _amd_ist_stark(karte: dict) -> bool:
    """AMD-Eintrag aus der 'amd'-Liste als stark einstufen?

    - Arch gfx110x/gfx115x -> stark (Tabelle aus dem Brief);
    - sonst nur, wenn die Karte wie eine dedizierte Karte wirkt: kein
      UMA-Eintrag und >= 2 GB eigener VRAM;
    - alles andere (iGPU ohne Tabelle, zu kleines Carve-out) -> schwach.
    """
    arch = str(karte.get("arch") or "")
    if arch.startswith(("gfx110", "gfx115")):
        return True
    if not karte.get("uma"):
        return _zahl(karte.get("vram_gb")) >= 2.0
    return False


def _zahl(wert) -> float:
    """Zahlenspalte robust lesen; alles andere (None, String-Müll) -> 0.0."""
    try:
        return float(wert)
    except (TypeError, ValueError):
        return 0.0


def _dedizierte_vram_gb(karte: dict) -> float:
    """Hardware-Klasse einer Karte für die Klassengrenze: dedizierter Speicher.
    UMA-Einträge zählen nur ihr BIOS-Carve-out — der geteilte Pool ist
    Systemspeicher (keine Doppelzählung mit den RAM-Regeln)."""
    if karte.get("uma"):
        return _zahl(karte.get("dedicated_gb"))
    return _zahl(karte.get("vram_gb"))


def _verfuegbar_nvidia(karte: dict) -> float:
    """Für die ngl-Entscheidung: freier VRAM, sonst Gesamt-VRAM (free_gb None)."""
    free = karte.get("free_gb")
    if isinstance(free, (int, float)) and not isinstance(free, bool) and free >= 0.0:
        return float(free)
    return _zahl(karte.get("vram_gb"))


def _verfuegbar_amd(karte: dict) -> float:
    if karte.get("uma"):
        return _zahl(karte.get("dedicated_gb"))
    return _zahl(karte.get("vram_gb"))


def _ngl_fuer(verfuegbar_gb: float) -> int:
    """Voller Offload nur, wenn IQ3_XXS + KV-Marge passt (Brief: 1.8 GB),
    sonst Teil-Offload ngl=20 (im Brief festgeschrieben)."""
    return NGL_VOLL_OFFLOAD if verfuegbar_gb >= VOLLOFF_SCHWELLE_GB else NGL_TEIL_OFFLOAD


def _teil_offload_hinweis(verfuegbar_gb: float) -> str:
    return (f"Verfügbarer VRAM ({verfuegbar_gb:.1f} GB) reicht nicht für vollen Offload von "
            f"{QUANT} + KV-Marge (Schwelle {VOLLOFF_SCHWELLE_GB:.1f} GB): Teil-Offload "
            f"ngl={NGL_TEIL_OFFLOAD} gewählt — im Assistenten anpassbar.")


def _bezeichnung(geraet: dict) -> str:
    """Lesbare Bezeichnung für Hinweise: Name, sonst Vendor-/Device-IDs."""
    name = str(geraet.get("name") or "").strip()
    if name:
        return f"'{name}'"
    return (f"Vendor {int(geraet.get('vendor_id') or 0):04x}, "
            f"Device {int(geraet.get('device_id') or 0):04x}")


def route(hw: dict) -> dict:
    """Routing-Tabelle: Erkennungs-dict (hwcheck.detect()) -> Bau-Plan.

    Rein und deterministisch: liest nichts ein, mutiert die Eingabe nicht.
    """
    nvidia = [g for g in (hw.get("nvidia") or []) if isinstance(g, dict)]
    amd = [g for g in (hw.get("amd") or []) if isinstance(g, dict)]
    drm_andere = [g for g in (hw.get("drm_andere") or []) if isinstance(g, dict)]
    ram_gb = _zahl(hw.get("ram_gb"))
    smi_da = bool(hw.get("nvidia_smi_da"))

    hinweise: list[str] = []

    def hinweis(text: str) -> None:
        if text not in hinweise:
            hinweise.append(text)

    def ergebnis(spur: str, destination: str | None, ctx: int, ngl: int) -> dict:
        return {"spur": spur, "destination": destination, "quant": QUANT,
                "ctx": int(ctx), "ngl": int(ngl), "hinweise": list(hinweise)}

    # 1) RAM-Untergrenze — Maschinengate vor allem anderen.
    if ram_gb < RAM_STOP_GB:
        hinweis(f"Nur {ram_gb:.1f} GB RAM erkannt: Unter {RAM_STOP_GB:.0f} GB RAM ist der "
                f"Betrieb von Engine, Suche und Agent-Stack nicht zuverlässig möglich — "
                f"lauter Stopp mit Begründung, statt schwach zu bauen.")
        return ergebnis("stopp", None, 0, 0)

    # 2) Klassengrenze — ab 4 GB dedizierter VRAM ist mini_strata zuständig.
    karten = nvidia + amd
    max_vram = max((_dedizierte_vram_gb(k) for k in karten), default=0.0)
    if max_vram >= VERWEIS_AB_GB:
        karte = max(karten, key=_dedizierte_vram_gb)
        hinweis(f"Größte Karte: {karte.get('name') or 'unbekannt'} mit "
                f"{_dedizierte_vram_gb(karte):.1f} GB VRAM. Ab {VERWEIS_AB_GB:.0f} GB VRAM "
                f"ist mini_strata das zuständige Projekt — dieses Setup baut nichts; "
                f"stattdessen mini_strata verwenden.")
        return ergebnis("verweis_mini_strata", None, 0, 0)
    if BAND_UNTEN_GB <= max_vram < VERWEIS_AB_GB:
        hinweis(f"Diese Maschine liegt in der {BAND_UNTEN_GB:.0f}-{VERWEIS_AB_GB:.0f} GB "
                f"VRAM-Klasse (größte Karte: {max_vram:.1f} GB): GPU_FREI baut und richtet "
                f"ein — die Alternative für diese Klasse ist mini_strata (mehr VRAM erlaubt "
                f"größere Modelle).")

    # 3) NVIDIA mit Treiber -> CUDA-Spur (Vorrang vor Vulkan).
    if nvidia and smi_da:
        karte = max(nvidia, key=_verfuegbar_nvidia)
        verfuegbar = _verfuegbar_nvidia(karte)
        ngl = _ngl_fuer(verfuegbar)
        if ngl != NGL_VOLL_OFFLOAD:
            hinweis(_teil_offload_hinweis(verfuegbar))
        return ergebnis("cuda", "GPU-CUDA", CTX_GPU, ngl)

    # 4) NVIDIA ohne Treiber: lauter Hinweis, aber kein Blockieren — die Spur
    #    der anderen nutzbaren Karte wird sofort angeboten.
    nvidia_drm = any(g.get("vendor_id") == VENDOR_NVIDIA for g in drm_andere)
    if nvidia or nvidia_drm:
        hinweis("NVIDIA-Karte erkannt, aber ohne Treiber (nvidia-smi nicht ansprechbar): "
                "Den Treiber über den Treiberverwalter der Distribution installieren — das "
                "Setup installiert keine Treiber selbst. Nach der Treiberinstallation ist "
                "die CUDA-Spur möglich; bis dahin wird eine andere nutzbare Spur angeboten "
                "(kein Blockieren).")

    # 5) Vulkan: starke AMD-Karte (Tabelle oder dedizierte Karte) oder Intel Arc.
    amd_stark = [g for g in amd if _amd_ist_stark(g)]
    intel_stark = [g for g in drm_andere
                   if g.get("vendor_id") == VENDOR_INTEL
                   and starke_igpu(VENDOR_INTEL, g.get("device_id") or 0,
                                   g.get("name") or "")]
    if amd_stark:
        karte = max(amd_stark, key=_verfuegbar_amd)
        verfuegbar = _verfuegbar_amd(karte)
        ngl = _ngl_fuer(verfuegbar)
        if ngl != NGL_VOLL_OFFLOAD:
            hinweis(_teil_offload_hinweis(verfuegbar))
        return ergebnis("vulkan", "GPU-VULKAN", CTX_GPU, ngl)
    if intel_stark:
        # Im drm-Scan gibt es keine VRAM-Angabe: konservativer Teil-Offload, laut Hinweis.
        hinweis("VRAM dieser iGPU ist im drm-Scan nicht erfasst: konservativer Teil-Offload "
                f"(ngl={NGL_TEIL_OFFLOAD}) gewählt — im Assistenten anpassbar, wenn die "
                "Karte mehr Speicher hat.")
        return ergebnis("vulkan", "GPU-VULKAN", CTX_GPU, NGL_TEIL_OFFLOAD)

    # 6) CPU-Spur: schwache/unerkannte iGPUs laut einordnen, ctx nach RAM.
    ctx = CTX_CPU_GROSS if ram_gb >= 8.0 else CTX_CPU_KLEIN
    for g in drm_andere:
        vendor = g.get("vendor_id")
        if vendor == VENDOR_NVIDIA:
            continue    # über den Treiberhinweis (Schritt 4) schon abgedeckt
        if vendor == VENDOR_INTEL and _intel_ist_bekannt_schwach(g.get("device_id") or 0,
                                                                 g.get("name") or ""):
            hinweis("Schwache iGPU erkannt — Vulkan gemessen langsamer als CPU "
                    "(Referenzmessung: Intel HD Graphics 630 mit ~8 t/s gegen ~15 t/s CPU). "
                    "CPU-Spur ist die schnellere und ressourcenschonendere Wahl.")
        else:
            hinweis(f"Grafikkomponente {_bezeichnung(g)} nicht eingeordnet — als schwach "
                    f"eingestuft, CPU-Spur.")
    for g in amd:
        if not _amd_ist_stark(g):
            hinweis(f"AMD-Grafikeinheit {g.get('name') or g.get('arch') or 'unbekannt'} "
                    f"nicht eingeordnet — als schwach eingestuft, CPU-Spur.")
    if not nvidia and not amd and not drm_andere:
        hinweis("Keine GPU erkannt — CPU-Bau (Referenzweg).")
    return ergebnis("cpu", "CPU", ctx, 0)


def main(argv: list[str] | None = None) -> int:
    """CLI: --json liest das Erkennungs-dict von stdin und gibt den Plan als
    JSON aus; ohne --json kommt eine deutsche Übersicht. Fehler sind laut
    (Exit 2), es gibt keine stillen Defaults."""
    args = list(sys.argv[1:] if argv is None else argv)
    json_modus = "--json" in args
    unbekannt = [a for a in args if a != "--json"]
    if unbekannt:
        print(f"Unbekannte Argumente: {' '.join(unbekannt)} — erlaubt ist nur: --json",
              file=sys.stderr)
        return 2
    if getattr(sys.stdin, "isatty", lambda: False)():
        print("Kein Erkennungs-dict auf stdin: zuerst 'python3 setup/hwcheck.py --json' "
              "ausführen und weiterleiten.", file=sys.stderr)
        return 2
    text = sys.stdin.read().strip()
    if not text:
        print("Leere Eingabe: Erkennungs-dict (JSON) per stdin erwartet.", file=sys.stderr)
        return 2
    try:
        hw = json.loads(text)
    except json.JSONDecodeError as exc:
        print(f"Eingabe ist kein gültiges JSON: {exc}", file=sys.stderr)
        return 2
    if not isinstance(hw, dict):
        print("Eingabe ist kein JSON-Objekt — ein Erkennungs-dict "
              "(hwcheck.detect()) wurde erwartet.", file=sys.stderr)
        return 2
    ergebnis = route(hw)
    if json_modus:
        print(json.dumps(ergebnis, ensure_ascii=False, indent=2))
    else:
        print("GPU_FREI — Routing-Vorschlag")
        print(f"Spur: {ergebnis['spur']}")
        print(f"Ziel: {ergebnis['destination'] or '— (nichts bauen)'}")
        print(f"Modell: {ergebnis['quant']}   ctx: {ergebnis['ctx']}   ngl: {ergebnis['ngl']}")
        for h in ergebnis["hinweise"]:
            print(f"Hinweis: {h}")
    return 0


if __name__ == "__main__":
    sys.exit(main())