#!/usr/bin/env bash
# Test-Launcher: fuehrt alle tests/test_*.sh aus; Exit nicht-0, wenn einer fehlschlaegt.
set -u

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GEFEHLT=0
GEBESTANDEN=0

for t in "$TESTS_DIR"/test_*.sh; do
    name="$(basename "$t")"
    ausgabe="$(bash "$t" 2>&1)"
    rc=$?
    if [[ $rc -eq 0 ]]; then
        GEBESTANDEN=$((GEBESTANDEN + 1))
        echo "GRUEN : $name"
    else
        GEFEHLT=$((GEFEHLT + 1))
        echo "ROT   : $name (Exit $rc)"
        printf '%s\n' "$ausgabe" | sed 's/^/        | /'
    fi
done

echo "--------------------------------------------------"
echo "run_tests: $GEBESTANDEN bestanden, $GEFEHLT fehlgeschlagen"
[[ $GEFEHLT -eq 0 ]] && exit 0 || exit 1