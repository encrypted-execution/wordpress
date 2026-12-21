#!/usr/bin/env bash
# WordPress's own PHPUnit suite, vanilla vs scrambled. Runs INSIDE the
# scrambled image, attached to a network with a MariaDB server:
#   docker run --rm --network NET -e DB_HOST=db -v WPDEV:/src:ro -v "$PWD/difftest:/difftest:ro" \
#       -v OUT:/results IMAGE /difftest/wp-phpunit.sh
# WPDEV is a wordpress-develop checkout (matching the image's WordPress) with
# `composer install` already run (vendor/ with PHPUnit). Run 1: vanilla php on
# the original tree. Run 2: the WHOLE tree (WordPress, tests, PHPUnit and its
# vendor deps) transformed, under scrambled php, at the same path. The sets of
# passing / failing / erroring / skipped tests must be identical.
set -uo pipefail
DICT=/var/lib/encrypted-execution/token-map.json
T=/usr/local/bin/ee-transform.php
R=/results; W=/w/wp
mkdir -p $R
run() { # name php
    rm -rf $W; mkdir -p /w; cp -a /src $W
    sed -e "s/youremptytestdbnamehere/wptests_$1/" -e 's/yourusernamehere/root/' -e 's/yourpasswordhere/root/' \
        -e "s/'localhost'/'${DB_HOST:-db}'/" -e "s|'WP_PHP_BINARY', 'php'|'WP_PHP_BINARY', '$2'|" \
        $W/wp-tests-config-sample.php > $W/wp-tests-config.php
    php.vanilla -r '$m = new mysqli(getenv("DB_HOST") ?: "db", "root", "root"); $m->query("CREATE DATABASE IF NOT EXISTS wptests_'$1'");'
    if [ "$2" != php.vanilla ]; then
        php.vanilla $T --dir $W $DICT php,inc 2>&1 | tail -3
        # PHP entry points without a .php extension (composer bin proxies, phpunit)
        for f in $W/vendor/bin/* $W/vendor/phpunit/phpunit/phpunit; do
            [ -f "$f" ] && head -c 200 "$f" | grep -q '<?php' && php.vanilla $T "$f" "$f" $DICT >/dev/null
        done
    fi
    cd $W
    echo "== $1: $(date -u +%T) =="
    timeout 7200 $2 -d memory_limit=1G vendor/bin/phpunit -c phpunit.xml.dist --log-junit $R/$1.xml > $R/$1.txt 2>&1
    echo "exit $?" >> $R/$1.txt
    tail -6 $R/$1.txt
    echo "== $1 done: $(date -u +%T) =="
}
run vanilla php.vanilla
run scrambled php
php.vanilla -r '
function res($f) { $x = simplexml_load_file($f); $o = [];
  foreach ($x->xpath("//testcase") as $t) { $k = (string)$t["class"] . "::" . (string)$t["name"];
    $o[$k] = isset($t->failure) ? "failure" : (isset($t->error) ? "error" : (isset($t->skipped) ? "skipped" : (isset($t->warning) ? "warning" : "pass"))); }
  return $o; }
$v = res("/results/vanilla.xml"); $s = res("/results/scrambled.xml");
$c = fn($a) => array_count_values($a);
echo "vanilla:   ", count($v), " tests ", json_encode($c($v)), "\n";
echo "scrambled: ", count($s), " tests ", json_encode($c($s)), "\n";
$diff = [];
foreach ($v + $s as $k => $_) { if (($v[$k] ?? "missing") !== ($s[$k] ?? "missing")) $diff[] = "$k: vanilla=" . ($v[$k] ?? "missing") . " scrambled=" . ($s[$k] ?? "missing"); }
echo count($diff), " test(s) with a different outcome\n", implode("\n", array_slice($diff, 0, 200)), "\n";
file_put_contents("/results/outcome-diff.txt", implode("\n", $diff));
exit($diff ? 1 : 0);'
