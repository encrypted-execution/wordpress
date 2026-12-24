<?php
/*
 * Is a dialect's scrambled grammar in effect in the served tree? Run as root
 * inside the image, with this script on stdin:
 *
 *   php.vanilla -- MAP SOURCE [SERVED] < tests/grammar-in-effect.php
 *
 * Transforms SOURCE (a vanilla PHP file) with the full token map and with
 * its lexical part alone (no "@grammar." entries). Passes ("in-effect") when
 * the two differ, i.e. the grammar restructured the file, and SERVED (when
 * given) is byte-identical to the full transform.
 *
 * Holds for every grammar: the `return` construct has a single variant
 * (XKE, the expression before the keyword), never vanilla order, so any file
 * with a `return` statement differs. It does NOT rely on line directives,
 * which only appear when a component moves to another line (variants such as
 * KCB[ keep every component on its line, so a file may get none).
 * Fails without a grammar (the two maps are the same).
 */
[, $map, $src] = $argv + [null, null, null];
$served = $argv[3] ?? '';
$m = json_decode((string) @file_get_contents($map), true);
if (!is_array($m)) { echo "cannot read the token map $map\n"; exit(1); }
$lex = array_filter($m, fn ($k) => !str_starts_with($k, '@grammar.'), ARRAY_FILTER_USE_KEY);
if (count($lex) === count($m)) { echo "no grammar in the token map\n"; exit(1); }
if (!preg_match('/\breturn\b/', (string) file_get_contents($src))) { echo "$src has no return statement\n"; exit(1); }
$d = sys_get_temp_dir() . '/ee-gie-' . getmypid();
@mkdir($d, 0700);
file_put_contents("$d/lex.json", json_encode($lex));
$T = '/usr/local/bin/ee-transform.php';
foreach (["$map" => "$d/g.php", "$d/lex.json" => "$d/l.php"] as $mf => $out) {
    exec('php.vanilla ' . escapeshellarg($T) . ' ' . escapeshellarg($src) . ' ' . escapeshellarg($out) . ' '
        . escapeshellarg($mf) . ' 2>&1', $o, $rc);
    if ($rc !== 0 || !is_file($out)) { echo "transform failed: " . implode(' ', $o) . "\n"; exit(1); }
}
$g = file_get_contents("$d/g.php"); $l = file_get_contents("$d/l.php");
array_map('unlink', glob("$d/*")); rmdir($d);
if ($g === $l) { echo "the grammar does not restructure $src\n"; exit(1); }
if ($served !== '' && @file_get_contents($served) !== $g) { echo "$served is not the grammar transform of $src\n"; exit(1); }
echo "in-effect (" . substr_count($g, '/*@line ') . " line directives)\n";
