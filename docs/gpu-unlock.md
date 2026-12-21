# gpu-unlock — Recherchebeleg (Entscheidung: Hinweis entfällt)

Stand und Abruf: 20.12.2026.

Frage: Gibt es für die gpu_frei-Karte (ältere GeForce mit ≤ 2 GB VRAM,
z. B. GT 720M, Kepler/Maxwell) ein Repo oder Tool, das solchen Karten
VRAM-Leistung, P2P, vBIOS oder TDP konkret nützt?

## Ergebnis

**Nicht belegt — der Hinweis im Setup entfällt.** Keiner der untersuchten
Kandidaten hilft Karten dieser Klasse. Die Konstante
`GPU_FREI_GPU_UNLOCK_HINWEIS` in setup.sh bleibt daher leer (Projektregel:
ohne Beleg kein Hinweis im Setup).

## Kandidaten im Einzelnen

### 1. gpu_unlock (smallwwh) — Mining-vBIOS-Unlock

- URL: https://github.com/smallwwh/gpu_unlock
- Abruf 20.12.2026: HTTP 404 — das Repository existiert nicht (mehr).
- Bewertung: nicht belegbar, kein Hinweis.

### 2. Zagitta/gpu-unlock — Tensor-Durchsatz-Unlock

- URL: https://github.com/Zagitta/gpu-unlock (Abruf 20.12.2026)
- Was es ist: Linux-Kernelmodul, das vor dem Laden des NVIDIA-Treibers die
  FP16/BF16/TF32-Tensor-Rate von GeForce-Karten von der halben auf volle
  Geschwindigkeit hebt (bis zu 2× Tensor-Durchsatz). Kein vBIOS-Flash,
  keine Treiber-Patches.
- Für welche Karten: ausschließlich RTX 20 (Turing, experimentell),
  RTX 30 (Ampere, stabil) und RTX 40 (Ada, experimentell); Blackwell
  wird nicht unterstützt.
- Nutzen für gpu_frei-Klasse: **nein**. Kepler/Maxwell haben keine
  Tensor-Cores und werden vom Modul nicht unterstützt; eine GT 720M
  (GK208, Kepler, 2013) profitiert in keiner Weise.

### 3. Cinderella-Man/how-to-enable-p2p-on-nvidia-gpus — P2P auf GeForce

- URL: https://github.com/Cinderella-Man/how-to-enable-p2p-on-nvidia-gpus
  (Abruf 20.12.2026)
- Was es ist: Anleitung plus gepatchte NVIDIA-open-kernel-modules für
  GPU-zu-GPU-P2P über PCIe (Tensor-Split in llama.cpp, vLLM, Training).
- Für welche Karten: GA102 (RTX 3080/3090) und Pascal (GTX-10-Serie,
  P106/P104, Tesla V100/P40) verifiziert, Turing experimentell.
  Voraussetzung: mindestens zwei Karten, Ubuntu 26.04, Treiber 620.73.04.
- Nutzen für gpu_frei-Klasse: **nein**. Kepler/Maxwell werden nicht
  abgedeckt, und gpu_frei-Maschinen sind Ein-Karten-Geräte — P2P braucht
  zwei oder mehr Karten.

### 4. Kepler BIOS Tweaker / vBIOS-Editoren (TDP-, Takt-, Spannungs-Unlock)

- URLs: https://www.techpowerup.com/download/kepler-bios-tweaker/ und
  https://forum.overclock3d.net/threads/nvidia-maxwell-kepler-bios-editing-unlocking-thread-gtx-2xx-to-9xx-now-supported.67862/
  (Abruf 20.12.2026)
- Was es ist: vBIOS-Bearbeitung für Desktop-Kepler (GTX 600/700):
  TDP-Limit entfernen, Spannung und Takte ändern, NVFlash.
- Nutzen für gpu_frei-Klasse: **nein**. Das ist Übertaktung für
  Desktop-Karten — kein VRAM-Gewinn, keine Inferenz-Leistung. Mobile
  Karten der GT-720M-Klasse sind kein Zielgebiet dieser Tools; vBIOS-Flashing
  auf alten Notebooks ist riskant und bringt für LLM-Betrieb nichts.

## Randnotiz: was für Kepler wirklich existiert

Für Kepler-GPU-Betrieb gibt es Baupatches für llama.cpp (Compute Capability
3.5/3.7, CUDA-11.x-Builds, 470er-Legacy-Treiber), z. B.
https://github.com/Mr-DS-ML-85/llamacpp-kepler oder
https://github.com/diogosiebert/llamacpp-kepler (Abruf 20.12.2026). Das ist
Engine-Bau-Thematik (llama-builder) und kein gpu-unlock-Hinweis — hier nur
der Vollständigkeit halber notiert, damit die Recherche lückenlos ist.

## Konsequenz für setup.sh

- `GPU_FREI_GPU_UNLOCK_HINWEIS=""` (leer) — der cuda-Zweig gibt nur etwas
  aus, wenn ein Text eingetragen ist.
- Test (g) in tests/test_setup.sh prüft: cuda-Fixture-Output enthält
  KEINEN gpu-unlock-Text; cpu-Fixture nie (Test (i)).
