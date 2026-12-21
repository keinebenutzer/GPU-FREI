# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Tests für setup/route.py — Routing-Tabelle als reine Funktion (Task 2).

Fixtures sind reine Dictionaries in EXAKT der Form von hwcheck.detect()
(Task 1): keine Mocks, kein sysfs, kein nvidia-smi — route() darf keine
I/O-Systeme anfassen.  Die Brief-Fälle (a)–(j) sind 1:1 abgedeckt, dazu
Schema, Prioritäten, Grenzwerte und die json-CLI.

    python3 -m unittest tests.test_route -v
"""
from __future__ import annotations

import contextlib
import copy
import io
import json
import sys
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "setup"))
import route  # noqa: E402


# --------------------------------------------------------------- Fixture-Bau

def hw(nvidia=None, amd=None, drm_andere=None, ram_gb=16.0, nvidia_smi_da=True, cpu=None):
    """Ein Erkennungs-dict in EXAKT der Form von hwcheck.detect() (Task 1)."""
    return {"nvidia": nvidia or [], "amd": amd or [], "drm_andere": drm_andere or [],
            "ram_gb": ram_gb,
            "cpu": cpu or {"cores": 4, "model": "Intel(R) Core(TM) i5-7500 CPU @ 3.40GHz", "avx2": True},
            "nvidia_smi_da": nvidia_smi_da}


def nvidia_karte(name="NVIDIA GeForce MX450", vram_gb=2.0, free_gb=1.9, arch="75", driver="550.54.14"):
    """Ein NVIDIA-Eintrag wie aus hwcheck.gpus() (Nicht-UMA)."""
    return {"index": 0, "name": name, "vram_gb": vram_gb, "free_gb": free_gb,
            "arch": arch, "driver": driver}


def amd_karte(name="AMD Radeon RX 6500 XT", vram_gb=3.0, gtt_gb=0.5, arch="gfx1034"):
    """Ein AMD-Eintrag wie aus hwcheck.amd_gpus() (diskret, ohne UMA)."""
    return {"index": 0, "name": name, "vram_gb": vram_gb, "gtt_gb": gtt_gb, "arch": arch}


def drm_geraet(name="Intel HD Graphics 630 (Kaby Lake)", vendor_id=0x8086, device_id=0x5917):
    """Ein Eintrag aus hwchecks drm_andere-Liste."""
    return {"vendor_id": vendor_id, "device_id": device_id, "name": name}


# --------------------------------------------------------------- Fall (a)

class FallAVerweis(unittest.TestCase):
    """(a) größte Karte 6 GB VRAM -> verweis_mini_strata, hinweise nennen mini_strata."""

    def test_nvidia_6gb_verweis(self):
        fixture = hw(nvidia=[nvidia_karte(name="NVIDIA GeForce RTX 3050 Laptop", vram_gb=6.0, free_gb=5.0)])
        r = route.route(fixture)
        self.assertEqual(r["spur"], "verweis_mini_strata")
        self.assertIsNone(r["destination"])
        self.assertTrue(any("mini_strata" in h for h in r["hinweise"]),
                        f"hinweise müssen mini_strata nennen: {r['hinweise']}")

    def test_amd_6gb_verweis(self):
        fixture = hw(amd=[amd_karte(name="AMD Radeon RX 6600", vram_gb=6.0, gtt_gb=0.5, arch="gfx1032")])
        r = route.route(fixture)
        self.assertEqual(r["spur"], "verweis_mini_strata")
        self.assertIsNone(r["destination"])
        self.assertTrue(any("mini_strata" in h for h in r["hinweise"]))

    def test_grenze_ab_4_gw_ist_verweis_genau(self):
        # Die Klassengrenze liegt ab 4 GB: 4.0 GB -> Verweis, knapp darunter -> Bau.
        self.assertEqual(route.route(hw(nvidia=[nvidia_karte(vram_gb=4.0, free_gb=3.5)]))["spur"],
                         "verweis_mini_strata")
        self.assertNotEqual(route.route(hw(nvidia=[nvidia_karte(vram_gb=3.9, free_gb=3.4)]))["spur"],
                            "verweis_mini_strata")


# --------------------------------------------------------------- Fall (b)

class FallBBau2Bis4GB(unittest.TestCase):
    """(b) 3 GB VRAM -> baut (spur cuda/vulkan je nach Vendor) UND hinweis nennt
    mini_strata-Alternative."""

    def test_nvidia_3gb_baut_cuda_mit_alternativ_hinweis(self):
        r = route.route(hw(nvidia=[nvidia_karte(vram_gb=3.0, free_gb=2.5)]))
        self.assertEqual(r["spur"], "cuda")
        self.assertEqual(r["destination"], "GPU-CUDA")
        self.assertTrue(any("mini_strata" in h for h in r["hinweise"]),
                        f"hinweise müssen mini_strata-Alternative nennen: {r['hinweise']}")

    def test_amd_3gb_baut_vulkan_mit_alternativ_hinweis(self):
        r = route.route(hw(amd=[amd_karte(vram_gb=3.0, gtt_gb=0.5, arch="gfx1034")]))
        self.assertEqual(r["spur"], "vulkan")
        self.assertEqual(r["destination"], "GPU-VULKAN")
        self.assertTrue(any("mini_strata" in h for h in r["hinweise"]))

    def test_band_grenze_ab_2_gw_mit_alternativ_hinweis(self):
        # '2–4 GB' inklusive 2.0: der Nutzer hat die Grenze an 2 und 4 gezogen.
        r = route.route(hw(nvidia=[nvidia_karte(vram_gb=2.0, free_gb=1.9)]))
        self.assertEqual(r["spur"], "cuda")
        self.assertTrue(any("mini_strata" in h for h in r["hinweise"]),
                        f"ab 2 GB muss der mini_strata-Hinweis kommen: {r['hinweise']}")

    def test_unter_2_gw_ohne_alternativ_hinweis(self):
        # Unter 2 GB ist Kernklasse von GPU_FREI: ohne mini_strata-Hinweis bauen.
        r = route.route(hw(nvidia=[nvidia_karte(vram_gb=1.9, free_gb=1.5)]))
        self.assertEqual(r["spur"], "cuda")
        self.assertFalse(any("mini_strata" in h for h in r["hinweise"]),
                         f"unter 2 GB darf kein mini_strata-Hinweis sein: {r['hinweise']}")


# --------------------------------------------------------------- Fall (c)

NVIDIA_OHNE_TREIBER = drm_geraet(name="NVIDIA GeForce RTX 3050 Laptop (GA107)",
                                 vendor_id=0x10DE, device_id=0x2484)


class FallCNvidiaOhneTreiber(unittest.TestCase):
    """(c) NVIDIA-Karte, nvidia_smi_da=False -> spur NICHT cuda, hinweis
    'Treiberverwalter'; Intel-iGPU in drm_andere -> spur='cpu'-Vorschlag mit
    Hinweis, dass nach Treiber cuda möglich wird (Blockade-Verbot aus Review Focus)."""

    def test_nvidia_ohne_treiber_mit_intel_igpu_ergibt_cpu(self):
        fixture = hw(nvidia=[], amd=[], nvidia_smi_da=False,
                     drm_andere=[NVIDIA_OHNE_TREIBER, drm_geraet()])
        r = route.route(fixture)
        self.assertNotEqual(r["spur"], "cuda")
        self.assertEqual(r["spur"], "cpu")
        self.assertEqual(r["destination"], "CPU")
        text = " ".join(r["hinweise"])
        self.assertIn("Treiberverwalter", text)
        self.assertIn("CUDA", text)          # nach Treiberinstallation möglich
        self.assertIn("Vulkan gemessen langsamer", text)   # schwache Intel-iGPU

    def test_nvidia_ohne_treiber_allein_cpu_weiter_ohne_blockade(self):
        # Review Focus: lauter Hinweis + weiter mit anderer nutzebarer Spur,
        # kein Absturz, kein Blockieren — ohne zweite Karte bleibt es beim CPU-Bau.
        fixture = hw(nvidia=[], amd=[], nvidia_smi_da=False, drm_andere=[NVIDIA_OHNE_TREIBER])
        r = route.route(fixture)
        self.assertEqual(r["spur"], "cpu")
        self.assertIn("Treiberverwalter", " ".join(r["hinweise"]))

    def test_nvidia_ohne_treiber_mit_starker_igpu_ergibt_vulkan(self):
        # Blockade-Verbot: die Spur der anderen nutzbaren Karte wird sofort angeboten.
        fixture = hw(nvidia=[], amd=[], nvidia_smi_da=False,
                     drm_andere=[NVIDIA_OHNE_TREIBER,
                                 drm_geraet(name="Intel Arc A380", device_id=0x56A1)])
        r = route.route(fixture)
        self.assertEqual(r["spur"], "vulkan")
        self.assertEqual(r["destination"], "GPU-VULKAN")
        self.assertIn("Treiberverwalter", " ".join(r["hinweise"]))

    def test_mit_treiber_ist_cuda_nicht_beeinflusst(self):
        # Treiber da (nvidia-Liste gefüllt) -> CUDA-Spur, kein Treiberhinweis.
        fixture = hw(nvidia=[nvidia_karte(vram_gb=2.0, free_gb=1.9)], nvidia_smi_da=True,
                     drm_andere=[NVIDIA_OHNE_TREIBER])
        r = route.route(fixture)
        self.assertEqual(r["spur"], "cuda")
        self.assertNotIn("Treiberverwalter", " ".join(r["hinweise"]))


# --------------------------------------------------------------- Fall (d)

class FallDSchwacheIGPU(unittest.TestCase):
    """(d) Intel UHD 630 (pci 0x191b o. ä.) allein -> spur='cpu',
    hinweis 'schwache iGPU, Vulkan gemessen langsamer'."""

    def test_intel_hd630_allein_ergibt_cpu(self):
        fixture = hw(drm_andere=[drm_geraet()])   # 0x8086:0x5917 HD Graphics 630
        r = route.route(fixture)
        self.assertEqual(r["spur"], "cpu")
        self.assertEqual(r["destination"], "CPU")
        text = " ".join(r["hinweise"]).lower()
        self.assertIn("schwache igpu", text)
        self.assertIn("vulkan gemessen langsamer", text)

    def test_brief_platzhalter_id_0x191b_auch_schwach(self):
        # Der Brief nennt 'pci 0x191b o. ä.' — auch diese (unbekannte) Intel-ID
        # gilt als schwach; unbekannte iGPU = schwach mit 'nicht eingeordnet'.
        r = route.route(hw(drm_andere=[drm_geraet(name="Intel UHD 630", device_id=0x191B)]))
        self.assertEqual(r["spur"], "cpu")

    def test_unbekanntes_geraet_ist_schwach_mit_hinweis_nicht_eingeordnet(self):
        r = route.route(hw(drm_andere=[drm_geraet(name="", vendor_id=0x15AD, device_id=0x0405)]))
        self.assertEqual(r["spur"], "cpu")
        self.assertIn("nicht eingeordnet", " ".join(r["hinweise"]))


# --------------------------------------------------------------- Fall (e)

class FallERadeon780M(unittest.TestCase):
    """(e) Radeon 780M (gfx1103-Klasse) -> spur='vulkan'."""

    def test_gfx1103_uma_apu_ergibt_vulkan(self):
        # Realistische hwcheck-Ausgabe für eine AMD-APU (amd_apply_uma angewandt):
        # vram_gb = Carve-out + geteilter Pool, dedicated_gb = nur das BIOS-Carve-out.
        karte = {"index": 0,
                 "name": "AMD Radeon 780M / 760M / 740M (Ryzen 7040 / 8040, Phoenix / Hawk Point, gfx1103)",
                 "vram_gb": 8.5, "gtt_gb": 8.0, "arch": "gfx1103",
                 "uma": True, "dedicated_gb": 0.5, "shared_gb": 8.0}
        r = route.route(hw(amd=[karte], ram_gb=16.0))
        self.assertEqual(r["spur"], "vulkan")
        self.assertEqual(r["destination"], "GPU-VULKAN")
        # Die Klassengrenze zählt bei UMA nur das dedizierte Carve-out (0.5 GB < 4):
        self.assertNotEqual(r["spur"], "verweis_mini_strata")

    def test_gfx110x_ohne_uma_ist_auch_stark(self):
        r = route.route(hw(amd=[amd_karte(name="AMD Radeon RX 7600", vram_gb=2.5, arch="gfx1102")]))
        self.assertEqual(r["spur"], "vulkan")


# --------------------------------------------------------------- Fall (f)

class FallFArcA380(unittest.TestCase):
    """(f) Arc A380 -> spur='vulkan'."""

    def test_arc_a380_ergibt_vulkan(self):
        fixture = hw(drm_andere=[drm_geraet(name="Intel Arc A380", device_id=0x56A1)])
        r = route.route(fixture)
        self.assertEqual(r["spur"], "vulkan")
        self.assertEqual(r["destination"], "GPU-VULKAN")
        # Ohne VRAM-Angabe im drm-Scan: konservativer Teil-Offload mit lautem Hinweis.
        self.assertEqual(r["ngl"], route.NGL_TEIL_OFFLOAD)
        self.assertTrue(any("nicht erfasst" in h for h in r["hinweise"]),
                        f"Hinweis zur fehlenden VRAM-Angabe fehlt: {r['hinweise']}")


# --------------------------------------------------------------- Fall (g)

class FallGNvidiaMitTreiber(unittest.TestCase):
    """(g) 2 GB NVIDIA mit Treiber -> spur='cuda', quant IQ3_XXS, ctx 4096,
    ngl so gewählt, dass IQ3_XXS + KV-Marge in free_gb passt (full nur wenn
    free_gb >= 1.8, sonst ngl=20 Teil-Offload — Zahl im Test festgeschrieben)."""

    def test_free_gb_ge_genuegt_voller_offload(self):
        r = route.route(hw(nvidia=[nvidia_karte(vram_gb=2.0, free_gb=1.9)], nvidia_smi_da=True))
        self.assertEqual(r["spur"], "cuda")
        self.assertEqual(r["destination"], "GPU-CUDA")
        self.assertEqual(r["quant"], "IQ3_XXS")
        self.assertEqual(r["ctx"], 4096)
        self.assertEqual(r["ngl"], route.NGL_VOLL_OFFLOAD)   # full: 1.9 >= 1.8

    def test_free_gb_zu_knapp_ngl_20_teil_offload(self):
        r = route.route(hw(nvidia=[nvidia_karte(vram_gb=2.0, free_gb=1.0)], nvidia_smi_da=True))
        self.assertEqual(r["spur"], "cuda")
        self.assertEqual(r["ngl"], 20)                        # im Brief festgeschrieben
        self.assertEqual(r["ctx"], 4096)
        self.assertEqual(r["quant"], "IQ3_XXS")

    def test_genaue_schwelle_1_8_ist_voll(self):
        r = route.route(hw(nvidia=[nvidia_karte(vram_gb=2.0, free_gb=1.8)]))
        self.assertEqual(r["ngl"], route.NGL_VOLL_OFFLOAD)

    def test_free_gb_unbekannt_nutzt_gesamt_vram(self):
        # free_gb None (Treiber ohne memory.free-Spalte): wie effective_vram_gb
        # auf vram_gb zurückfallen -> 2.0 >= 1.8 -> voller Offload.
        karte = nvidia_karte(vram_gb=2.0)
        karte["free_gb"] = None
        r = route.route(hw(nvidia=[karte]))
        self.assertEqual(r["ngl"], route.NGL_VOLL_OFFLOAD)


# --------------------------------------------------------------- Fall (h)

class FallHStopp(unittest.TestCase):
    """(h) ram_gb=3.5 -> spur='stopp'."""

    def test_ram_unter_4_gib_ist_stopp(self):
        r = route.route(hw(ram_gb=3.5))
        self.assertEqual(r["spur"], "stopp")
        self.assertIsNone(r["destination"])
        self.assertTrue(r["hinweise"], "Stopp braucht eine laute Begründung")

    def test_stopp_hat_vorrang_vor_verweis(self):
        # RAM-Untergrenze ist eine Maschinengrenze für den ganzen Stack und gilt
        # vor der VRAM-Klassengrenze (Interpretationsentscheid, im Report belegt).
        r = route.route(hw(nvidia=[nvidia_karte(vram_gb=6.0)], ram_gb=3.5))
        self.assertEqual(r["spur"], "stopp")

    def test_grenzwert_4_gib_ist_noch_bau(self):
        self.assertNotEqual(route.route(hw(ram_gb=4.0))["spur"], "stopp")
        self.assertEqual(route.route(hw(ram_gb=3.9))["spur"], "stopp")


# --------------------------------------------------------------- Fall (i)

class FallILeereListen(unittest.TestCase):
    """(i) leere GPU-Listen -> spur='cpu'."""

    def test_ohne_jede_gpu_ergibt_cpu(self):
        r = route.route(hw(ram_gb=16.0, nvidia_smi_da=False))
        self.assertEqual(r["spur"], "cpu")
        self.assertEqual(r["destination"], "CPU")
        self.assertEqual(r["ctx"], 8192)
        self.assertEqual(r["ngl"], 0)
        self.assertEqual(r["quant"], "IQ3_XXS")


# --------------------------------------------------------------- Fall (j)

class FallJCpuCtxNachRam(unittest.TestCase):
    """(j) CPU-Pfad ram 16 GB -> ctx 8192, ram 6 GB -> ctx 4096."""

    def test_ctx_stufen(self):
        self.assertEqual(route.route(hw(ram_gb=16.0))["ctx"], 8192)
        self.assertEqual(route.route(hw(ram_gb=6.0))["ctx"], 4096)

    def test_grenzwerte_der_stufen(self):
        # >= 8 GB -> 8192; 4–8 GB -> 4096; < 4 GB -> Stopp (Fall h).
        self.assertEqual(route.route(hw(ram_gb=8.0))["ctx"], 8192)
        self.assertEqual(route.route(hw(ram_gb=7.9))["ctx"], 4096)
        self.assertEqual(route.route(hw(ram_gb=4.0))["ctx"], 4096)


# --------------------------------------------------------------- Schema & Reinheit

class SchemaUndReinheit(unittest.TestCase):
    """Schnittstellen-Vertrag aus dem Brief: exakte Schlüssel, exakte Wertmengen,
    reine Funktion (keine Seiteneffekte, Eingabe wird nicht mutiert)."""

    def test_exakte_schluessel(self):
        r = route.route(hw())
        self.assertEqual(set(r.keys()), {"spur", "destination", "quant", "ctx", "ngl", "hinweise"})

    def test_wertmengen(self):
        for fixture in (hw(),
                        hw(nvidia=[nvidia_karte(vram_gb=2.0, free_gb=1.0)]),
                        hw(drm_andere=[drm_geraet()]),
                        hw(ram_gb=3.5),
                        hw(nvidia=[nvidia_karte(vram_gb=6.0)])):
            r = route.route(fixture)
            self.assertIn(r["spur"], {"cpu", "vulkan", "cuda", "verweis_mini_strata", "stopp"})
            self.assertIn(r["destination"], {"CPU", "GPU-VULKAN", "GPU-CUDA", None})
            self.assertIsInstance(r["quant"], str)
            self.assertIsInstance(r["ctx"], int)
            self.assertIsInstance(r["ngl"], int)
            self.assertIsInstance(r["hinweise"], list)
            self.assertTrue(all(isinstance(h, str) for h in r["hinweise"]))

    def test_destination_passt_zu_spur(self):
        erwartung = {"cpu": "CPU", "vulkan": "GPU-VULKAN", "cuda": "GPU-CUDA",
                     "verweis_mini_strata": None, "stopp": None}
        for fixture in (hw(), hw(nvidia=[nvidia_karte(vram_gb=2.0)]),
                        hw(drm_andere=[drm_geraet(name="Intel Arc A380", device_id=0x56A1)]),
                        hw(ram_gb=3.5), hw(nvidia=[nvidia_karte(vram_gb=6.0)])):
            r = route.route(fixture)
            self.assertEqual(r["destination"], erwartung[r["spur"]], f"spur={r['spur']}")

    def test_route_ist_rein(self):
        fixture = hw(nvidia=[nvidia_karte(vram_gb=2.0, free_gb=1.9)])
        snapshot = copy.deepcopy(fixture)
        r1 = route.route(fixture)
        r2 = route.route(fixture)
        self.assertEqual(fixture, snapshot)   # Eingabe unverändert
        self.assertEqual(r1, r2)              # deterministisch


# --------------------------------------------------------------- starke_igpu

class StarkeIGPU(unittest.TestCase):
    """Hilfsfunktion aus Schritt 3: kleine pci/name-Tabelle."""

    def test_arc_ist_stark(self):
        self.assertTrue(route.starke_igpu(0x8086, 0x56A1, "Intel Arc A380"))

    def test_intel_6xx_generation_ist_schwach(self):
        self.assertFalse(route.starke_igpu(0x8086, 0x5917, "Intel HD Graphics 630 (Kaby Lake)"))
        self.assertFalse(route.starke_igpu(0x8086, 0x191B, "Intel UHD 630"))

    def test_unbekanntes_geraet_ist_schwach(self):
        self.assertFalse(route.starke_igpu(0x8086, 0x9999, ""))
        self.assertFalse(route.starke_igpu(0x15AD, 0x0405, "VMware SVGA II"))

    def test_amd_gfx11xx_ist_stark_older_gfx_schwach(self):
        self.assertTrue(route.starke_igpu(0x1002, 0, "AMD Radeon 780M (gfx1103)"))
        self.assertFalse(route.starke_igpu(0x1002, 0, "AMD Radeon Vega 8 (gfx90c)"))


# --------------------------------------------------------------- CLI

class Cli(unittest.TestCase):
    """python3 setup/route.py --json liest das Erkennungs-dict von stdin."""

    def test_json_cli_liest_stdin_und_druckt_route_dict(self):
        fixture = hw(nvidia=[nvidia_karte(vram_gb=2.0, free_gb=1.9)])
        buf = io.StringIO()
        with mock.patch.object(sys, "stdin", io.StringIO(json.dumps(fixture))), \
                contextlib.redirect_stdout(buf):
            code = route.main(["--json"])
        self.assertEqual(code, 0)
        parsed = json.loads(buf.getvalue())
        self.assertEqual(parsed["spur"], "cuda")
        self.assertEqual(set(parsed.keys()), {"spur", "destination", "quant", "ctx", "ngl", "hinweise"})

    def test_cli_ohne_json_gibt_deutsche_uebersicht(self):
        fixture = hw(ram_gb=3.5)
        buf = io.StringIO()
        with mock.patch.object(sys, "stdin", io.StringIO(json.dumps(fixture))), \
                contextlib.redirect_stdout(buf):
            code = route.main([])
        self.assertEqual(code, 0)
        text = buf.getvalue()
        self.assertIn("stopp", text)
        self.assertIn("RAM", text)

    def test_fehlerhafte_eingabe_exit_2(self):
        err = io.StringIO()
        with mock.patch.object(sys, "stdin", io.StringIO("{kein json")):
            with contextlib.redirect_stderr(err):
                self.assertEqual(route.main(["--json"]), 2)
        self.assertTrue(err.getvalue().strip(), "Fehler müssen laut sein")

    def test_eingabe_kein_objekt_exit_2(self):
        with mock.patch.object(sys, "stdin", io.StringIO("[1, 2, 3]")):
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(route.main(["--json"]), 2)

    def test_unbekannte_argument_exit_2_ohne_stdin_zu_lesen(self):
        # Argumente werden VOR dem stdin-Lesen geprüft (laut abbrechen, keine
        # stillen Defaults).
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(route.main(["--lautlos"]), 2)


if __name__ == "__main__":
    unittest.main()
