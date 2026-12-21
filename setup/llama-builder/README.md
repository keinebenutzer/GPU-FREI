# llama-builder

Baut `llama-server` aus aktuellen llama.cpp-Quellen und baut Modell-Supports
(Bienenelfe, MiniCPM5, Nanbeige; erweiterbar per Parameter) selbständig ein —
gesteuert durch `llama-builder.ini` (gleicher Name, gleicher Ordner wie das Skript).

**Wichtig:** llama-builder baut nur. Er startet niemals einen Serve und belastet
keine GPU, ohne dass du das Ziel explizit wählst.

## Aufruf

```bash
./llama-builder.sh                      # INI-Standard (destination, base_ref, Modelliste)
./llama-builder.sh a9760f820            # zusaetzliches Modell: Commit-Hash (master)
./llama-builder.sh 32767                # zusaetzliches Modell: GitHub-PR-Nummer
LLAMA_DEST=GPU-CUDA ./llama-builder.sh  # Ziel pro Aufruf ueberschreiben
./llama-builder.sh --destination GPU-VULKAN
```

Positionale Argumente sind Modell-Refs: **reine Zahl = GitHub-PR-Nummer**
(aufgeloest ueber `pull/<n>/head` — sinnvoll fuer **offene, noch nicht gemergte** PRs),
**Hex-String (7–40 Zeichen) = Commit-Hash**. Bereits gemergte Modell-Supports gehoeren
als **Master-Commit** in die INI (so wie Bienenelfe/MiniCPM5/Nanbeige unten) — dann greift
das Self-Healing. Aufgeloeste Refs werden als `cli-<n>` in der INI aufgenommen und wie
die INI-Modelle behandelt.

**Merge-Status zuerst (seit 18.12.):** Bei einer PR-Nummer wird vor jedem Merge-Versuch
der GitHub-Merge-Status gefragt. Ist der PR **gemerged** (auch squash-merged — dann ist
der rohe PR-Head nicht das, was in master landete), meldet der Tool laut den
GitHub-Merge-Commit und behandelt den Fall als **keinen Auftrag**: nothing to do. Eine
Zahl traegt keinen Namen, daher kann die „bereits enthalten“-Prüfung hier nicht greifen —
für gemergte Supports gehört der ModellNAME in die INI, keine Zahl. Ist der PR nicht
gemerged, wird der Status genannt und der normale Weg gegangen. Ist die API nicht
erreichbar, sagt der Tool das laut und verfährt wie bisher (kein stiller Rückfall).
Netztestnaht: `LLAMA_BUILDER_PR_JSON_CMD` (Kommando, das den PR-JSON liefert).

**Konfliktfall:** Ein offener PR-Head passt oft nicht 1:1 auf den aktuellen master
(z. B. #32767 „GigaChat 4 support"). Der Tool merged den **vollstaendigen PR-Zweig**
(Three-Way ab Verzweigungspunkt — kein Cherry-pick, der Mehr-Commit-PRs beschneidet).
Bleibt ein **echter** Konflikt, baut der Tool den **PR-Zweig direkt** (PR-Head als
Basis — der Zweig ist in sich konsistent und buildbar) und sagt das laut an, inklusive
Datum des PR-Stands. Juengere Basis-Aenderungen fehlen dann im Build — der gemeldete
Build-Commit ist der PR-Head, die Verifikation prueft genau dagegen.
Ein Cherry-Pick-Konflikt bei **Commit-Hash**-Refs bleibt ein lauter Exit 3: den
Eintrag in der INI korrigieren oder auskommentieren, sonst wiederholt jeder Lauf ihn.

## So arbeitet es

1. Klonen/Aktualisieren von `repo_url` (Standard: `https://github.com/ggml-org/llama.cpp`)
   nach `llama.cpp/` neben dem Skript (oder `LLAMA_CLONE_DIR`).
2. `base_ref` fest auschecken — mit **HEAD-Garantie**: nach dem Checkout wird
   `git rev-parse HEAD` gegen den aufgelösten Commit geprüft (baut nie blind HEAD).
   Ast-Namen (`master`, Tags) werden zuerst gegen das **gerade fetchte `origin`**
   aufgelöst — ein lokaler Ast aus dem Klonzeitpunkt kann veraltet sein.
3. Jedes **aktive** Modell der INI prüfen (**Self-Healing**):
   - bereits nativ im Quellbaum (Markerdatei des Support-Commits vorhanden,
     Name in der Architektur-Registry, oder Support-Commit bereits Ahn der
     ausgecheckten Historie) → Eintrag wird **auskommentiert** mit
     Vermerk `; bereits im Standard (Basis <hash>, <datum>)`,
   - sonst → PR-Nummer: **vollstaendiger PR-Zweig wird gemerged** (Konflikt ->
     PR-Zweig direkt als Basis, laut angekuendigt); Commit-Hash: **cherry-pick**.
4. Bauen (`llama-server`), Ziel aus INI/Env/CLI.
5. **Verifikation:** `llama-server --version` muss den finalen Build-Commit melden.

## INI-Format (`llama-builder.ini`)

```ini
[build]
destination = CPU          # CPU | GPU-CUDA | GPU-VULKAN
cuda_arch =                # nur bei GPU-CUDA, z.B. 86; leer = cmake-Auto
base_ref = master          # master, Tag oder Commit
repo_url = https://github.com/ggml-org/llama.cpp

[models]
# name = <commit-hash oder PR-Nummer>   (name: [a-z0-9_-])
bienenelfe = a9760f8203f648e68aa1abcbcad3529857278070
minicpm5 = e18d1b21505423004e48b85403e3c699407e97c1
nanbeige = b77d646751d01c0962bc203b6809e9d94f7d50b7
```

Abgearbeitete Einträge bleiben auskommentiert in der Datei (Dokumentation des
Stands), zum Beispiel:

```ini
# bienenelfe = a9760f8203f648e68aa1abcbcad3529857278070   ; bereits im Standard (Basis d7461c9a3, 2026-12-17)
```

**Override-Priorität für `destination`:** CLI `--destination` > Env `LLAMA_DEST` > INI.
Inline-Kommentare in Werten (`#` oder `;`) werden abgeschnitten — `destination = CPU   # Text` ist erlaubt.

## Exit-Codes

| Code | Bedeutung |
|------|-----------|
| 0 | Erfolg |
| 1 | allgemeiner Fehler (INI, Klon, Duplikat) |
| 2 | Usage / ungültiger Aufrufparameter |
| 3 | Ref nicht auflösbar / Cherry-Pick-Konflikt / HEAD-Garantie verletzt |
| 4 | Build-Fehler (cmake oder Kompilierung) |
| 5 | Verifikation fehlgeschlagen (Build meldet falschen Commit) |

## Beispiel: „Bienenelfe bereits im Standard“

Der Bienenelfe-Support landete am 10.12.2026 mit `a9760f820` (#34301) in
llama.cpp master und ist seit Release v1.2.0 (16.12.2026) in jedem aktuellen
master enthalten. Ein Lauf mit `base_ref = master` meldet daher:

```
llama-builder: Modell 'bienenelfe' ist bereits nativ enthalten — uebersprungen.
llama-builder: Modell 'bienenelfe' bereits im Standard — INI-Eintrag auskommentiert.
```

und die INI-Zeile steht danach auskommentiert mit Vermerk. Dasselbe gilt für
`minicpm5` (#32644, 29.11.2026) und `nanbeige` (#25994, 27.07.2026), solange
der Basis-Ref neu genug ist.

## Beweislauf (CPU, 17.12.2026)

Vollständiger Lauf auf einer CPU-Maschine (`~/Machen/llama-builder`), Basis `master`
über `origin` aufgelöst. Alle drei Modell-Eintrage erkannten Self-Healing
(auskommentiert), Build + Verifikation:

```
llama-builder: Verifikation ok: llama-server meldet Commit 7b6f97fc5 (erwartet 7b6f97fc534a31507f079c4ad1aaf9b6516efd82)
llama-builder: FERTIG
  Build:   ~/Machen/llama-builder/llama.cpp/build/bin/llama-server
  Commit:  7b6f97fc534a31507f079c4ad1aaf9b6516efd82
  Ziel:    CPU
  uebersprungen (nativ): keine
  angewendet (cherry-pick): keine
EXIT:0
```

Die INI nach dem Lauf trägt danach je Eintrag den Vermerk
`; bereits im Standard (Basis 7b6f97fc5, 2026-12-17)`.

## Tests

```bash
bash tests/run_tests.sh
```

Jede `tests/test_*.sh` ist auch einzeln ausführbar; sie erzeugt ihre eigenen
Git-Fixtures in einem Temp-Ordner.

## Grenzen

- Kein Serve-Start, kein GPU-Betrieb: Bauen ist die einzige Aufgabe.
- Die INI wird nur in der `[models]`-Sektion verändert (Auskommentieren, Anhängen);
  atomar über Temp-Datei + `mv`.
- `LLAMA_BUILDER_INI` ist ein Test-Hook, um eine andere INI zu verwenden.