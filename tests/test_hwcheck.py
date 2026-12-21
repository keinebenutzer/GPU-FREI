# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Tests für setup/hwcheck.py — Hardware-Erkennung des GPU_FREI-Setups.

Mocks nach dem Strata-Vorbild (tools/test_setup_amd.py): sysfs-Baum als
temporäres Verzeichnis, nvidia-smi-Ausgabe als Text-Stub. Kein GPU-Zugriff.

    python3 -m unittest tests.test_hwcheck -v
"""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "setup"))
import hwcheck  # noqa: E402


def fake_kfd_node(root: Path, i: int, ver: int, simd: int, minor: int,
                  name: str | None, vram: int, gtt: int) -> None:
    """Ein KFD-Topologie-Knoten plus zugehöriger drm-Render-Knoten (Vorbild: fake_sysfs)."""
    n = root / "class/kfd/kfd/topology/nodes" / str(i)
    n.mkdir(parents=True)
    (n / "properties").write_text(
        f"cpu_cores_count {0 if simd else 12}\nsimd_count {simd}\n"
        f"gfx_target_version {ver}\ndrm_render_minor {minor}\n")
    if simd:
        d = root / f"class/drm/renderD{minor}/device"
        d.mkdir(parents=True)
        (d / "mem_info_vram_total").write_text(str(vram))
        (d / "mem_info_gtt_total").write_text(str(gtt))
        if name is not None:
            (d / "product_name").write_text(name + "\n")


def fake_drm_card(root: Path, card: str, vendor: int, device: int,
                  vram: int = 0, gtt: int = 0) -> None:
    """Ein /sys/class/drm/cardX-Gerät mit vendor/device-Dateien (drm_all / AMD-Fallback)."""
    d = root / "class/drm" / card / "device"
    d.mkdir(parents=True)
    (d / "vendor").write_text(f"{vendor:04x}\n")
    (d / "device").write_text(f"{device:04x}\n")
    if vram:
        (d / "mem_info_vram_total").write_text(str(vram))
    if gtt:
        (d / "mem_info_gtt_total").write_text(str(gtt))


class NvidiaDetection(unittest.TestCase):
    """(a) nvidia-smi-CSV mit 6 Spalten; (b) memory.total [N/A] auf arm64."""

    def test_csv_sechs_spalten_mit_free_gb(self):
        text = "0, NVIDIA GeForce RTX 3060, 12288, 8.6, 550.54.14, 8192\n"
        with mock.patch.object(hwcheck, "out", lambda cmd: text):
            g = hwcheck.gpus()
        self.assertEqual(len(g), 1)
        self.assertEqual(g[0]["index"], 0)
        self.assertEqual(g[0]["name"], "NVIDIA GeForce RTX 3060")
        self.assertAlmostEqual(g[0]["vram_gb"], 12.0)
        self.assertAlmostEqual(g[0]["free_gb"], 8.0)
        self.assertEqual(g[0]["arch"], "86")
        self.assertEqual(g[0]["driver"], "550.54.14")
        # effective_vram_gb nimmt min(total, free): die Desktop-Karte nicht doppelt zaehlen
        self.assertAlmostEqual(hwcheck.effective_vram_gb(g[0]), 8.0)

    def test_csv_ohne_free_spalte_ergibt_free_gb_none(self):
        text = "0, NVIDIA GeForce MX450, 4096, 7.5, 535.0\n"
        with mock.patch.object(hwcheck, "out", lambda cmd: text):
            g = hwcheck.gpus()
        self.assertIsNone(g[0]["free_gb"])

    def test_arm64_memory_na_gibt_uma_eintrag(self):
        """(b) DGX-Spark-aehnlich: nvidia-smi nennt memory.total [N/A]; auf arm64 zaehlt
        der geteilte Speicher (RAM abzueglich OS-Reserve), dedicated_gb bleibt 0."""
        text = "0, NVIDIA GB10, [N/A], 12.1, 570.86.16, 20480\n"
        with mock.patch.object(hwcheck, "out", lambda cmd: text), \
                mock.patch.object(hwcheck, "is_arm64", lambda: True), \
                mock.patch.object(hwcheck, "ram_gb", lambda: 32.0):
            g = hwcheck.gpus()
        self.assertEqual(len(g), 1)
        self.assertTrue(g[0]["uma"])
        self.assertEqual(g[0]["dedicated_gb"], 0.0)
        self.assertAlmostEqual(g[0]["vram_gb"], 32.0 - hwcheck.UMA_OS_LEFT_GB)

    def test_arm64_memory_na_auf_x86_wird_nicht_gelistet(self):
        text = "0, Karte, [N/A], 8.6, 550.0, 0\n"
        with mock.patch.object(hwcheck, "out", lambda cmd: text), \
                mock.patch.object(hwcheck, "is_arm64", lambda: False):
            self.assertEqual(hwcheck.gpus(), [])

    def test_nvidia_smi_fehlt_ergibt_leere_liste(self):
        with mock.patch.object(hwcheck, "out", lambda cmd: ""):
            self.assertEqual(hwcheck.gpus(), [])


class AmdDetection(unittest.TestCase):
    """(c) KFD-Topologie; (d) drm ohne kfd als Fallback; (e) fremde Vendor-IDs."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_kfd_topologie_mit_zwei_gpu_knoten(self):
        """(c) VRAM und GTT getrennt, CPU-Knoten uebersprungen, HIP-Nummerierung."""
        fake_kfd_node(self.root, 0, 0, 0, 0, None, 0, 0)               # CPU-Knoten
        fake_kfd_node(self.root, 1, 110001, 32, 128, "AMD Radeon 780M", 8 << 30, 16 << 30)
        fake_kfd_node(self.root, 2, 120001, 128, 129, "AMD Radeon RX 9070", 32 << 30, 0)
        g = hwcheck.amd_gpus(str(self.root))
        self.assertEqual([x["arch"] for x in g], ["gfx1101", "gfx1201"])
        self.assertEqual([x["index"] for x in g], [0, 1])
        self.assertAlmostEqual(g[0]["vram_gb"], 8.0)
        self.assertAlmostEqual(g[0]["gtt_gb"], 16.0)
        self.assertEqual(g[0]["name"], "AMD Radeon 780M")
        self.assertAlmostEqual(g[1]["vram_gb"], 32.0)
        self.assertEqual(g[1]["gtt_gb"], 0.0)

    def test_drm_ohne_kfd_fallback_ueber_vendor_1002(self):
        """(d) Kein KFD, aber drm-Karte mit Vendor 0x1002: als amd-Eintrag gelistet."""
        fake_drm_card(self.root, "card1", 0x1002, 0x15BF, vram=2 << 30, gtt=8 << 30)
        self.assertEqual(hwcheck.amd_gpus(str(self.root)), [])   # kein KFD: leer
        found = hwcheck.drm_all(str(self.root))
        amd = [d for d in found if d["vendor_id"] == 0x1002]
        self.assertEqual(len(amd), 1)
        self.assertEqual(amd[0]["device_id"], 0x15BF)
        # detect() nutzt den Fallback, wenn KFD leer bleibt
        d = hwcheck.detect(sysfs=str(self.root))
        self.assertEqual(len(d["amd"]), 1)
        self.assertEqual(d["amd"][0]["arch"], hwcheck.AMD_IGPU_PCI[0x15BF])
        self.assertAlmostEqual(d["amd"][0]["gtt_gb"], 8.0)
        self.assertEqual(d["amd"][0]["index"], 0)
        self.assertNotIn(0x1002, [x["vendor_id"] for x in d["drm_andere"]])

    def test_fremder_vendor_gehoert_in_drm_andere_nicht_zu_amd(self):
        """(e) Vendor 0x8086 (Intel) landet in drm_andere, nicht in der amd-Liste."""
        fake_drm_card(self.root, "card0", 0x8086, 0x5917)
        fake_drm_card(self.root, "card1", 0x1002, 0x164F)
        # _pci_name deterministisch auf leer patchen: der lspci-Fallback wuerde auf
        # Maschinen MIT pciutils (Zielmaschinen) einen Namen liefern und die
        # Assertion maschinenabhaengig machen (Review Important-1).
        with mock.patch.object(hwcheck, "_pci_name", lambda vendor, device: ""), \
                mock.patch.object(hwcheck, "out", lambda cmd: ""):
            d = hwcheck.detect(sysfs=str(self.root))
        vendors = sorted(x["vendor_id"] for x in d["drm_andere"])
        self.assertIn(0x8086, vendors)
        # die AMD-Karte erscheint als amd-Eintrag, 0x8086 nicht in der amd-Liste
        self.assertEqual(len(d["amd"]), 1)
        self.assertEqual(d["amd"][0]["name"], "")
        self.assertEqual([x["vendor_id"] for x in d["drm_andere"] if x["vendor_id"] == 0x1002], [])
        entry = next(x for x in d["drm_andere"] if x["vendor_id"] == 0x8086)
        self.assertEqual(entry["device_id"], 0x5917)

    def test_drm_all_listet_alle_vendor_ids_mit_namen(self):
        fake_drm_card(self.root, "card0", 0x8086, 0x5917)     # Intel HD 630: in der kleinen Tabelle
        fake_drm_card(self.root, "card1", 0x10de, 0x2484)     # NVIDIA: lspci-Fallback
        found = hwcheck.drm_all(str(self.root))
        by_vendor = {x["vendor_id"]: x for x in found}
        self.assertIn(0x8086, by_vendor)
        self.assertIn(0x10de, by_vendor)
        self.assertEqual(by_vendor[0x8086]["device_id"], 0x5917)

    def test_fehlende_sys_baeume_ergibt_leere_listen(self):
        """(f) Leerer sysfs-Baum: keine Exception, alles leer (cpu/ram kommen aus dem Echtsystem)."""
        with mock.patch.object(hwcheck, "out", lambda cmd: ""):
            d = hwcheck.detect(sysfs=str(self.root))
        self.assertEqual(d["nvidia"], [])
        self.assertEqual(d["amd"], [])
        self.assertEqual(d["drm_andere"], [])
        self.assertIsInstance(d["ram_gb"], float)
        self.assertIn("cores", d["cpu"])

    def test_detect_liefert_exakte_schluessel(self):
        with mock.patch.object(hwcheck, "out", lambda cmd: ""):
            d = hwcheck.detect(sysfs=str(self.root))
        self.assertEqual(set(d.keys()),
                         {"nvidia", "amd", "drm_andere", "ram_gb", "cpu", "nvidia_smi_da"})
        self.assertIsInstance(d["nvidia_smi_da"], bool)


class CpuInfo(unittest.TestCase):
    """cpu aus /proc/cpuinfo: Modell, physikalische Kernzahl, avx2-Flag."""

    CPUINFO = (
        "processor\t: 0\n"
        "model name\t: Intel(R) Core(TM) i5-7500 CPU @ 3.40GHz\n"
        "cpu cores\t: 4\n"
        "siblings\t: 4\n"
        "flags\t\t: fpu vme de avx2 sse4_2 popcnt\n"
        "processor\t: 1\n"
        "model name\t: Intel(R) Core(TM) i5-7500 CPU @ 3.40GHz\n"
        "cpu cores\t: 4\n"
        "siblings\t: 4\n"
        "flags\t\t: fpu vme de avx sse4_2\n")

    def test_cpu_aus_cpuinfo(self):
        with mock.patch("builtins.open", mock.mock_open(read_data=self.CPUINFO)):
            c = hwcheck.cpu_info()
        self.assertEqual(c["cores"], 4)
        self.assertEqual(c["model"], "Intel(R) Core(TM) i5-7500 CPU @ 3.40GHz")
        self.assertTrue(c["avx2"])

    def test_cpu_ohne_avx2(self):
        text = "processor\t: 0\nmodel name\t: AMD A8-6410\nflags\t\t: avx sse4_2\n"
        with mock.patch("builtins.open", mock.mock_open(read_data=text)):
            c = hwcheck.cpu_info()
        self.assertFalse(c["avx2"])

    def test_cpu_feHLT_nicht(self):
        def boom(*a, **k):
            raise OSError
        with mock.patch("builtins.open", boom):
            c = hwcheck.cpu_info()
        self.assertEqual(c, {"cores": 0, "model": "", "avx2": False})


class Cli(unittest.TestCase):
    """--json druckt das detect()-dict als JSON."""

    def test_json_cli(self):
        with mock.patch.object(hwcheck, "out", lambda cmd: ""), \
                mock.patch.object(sys, "argv", ["hwcheck.py", "--json"]), \
                mock.patch("sys.stdout.write"):
            buf = []
            with mock.patch("builtins.print", lambda *a, **k: buf.append(" ".join(map(str, a)))):
                hwcheck.main(["--json"])
            parsed = json.loads("".join(buf))
            self.assertEqual(set(parsed.keys()),
                             {"nvidia", "amd", "drm_andere", "ram_gb", "cpu", "nvidia_smi_da"})


if __name__ == "__main__":
    unittest.main()