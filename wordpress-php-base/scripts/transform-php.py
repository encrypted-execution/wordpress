#!/usr/bin/env python3
"""
Transform PHP source files using token dictionary
Replaces PHP keywords with their scrambled equivalents

Usage: python3 transform-php.py <input-file> <output-file> <dictionary-json>
"""

import json
import re
import sys

def transform_php_file(input_file, output_file, dict_file):
    """Transform a PHP file using the token dictionary."""

    # Load dictionary
    try:
        with open(dict_file, 'r') as f:
            dictionary = json.load(f)
    except FileNotFoundError:
        print(f"Error: Dictionary file not found: {dict_file}", file=sys.stderr)
        return False
    except json.JSONDecodeError:
        print(f"Error: Invalid JSON in dictionary file", file=sys.stderr)
        return False

    # Read input file
    try:
        with open(input_file, 'r') as f:
            content = f.read()
    except FileNotFoundError:
        print(f"Error: Input file not found: {input_file}", file=sys.stderr)
        return False

    # PHP type names that should NOT be transformed
    # These are used in type declarations and must remain as-is
    TYPE_NAMES = {
        'int', 'float', 'string', 'bool', 'array', 'object',
        'callable', 'iterable', 'void', 'mixed', 'never',
        'null', 'false', 'true', 'self', 'parent', 'static'
    }

    # Transform keywords (only multi-character ones, not operators or type names)
    for original, scrambled in dictionary.items():
        # Skip single-character tokens (operators)
        if len(original) == 1:
            continue

        # Skip PHP type names - they must not be scrambled
        if original.lower() in TYPE_NAMES:
            continue

        # Use word boundaries to match whole words only
        # This prevents replacing keywords inside variable names or strings
        pattern = r'\b' + re.escape(original) + r'\b'
        content = re.sub(pattern, scrambled, content)

    # Write output
    try:
        with open(output_file, 'w') as f:
            f.write(content)
    except IOError as e:
        print(f"Error: Could not write to output file: {output_file}", file=sys.stderr)
        print(f"       {e}", file=sys.stderr)
        return False

    print(f"Transformed: {input_file} -> {output_file}")
    return True

if __name__ == '__main__':
    if len(sys.argv) < 4:
        print(f"Usage: {sys.argv[0]} <input-file> <output-file> <dictionary-json>", file=sys.stderr)
        sys.exit(1)

    input_file = sys.argv[1]
    output_file = sys.argv[2]
    dict_file = sys.argv[3]

    success = transform_php_file(input_file, output_file, dict_file)
    sys.exit(0 if success else 1)
