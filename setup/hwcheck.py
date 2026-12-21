#!/usr/bin/env python3
# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""hwcheck.py — Hardware-Erkennung fuer das GPU_FREI-Setup (Task 1).

Liest CPU, RAM und Grafikkarten (NVIDIA ueber nvidia-smi, AMD ueber die
KFD-Topologie mit drm-Fallback, alle übrigen PCI-Geräte ueber den drm-Scan)
und liefert ein Dictionary, das Task 2 (Routing) konsumiert:

    detect() -> {"nvidia": [...], "amd": [...], "drm_andere": [...],
                 "ram_gb": float, "cpu": {"cores", "model", "avx2"},
                 "nvidia_smi_da": bool}

CLI:  python3 setup/hwcheck.py --json   druckt das dict als JSON.

Ausschliesslich Python-Stdlib, keine Abhaengigkeiten, kein GPU-Zugriff ausser
nvidia-smi (das nur lesend abfragen, falls vorhanden).

Uebernommen aus Strata terminal/setup.py:
    out(), ram_gb() (Linux-Zweig), is_arm64(), gpus(), effective_vram_gb(),
    amd_gpus() (KFD-Topologie), amd_pci_devices() -> drm_all(),
    amd_apply_uma()/UMA_OS_LEFT_GB/AMD_IGPU_PCI/AMD_NAMES.
    Der drm-Scan wurde zu drm_all(sysfs) erweitert: er listet ALLE
    Vendor-IDs (0x10de, 0x1002, 0x8086, ...) statt nur AMD.
"""
from __future__ import annotations

import json
import os
import platform
import re
import subprocess
import sys
from pathlib import Path

# --------------------------------------------------------------- Grundbausteine


def out(cmd):
    """# übernommen aus Strata terminal/setup.py (out) — Kommando ausführen,
    stdout als Text; bei Fehlern (nicht vorhanden, Timeout) leerer String."""
    try:
        return subprocess.run(cmd, capture_output=True, text=True, errors="replace",
                              timeout=60).stdout or ""
    except (OSError, subprocess.TimeoutExpired):
        return ""


def is_arm64() -> bool:
    """# übernommen aus Strata terminal/setup.py (is_arm64) — ein ARM64-Prozessor
    (z. B. DGX Spark / GB10): kein AVX, nvidia-smi nennt memory.total oft [N/A]."""
    return platform.machine().lower() in ("aarch64", "arm64")


def _cgroup_memory_limit() -> int | None:
    """Das kleinste Speicherlimit (Bytes) dieses Prozesses aus cgroup v2
    (memory.max) oder v1 (memory.limit_in_bytes), None wenn keines gesetzt ist
    oder nicht lesbar.  Sinngemäß übernommen aus Strata terminal/setup.py
    (ram_gb / _cgroup_memory_limit), hier als reiner Stdlib-Leser."""
    best = None
    for path in ("/sys/fs/cgroup/memory.max", "/sys/fs/cgroup/memory/memory.limit_in_bytes"):
        try:
            text = Path(path).read_text().strip()
        except OSError:
            continue
        if text in ("max", ""):
            continue
        try:
            value = int(text)
        except ValueError:
            continue
        if value <= 0 or value >= 2 ** 62:      # "unbegrenzt"-Sentinel (z. B. v1: 9223372036854771712)
            continue
        if best is None or value < best:
            best = value
    return best


def ram_gb() -> float:
    """# übernommen aus Strata terminal/setup.py (ram_gb, Linux-Zweig) —
    Gesamtarbeitsspeicher in GiB aus /proc/meminfo; in einer Container-Umgebung
    gilt das cgroup-Limit, wenn es kleiner ist.  0.0 wenn nicht lesbar."""
    total = 0.0
    try:
        with open("/proc/meminfo") as stream:
            for line in stream:
                if line.startswith("MemTotal"):
                    total = int(line.split()[1]) * 1024 / 2 ** 30
                    break
    except (OSError, ValueError):
        pass
    if total <= 0.0:
        return 0.0
    limit = _cgroup_memory_limit()
    if limit is not None and limit / 2 ** 30 < total:
        return limit / 2 ** 30
    return total


# --------------------------------------------------------------- NVIDIA


UMA_OS_LEFT_GB = 6    # # übernommen aus Strata terminal/setup.py — Anteil des
                      # vereinheitlichten Speichers, den das Betriebssystem behält


def gpus():
    """# übernommen aus Strata terminal/setup.py (gpus) — alle NVIDIA-GPUs in der
    Nummerierung von nvidia-smi (PCI-Bus-Reihenfolge).  Fragt memory.free neben
    memory.total ab; auf arm64 wird memory.total [N/A] als unified memory
    (RAM minus OS-Reserve, dedicated_gb 0) gewertet."""
    s = out(["nvidia-smi", "--query-gpu=index,name,memory.total,compute_cap,driver_version,memory.free",
             "--format=csv,noheader,nounits"])
    found = []
    for line in s.strip().splitlines():
        try:
            parts = [x.strip() for x in line.split(",")]
            if len(parts) < 5:
                continue
            idx, name, mem, cc, drv = parts[:5]
            free_gb_val = None
            if len(parts) >= 6:
                try:
                    free_gb_val = float(parts[5]) / 1024.0
                except ValueError:
                    free_gb_val = None
            try:
                mem_gb = float(mem) / 1024.0        # nvidia-smi nounits: MiB
            except ValueError:
                if not is_arm64():
                    raise                           # wie in Strata auf x86: Karte ohne Angabe wird nicht gelistet
                # ARM64 (z. B. DGX Spark / GB10): ein Speicher für CPU und GPU,
                # nvidia-smi nennt memory.total als [N/A].  Gezaehlt wie das
                # Strix-Halo-Vorbild: die GPU darf den RAM ohne OS-Anteil nutzen,
                # aber nichts davon ist zusaetzlicher Platz neben dem RAM
                # (dedicated_gb 0), damit die Low-RAM-Regeln ihn nicht doppelt zaehlen.
                shared = max(0.0, ram_gb() - UMA_OS_LEFT_GB)
                entry = {"index": int(idx), "name": name, "vram_gb": shared, "arch": cc.replace(".", ""),
                         "driver": drv, "uma": True, "dedicated_gb": 0.0, "shared_gb": shared,
                         "free_gb": free_gb_val}
                found.append(entry)
                continue
            entry = {"index": int(idx), "name": name, "vram_gb": mem_gb, "arch": cc.replace(".", ""),
                     "driver": drv, "free_gb": free_gb_val}
            found.append(entry)
        except ValueError:
            continue
    return found


def effective_vram_gb(g) -> float:
    """# übernommen aus Strata terminal/setup.py (effective_vram_gb) — nutzbare
    VRAM einer Karte: wenn nvidia-smi free_gb meldet, min(vram_gb, free_gb),
    damit von Desktop/Browser/anderem Prozess belegte Karten keine zu groben
    Stufen waehlen; sonst vram_gb."""
    if not isinstance(g, dict):
        return 0.0
    total = float(g.get("vram_gb") or 0.0)
    free = g.get("free_gb")
    if isinstance(free, (int, float)) and not isinstance(free, bool) and free >= 0.0 and not g.get("uma"):
        return min(total, float(free))
    return total


# --------------------------------------------------------------- AMD


# übernommen aus Strata terminal/setup.py (AMD_IGPU_PCI): PCI-Geraete-IDs der
# AMD-iGPUs mit ihrer gfx-Architektur.
AMD_IGPU_PCI = {0x1586: "gfx1151",                                    # Strix Halo
                0x150E: "gfx1150",                                    # Strix Point: Radeon 880M / 890M
                0x1114: "gfx1152", 0x1902: "gfx1152",                 # Krackan Point: Radeon 840M / 860M
                0x15BF: "gfx1103", 0x15C8: "gfx1103", 0x164F: "gfx1103",   # Phoenix: Radeon 740M / 760M / 780M
                0x1900: "gfx1103", 0x1901: "gfx1103"}                 # Hawk Point

# übernommen aus Strata terminal/setup.py (AMD_NAMES): Namen, wenn sysfs keinen
# product_name hat.
AMD_NAMES = {"gfx1100": "AMD Radeon RX 7900 series (gfx1100)",
             "gfx1101": "AMD Radeon RX 7800 XT / 7700 XT (gfx1101)",
             "gfx1102": "AMD Radeon RX 7600 / 7600 XT (gfx1102)",
             "gfx1200": "AMD Radeon RX 9060 series (gfx1200)",
             "gfx1201": "AMD Radeon RX 9070 series / AI PRO R9700 (gfx1201)",
             "gfx1030": "AMD Radeon RX 6800 / 6900 series (gfx1030)",
             "gfx1031": "AMD Radeon RX 6700 XT series (gfx1031)",
             "gfx1032": "AMD Radeon RX 6600 / 6600 XT / 6650 XT (gfx1032)",
             "gfx1151": "AMD Radeon 8060S / 8050S / 8040S (Ryzen AI Max, Strix Halo, gfx1151)",
             "gfx1150": "AMD Radeon 890M / 880M (Ryzen AI 300, Strix Point, gfx1150)",
             "gfx1152": "AMD Radeon 860M / 840M (Ryzen AI 300, Krackan Point, gfx1152)",
             "gfx1103": "AMD Radeon 780M / 760M / 740M (Ryzen 7040 / 8040, Phoenix / Hawk Point, gfx1103)",
             "gfx906": "AMD Instinct MI50 / MI60 / Radeon VII (gfx906)"}

STRIX_HALO_ARCH = "gfx1151"
STRIX_HALO_BY_SIMDS = {80: "8060S", 64: "8050S", 32: "8040S"}   # KFD simd_count (2 pro CU): 40 / 32 / 16 CUs


def gfx_arch_is(arch, name) -> bool:
    """# übernommen aus Strata terminal/setup.py (gfx_arch_is): arch ist genau
    'name' (oder 'name:...'), nie nur ein Praefix."""
    arch = str(arch or "")
    return arch == name or arch.startswith(name + ":")


# Opt-in-Schalter fuer die ueblichen AMD-iGPUs (sinngemaess Strata
# GFX1150_OPT_IN / GFX1103_OPT_IN, hier mit GPUFREI_ Praefix; Standard an).
GFX1150_OPT_IN = os.environ.get("GPUFREI_GFX1150", "1") != "0"
GFX1103_OPT_IN = os.environ.get("GPUFREI_GFX1103", "1") != "0"


def is_uma_apu(g) -> bool:
    """# sinngemaess aus Strata terminal/setup.py (is_uma_apu): eine AMD-APU mit
    vereinheitlichtem Speicher, deren 'VRAM' ein BIOS-Carve-out plus geteilter
    Systemspeicher ist: Strix Halo (gfx1151) immer; gfx1150 / gfx1103 per
    Opt-in-Schalter.  Alles andere ist eine diskrete Karte."""
    arch = g.get("arch") if isinstance(g, dict) else None
    return (gfx_arch_is(arch, STRIX_HALO_ARCH)
            or (GFX1150_OPT_IN and gfx_arch_is(arch, "gfx1150"))
            or (GFX1103_OPT_IN and gfx_arch_is(arch, "gfx1103")))


def amd_apply_uma(g: dict, gtt_gb: float = 0.0, ram: float | None = None) -> dict:
    """# sinngemaess aus Strata terminal/setup.py (amd_apply_uma): Strix Halo ist
    eine APU mit vereinheitlichtem Speicher.  'dedicated_gb' ist das BIOS-Carve-out
    (der einzige Teil, der zusaetzlich zum RAM zaehlt); der geteilte Teil IST der
    RAM, in dem die Modell-Experten liegen.  vram_gb = Carve-out + geteilter Pool
    abzueglich OS-Anteil."""
    if g.get("uma") or not is_uma_apu(g):
        return g
    ram = ram_gb() if ram is None else ram
    carve = max(0.0, float(g.get("vram_gb") or 0.0))
    shared = gtt_gb if gtt_gb > 0 else ram / 2
    shared = max(0.0, min(shared, ram - UMA_OS_LEFT_GB))
    g.update({"uma": True, "dedicated_gb": carve, "shared_gb": shared, "vram_gb": carve + shared})
    return g


def amd_gpus(sysfs: str = "/sys"):
    """# übernommen aus Strata terminal/setup.py (amd_gpus) — AMD-GPUs aus der
    KFD-Topologie des Kernels (amdgpu-Treiber, kein ROCm noetig), nummeriert wie
    HIP: nur die GPU-Knoten, CPU-Knoten uebersprungen.  sysfs: der zu lesende
    Baum (Tests mocken einen temporären).  Integrierte GPUs werden ebenfalls
    gelistet.  Eintraege: index, name, vram_gb, gtt_gb, arch; bei UMA-APUs zusaetz-
    lich uma, dedicated_gb, shared_gb (amd_apply_uma)."""
    base = Path(sysfs) / "class/kfd/kfd/topology/nodes"
    found = []
    if not base.is_dir():
        return found
    for node in sorted((p for p in base.iterdir() if p.name.isdigit()), key=lambda p: int(p.name)):
        try:
            props = {}
            for line in (node / "properties").read_text().splitlines():
                k, _, v = line.partition(" ")
                props[k] = v.strip()
            ver = int(props.get("gfx_target_version") or 0)
            if ver == 0 or int(props.get("simd_count") or 0) == 0:
                continue
        except (OSError, ValueError):
            continue
        arch = f"gfx{ver // 10000}{(ver // 100) % 100:x}{ver % 100:x}"
        dev = Path(sysfs) / f"class/drm/renderD{props.get('drm_render_minor', '')}/device"
        try:
            vram = int((dev / "mem_info_vram_total").read_text()) / 2 ** 30
        except (OSError, ValueError):
            vram = 0.0
        try:
            name = (dev / "product_name").read_text().strip() or f"AMD Radeon ({arch})"
        except OSError:
            name = f"AMD Radeon ({arch})"
        if name == f"AMD Radeon ({arch})" and arch in AMD_NAMES:
            name = AMD_NAMES[arch]
            if gfx_arch_is(arch, STRIX_HALO_ARCH) and int(props.get("simd_count") or 0) in STRIX_HALO_BY_SIMDS:
                name = (f"AMD Radeon {STRIX_HALO_BY_SIMDS[int(props['simd_count'])]} "
                        "(Ryzen AI Max, Strix Halo, gfx1151)")   # die CU-Zahl unterscheidet 8060S / 8050S / 8040S
        try:
            gtt = int((dev / "mem_info_gtt_total").read_text()) / 2 ** 30
        except (OSError, ValueError):
            gtt = 0.0
        g = {"index": len(found), "name": name, "vram_gb": vram, "gtt_gb": gtt, "arch": arch}
        found.append(amd_apply_uma(g, gtt))            # Strix Halo / iGPUs: unified memory (Carve-out + geteilter Pool)
    return found


# --------------------------------------------------------------- drm-Scan (alle Hersteller)


# Kleine PCI-ID-Tabelle fuer die haeufigsten Grafikkarten (Name, wenn sysfs/lspci
# nichts liefert).  Ausbaufahig; der lspci-Fallback faengt den Rest.
PCI_NAMES = {
    (0x8086, 0x5917): "Intel HD Graphics 630 (Kaby Lake)",
    (0x8086, 0x46D3): "Intel UHD Graphics (Alder Lake)",
    (0x8086, 0x9BC4): "Intel UHD Graphics (Ice Lake)",
    (0x8086, 0xA780): "Intel Graphics (Meteor Lake)",
    (0x10DE, 0x2484): "NVIDIA GeForce RTX 3050 Laptop (GA107)",
    (0x10DE, 0x25A0): "NVIDIA GeForce RTX 4060 Laptop (AD107)",
    (0x15AD, 0x0405): "VMware SVGA II",
    (0x1AF4, 0x1050): "Virtio-GPU",
}


def _pci_name(vendor: int, device: int) -> str:
    """Name eines PCI-Geräts: erst die kleine Tabelle, dann lspci als Fallback,
    sonst leerer String.  Erweitert den Strata-drm-Scan (amd_pci_devices), der
    nur AMD-Karten kannte."""
    name = PCI_NAMES.get((vendor, device), "")
    if name:
        return name
    text = out(["lspci", "-nn", "-d", f"{vendor:04x}:{device:04x}"])
    for line in text.splitlines():
        # lspci -nn: "00:02.0 VGA compatible controller [0300]: Hersteller Muster [8086:5917]"
        m = re.match(r"^[0-9a-fA-F:.]+\s+.*?\]:\s*(.+?)\s*\[[0-9a-fA-F]{4}:[0-9a-fA-F]{4}\]\s*$", line)
        if m:
            return m.group(1).strip()
    return ""


def drm_all(sysfs: str = "/sys") -> list[dict]:
    """# uebernommen und erweitert aus Strata terminal/setup.py (amd_pci_devices,
    Zeile ~5538): liest /sys/class/drm/card*/device.  Strata listete nur AMD
    (Vendor 0x1002); hier werden ALLE Vendor-IDs gelistet (0x10de, 0x1002,
    0x8086, ...), mit Namen aus der PCI-Namen-Tabelle plus lspci-Fallback.
    Eintraege: vendor_id, device_id, name, arch, vram_gb, gtt_gb."""
    found = []
    base = Path(sysfs) / "class/drm"
    if not base.is_dir():
        return found
    for card in sorted(base.glob("card[0-9]*")):
        if not card.name[4:].isdigit():
            continue
        try:
            dev = card / "device"
            vendor = int((dev / "vendor").read_text().strip(), 16)
            device_id = int((dev / "device").read_text().strip(), 16)
        except (OSError, ValueError):
            continue
        row = {"vendor_id": vendor, "device_id": device_id, "name": _pci_name(vendor, device_id),
               "arch": AMD_IGPU_PCI.get(device_id, "") if vendor == 0x1002 else "",
               "vram_gb": 0.0, "gtt_gb": 0.0}
        for key, f in (("vram_gb", "mem_info_vram_total"), ("gtt_gb", "mem_info_gtt_total")):
            try:
                row[key] = int((dev / f).read_text()) / 2 ** 30
            except (OSError, ValueError):
                pass
        found.append(row)
    return found


def amd_from_drm(sysfs: str = "/sys") -> list[dict]:
    """Fallback, wenn die KFD-Topologie leer bleibt (Kernel ohne /dev/kfd): die
    AMD-Karten (Vendor 0x1002) aus dem drm-Scan, in derselben Eintragsform wie
    amd_gpus().  Sinngemaess aus Strata amd_pci_devices (das die Karten nur
    benannte, ohne HIP-Nummerierung)."""
    found = []
    for row in drm_all(sysfs):
        if row["vendor_id"] != 0x1002:
            continue
        found.append({"index": len(found), "name": row["name"], "vram_gb": row["vram_gb"],
                      "gtt_gb": row["gtt_gb"], "arch": row["arch"]})
    return [amd_apply_uma(g, g["gtt_gb"]) for g in found]


# --------------------------------------------------------------- CPU


def cpu_info() -> dict:
    """CPU aus /proc/cpuinfo: Modellname, PHYSIKALISCHE Kernzahl (Feld 'cpu
    cores', nicht 'siblings' — das zaehlt Hyper-Threading mit) und das avx2-Flag
    (Vereinigung ueber alle Kerne).  Ohne /proc/cpuinfo: {"cores": 0, "model": "",
    "avx2": False}."""
    cores = 0
    model = ""
    avx2 = False
    try:
        with open("/proc/cpuinfo") as stream:
            text = stream.read()
    except OSError:
        return {"cores": cores, "model": model, "avx2": avx2}
    for line in text.splitlines():
        if not model and line.startswith("model name"):
            model = line.split(":", 1)[1].strip()
        elif line.startswith("cpu cores"):
            try:
                cores = max(cores, int(line.split(":", 1)[1].strip()))
            except ValueError:
                pass
        elif line.startswith("flags") and "avx2" in line.split(":", 1)[1].split():
            avx2 = True
    return {"cores": cores, "model": model, "avx2": avx2}


# --------------------------------------------------------------- Gesamterkennung


def detect(sysfs: str = "/sys") -> dict:
    """Das Erkennungsergebnis fuer Task 2 (Routing).  Schluessel: nvidia, amd,
    drm_andere, ram_gb, cpu, nvidia_smi_da.  drm_andere enthaelt alle drm-Geräte
    mit Vendor-ID außer 0x1002 (AMD geht in 'amd')."""
    nvidia = gpus()
    amd = amd_gpus(sysfs)
    if not amd:
        amd = amd_from_drm(sysfs)                  # Kernel ohne KFD: drm-Fallback
    drm_andere = [{"vendor_id": r["vendor_id"], "device_id": r["device_id"], "name": r["name"]}
                  for r in drm_all(sysfs) if r["vendor_id"] != 0x1002]
    # nvidia-smi ueberhaupt ansprechbar (Treiber installiert)?
    smi_da = bool(out(["nvidia-smi", "--query-gpu=driver_version", "--format=csv,noheader"]).strip())
    return {"nvidia": nvidia, "amd": amd, "drm_andere": drm_andere, "ram_gb": ram_gb(),
            "cpu": cpu_info(), "nvidia_smi_da": smi_da}


def main(argv: list[str] | None = None) -> int:
    """CLI: --json druckt das detect()-dict als JSON, sonst eine deutsche
    Uebersicht fuer den Menschen."""
    args = list(sys.argv[1:] if argv is None else argv)
    result = detect()
    if "--json" in args:
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0
    print("GPU_FREI — Hardware-Erkennung")
    print(f"RAM: {result['ram_gb']:.1f} GiB")
    c = result["cpu"]
    print(f"CPU: {c['model'] or 'unbekannt'} — {c['cores']} Kerne, AVX2: {'ja' if c['avx2'] else 'nein'}")
    if result["nvidia"]:
        for g in result["nvidia"]:
            free = f", frei {g['free_gb']:.1f} GiB" if g.get("free_gb") is not None else ""
            print(f"NVIDIA {g['index']}: {g['name']} — {g['vram_gb']:.1f} GiB VRAM{free} (Arch {g['arch']}, Treiber {g['driver']})")
    else:
        print("NVIDIA: keine Karte (nvidia-smi: " + ("vorhanden" if result["nvidia_smi_da"] else "nicht installiert") + ")")
    for g in result["amd"]:
        extra = " (unified memory)" if g.get("uma") else ""
        print(f"AMD {g['index']}: {g['name']} — {g['vram_gb']:.1f} GiB VRAM, {g['gtt_gb']:.1f} GiB GTT{extra} ({g['arch']})")
    if not result["amd"]:
        print("AMD: keine Karte")
    if result["drm_andere"]:
        print("Andere Grafikkarten (drm):")
        for r in result["drm_andere"]:
            print(f"  {r['vendor_id']:04x}:{r['device_id']:04x} {r['name'] or 'unbekannt'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())