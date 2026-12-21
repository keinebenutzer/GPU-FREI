#!/usr/bin/env bash
# tests/test_setup.sh — Tests für Task 3: bootstrap.sh + setup.sh (Setup-Assistent).
#
# Deckt die vier Fälle aus dem Task-3-Brief ab:
#   (a) bash -n über beide Skripte
#   (b) GPU_FREI_DRYRUN=1 + FIXTURE=tests/fixtures/hw_cpu.json + --yes-fixture:
#       erwartete Aktionszeilen (apt-Zeile mit der Paketliste wörtlich aus den
#       Global Constraints; Engine-Zeile mit "llama-builder.sh --destination CPU")
#   (c) Aufruf ohne TTY und ohne Fixture -> Exit-Code 3 mit Meldung „interaktiv starten"
#   (d) Fixture mit spur=verweis_mini_strata -> Exit 0, Verweis-Text, keine Installation
#   (e) Exit-2-Vertrag: Eingabefehler (FIXTURE fehlt/kaputt, --yes-fixture ohne
#       FIXTURE, ungültiger DRYRUN-Wert) enden mit Exit 2, nicht 1
#   (f) NVIDIA ohne Treiber (nvidia_smi_da=false): das Spur-Menü bietet cuda NICHT an
# Zusätzlich Task 4 (Engine-Schritt + vendorierte Bau-Werkzeuge):
#   (g) DRYRUN + cuda-Fixture: INI-Ausgabe 'destination = GPU-CUDA'; nach dem
#       cuda-Zweig folgt die VRAM-Spar-Aktionszeile (NVIDIA-speicher_fresser);
#       der gpu-unlock-Hinweis entfällt laut Beleg docs/gpu-unlock.md (leer)
#   (h) DRYRUN + vulkan-Fixture: INI-Ausgabe 'destination = GPU-VULKAN';
#       NVIDIA-Sonderpfade bleiben dem cuda-Zweig vorbehalten
#   (i) CPU-Fixture: keine NVIDIA-Sonderpfade im Output
#   (j) vendorierte Bau-Werkzeuge sind vorhanden (setup/llama-builder/,
#       setup/NVIDIA-speicher_fresser.sh)
# Zusätzlich Task 5 (Stack-Schritte: Suche, Agenten, Proxy, Desktop, Bericht):
#   (k) DRYRUN-Aktionszeilen metasearch: Clone-URL wörtlich
#       https://github.com/MikeLuu99/metasearch-rust.git + cargo build --release
#       + Binary-Name metadata-search-engine-rs
#   (l) Port-80-Prüfung (ss über PATH-Stub): Port 80 frei -> lighttpd-
#       Aktivierungszeilen (Conf-Ziel, Neustart, mod_proxy); Port 80 belegt
#       durch FREMDEN Beleger (apache2) -> Meldung nennt den Beleger und die
#       Frage nach Alternativ-Port bleibt, KEINE stille Umschaltung;
#       (l2) EIGENER lighttpd-Beleger (apt-Bootstrap, ohne root via
#       pgrep+systemctl erkannt) -> KEIN Konflikt: keine Frage,
#       Aktivierungszeilen folgen;
#       (l3) ECHTLAUF mit geschlossenem stdin + fremdem Konflikt-Beleger ->
#       lauter Abbruch mit Exit 2 (Eingabe-Ende — kein Warten, kein Weiterlauf);
#       (l4) ECHTLAUF: lighty-enable-mod-Stub mit Exit 2 ('already enabled') +
#       vorhandener Aktivierungs-Conf (Test-Hook LIGHTTPD_PROXY_CONF) -> Wizard
#       laeuft durch, Conf-Aktivierung folgt, kein Abbruch;
#       (l5) ECHTLAUF: Stub Exit 2 OHNE vorhandene Conf -> echter Fehlerpfad
#       bleibt laut (Abbruch Exit 1, keine stillen Weiterlauf)
#   (m) Desktop-Eintrag: neutrale Vorlage (kein '/home/'-Pfad, Platzhalter);
#       xdg-user-dir-Stub (Xfce-Fixture) -> Schreibtisch-Pfad; Stub bricht ab
#       -> Fallback ~/Desktop; chmod +x als geplante Aktion sichtbar
#   (n) Elfe-Start-Verdrahtung aus dem Plan (ctx/ngl/quant + Engine-Pfad des
#       Task-4-Baus) und Abschlussbericht mit Stack-Ports + Logpfaden
#
# Aufruf: bash tests/test_setup.sh  (vom Repo-Root; braucht kein sudo und kein Netz)
set -u

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ANZAHL_TESTS=0
ANZAHL_FEHLER=0

pruefe() {  # $1 = Beschreibung, $2 = 0 (bestanden) / 1 (fehlgeschlagen)
  ANZAHL_TESTS=$((ANZAHL_TESTS + 1))
  if [[ "$2" -eq 0 ]]; then
    printf 'OK    %s\n' "$1"
  else
    ANZAHL_FEHLER=$((ANZAHL_FEHLER + 1))
    printf 'FEHL  %s\n' "$1"
  fi
}

pruefe_exit() {  # $1 = Beschreibung, $2 = erwarteter Exit, $3 = erhaltener Exit
  if [[ "$2" == "$3" ]]; then
    pruefe "$1 (Exit $2)" 0
  else
    pruefe "$1 (erwartet Exit $2, erhalten $3)" 1
  fi
}

# --------------------------------------------------------------- (a) Syntax
bash -n bootstrap.sh setup.sh
pruefe "(a) bash -n bootstrap.sh setup.sh" $?

# ------------------------------------------------------------- (b) DRYRUN
PLAN_VORHER="nein"; [[ -e .gpu_frei_plan.json ]] && PLAN_VORHER="ja"
AUSGABE_B="$(GPU_FREI_DRYRUN=1 FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_B=$?
pruefe_exit "(b) DRYRUN + CPU-Fixture + --yes-fixture" 0 "$CODE_B"

grep -qF 'apt-get install -y build-essential libclang-dev libssl-dev cmake ninja-build git libvulkan-dev glslang-tools vulkan-tools pciutils python3-venv lighttpd libnotify-bin' <<<"$AUSGABE_B"
pruefe "(b) apt-Zeile enthält die Paketliste wörtlich (Global Constraints)" $?

grep -qF 'llama-builder.sh --destination CPU' <<<"$AUSGABE_B"
pruefe "(b) Engine-Zeile enthält llama-builder.sh --destination CPU" $?

grep -qF 'Keine GPU erkannt' <<<"$AUSGABE_B"
pruefe "(b) route-Hinweis ungekürzt sichtbar (CPU-Fixture)" $?

PLAN_NACHHER="nein"; [[ -e .gpu_frei_plan.json ]] && PLAN_NACHHER="ja"
if [[ "$PLAN_VORHER" == "$PLAN_NACHHER" ]]; then
  pruefe "(b) DRYRUN schreibt keine .gpu_frei_plan.json" 0
else
  pruefe "(b) DRYRUN schreibt keine .gpu_frei_plan.json (vorher $PLAN_VORHER, nachher $PLAN_NACHHER)" 1
fi

# ------------------------------------------------------- (c) ohne TTY, ohne Fixtur
AUSGABE_C="$(env -u GPU_FREI_DRYRUN -u FIXTURE ./setup.sh < /dev/null 2>&1)"
CODE_C=$?
pruefe_exit "(c) ohne TTY und ohne Fixture" 3 "$CODE_C"

grep -qiF 'interaktiv starten' <<<"$AUSGABE_C"
pruefe "(c) Meldung enthält 'interaktiv starten'" $?

# ------------------------------------------------------------- (d) verweis
AUSGABE_D="$(GPU_FREI_DRYRUN=1 FIXTURE=tests/fixtures/hw_verweis.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_D=$?
pruefe_exit "(d) verweis-Fixture beendet sich" 0 "$CODE_D"

grep -qF 'mini_strata' <<<"$AUSGABE_D"
pruefe "(d) Verweis-Text nennt mini_strata" $?

if grep -qF 'apt-get install' <<<"$AUSGABE_D"; then
  pruefe "(d) keine apt-Installation (apt-Zeile fehlt)" 1
else
  pruefe "(d) keine apt-Installation (apt-Zeile fehlt)" 0
fi

if grep -qF 'llama-builder.sh' <<<"$AUSGABE_D"; then
  pruefe "(d) kein Engine-Bau (Engine-Zeile fehlt)" 1
else
  pruefe "(d) kein Engine-Bau (Engine-Zeile fehlt)" 0
fi

# ---------------------------------------------------- (e) Exit-2-Vertrag
# Eingabefehler (wie im Header vertrag: Exit 2, nicht 1): hier je einer der
# vier Stellen, die Important-1 betroffen waren.
AUSGABE_E1="$(env -u GPU_FREI_DRYRUN FIXTURE=tests/fixtures/gibt_es_nicht.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_E1=$?
pruefe_exit "(e) FIXTURE-Datei fehlt -> Exit 2" 2 "$CODE_E1"

KAPUTT="$(mktemp)"
printf 'das ist kein json' > "$KAPUTT"
AUSGABE_E2="$(env -u GPU_FREI_DRYRUN FIXTURE=$KAPUTT ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_E2=$?
rm -f "$KAPUTT"
pruefe_exit "(e) FIXTURE kaputt -> Exit 2" 2 "$CODE_E2"

AUSGABE_E3="$(env -u FIXTURE -u GPU_FREI_DRYRUN ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_E3=$?
pruefe_exit "(e) --yes-fixture ohne FIXTURE -> Exit 2" 2 "$CODE_E3"

AUSGABE_E4="$(GPU_FREI_DRYRUN=2 FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_E4=$?
pruefe_exit "(e) ungültiger GPU_FREI_DRYRUN-Wert -> Exit 2" 2 "$CODE_E4"

# ------------------------------------------------- (f) cuda-Menü ohne Treiber
# Important-2: NVIDIA-Karte ohne nvidia-smi (nvidia_smi_da=false) darf im
# Spur-Menü KEINE cuda-Anzeige bekommen — das Routing lässt CUDA nur bei
# nvidia UND nvidia_smi_da zu (route.py: `if nvidia and smi_da`).
if command -v script >/dev/null 2>&1; then
  AUSGABE_F="$(printf 'n\n0\n' | GPU_FREI_DRYRUN=1 FIXTURE=tests/fixtures/hw_nvidia_treiberlos.json script -qec "./setup.sh" /dev/null 2>&1)"
  if grep -qF '3) cuda' <<<"$AUSGABE_F"; then
    pruefe "(f) cuda-Menü ohne Treiber: cuda NICHT angeboten" 1
  else
    pruefe "(f) cuda-Menü ohne Treiber: cuda NICHT angeboten" 0
  fi
  if grep -qF '1) cpu' <<<"$AUSGABE_F"; then
    pruefe "(f) cuda-Menü ohne Treiber: Menü erreichbar (cpu sichtbar, Abbruch 0)" 0
  else
    pruefe "(f) cuda-Menü ohne Treiber: Menü erreichbar (cpu sichtbar, Abbruch 0)" 1
  fi
else
  pruefe "(f) cuda-Menü ohne Treiber: 'script' fehlt — Test nicht möglich" 1
fi

# --------------------------------------------- (g) DRYRUN cuda-Fixture (Task 4)
# Der Engine-Schritt erzeugt aus dem Plan die llama-builder-INI. Das cuda-Fixture
# (NVIDIA + nvidia-smi ansprechbar) muss auf 'destination = GPU-CUDA' laufen;
# nach dem cuda-Zweig folgt die VRAM-Spar-Aktionszeile. Der gpu-unlock-Hinweis
# ENTFÄLLT sich laut Recherchebeleg docs/gpu-unlock.md (20.12.2026): die
# Konstante ist leer, der cuda-Zweig gibt deshalb keine Hinweiszeile aus.
AUSGABE_G="$(GPU_FREI_DRYRUN=1 FIXTURE=tests/fixtures/hw_cuda.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_G=$?
pruefe_exit "(g) DRYRUN + cuda-Fixture" 0 "$CODE_G"

grep -qF 'destination = GPU-CUDA' <<<"$AUSGABE_G"
pruefe "(g) INI-Ausgabe enthält 'destination = GPU-CUDA'" $?

grep -qF 'NVIDIA-speicher_fresser' <<<"$AUSGABE_G"
pruefe "(g) VRAM-Spar-Aktionszeile vorhanden (cuda-Zweig)" $?

if grep -qF 'gpu-unlock' <<<"$AUSGABE_G"; then
  pruefe "(g) gpu-unlock-Hinweis entfällt (Konstante leer, kein Beleg)" 1
else
  pruefe "(g) gpu-unlock-Hinweis entfällt (Konstante leer, kein Beleg)" 0
fi

# Reihenfolge: Die VRAM-Spar-Zeile MUSS auf den cuda-Zweig (INI-Ausgabe)
# folgen — nicht davor und nicht im cuda-Outer-hinaus.
ZEILE_INI_G="$(grep -nF 'destination = GPU-CUDA' <<<"$AUSGABE_G" | head -1 | cut -d: -f1)"
ZEILE_VRAM_G="$(grep -nF 'NVIDIA-speicher_fresser' <<<"$AUSGABE_G" | head -1 | cut -d: -f1)"
if [[ -n "$ZEILE_INI_G" && -n "$ZEILE_VRAM_G" && "$ZEILE_VRAM_G" -gt "$ZEILE_INI_G" ]]; then
  pruefe "(g) VRAM-Spar-Zeile folgt dem cuda-Zweig" 0
else
  pruefe "(g) Reihenfolge cuda-Zweig (ini=$ZEILE_INI_G vram=$ZEILE_VRAM_G)" 1
fi

# --------------------------------------------- (h) DRYRUN vulkan-Fixture (Task 4)
AUSGABE_H="$(GPU_FREI_DRYRUN=1 FIXTURE=tests/fixtures/hw_vulkan.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_H=$?
pruefe_exit "(h) DRYRUN + vulkan-Fixture" 0 "$CODE_H"

grep -qF 'destination = GPU-VULKAN' <<<"$AUSGABE_H"
pruefe "(h) INI-Ausgabe enthält 'destination = GPU-VULKAN'" $?

grep -qF 'llama-builder.sh --destination GPU-VULKAN' <<<"$AUSGABE_H"
pruefe "(h) Engine-Zeile enthält llama-builder.sh --destination GPU-VULKAN" $?

# NVIDIA-Sonderpfade (GSP/VRAM-Sparen, gpu-unlock) gehören NUR in den cuda-Zweig:
if grep -qF 'NVIDIA-speicher_fresser' <<<"$AUSGABE_H" || grep -qF 'gpu-unlock' <<<"$AUSGABE_H"; then
  pruefe "(h) keine NVIDIA-Sonderpfade auf der vulkan-Spur" 1
else
  pruefe "(h) keine NVIDIA-Sonderpfade auf der vulkan-Spur" 0
fi

# ------------------------------- (i) CPU-Fixture ohne NVIDIA-Sonderpfade (Task 4)
if grep -qF 'gpu-unlock' <<<"$AUSGABE_B" || grep -qF 'NVIDIA-speicher_fresser' <<<"$AUSGABE_B"; then
  pruefe "(i) CPU-Fixture: keine NVIDIA-Sonderpfade (gpu-unlock/VRAM-Spar fehlen)" 1
else
  pruefe "(i) CPU-Fixture: keine NVIDIA-Sonderpfade (gpu-unlock/VRAM-Spar fehlen)" 0
fi

# ------------------------------- (j) vendorierte Bau-Werkzeuge vorhanden (Task 4)
if [[ -x setup/llama-builder/llama-builder.sh ]]; then
  pruefe "(j) vendorierter llama-builder vorhanden und ausführbar" 0
else
  pruefe "(j) vendorierter llama-builder vorhanden und ausführbar" 1
fi
if [[ -f setup/NVIDIA-speicher_fresser.sh ]]; then
  pruefe "(j) vendoriertes NVIDIA-speicher_fresser.sh vorhanden" 0
else
  pruefe "(j) vendoriertes NVIDIA-speicher_fresser.sh vorhanden" 1
fi

# ------------------------------------------- (k) metasearch-Aktionszeilen (Task 5)
# Der Suche-Schritt klonnt metasearch-rust von GitHub und baut es mit cargo.
grep -qF 'https://github.com/MikeLuu99/metasearch-rust.git' <<<"$AUSGABE_B"
pruefe "(k) metasearch-Clone-URL wörtlich (GitHub)" $?

grep -qF 'cargo build --release' <<<"$AUSGABE_B"
pruefe "(k) cargo-build-Aktionszeile vorhanden" $?

grep -qF 'metadata-search-engine-rs' <<<"$AUSGABE_B"
pruefe "(k) Binary-Name metadata-search-engine-rs angegeben" $?

# --------------------------------- (l) Port-80-Prüfung mit ss-Test-Stub (Task 5)
# lighttpd braucht Port 80. Ist er belegt, muss das Setup laut melden (Beleger
# nennen) und nach einem Alternativ-Port fragen — KEINE stille Umschaltung.
STUB_L="$(mktemp -d)"
cat > "$STUB_L/ss" <<'EOF'
#!/bin/sh
# Test-Stub: 'ss -ltnp' mit einem Listen-Socket auf :8080 (Port 80 frei)
echo 'State     Recv-Q Send-Q Local Address:Port     Peer Address:Port Process'
echo 'LISTEN    0      511    0.0.0.0:8080           0.0.0.0:*         users:(("stub-ding",pid=1111,fd=3))'
EOF
chmod +x "$STUB_L/ss"
AUSGABE_L1="$(PATH="$STUB_L:$PATH" GPU_FREI_DRYRUN=1 FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_L1=$?
pruefe_exit "(l) Port 80 frei (ss-Stub): DRYRUN läuft durch" 0 "$CODE_L1"

if grep -qF 'belegt' <<<"$AUSGABE_L1"; then
  pruefe "(l) Port 80 frei: keine Beleg-Meldung" 1
else
  pruefe "(l) Port 80 frei: keine Beleg-Meldung" 0
fi

grep -qF '/etc/lighttpd/conf-enabled/lighttpd-99-bienenelfe.conf' <<<"$AUSGABE_L1"
pruefe "(l) Port 80 frei: lighttpd-Conf-Ziel als Aktionszeile" $?

grep -qF 'systemctl restart lighttpd' <<<"$AUSGABE_L1"
pruefe "(l) Port 80 frei: lighttpd-Neustart als Aktionszeile" $?

grep -qF 'lighty-enable-mod proxy' <<<"$AUSGABE_L1"
pruefe "(l) Port 80 frei: mod_proxy wird aktiviert (lighty-enable-mod)" $?

cat > "$STUB_L/ss" <<'EOF'
#!/bin/sh
# Test-Stub: 'ss -ltnp' mit Port 80 belegt durch 'apache2' (fremder Beleger)
echo 'State     Recv-Q Send-Q Local Address:Port     Peer Address:Port Process'
echo 'LISTEN    0      511    0.0.0.0:80             0.0.0.0:*         users:(("apache2",pid=4242,fd=3))'
EOF
AUSGABE_L2="$(PATH="$STUB_L:$PATH" GPU_FREI_DRYRUN=1 FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_L2=$?
pruefe_exit "(l) Port 80 belegt durch fremden Beleger (ss-Stub): DRYRUN bleibt bei Exit 0" 0 "$CODE_L2"

grep -qF 'apache2' <<<"$AUSGABE_L2"
pruefe "(l) Port 80 belegt: Meldung nennt den Beleger (apache2)" $?

grep -qF 'Alternativ-Port' <<<"$AUSGABE_L2"
pruefe "(l) Port 80 belegt: Frage bleibt (Alternativ-Port)" $?

if grep -qF 'systemctl restart lighttpd' <<<"$AUSGABE_L2" || grep -qF 'conf-enabled/lighttpd-99-bienenelfe.conf' <<<"$AUSGABE_L2"; then
  pruefe "(l) Port 80 belegt: keine stille Umschaltung (keine Aktivierungszeile)" 1
else
  pruefe "(l) Port 80 belegt: keine stille Umschaltung (keine Aktivierungszeile)" 0
fi

# ----------------- (l2) Eigener lighttpd-Beleger gilt NICHT als Konflikt (E2E-Fix)
# Der apt-Bootstrap startet lighttpd beim Installieren automatisch und belegt :80
# (Default-Conf). Dieser EIGENE Dienst ist kein Konflikt: KEINE Frage nach einem
# Alternativ-Port, die Aktivierungszeilen folgen. Ohne root zeigt ss keine
# users() — pgrep -x lighttpd + systemctl is-active erkennen den Dienst.
STUB_LT="$(mktemp -d)"
cat > "$STUB_LT/ss" <<'EOF'
#!/bin/sh
# Test-Stub: 'ss -ltnp' wie ohne root: :80 LISTEN, aber ohne users()-Spalte
echo 'State     Recv-Q Send-Q Local Address:Port     Peer Address:Port Process'
echo 'LISTEN    0      511    0.0.0.0:80             0.0.0.0:*'
EOF
cat > "$STUB_LT/pgrep" <<'EOF'
#!/bin/sh
# Test-Stub: pgrep -x lighttpd findet den Dienst (wie nach apt-Installation)
if [ "$1" = "-x" ] && [ "$2" = "lighttpd" ]; then
  echo 4321
  exit 0
fi
exit 1
EOF
cat > "$STUB_LT/systemctl" <<'EOF'
#!/bin/sh
# Test-Stub: systemctl is-active lighttpd -> active
if [ "$1" = "is-active" ] && [ "$2" = "lighttpd" ]; then
  echo active
  exit 0
fi
exit 0
EOF
chmod +x "$STUB_LT"/*
AUSGABE_L2b="$(PATH="$STUB_LT:$PATH" GPU_FREI_DRYRUN=1 FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_L2b=$?
pruefe_exit "(l2) Eigener lighttpd-Beleger: DRYRUN endet bei Exit 0" 0 "$CODE_L2b"

if grep -qF 'Frage: Welchen Alternativ-Port' <<<"$AUSGABE_L2b"; then
  pruefe "(l2) Eigener lighttpd: KEINE Frage nach Alternativ-Port" 1
else
  pruefe "(l2) Eigener lighttpd: KEINE Frage nach Alternativ-Port" 0
fi

if grep -qF 'eigenen lighttpd-Dienst' <<<"$AUSGABE_L2b" && grep -qF 'kein Konflikt' <<<"$AUSGABE_L2b"; then
  pruefe "(l2) Eigener lighttpd: laute Meldung 'eigener Dienst — kein Konflikt'" 0
else
  pruefe "(l2) Eigener lighttpd: laute Meldung 'eigener Dienst — kein Konflikt'" 1
fi

if grep -qF '/etc/lighttpd/conf-enabled/lighttpd-99-bienenelfe.conf' <<<"$AUSGABE_L2b" && grep -qF 'systemctl restart lighttpd' <<<"$AUSGABE_L2b"; then
  pruefe "(l2) Eigener lighttpd: Aktivierungszeilen folgen (Conf + Neustart)" 0
else
  pruefe "(l2) Eigener lighttpd: Aktivierungszeilen folgen (Conf + Neustart)" 1
fi
rm -rf "$STUB_LT"

# ------- (l3) ECHTLAUF: geschlossener stdin + fremder Konflikt-Beleger -> Exit 2
# Der Fixture-Lauf hat keinen stdin (geschlossen) und ein fremder Beleger hält
# :80: der Wizard darf nicht endlos warten oder leer weiterlaufen — lauter
# Exit 2 (Eingabefehler-Vertrag). Der Engine-Schritt ist gestubbt (Repo-Kopie),
# damit der echte Ablauf bis zum Proxy-Schritt gelangt.
STUB_EOF="$(mktemp -d)"
REPO_EOF="$(mktemp -d)"
HOME_EOF="$(mktemp -d)"
tar -C . --exclude=.git -cf - setup.sh setup tests/fixtures | tar -C "$REPO_EOF" -xf -
printf '#!/bin/sh\nexit 0\n' > "$REPO_EOF/setup/llama-builder/llama-builder.sh"
chmod +x "$REPO_EOF/setup/llama-builder/llama-builder.sh"
cat > "$STUB_EOF/ss" <<'EOF'
#!/bin/sh
# Test-Stub: 'ss -ltnp' mit Port 80 belegt durch apache2 (fremder Beleger)
echo 'State     Recv-Q Send-Q Local Address:Port     Peer Address:Port Process'
echo 'LISTEN    0      511    0.0.0.0:80             0.0.0.0:*         users:(("apache2",pid=4321,fd=3))'
EOF
cat > "$STUB_EOF/pgrep" <<'EOF'
#!/bin/sh
# Test-Stub: kein lighttpd-Prozess (fremder Beleger bleibt fremd)
exit 1
EOF
cat > "$STUB_EOF/git" <<'EOF'
#!/bin/sh
# git-stub: clone erzeugt den Klon-Ordner (Bau selbst ist gestubt)
if [ "$1" = "clone" ]; then
  mkdir -p "$3/.git"
fi
exit 0
EOF
cat > "$STUB_EOF/cargo" <<'EOF'
#!/bin/sh
# cargo-stub: erzeugt das Release-Binary (Build ist gestubt)
dir=""
prev=""
for a in "$@"; do
  if [ "$prev" = "--manifest-path" ]; then dir="$(dirname "$a")"; fi
  prev="$a"
done
[ -n "$dir" ] || dir="$PWD"
mkdir -p "$dir/target/release"
: > "$dir/target/release/metadata-search-engine-rs"
chmod +x "$dir/target/release/metadata-search-engine-rs"
exit 0
EOF
printf '#!/bin/sh\nexit 0\n' > "$STUB_EOF/apt-get"
printf '#!/bin/sh\nexit 0\n' > "$STUB_EOF/sudo"
printf '#!/bin/sh\nexit 0\n' > "$STUB_EOF/uv"
chmod +x "$STUB_EOF"/*
AUSGABE_L3="$(cd "$REPO_EOF" && env -u GPU_FREI_DRYRUN HOME="$HOME_EOF" PATH="$STUB_EOF:$PATH" FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_L3=$?
pruefe_exit "(l3) ECHTLAUF + geschlossener stdin + fremder Konflikt: Exit 2 (lauter Abbruch)" 2 "$CODE_L3"

if grep -qF 'Port-80-Konflikt' <<<"$AUSGABE_L3" && grep -qF 'apache2' <<<"$AUSGABE_L3"; then
  pruefe "(l3) Abbruch nennt Konflikt und Beleger apache2" 0
else
  pruefe "(l3) Abbruch nennt Konflikt und Beleger apache2" 1
fi

grep -qF 'Eingabe-Ende' <<<"$AUSGABE_L3"
pruefe "(l3) Abbruch nennt Eingabe-Ende" $?

if [ -e "$HOME_EOF/.local/bin/Elfe-Start" ]; then
  pruefe "(l3) Nach dem Abbruch laufen keine Proxy-/Elfe-Start-Schritte" 1
else
  pruefe "(l3) Nach dem Abbruch laufen keine Proxy-/Elfe-Start-Schritte" 0
fi
rm -rf "$STUB_EOF" "$REPO_EOF" "$HOME_EOF"
rm -rf "$STUB_L"

# ------- (l4) ECHTLAUF: mod_proxy schon aktiv (lighty-enable-mod Exit 2) -> weiter
# E2E-Fund Dell 20.12.: 'lighty-enable-mod proxy' liefert Exit 2 ('already
# enabled'), wenn das Modul schon aktiv ist — unter set -euo pipefail wäre der
# zweite und jeder weitere Lauf genau dort tot. Mit vorhandener Aktivierungs-
# Conf (Test-Hook LIGHTTPD_PROXY_CONF) überspringt der Wizard den Aufruf laut;
# die Conf-Aktivierung und der Rest des Laufs laufen unverändert durch.
STUB_L4="$(mktemp -d)"
REPO_L4="$(mktemp -d)"
HOME_L4="$(mktemp -d)"
tar -C . --exclude=.git -cf - setup.sh setup tests/fixtures | tar -C "$REPO_L4" -xf -
printf '#!/bin/sh\nexit 0\n' > "$REPO_L4/setup/llama-builder/llama-builder.sh"
chmod +x "$REPO_L4/setup/llama-builder/llama-builder.sh"
touch "$STUB_L4/10-proxy.conf"  # 'Modul bereits aktiv' — Ziel des Test-Hooks
cat > "$STUB_L4/ss" <<'EOF'
#!/bin/sh
# Test-Stub: 'ss -ltnp' mit Port 80 FREI (nur :8080 lauscht)
echo 'State     Recv-Q Send-Q Local Address:Port     Peer Address:Port Process'
echo 'LISTEN    0      511    0.0.0.0:8080            0.0.0.0:*'
EOF
cat > "$STUB_L4/systemctl" <<'EOF'
#!/bin/sh
# Test-Stub: systemctl is-active lighttpd -> active
if [ "$1" = "is-active" ]; then echo active; exit 0; fi
exit 0
EOF
cat > "$STUB_L4/lighty-enable-mod" <<EOF
#!/bin/sh
# Test-Stub wie Dell: Modul schon aktiv -> 'already enabled' + Exit 2
echo "aufgerufen" >> "$STUB_L4/log-lighty-enable-mod"
echo "already enabled" >&2
exit 2
EOF
cat > "$STUB_L4/xdg-user-dir" <<'EOF'
#!/bin/sh
# Test-Stub: liefert den Desktop-Pfad aus XDG_TEST_DESKTOP (wie xdg-user-dir DESKTOP)
if [ "$1" = "DESKTOP" ] && [ -n "${XDG_TEST_DESKTOP:-}" ]; then
  printf '%s\n' "$XDG_TEST_DESKTOP"
  exit 0
fi
exit 1
EOF
cat > "$STUB_L4/git" <<'EOF'
#!/bin/sh
# git-stub: clone erzeugt den Klon-Ordner (Bau selbst ist gestubt)
if [ "$1" = "clone" ]; then mkdir -p "$3/.git"; fi
exit 0
EOF
cat > "$STUB_L4/cargo" <<'EOF'
#!/bin/sh
# cargo-stub: erzeugt das Release-Binary (Build ist gestubt)
dir=""; prev=""
for a in "$@"; do
  if [ "$prev" = "--manifest-path" ]; then dir="$(dirname "$a")"; fi
  prev="$a"
done
[ -n "$dir" ] || dir="$PWD"
mkdir -p "$dir/target/release"
: > "$dir/target/release/metadata-search-engine-rs"
chmod +x "$dir/target/release/metadata-search-engine-rs"
exit 0
EOF
for stub in lighttpd apt-get uv; do printf '#!/bin/sh\nexit 0\n' > "$STUB_L4/$stub"; done
cat > "$STUB_L4/sudo" <<EOF
#!/usr/bin/env bash
# sudo-stub: leitet /etc-Pfade auf ein Test-Root um und führt den Befehl aus
# (Testumgebung ohne root) — sonst würde lighty-enable-mod gar nicht laufen.
ROOT="$STUB_L4/root"
args=()
for a in "\$@"; do
  case "\$a" in /etc/*) a="\$ROOT\$a" ;; esac
  args+=("\$a")
done
exec "\${args[@]}"
EOF
chmod +x "$STUB_L4"/*
AUSGABE_L4="$(cd "$REPO_L4" && env -u GPU_FREI_DRYRUN HOME="$HOME_L4" XDG_TEST_DESKTOP="$HOME_L4/Schreibtisch" LIGHTTPD_PROXY_CONF="$STUB_L4/10-proxy.conf" PATH="$STUB_L4:$PATH" FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_L4=$?
pruefe_exit "(l4) ECHTLAUF + mod_proxy schon aktiv: Exit 0 (Stub-Exit 2 ist nicht mehr fatal)" 0 "$CODE_L4"

grep -qF 'mod_proxy bereits aktiv — überspringen' <<<"$AUSGABE_L4"
pruefe "(l4) laute Überspringen-Meldung statt Aufruf" $?

if [ -e "$STUB_L4/log-lighty-enable-mod" ]; then
  pruefe "(l4) lighty-enable-mod wird NICHT aufgerufen" 1
else
  pruefe "(l4) lighty-enable-mod wird NICHT aufgerufen" 0
fi

if grep -qF '+ sudo cp' <<<"$AUSGABE_L4" && grep -qF 'Elfe-Start installiert' <<<"$AUSGABE_L4"; then
  pruefe "(l4) Conf-Aktivierung + Verdrahtung laufen danach durch" 0
else
  pruefe "(l4) Conf-Aktivierung + Verdrahtung laufen danach durch" 1
fi
rm -rf "$STUB_L4" "$REPO_L4" "$HOME_L4"

# ------- (l5) ECHTLAUF: lighty-enable-mod Exit 2 OHNE vorhandene Conf -> laut
# Das umgekehrte Muster: der Stub liefert Exit 2 und die Aktivierungs-Conf FEHLT
# (Test-Hook zeigt auf einen nicht vorhandenen Pfad). Dann ist der Fehlschlag
# echt — der Wizard muss laut abbrechen (Exit 1) und darf nicht still weiter-
# laufen (kein '|| true', das echte Fehler versteckt).
STUB_L5="$(mktemp -d)"
REPO_L5="$(mktemp -d)"
HOME_L5="$(mktemp -d)"
tar -C . --exclude=.git -cf - setup.sh setup tests/fixtures | tar -C "$REPO_L5" -xf -
printf '#!/bin/sh\nexit 0\n' > "$REPO_L5/setup/llama-builder/llama-builder.sh"
chmod +x "$REPO_L5/setup/llama-builder/llama-builder.sh"
cat > "$STUB_L5/ss" <<'EOF'
#!/bin/sh
# Test-Stub: 'ss -ltnp' mit Port 80 FREI (nur :8080 lauscht)
echo 'State     Recv-Q Send-Q Local Address:Port     Peer Address:Port Process'
echo 'LISTEN    0      511    0.0.0.0:8080            0.0.0.0:*'
EOF
cat > "$STUB_L5/systemctl" <<'EOF'
#!/bin/sh
# Test-Stub: systemctl is-active lighttpd -> active
if [ "$1" = "is-active" ]; then echo active; exit 0; fi
exit 0
EOF
cat > "$STUB_L5/lighty-enable-mod" <<EOF
#!/bin/sh
# Test-Stub: echter Fehlschlag (Exit 2) — das Modul ist NICHT bereits aktiv
echo "aufgerufen" >> "$STUB_L5/log-lighty-enable-mod"
echo "FEHLER: Modul kann nicht aktiviert werden" >&2
exit 2
EOF
cat > "$STUB_L5/xdg-user-dir" <<'EOF'
#!/bin/sh
# Test-Stub: liefert den Desktop-Pfad aus XDG_TEST_DESKTOP (wie xdg-user-dir DESKTOP)
if [ "$1" = "DESKTOP" ] && [ -n "${XDG_TEST_DESKTOP:-}" ]; then
  printf '%s\n' "$XDG_TEST_DESKTOP"
  exit 0
fi
exit 1
EOF
cat > "$STUB_L5/git" <<'EOF'
#!/bin/sh
# git-stub: clone erzeugt den Klon-Ordner (Bau selbst ist gestubt)
if [ "$1" = "clone" ]; then mkdir -p "$3/.git"; fi
exit 0
EOF
cat > "$STUB_L5/cargo" <<'EOF'
#!/bin/sh
# cargo-stub: erzeugt das Release-Binary (Build ist gestubt)
dir=""; prev=""
for a in "$@"; do
  if [ "$prev" = "--manifest-path" ]; then dir="$(dirname "$a")"; fi
  prev="$a"
done
[ -n "$dir" ] || dir="$PWD"
mkdir -p "$dir/target/release"
: > "$dir/target/release/metadata-search-engine-rs"
chmod +x "$dir/target/release/metadata-search-engine-rs"
exit 0
EOF
for stub in lighttpd apt-get uv; do printf '#!/bin/sh\nexit 0\n' > "$STUB_L5/$stub"; done
cat > "$STUB_L5/sudo" <<EOF
#!/usr/bin/env bash
# sudo-stub: leitet /etc-Pfade auf ein Test-Root um und führt den Befehl aus
# (Testumgebung ohne root) — sonst würde lighty-enable-mod gar nicht laufen.
ROOT="$STUB_L5/root"
args=()
for a in "\$@"; do
  case "\$a" in /etc/*) a="\$ROOT\$a" ;; esac
  args+=("\$a")
done
exec "\${args[@]}"
EOF
chmod +x "$STUB_L5"/*
AUSGABE_L5="$(cd "$REPO_L5" && env -u GPU_FREI_DRYRUN HOME="$HOME_L5" XDG_TEST_DESKTOP="$HOME_L5/Schreibtisch" LIGHTTPD_PROXY_CONF="$STUB_L5/10-proxy.conf-fehlt" PATH="$STUB_L5:$PATH" FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_L5=$?
pruefe_exit "(l5) ECHTLAUF + echter lighty-enable-mod-Fehlschlag: Exit 1 (lauter Abbruch)" 1 "$CODE_L5"

if grep -qF 'lighty-enable-mod proxy ist fehlgeschlagen' <<<"$AUSGABE_L5"; then
  pruefe "(l5) Abbruch nennt den fehlgeschlagenen lighty-enable-mod-Lauf" 0
else
  pruefe "(l5) Abbruch nennt den fehlgeschlagenen lighty-enable-mod-Lauf" 1
fi

if [ -e "$STUB_L5/log-lighty-enable-mod" ]; then
  pruefe "(l5) lighty-enable-mod wurde aufgerufen (echter Fehlerpfad)" 0
else
  pruefe "(l5) lighty-enable-mod wurde aufgerufen (echter Fehlerpfad)" 1
fi

if [ -e "$HOME_L5/.local/bin/Elfe-Start" ]; then
  pruefe "(l5) Nach dem Abbruch läuft keine Elfe-Start-Verdrahtung" 1
else
  pruefe "(l5) Nach dem Abbruch läuft keine Elfe-Start-Verdrahtung" 0
fi
rm -rf "$STUB_L5" "$REPO_L5" "$HOME_L5"

# --------------------------- (m) Desktop-Eintrag je Umgebung (Task 5)
# Ruling: Pfad per 'xdg-user-dir DESKTOP' ermitteln (deutsches Xfce:
# ~/Schreibtisch), Fallback ~/Desktop. Testbar über einen PATH-Stub für
# xdg-user-dir; die Xfce-Konvention wird über XDG_CURRENT_DESKTOP gefixt.
if [[ -f setup/Schreibtisch-Verknuepfung.desktop ]]; then
  pruefe "(m) Desktop-Vorlage setup/Schreibtisch-Verknuepfung.desktop vorhanden" 0
else
  pruefe "(m) Desktop-Vorlage setup/Schreibtisch-Verknuepfung.desktop vorhanden" 1
fi

if [[ -f setup/Schreibtisch-Verknuepfung.desktop ]] && grep -q '/home/' setup/Schreibtisch-Verknuepfung.desktop; then
  pruefe "(m) Desktop-Vorlage ist neutral (kein '/home/'-Pfad drin)" 1
else
  pruefe "(m) Desktop-Vorlage ist neutral (kein '/home/'-Pfad drin)" 0
fi

if [[ -f setup/Schreibtisch-Verknuepfung.desktop ]] && grep -qF '__ELFE_START_PFAD__' setup/Schreibtisch-Verknuepfung.desktop; then
  pruefe "(m) Desktop-Vorlage enthält den Platzhalter __ELFE_START_PFAD__" 0
else
  pruefe "(m) Desktop-Vorlage enthält den Platzhalter __ELFE_START_PFAD__" 1
fi

STUB_M="$(mktemp -d)"
FAKT_DESK_ORG="$(mktemp -d)"
FAKT_DESK="$FAKT_DESK_ORG/Schreibtisch"
cat > "$STUB_M/xdg-user-dir" <<'EOF'
#!/bin/sh
# Test-Stub: liefert den Desktop-Pfad aus XDG_TEST_DESKTOP (wie xdg-user-dir DESKTOP)
if [ "$1" = "DESKTOP" ] && [ -n "${XDG_TEST_DESKTOP:-}" ]; then
  printf '%s\n' "$XDG_TEST_DESKTOP"
  exit 0
fi
exit 1
EOF
chmod +x "$STUB_M/xdg-user-dir"
AUSGABE_M1="$(PATH="$STUB_M:$PATH" XDG_CURRENT_DESKTOP=XFCE XDG_TEST_DESKTOP="$FAKT_DESK" GPU_FREI_DRYRUN=1 FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_M1=$?
pruefe_exit "(m) Xfce-Umgebung (xdg-user-dir-Stub): DRYRUN läuft durch" 0 "$CODE_M1"

grep -qF "$FAKT_DESK" <<<"$AUSGABE_M1"
pruefe "(m) Xfce-Umgebung: Eintrag zielt auf den ermittelten Schreibtisch-Pfad" $?

grep -qF 'chmod +x' <<<"$AUSGABE_M1"
pruefe "(m) Xfce-Umgebung: chmod +x als geplante Aktion sichtbar" $?

cat > "$STUB_M/xdg-user-dir" <<'EOF'
#!/bin/sh
# Test-Stub: xdg-user-dir bricht ab (wie eine nicht eingerichtete Umgebung)
exit 1
EOF
AUSGABE_M2="$(PATH="$STUB_M:$PATH" GPU_FREI_DRYRUN=1 FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_M2=$?
pruefe_exit "(m) xdg-user-dir bricht ab (Fallback): DRYRUN läuft durch" 0 "$CODE_M2"

grep -qF "$HOME/Desktop" <<<"$AUSGABE_M2"
pruefe "(m) xdg-user-dirbruch: Fallback ~/Desktop" $?
rm -rf "$STUB_M" "$FAKT_DESK_ORG"

# ------------------- (n) Elfe-Start-Verdrahtung + Abschlussbericht (Task 5)
# ctx/quant/ngl kommen aus dem Plan (CPU-Fixture: ctx=8192, ngl=0, IQ3_XXS);
# der Engine-Pfad zeigt auf den Task-4-Bau; der Bericht nennt Ports + Logs.
grep -qF 'ctx=8192' <<<"$AUSGABE_B"
pruefe "(n) Elfe-Start: ctx aus dem Plan verdrahtet (8192)" $?

grep -qF 'ngl=0' <<<"$AUSGABE_B"
pruefe "(n) Elfe-Start: ngl aus dem Plan verdrahtet (0)" $?

grep -qF 'quant=IQ3_XXS' <<<"$AUSGABE_B"
pruefe "(n) Elfe-Start: quant aus dem Plan verdrahtet (IQ3_XXS)" $?

# E2E-Fund Dell 20.12. (6.): der AKTUELLE llama.cpp-Master matcht das ':'-Feld
# von -hf gegen QUANTS, nicht gegen Dateinamen ('...:Bienenelfe-Mini-IQ3_XXS.gguf'
# -> 'no GGUF files found'). Ziel ist das Quant-Format '<repo>:<quant>'
# (':IQ3_XXS') — im Ziel darf KEIN '.gguf' stehen (schließt die '.gguf.gguf'-
# artige Doppelung und den Datei-Namen aus Abschnitt 11 aus).
grep -qF 'GGUF:IQ3_XXS' <<<"$AUSGABE_B"
pruefe "(n) Elfe-Start: -hf-Ziel ist das Quant-Format ':IQ3_XXS'" $?

if grep -qE 'GGUF:[^ "]*\.gguf' <<<"$AUSGABE_B"; then
  pruefe "(n) Elfe-Start: -hf-Ziel ohne '.gguf'-Doppelung" 1
else
  pruefe "(n) Elfe-Start: -hf-Ziel ohne '.gguf'-Doppelung" 0
fi

grep -qF 'llama-builder/llama.cpp/build/bin/llama-server' <<<"$AUSGABE_B"
pruefe "(n) Elfe-Start: Engine-Pfad des Task-4-Baus verdrahtet" $?

grep -qF 'agent-web.py' <<<"$AUSGABE_B"
pruefe "(n) Agent-Dateien (agent-web.py) als Aktion sichtbar" $?

if grep -qF 'Port 9931' <<<"$AUSGABE_B" && grep -qF 'Port 8888' <<<"$AUSGABE_B" && grep -qF 'Port 8090' <<<"$AUSGABE_B"; then
  pruefe "(n) Abschlussbericht nennt die Stack-Ports 9931/8888/8090" 0
else
  pruefe "(n) Abschlussbericht nennt die Stack-Ports 9931/8888/8090" 1
fi

grep -qF 'elfe-llama.log' <<<"$AUSGABE_B"
pruefe "(n) Abschlussbericht nennt die Logpfade" $?

# ------- (n2) ECHTLAUF-Verdrahtung: installierte Elfe-Start-Kopie (uv/PATH-Fix)
# E2E-Fund Dell 20.12.: der Web-Agent starb sofort ('/usr/bin/env: uv: No such
# file or directory'), weil ~/.local/bin in nicht-interaktiven Startumgebungen
# nicht im PATH steckt. Der Seed hat deshalb PATH + lauten uv-Check ergaenzt.
# Hier faehrt der ECHTE Verdrahtungslauf (Repo-Kopie, Engine-Bau gestubbt,
# Port 80 frei): die installierte Kopie muss die PATH-Zeile enthalten.
STUB_W="$(mktemp -d)"
REPO_W="$(mktemp -d)"
HOME_W="$(mktemp -d)"
tar -C . --exclude=.git -cf - setup.sh setup tests/fixtures | tar -C "$REPO_W" -xf -
printf '#!/bin/sh\nexit 0\n' > "$REPO_W/setup/llama-builder/llama-builder.sh"
chmod +x "$REPO_W/setup/llama-builder/llama-builder.sh"
cat > "$STUB_W/ss" <<'EOF'
#!/bin/sh
# Test-Stub: 'ss -ltnp' mit Port 80 FREI (nur :8080 lauscht)
echo 'State     Recv-Q Send-Q Local Address:Port     Peer Address:Port Process'
echo 'LISTEN    0      511    0.0.0.0:8080            0.0.0.0:*'
EOF
cat > "$STUB_W/systemctl" <<'EOF'
#!/bin/sh
# Test-Stub: systemctl is-active lighttpd -> active
if [ "$1" = "is-active" ]; then echo active; exit 0; fi
exit 0
EOF
cat > "$STUB_W/xdg-user-dir" <<'EOF'
#!/bin/sh
# Test-Stub: liefert den Desktop-Pfad aus XDG_TEST_DESKTOP (wie xdg-user-dir DESKTOP)
if [ "$1" = "DESKTOP" ] && [ -n "${XDG_TEST_DESKTOP:-}" ]; then
  printf '%s\n' "$XDG_TEST_DESKTOP"
  exit 0
fi
exit 1
EOF
cat > "$STUB_W/git" <<'EOF'
#!/bin/sh
# git-stub: clone erzeugt den Klon-Ordner (Bau selbst ist gestubt)
if [ "$1" = "clone" ]; then mkdir -p "$3/.git"; fi
exit 0
EOF
cat > "$STUB_W/cargo" <<'EOF'
#!/bin/sh
# cargo-stub: erzeugt das Release-Binary (Build ist gestubt)
dir=""; prev=""
for a in "$@"; do
  if [ "$prev" = "--manifest-path" ]; then dir="$(dirname "$a")"; fi
  prev="$a"
done
[ -n "$dir" ] || dir="$PWD"
mkdir -p "$dir/target/release"
: > "$dir/target/release/metadata-search-engine-rs"
chmod +x "$dir/target/release/metadata-search-engine-rs"
exit 0
EOF
for stub in lighttpd lighty-enable-mod sudo apt-get uv; do printf '#!/bin/sh\nexit 0\n' > "$STUB_W/$stub"; done
chmod +x "$STUB_W"/*
AUSGABE_N2="$(cd "$REPO_W" && env -u GPU_FREI_DRYRUN HOME="$HOME_W" XDG_TEST_DESKTOP="$HOME_W/Schreibtisch" PATH="$STUB_W:$PATH" FIXTURE=tests/fixtures/hw_cpu.json ./setup.sh --yes-fixture < /dev/null 2>&1)"
CODE_N2=$?
pruefe_exit "(n2) ECHTLAUF-Verdrahtung (Port 80 frei): Exit 0" 0 "$CODE_N2"

ELFE_INSTALLIERT="$HOME_W/.local/bin/Elfe-Start"
if [ -x "$ELFE_INSTALLIERT" ]; then
  pruefe "(n2) installierte Elfe-Start-Kopie existiert und ist ausfuehrbar" 0
else
  pruefe "(n2) installierte Elfe-Start-Kopie existiert und ist ausfuehrbar" 1
fi

grep -qF 'export PATH="$HOME/.local/bin:$PATH"' "$ELFE_INSTALLIERT" 2>/dev/null
pruefe "(n2) installierte Elfe-Start-Kopie enthaelt die PATH-Zeile (uv-Fix)" $?

grep -qF 'uv nicht gefunden' "$ELFE_INSTALLIERT" 2>/dev/null
pruefe "(n2) installierte Elfe-Start-Kopie enthaelt den lauten uv-Check" $?
rm -rf "$STUB_W" "$REPO_W" "$HOME_W"

# ---------------------------------------------------- Bonus: bootstrap ohne URL
bash bootstrap.sh < /dev/null
pruefe_exit "(Bonus) bootstrap.sh ohne URL" 2 $?

# --------------------------------------------------------------------- Fazit
echo
printf '%d von %d Tests bestanden.\n' "$((ANZAHL_TESTS - ANZAHL_FEHLER))" "$ANZAHL_TESTS"
[[ "$ANZAHL_FEHLER" -eq 0 ]]