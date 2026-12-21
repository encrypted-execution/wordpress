# Scrambled WordPress

[![Build, Test, and Publish](https://github.com/encrypted-execution/wordpress/actions/workflows/publish.yml/badge.svg)](https://github.com/encrypted-execution/wordpress/actions/workflows/publish.yml)

A drop-in `php:8.3-apache` image that compiles a **per-build scrambled PHP
dialect** into the interpreter and runs a full, unmodified WordPress on top of
it. The Zend lexer is patched at build time so the interpreter understands only
this build's private dialect; WordPress source is transformed into that dialect
at container start. Injected vanilla PHP (an uploaded web shell, an `eval`'d
payload, a tampered plugin file) will not parse.

This is a moving-target / code-diversity defense — the language-layer
instantiation of the Encrypted Execution thesis — **not** a confidentiality
boundary. The scrambler and transformer are shared, unchanged, with the toy
prototype in the [`scrambled-php/`](https://github.com/encrypted-execution/php/tree/main/scrambled-php)
directory of the `encrypted-execution/php` repo.

## Pull the published image (out-of-the-box drop-in)

CI builds, tests and publishes the image on every change to `main`:

```bash
docker pull ghcr.io/encrypted-execution/encrypted-wordpress:latest
```

Use it anywhere you'd use the official `wordpress` image — same
`WORDPRESS_DB_*` env and port 80. `SCRAMBLE_ON_START=true` (default) serves the
scrambled dialect; `false` serves vanilla.

> **Security caveat.** A *published* image bakes a single dialect, and its
> transformer + `token-map.json` live inside the image — so the dialect is
> recoverable by anyone who can read the image. The prebuilt image is therefore
> a convenience/demo drop-in. For real moving-target protection, **build your
> own** image with a private `--seed` (below) so the dialect is unique to your
> deployment and not published anywhere.

## Quick start (build your own dialect)

```bash
# keyword-scrambled WordPress (default), served under the dialect
docker compose up --build

# full dialect: keywords + operators + symbols + close tag, fixed PRIVATE seed
SCRAMBLE_FACTORS=all SCRAMBLE_SEED=my-private-seed docker compose up --build

# open http://localhost:8080  and run the famous 5-minute install
```

One-command end-to-end proof (builds, boots with mariadb, installs WordPress
over HTTP, verifies the running site):

```bash
SCRAMBLE_FACTORS=all SCRAMBLE_SEED=wp-all1 ./test.sh
# => RESULT: 8 passed, 0 failed
```

## Knobs

| Variable | Where | Default | Meaning |
|---|---|---|---|
| `SCRAMBLE_FACTORS` | build arg | `keywords` | `keywords,operators,symbols,syntax` or `all` |
| `SCRAMBLE_SEED`    | build arg | `wp-demo` | fixes the dialect; omit for a random one per build |
| `SCRAMBLE_ON_START`| runtime env | `true` | `true`: serve the scrambled dialect; `false`: serve vanilla (drop-in passthrough) |

The dialect is chosen **at build time** (the lexer is recompiled), so changing
`SCRAMBLE_FACTORS`/`SCRAMBLE_SEED` requires `--build`. `SCRAMBLE_ON_START` only
swaps which Apache module (scrambled vs vanilla `libphp.so`) and docroot are
used at boot, so it can flip without rebuilding.

## How it works

Multi-stage `Dockerfile`:

1. **vanilla** — the official `php:8.3-apache` build, configured exactly as
   upstream (`php -i` Configure Command) plus `mysqli`/`pdo_mysql`. Cached.
2. **scrambled** — the Rust scrambler patches the Zend scanner, `re2c` + `make`
   recompile **only** the lexer (token IDs unchanged, so the parser is
   untouched), and the scrambled `libphp.so` + CLI are installed. The vanilla
   `libphp.so`/`php` are snapshotted as `*.vanilla`; `token-map.json` is saved.
3. **wordpress** — downloads WordPress, installs the entrypoint and the PHP
   source transformer.

At container start (`docker-entrypoint.sh`), with `SCRAMBLE_ON_START=true`:
the scrambled Apache module is activated, `/wordpress` is deep-copied to
`/var/www/html`, and **every** `.php` is rewritten into the build dialect by
`ee-transform.php` running under the snapshotted **vanilla** `php.vanilla`
(vanilla tokenization is required to read the original source). The mounted
`/wordpress` is never mutated. With `SCRAMBLE_ON_START=false` the vanilla module
serves `/wordpress` directly — a true drop-in replacement.

## Scrambling mechanisms demonstrated

All four factors run together on real WordPress:

| Factor | Renames | Example (`?>` → `^,`, `->` → `~~`, …) |
|---|---|---|
| keywords  | 69 language keywords incl. `function`, `echo`, `die`/`exit`, `yield` | `function` → `adgryb2ae` |
| operators | 34 multi-char operators incl. `->`, `::`, `===`, `=>`, `&&` | `->` → `~~` |
| symbols   | 16 single-char symbols incl. curly braces `{ }`, parens `( )`, `;` `,` | `{` → `^+`, `;` → `:|` |
| syntax    | the close tag `?>` | `?>` → `^,` |

Constructs that the Zend **scanner/compiler** recognises by hard-coded C or a
literal-string check (not a renameable grammar rule) are intentionally left in
their literal form by the transformer, so the scrambled interpreter still
accepts them: the open tag `<?php`, casts `(int)`/`(array)`/…, and every token
of a *simple* string interpolation (`"$wpdb->options"`, `"$a[-1]"`,
`"$a[key]"`, `"$o?->p"`, also in heredocs and backticks). A `//`/`#` comment
that ends at a close tag is rewritten as an equivalent `/* */` comment (line
numbers preserved).

Keywords vs identifiers: the transformer tokenizes with `TOKEN_PARSE`, so the
vanilla parser decides which words are keywords. A keyword used as a name
(`function list()`, `Foo::new()`, `Foo::class`, `$x->class`, `const IF`, named
argument `f(array: 1)`) is emitted literally; the scrambled lexer, whose
keyword rules were renamed, lexes the literal word as an ordinary identifier.

Besides renaming rules, the scrambler patches the few places where the scanner
or engine embeds a renamed lexeme in *context* (see `patch_lookahead_rules`
and `patch_internal_default_values` in `scrambler/src/main.rs`):
`enum` vs a class named `Enum` (`extends`/`implements` lookahead), the
`&...$args` by-ref variadic lookahead, `"${name}"`, the `{TOKENS}` class used by
the string var-offset state, the close tag's line counting, and the default
values of internal-function parameters, which the engine compiles from source
strings at runtime (`htmlspecialchars($s, double_encode: false)`). See
[`../../scrambled-php/RESULTS.md`](../../scrambled-php/RESULTS.md) for the full
table and the reasoning behind each.

## What `test.sh` proves

CI runs it on every PR and, on `main`, **before** the image
is pushed (the push step only runs if both runs below pass). Bodies are checked,
never just HTTP status, because PHP parse/fatal errors render with HTTP 200.

**Scrambled run** (`SCRAMBLE_FACTORS=all SCRAMBLE_ON_START=true SELFTEST=1`):

- *Success suite* — the WP installer completes (`Success!`); the front page
  renders the site title, the PHP-generated `generator` meta and the first post;
  `?p=1` renders the post's title and content; REST `/wp/v2/posts` returns it as
  JSON; logging in renders the wp-admin Dashboard for the admin user (all with
  a `WORDPRESS_CONFIG_EXTRA` snippet set, which wp-config.php evals); no body
  contains `Parse error` / `Fatal error` / PHP warnings, and the logs have no fatals.
- *Protection invariants* — the image defaults to `SCRAMBLE_ON_START=true`,
  Apache runs the scrambled `libphp.so`, the docroot is transformed, and the
  entrypoint transformed >1000 files with 0 failures.
- *Negative suite* — vanilla PHP payloads printing the computed marker
  `"INJ"."ECTED"` are planted one at a time in the docroot, `wp-content/uploads`,
  `wp-content/mu-plugins` (auto-included by WordPress) and appended to the active
  theme's `functions.php` (included by WordPress). `INJECTED` must not appear in
  any response; afterwards the site must be healthy again.
- *Selftest* — the transformed docroot is overwritten with the untransformed
  sources; the success suite must then **fail** (proves it detects broken transforms).

**Unscrambled control run** (`SCRAMBLE_ON_START=false`): the success suite must
pass (vanilla passthrough works) and the negative suite must see `INJECTED` in
**all** probe responses (proves the negative suite can fail).

```bash
SCRAMBLE_FACTORS=all SCRAMBLE_SEED=wp-all1 SELFTEST=1 ./test.sh   # => RESULT: 14 passed, 0 failed
SCRAMBLE_FACTORS=all SCRAMBLE_SEED=wp-all1 SCRAMBLE_ON_START=false ./test.sh   # => 9 passed
```

## Differential testing of the dialect (`difftest/`)

Vanilla PHP is the oracle: a program run under vanilla PHP and the same program
transformed and run under the scrambled PHP, **at the same path**, must produce
identical stdout, stderr and exit code. Everything runs inside the built image
(`php.vanilla` and the scrambled `php` side by side).

| Suite | What | Where it runs |
|---|---|---|
| `cases.sh` | Regression corpus `difftest/cases/`: one minimized repro per bug found (`bugNN_*.php`) plus torture tests (every interpolation form, heredoc/nowdoc edges, keywords as names, enums/attributes/readonly, named args, first-class callables, nullsafe, spread, alternate syntax and inline HTML, `declare`, `goto`, `__halt_compiler`, casts with spaces, namespaces, all internal-function default values, ...), each with its expected vanilla output. Also checks that vanilla still produces `.expect` and that the *untransformed* source does not run under the dialect. | every PR (required job) |
| `zend-diff.sh` | PHP 8.3's own language tests: `Zend/tests`, `tests/lang`, `ext/tokenizer/tests` (4,622 runnable `.phpt` cases; 120 skipped by `--SKIPIF--`/missing extension/SAPI-only sections). Runtime differential (nondeterministic tests are detected by running vanilla twice and excluded) plus an **opcode differential**: every case is compiled, not run, by both interpreters with the opcache opcode dump enabled and the dumps must be identical. Mismatches must be listed in `zend-known-divergences.txt` (all by design, see Limitations). | every PR (required job) |
| `corpus-diff.sh` | Compile differential over a real PHP tree: `php -l` must accept every transformed file whose original passes, and the opcode dumps must be identical. | WordPress core on every PR; latest WordPress + WooCommerce, Yoast SEO, Jetpack, Elementor, Contact Form 7, Akismet + 2 block themes weekly |
| `wp-plugins.sh` | Boots that WordPress + plugins in both modes, activates every plugin through wp-admin, seeds a WooCommerce product, requests 48 front-end/admin/REST pages and compares status, title, PHP errors in bodies and the PHP error log. | weekly (`scrambled-difftest-full.yml`) |
| `wp-phpunit.sh` | WordPress's own PHPUnit suite (wordpress-develop, PHPUnit and vendor deps transformed too) vs a vanilla run. | manual (see results below) |

```bash
docker build --target wordpress --build-arg SCRAMBLE_FACTORS=all -t sw .
docker run --rm -v "$PWD/difftest:/difftest:ro" sw /difftest/cases.sh          # => RESULT: 33 passed, 0 failed
docker run --rm -v "$PWD/difftest:/difftest:ro" -v /tmp/z:/results sw /difftest/zend-diff.sh
docker run --rm -e CORPUS=/usr/src/wordpress -v "$PWD/difftest:/difftest:ro" -v /tmp/c:/results sw /difftest/corpus-diff.sh
# add a case: write difftest/cases/NAME.php, then regenerate expectations from vanilla
docker run --rm -v "$PWD/difftest:/difftest" sw /difftest/cases.sh --update   # review the .expect diff!
```

## Limitations (by design)

The dialect applies to source **transformed at container start**. Anything that
produces or inspects PHP source at runtime sees the difference:

* **`eval()` of vanilla strings** fails with a ParseError. The transformer
  rewrites code, never string contents. This is the injection defense working
  (an `eval`'d payload is exactly what must not run). Code that evals at
  runtime must build its source in the dialect. The one place the *engine*
  compiles source, internal-function default values, is translated by the
  patched interpreter. The operator-supplied `WORDPRESS_CONFIG_EXTRA`, which
  `wp-config.php` evals, is translated by the entrypoint.
* **PHP files written or downloaded at runtime** are vanilla until the next
  container start re-transforms the docroot. This covers plugins/themes
  installed or updated from wp-admin, language packs (WordPress 6.5+ stores
  translations as `.l10n.php` files that it `include`s), caches that
  `var_export` PHP to disk, and stream wrappers that serve source.
  Pre-install plugins/themes/languages in `/wordpress` and restart instead
  (in WordPress, also set `DISALLOW_FILE_MODS`).
* **Code that tokenizes or reads PHP source**: `token_get_all()`/`PhpToken`
  (they use the scrambled lexer, so vanilla source tokenizes differently),
  `highlight_file()`/`php_strip_whitespace()`, and regexes over a file's own
  source. `__COMPILER_HALT_OFFSET__` is correct for the transformed file (the
  data after `__halt_compiler();` is byte-identical) but its numeric value
  differs.
* **Lexer ini settings** must match between transform and serve time:
  `short_open_tag` (the image default, On, is used for both) and
  `zend.multibyte` with a non-ASCII-compatible script encoding.
* Code generators in test tooling (PHPUnit mock objects and process isolation
  both `eval`/run generated vanilla source) do not work under the dialect.
* Memory accounting differs slightly (`memory_get_usage()`, the exact byte count
  in "Allowed memory size exhausted" messages) because transformed source is
  larger.

### Results (PHP 8.3.38, WordPress 6.7.1 image; full numbers in the PR)

* Regression corpus: 33/33 (21 torture cases, 12 minimized repros). Before the
  fixes, 9 of the 21 torture cases and 12 of 12 repros failed.
* PHP language tests: 4,476 of 4,619 deterministic cases identical at runtime
  (before: 4,351), 4,618 of 4,622 identical opcode dumps (before: 4,163; the
  remaining 4 are `__COMPILER_HALT_OFFSET__` values). Same result with two other
  seeds; with `SCRAMBLE_FACTORS=keywords` a subset of the same divergences. All 143 runtime mismatches are the
  categories above: 85 `eval`, 36 tokenizer, 5 halt offset, 4 `zend.multibyte`,
  3 highlight/strip, 3 memory accounting, 3 runtime-generated files, 2 stream
  wrapper sources, 2 `short_open_tag`.
* Real-world compile differential (WordPress 7.2 + 6.7.1 core, six plugins, two
  block themes; 13,609 files): 13,609 identical opcode dumps, 0 lint
  regressions (before: 5,395 identical, 6 files no longer parsed).
* Live plugins: all six activate; 48 pages identical in both modes; no
  scrambled-only PHP log lines.
* WordPress PHPUnit suite (6.7.1, 24,698 tests): every outcome that differs
  (310) is in a category above: PHPUnit mock objects 139 (+57 follow-on
  failures from fixture directories those tests leave behind), PHPUnit process
  isolation 43, tests that read WordPress source with regexes 62, tests that
  write PHP files and include them 9.
