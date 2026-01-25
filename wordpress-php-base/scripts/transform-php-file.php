#!/usr/bin/env php
<?php
/**
 * Transform PHP source files using token dictionary
 * Replaces PHP keywords with their scrambled equivalents
 *
 * Usage: php transform-php-file.php <input-file> <output-file> <dictionary-json>
 */

if ($argc < 4) {
    fprintf(STDERR, "Usage: %s <input-file> <output-file> <dictionary-json>\n", $argv[0]);
    exit(1);
}

$inputFile = $argv[1];
$outputFile = $argv[2];
$dictFile = $argv[3];

// Load dictionary
if (!file_exists($dictFile)) {
    fprintf(STDERR, "Error: Dictionary file not found: %s\n", $dictFile);
    exit(1);
}

$dictionary = json_decode(file_get_contents($dictFile), true);
if (!$dictionary) {
    fprintf(STDERR, "Error: Invalid JSON in dictionary file\n");
    exit(1);
}

// Read input file
if (!file_exists($inputFile)) {
    fprintf(STDERR, "Error: Input file not found: %s\n", $inputFile);
    exit(1);
}

$content = file_get_contents($inputFile);

// PHP type names that should NOT be transformed
// These are used in type declarations and must remain as-is
$typeNames = [
    'int', 'float', 'string', 'bool', 'array', 'object',
    'callable', 'iterable', 'void', 'mixed', 'never',
    'null', 'false', 'true', 'self', 'parent', 'static'
];

// Transform keywords (only the PHP keyword ones, not character operators or type names)
foreach ($dictionary as $original => $scrambled) {
    // Skip single-character tokens (operators)
    if (strlen($original) === 1) {
        continue;
    }

    // Skip PHP type names - they must not be scrambled
    if (in_array(strtolower($original), $typeNames)) {
        continue;
    }

    // Replace keyword as whole word with word boundaries
    // Use regex to ensure we're matching whole words
    $pattern = '/\b' . preg_quote($original, '/') . '\b/';
    $content = preg_replace($pattern, $scrambled, $content);
}

// Write output
if (file_put_contents($outputFile, $content) === false) {
    fprintf(STDERR, "Error: Could not write to output file: %s\n", $outputFile);
    exit(1);
}

echo "Transformed: $inputFile -> $outputFile\n";
exit(0);
