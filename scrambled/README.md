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

`SCRAMBLE_FACTORS=all` on independent seeds (`wp-all1`, `wp-all2-xyz`): the WP
installer completes under the dialect; the front page returns HTTP 200 with the
right title and no PHP errors; `wp-login.php`/`wp-admin` and the REST API serve;
and container logs contain zero `PHP Fatal`/`Parse error`. 1249 PHP files are
transformed per boot with 0 failures.

It also asserts the protection itself (these would have caught an image that
silently serves vanilla PHP while WordPress still "works"):

- the image's default is `SCRAMBLE_ON_START=true` (a plain `docker run` is protected);
- Apache is running the scrambled `libphp.so`, and the docroot PHP differs from
  the vanilla source; the entrypoint log reports >1000 files transformed, 0 failures;
- **negative control:** a vanilla `.php` dropped into the docroot is rejected with
  a parse error and does not execute. That is the defense: code not written in
  this build's dialect does not run.

CI also runs `SCRAMBLE_ON_START=false ./test.sh` to prove the (unprotected)
vanilla passthrough still serves WordPress.
