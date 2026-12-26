#!/usr/bin/env bash
# The GRAMMAR LAYER check of tests/test.sh (tests/grammar-in-effect.php) must
# hold for every scrambled grammar, not only for the one a test container
# happens to draw. For N grammar seeds (default 40; same spelling, the
# grammar drawn from SCRAMBLE_GRAMMAR_SEED exactly as a container does), the
# token map comes from php-scrambler and the check runs on core files:
#   * grammar on: in-effect for every seed and every file;
#   * control: the same files with each seed's grammar-off map: never;
# and reports how many seeds give a file no line directive at all (why the
# earlier directive-based check was seed-dependent).
#
#   tests/grammar-seeds.sh IMAGE [N]
set -euo pipefail
IMG="${1:?image}"; N="${2:-40}"
[[ "$N" =~ ^[1-9][0-9]*$ ]] || { echo "N must be a positive integer" >&2; exit 2; }
cd "$(dirname "$0")"
docker run --rm -i --entrypoint bash -e N="$N" -v "$PWD/grammar-in-effect.php:/t/gie.php:ro" "$IMG" <<'SH'
set -euo pipefail
SRC="$EE_PHP_SRC"
FILES=(/usr/src/wordpress/wp-includes/load.php /usr/src/wordpress/wp-includes/plugin.php /usr/src/wordpress/wp-includes/option.php)
expected=$((N * ${#FILES[@]}))
on=0; off_ok=0; total=0; nodir=0
for i in $(seq 1 "$N"); do
    for g in on off; do
        rm -rf /w && mkdir -p /w/Zend
        for f in zend_language_scanner.l zend_language_parser.y zend_API.c; do cp "$SRC/Zend/$f.orig" "/w/Zend/$f"; done
        args=(--php-src /w --factors all --open-tag trap --out /w/map.json)
        [ $g = on ] && args+=(--grammar)
        # A generator failure is a FAILED CHECK, never a skipped seed. set -e
        # and the exact count assertions below make both early and late pipe /
        # command failures propagate to the host.
        SCRAMBLE_SEED=gs-lex SCRAMBLE_GRAMMAR_SEED="gs-$i" php-scrambler "${args[@]}" >/dev/null 2>&1 \
            || { echo "FAIL seed gs-$i ($g): php-scrambler failed"; exit 1; }
        for f in "${FILES[@]}"; do
            rc=0
            r="$(php.vanilla -- /w/map.json "$f" < /t/gie.php 2>&1)" || rc=$?
            if [ $g = on ]; then
                total=$((total+1))
                [ "$rc" -eq 0 ] && [[ "$r" == in-effect* ]] \
                    || { echo "FAIL seed gs-$i $(basename "$f"): rc=$rc: $r"; exit 1; }
                on=$((on+1))
                # Some valid grammars produce no line directive at all; this is
                # telemetry only, never an alternative to the in-effect oracle.
                if [[ "$r" == "in-effect (0 line"* ]]; then
                    nodir=$((nodir+1))
                    echo "  seed gs-$i: $(basename "$f") gets no line directive (the old directive check fails here)"
                fi
            else
                # grammar-in-effect.php deliberately exits 1 for the control's
                # exact no-grammar result. Other statuses/outputs are failures,
                # not a broadly accepted "not in effect" condition.
                [ "$rc" -eq 1 ] && [ "$r" = "no grammar in the token map" ] \
                    || { echo "FAIL seed gs-$i $(basename "$f"): invalid grammar-off control rc=$rc: $r"; exit 1; }
                off_ok=$((off_ok+1))
            fi
        done
    done
done
echo "grammar on: in effect for $on of $total (seed x file); of those, $nodir have no line directive at all"
echo "grammar off (control): not in effect for $off_ok of $total"
[ "$total" -eq "$expected" ] || { echo "RESULT: FAIL: ran $total seed x file checks, expected exactly $expected ($N x ${#FILES[@]})"; exit 1; }
[ "$on" -eq "$expected" ] && [ "$off_ok" -eq "$expected" ] && echo "RESULT: grammar-layer check holds for all $N grammar seeds ($expected on + $expected exact off controls)" \
    || { echo "RESULT: grammar-layer check is seed-dependent (on=$on off=$off_ok expected=$expected)"; exit 1; }
SH
