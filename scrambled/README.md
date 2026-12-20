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
accepts them: the open tag `<?php`, casts `(int)`/`(array)`/…, the `::class`
magic constant, `->` inside *simple* string interpolation (`"$wpdb->options"`),
and the `?>` that ends a `//`/`#` comment. See
[`../../scrambled-php/RESULTS.md`](../../scrambled-php/RESULTS.md) for the full
table and the reasoning behind each.

## What `test.sh` proves

CI runs it on every PR touching `scrambled/` and, on `main`, **before** the image
is pushed (the push step only runs if both runs below pass). Bodies are checked,
never just HTTP status, because PHP parse/fatal errors render with HTTP 200.

**Scrambled run** (`SCRAMBLE_FACTORS=all SCRAMBLE_ON_START=true SELFTEST=1`):

- *Success suite* — the WP installer completes (`Success!`); the front page
  renders the site title, the PHP-generated `generator` meta and the first post;
  `?p=1` renders the post's title and content; REST `/wp/v2/posts` returns it as
  JSON; logging in renders the wp-admin Dashboard for the admin user; no body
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
