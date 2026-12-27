[![pr-validation](https://github.com/encrypted-execution/wordpress/actions/workflows/pr-validation.yml/badge.svg)](https://github.com/encrypted-execution/wordpress/actions/workflows/pr-validation.yml)
[![publish](https://github.com/encrypted-execution/wordpress/actions/workflows/publish.yml/badge.svg)](https://github.com/encrypted-execution/wordpress/actions/workflows/publish.yml)
[![difftest-full](https://github.com/encrypted-execution/wordpress/actions/workflows/difftest-full.yml/badge.svg)](https://github.com/encrypted-execution/wordpress/actions/workflows/difftest-full.yml)

# WordPress on Encrypted Execution PHP

A drop-in for the official [`wordpress:php8.5-apache`](https://hub.docker.com/_/wordpress/)
image whose PHP interpreter only understands a **private dialect of PHP, generated
for each container** when it first starts. At start-up WordPress core, your
plugins and your themes are rewritten into that dialect. Untransformed PHP that
later reaches the parser, such as an uploaded web shell or an `eval`'d payload,
is rejected before it runs. Code written for one container is rejected by every
other container, including another container of the same image. Source that the
operator deliberately adds to `/var/www/html` is trusted and transformed on
restart: this is source-level lexical binding, not cryptographic authorization or
proof of who wrote a file.

`ghcr.io/encrypted-execution/wordpress:php8.5-apache` is
[docker-library/wordpress `latest/php8.5/apache`](https://github.com/docker-library/wordpress/tree/master/latest/php8.5/apache)
built `FROM` [`ghcr.io/encrypted-execution/php:8.5-apache`](https://github.com/encrypted-execution/php),
the encrypted-execution counterpart of `php:8.5-apache`. Same environment
variables, same `/var/www/html` volume, same port 80.

This is a moving-target / code-diversity defense against code injection, not a
confidentiality boundary (see [Limitations](#limitations)).

The protection comes entirely from the PHP image underneath:
[encrypted-execution/php](https://github.com/encrypted-execution/php#why-php-a-reference-implementation)
is the reference implementation of the technique (lexical dialects,
entry-point traps, per-container dialects, transformation of trusted code), and
this repository shows it holding up on a large real application. The same idea
extends to ISAs, ABIs and kernels, and, as future work, to per-site JavaScript
dialects in a browser for closed-loop systems.

## Defaults: everything on

This image turns on **every** scrambling layer the PHP image offers, so it
shows the full defense in a real application:

| Layer | Variable (default) | What it does | Opt out |
|---|---|---|---|
| Lexical dialect | `SCRAMBLE_FACTORS=all` | keywords, operators, symbols and the close tag are respelled | a subset, e.g. `keywords,operators` |
| Per-container dialect | `SCRAMBLE_DIALECT=per-container` | a fresh dialect for each container, at its first start | `baked` (the image's own, shared) |
| Secret open tags | `SCRAMBLE_OPEN_TAG=true` | a vanilla `<?php` / `<?=` file is trapped at its open tag and logged | `false` |
| Scrambled grammar | `SCRAMBLE_GRAMMAR=true` | the dialect has its own statement order: vanilla-order code does not parse even in the dialect's spelling ([how](https://github.com/encrypted-execution/php/blob/main/engine/docs/grammar-scrambling.md)) | `false` |

A layer is fixed when a container first builds its dialect. To change one,
recreate the container: a restart keeps the dialect, and a container whose
dialect lacks a layer you then ask for refuses to start. The log shows what is
active:

```
[encrypted-execution] per-container dialect built in 5.3s
[encrypted-execution] open tags: secret (this dialect's own <?php / <?=)
[encrypted-execution] grammar: scrambled (15 constructs in this dialect's own order)
```

Archived CI cost measurements on GitHub `ubuntu-latest` amd64 and
`ubuntu-24.04-arm` (4 CPUs, `tests/test.sh` `TIMING` lines). They document the
stated runs, not a new benchmark at every source revision:

| Layers | Runner | Dialect build | WordPress transform (1,686 files) | `compose up` to HTTP ready |
|---|---|---|---|---|
| lexical only (`SCRAMBLE_OPEN_TAG=false SCRAMBLE_GRAMMAR=false`) | amd64 | 9.7 s | 2.3 s | 20 s |
| + secret open tag (`SCRAMBLE_GRAMMAR=false`) | amd64 | 9.8 s | 2.3 s | 20 s |
| **everything on (default)** | amd64 | 10.6 s | 5.5 s | 31 s |
| lexical only | arm64 | 6.5 s | 1.3 s | 16 s |
| + secret open tag | arm64 | 6.6 s | 1.4 s | 16 s |
| **everything on (default)** | arm64 | 6.9 s | 3.3 s | 27 s |

The dialect build happens only at a container's first start (restarts reuse the
dialect); the WordPress transform runs at every start. The transformed grammar
compiles to the same AST and opcodes as vanilla PHP. CI checks output and
business behavior; it does not measure or claim byte-for-byte request latency,
and scanner/source-size costs are not inferred to be zero from opcode identity.

WordPress keeps `display_errors = Off` and `log_errors = On` (upstream's
`error-logging.ini`; CI checks it under the scrambled Apache module). A parse
error therefore goes to the container log, where it is a detection signal, and
is never shown to a visitor: an error message would reveal part of the dialect
(see [error messages](https://github.com/encrypted-execution/php/blob/main/engine/docs/grammar-scrambling.md#81-error-messages)).

## Quick start

```bash
docker network create ee-wp
docker run -d --name ee-wp-db --network ee-wp \
  -e MARIADB_DATABASE=wordpress -e MARIADB_USER=wordpress \
  -e MARIADB_PASSWORD=wordpress -e MARIADB_RANDOM_ROOT_PASSWORD=1 \
  mariadb:11
docker run -d --name ee-wp --network ee-wp -p 8080:80 \
  -e WORDPRESS_DB_HOST=ee-wp-db -e WORDPRESS_DB_USER=wordpress \
  -e WORDPRESS_DB_PASSWORD=wordpress -e WORDPRESS_DB_NAME=wordpress \
  -v ee-wp-html:/var/www/html \
  ghcr.io/encrypted-execution/wordpress:php8.5-apache

# first start: builds this container's dialect (~5-15 s) and transforms WordPress
until curl -fs -o /dev/null http://localhost:8080/wp-admin/install.php; do sleep 2; done
docker logs ee-wp 2>&1 | grep -E 'built in|fingerprint|open tags|grammar|app: Transformed'
```

```
[encrypted-execution] per-container dialect built in 5.3s
[encrypted-execution] dialect fingerprint: 6cf732c0956191b2
[encrypted-execution] open tags: secret (this dialect's own <?php / <?=)
[encrypted-execution] grammar: scrambled (15 constructs in this dialect's own order)
[encrypted-execution]   app: Transformed 1686 PHP file(s), 0 failure(s)
```

Open <http://localhost:8080> and run the usual WordPress installer. Images are
published for `linux/amd64` and `linux/arm64`.

### See the defense work

```bash
# what Apache serves: WordPress rewritten into this container's dialect
docker exec ee-wp tail -n 1 /var/www/scrambled/index.php

# an attacker drops a vanilla PHP web shell into uploads
docker exec ee-wp sh -c 'echo "<?php echo \"pw\" . \"ned-\" . (6*7);" > /var/www/scrambled/wp-content/uploads/shell.php'
curl -s -w ' HTTP %{http_code}\n' http://localhost:8080/wp-content/uploads/shell.php
docker logs ee-wp 2>&1 | grep -m1 'PHP Parse error'

# WordPress keeps working
curl -s http://localhost:8080/wp-admin/install.php | grep -o '<title>[^<]*'
```

```
kyeax6y4h __DIR__ . '/wp-blog-header.php'|,                  <- yours will differ
 HTTP 500                                                    <- "pwned-42" is never printed
[...] PHP Parse error:  syntax error, unexpected double-quoted string "pw" in /var/www/html/wp-content/uploads/shell.php on line 1
<title>WordPress &rsaquo; Installation
```

Clean up:

```bash
docker rm -f ee-wp ee-wp-db && docker volume rm ee-wp-html && docker network rm ee-wp
```

### docker compose

```yaml
# docker-compose.yml
services:
  wordpress:
    image: ghcr.io/encrypted-execution/wordpress:php8.5-apache
    restart: always
    ports:
      - "8080:80"
    environment:
      WORDPRESS_DB_HOST: db
      WORDPRESS_DB_USER: wordpress
      WORDPRESS_DB_PASSWORD: wordpress
      WORDPRESS_DB_NAME: wordpress
    volumes:
      - wordpress:/var/www/html
    depends_on:
      db:
        condition: service_healthy

  db:
    image: mariadb:11
    restart: always
    environment:
      MARIADB_DATABASE: wordpress
      MARIADB_USER: wordpress
      MARIADB_PASSWORD: wordpress
      MARIADB_RANDOM_ROOT_PASSWORD: '1'
    volumes:
      - db:/var/lib/mysql
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 5s
      retries: 30

volumes:
  wordpress:
  db:
```

```bash
docker compose up -d
until curl -fs -o /dev/null http://localhost:8080/wp-admin/install.php; do sleep 2; done
# open http://localhost:8080
```

## Tags

Names mirror the upstream `wordpress` image (`wordpress:7.2.0-php8.5-apache`
becomes `ghcr.io/encrypted-execution/wordpress:7.2.0-php8.5-apache`):

| Tags | WordPress | PHP | Variant | Dockerfile |
|---|---|---|---|---|
| `7.2.0-php8.5-apache`, `7.2-php8.5-apache`, `7-php8.5-apache`, `php8.5-apache`, `php8.5`, `latest` | 7.2 | 8.5 ([`ghcr.io/encrypted-execution/php:8.5-apache`](https://github.com/encrypted-execution/php)) | Apache (mod_php), Debian trixie | [`latest/php8.5/apache/Dockerfile`](latest/php8.5/apache/Dockerfile) |

Every publish also pushes an immutable `<full-git-sha>-<full-base-sha256-hex>`
provenance tag (plus `-amd64` / `-arm64`), identifying both source and base. A
base update therefore cannot overwrite an earlier commit's image. Publication
reuses an existing single-arch tag only when architecture, execution config
(including environment, exposed ports and user), labels and ordered
uncompressed layers match the tested image, and reuses a
multi-arch tag only when both children are the expected registry manifests;
otherwise it refuses the write. These semantic checks intentionally do not
require Buildx's local export digest to equal GHCR's canonical registry digest.
The base image and source revision are also recorded in
`org.opencontainers.image.base.*` and `org.opencontainers.image.revision` labels:

```bash
docker buildx imagetools inspect ghcr.io/encrypted-execution/wordpress:php8.5-apache \
  --format '{{json .Image}}' | jq '.["linux/amd64"].config.Labels'
```

The WordPress 7.2 archive build is pinned to SHA-256
`acacf7a3a824549863e0815ad0f6b2733af8e57483957d44144bf1ba0fa8fc40`.
WordPress.org does not publish a SHA-256 endpoint for this archive; that digest
was independently computed after verifying the official archive against the
upstream-published SHA-1 (`c637150bf7f49be7027514ba96cc3ff5389caf40`), and the
build now verifies SHA-256 before extraction.

The image is rebuilt, re-tested and re-published whenever the base image
changes (a `php-base-updated` dispatch from the php repository, plus a daily
digest check that skips an unchanged base). Version, PHP, `latest`, and retired
legacy-name tags are **mutable aliases**, listed separately above and distinct
from the immutable provenance tags. The whole publish pipeline is serialized;
a superseded `main` push may publish its write-once provenance tags but cannot
move any shared alias over a newer revision.

## How it works

```
/var/www/html        the volume: WordPress as you know it (vanilla PHP). Trusted source:
                     what you mount, persist, back up and add plugins/themes to.
/var/www/scrambled   what Apache serves: a copy of /var/www/html transformed into this
                     container's dialect, regenerated at every start.
```

At start (`docker-ee-wordpress-entrypoint`):

1. **Upstream WordPress setup**, unmodified: the official `docker-entrypoint.sh`
   copies WordPress into `/var/www/html` if it is not there yet and writes
   `wp-config.php` from the `WORDPRESS_*` variables.
2. **The base image's entrypoint** ([encrypted-execution/php](https://github.com/encrypted-execution/php)):
   on the container's first start, generate a fresh dialect and rebuild the
   scrambled PHP CLI and Apache module for it (~5-15 s); later starts reuse it.
   Swap the scrambled interpreter in and self-check that it rejects vanilla
   PHP. Deep-copy `/var/www/html` to `/var/www/scrambled`, transform every
   `.php` file, and point Apache at the copy. The paths in `EE_APP_EXCLUDE`
   (here `wp-content/uploads`, always, and `wp-content/cache`) are not copied: the copy gets a symlink
   to the volume instead, so media persist, start-up does not grow with the
   media library, and uploads are **never** transformed: a PHP file that lands
   there stays vanilla and is rejected, also after a restart. The rest of the
   copy is then made `root:root`, directories `0755`, files `0644`: Apache and
   PHP (`www-data`) cannot create, change or delete served code. Under the
   defaults, uploads and `wp-content/cache` are the writable application-data
   exceptions; any additional operator-configured `EE_APP_EXCLUDE` paths keep
   their original ownership and modes too. `EE_SERVED_WRITABLE=true`
   in the base image keeps the source's ownership throughout the copy instead.
   Executable files in the hardened copy retain execute permission as `0755`.
   Dialect
   material (token map, scrambled binaries, build tree) is readable by root
   only.
3. **WordPress specifics** (`ee-wordpress-post-transform`):
   * checks that the served `wp-content/uploads` is that link (fail closed).
   * `DISALLOW_FILE_MODS` is set by an mu-plugin (unless your config already
     defines it): see [Plugins and themes](#plugins-and-themes).
   * `WORDPRESS_CONFIG_EXTRA` / `WORDPRESS_CONFIG_EXTRA_FILE`, which
     `wp-config.php` `eval()`s on every request, are translated into the dialect
     and stored as `root:www-data` `0640` below a `0750` parent at
     `/var/lib/encrypted-execution-wordpress/`. The original file takes
     precedence over inline config, as upstream. The persisted translation lets
     later `docker exec` PHP processes use it without world-readable environment
     dumps; other users cannot search the parent or read the snippet.
4. The requested command, normally `apache2-foreground`. Non-Apache commands
   follow the **same** install/populate, transform, post-transform, and
   config-extra path: `docker run IMAGE php ...` works on fresh and existing
   volumes. Initial entrypoint startup requires root; after startup,
   `docker exec --user www-data ... php ...` can read the translated config and
   transformed application without becoming root.

Every step fails closed: if anything goes wrong the container exits instead of
serving vanilla PHP. The vanilla interpreter stays in the image at rest, so a
derived image can `RUN docker-php-ext-install ...` or `pecl install ...` exactly
as with upstream; the extensions run under the scrambled interpreter too (CI
checks gd, mysqli, zip, intl, exif, imagick, bcmath and opcache under both the
scrambled CLI and the scrambled Apache module).

### A dialect per container

Two containers of the same image get different dialects, so the public image
does not reveal the dialect your container runs, and a payload crafted for one
container does not run in another (`docker logs <container> 2>&1 | grep fingerprint`
shows which dialect a container runs).

| Variable | Default | Meaning |
|---|---|---|
| `SCRAMBLE_DIALECT` | `per-container` | `per-container`: fresh dialect at the container's first start, kept across `docker restart`. `baked`: the dialect built into the image (faster start, shared by every container of the image and recoverable by anyone who pulls it). |
| `SCRAMBLE_SEED` | (random) | Derive the dialect from this seed: replicas behind a load balancer that set the same seed share a dialect. Keep it secret. |
| `SCRAMBLE_ON_START` | `true` | `false` serves vanilla PHP with **no protection** (debugging / comparison only; logs a loud warning). |
| `EE_APP_EXCLUDE` | `wp-content/uploads:wp-content/cache` | Paths under `/var/www/html` (`:`-separated) served from the volume as-is: not copied, not transformed, so ordinary vanilla PHP in them is rejected rather than made runnable by startup. The default two are the writable application-data exceptions; every additional path you configure is another such exception, while the rest of the served copy is root-owned and read-only to WordPress. Use it for data directories (e.g. a cache that writes no PHP). Setting it replaces the default cache entry, but your entries are always **added** to the mandatory `wp-content/uploads` exclusion; uploads cannot be dropped from the list. |
| `EE_WORDPRESS_ALLOW_FILE_MODS` | `false` | `true` removes only the application-level `DISALLOW_FILE_MODS` mu-plugin. It does **not** grant filesystem write access or recommend `EE_SERVED_WRITABLE`; the default root-owned served tree still blocks writes (see below). |
| `SCRAMBLE_FACTORS` | `all` | Lexical factors of the dialect (`keywords,operators,symbols,syntax` or `all`). |
| `SCRAMBLE_OPEN_TAG` | `true` | Secret open tags: a vanilla `<?php`/`<?=` file is trapped at its open tag and logged (`encrypted-execution: vanilla PHP open tag ... rejected`). `WORDPRESS_CONFIG_EXTRA` keeps working, and plugin, theme and page-template headers written on the open tag's line (`<?php /* Template Name: Wide */ ?>`) are still found (the transformer moves the comment to its own line and keeps every line number). `false` to opt out. See [the base image](https://github.com/encrypted-execution/php#secret-open-tags-opt-in-scramble_open_tag). |
| `SCRAMBLE_GRAMMAR` | `true` | Scrambled grammar: the dialect has its own statement structure (`if`, loops, `try`, functions, classes, closures), so code in vanilla statement order does not parse even when it is spelled in the dialect. `false` to opt out. See [grammar scrambling](https://github.com/encrypted-execution/php/blob/main/engine/docs/grammar-scrambling.md). |

### Plugins and themes

Plugins and themes in `/var/www/html/wp-content` are transformed at start and
work normally; activate and configure them in wp-admin as usual. To add or
update one, put it in the volume (or a derived image) and restart:

```bash
docker cp my-plugin ee-wp:/var/www/html/wp-content/plugins/
docker exec ee-wp chown -R www-data:www-data /var/www/html/wp-content/plugins/my-plugin
docker restart ee-wp    # same dialect; my-plugin is transformed and can be activated
```

Installing or updating code **from wp-admin** (plugins, themes, core,
translations) is disabled with `DISALLOW_FILE_MODS`: WordPress would write
vanilla PHP into the served tree at runtime, which the scrambled interpreter
rejects (by design: that is exactly what injected code looks like), and core
auto-updates would break the site. Update WordPress core by pulling a newer
image tag.

`EE_WORDPRESS_ALLOW_FILE_MODS=true` is an explicit **application-policy opt-out
only**: it omits the mu-plugin's `DISALLOW_FILE_MODS` definition. It neither
mounts anything writable nor grants `www-data` permission to modify served code;
with the defaults, the root-owned `0755` directories and `0644` files still block
those writes. Do not casually combine it with `EE_SERVED_WRITABLE`, which is a
separate, riskier opt-out from served-code filesystem hardening and is not needed
for this policy switch. Outside a deliberately writable deployment, add code to
`/var/www/html` and restart as shown above.

## What CI proves

Every pull request runs, natively on amd64 and arm64
([`pr-validation.yml`](.github/workflows/pr-validation.yml), required checks
"Full scrambled WordPress (all factors, ubuntu-latest / ubuntu-24.04-arm)"),
and every publish runs on the exact image it then pushes,
[`tests/test.sh`](tests/test.sh). It checks response bodies and logs, never just
HTTP status:

* **Success:** the installer, front page, a post, REST and the logged-in admin
  dashboard render the expected content, with `WORDPRESS_CONFIG_EXTRA` set; no
  PHP fatal/parse errors in bodies or logs.
* **Defaults: everything on.** The image's defaults are every layer
  (`SCRAMBLE_FACTORS=all`, `SCRAMBLE_DIALECT=per-container`,
  `SCRAMBLE_OPEN_TAG=true`, `SCRAMBLE_GRAMMAR=true`), and each layer is proven
  active in the running container from its token map and log: keywords,
  operators, symbols and syntax respelled; secret `<?php`/`<?=`; the grammar's
  constructs and the line directives in served files. `display_errors` is off
  under the scrambled Apache module.
* **Invariants:** a plain `docker run` is protected; Apache and the CLI run the scrambled
  builds; Apache serves the transformed copy; >1000 files transformed with 0
  failures; uploads are the persistent, untransformed volume directory (also
  when `EE_APP_EXCLUDE` is set by the user), owned by `www-data`;
  `wp-content/cache` is excluded and writable by default; the rest of the
  served tree is `root:root` with no writable or sticky bits, and `www-data`
  cannot create, modify or delete code in the docroot, plugins, mu-plugins or
  the theme; `www-data` cannot read the token map.
* **Extensions:** gd, mysqli, zip, intl, exif, imagick, bcmath and opcache are
  loaded by the scrambled CLI and the scrambled Apache module.
* **Plugins:** Hello Dolly activates from wp-admin and runs; a plugin added to
  the volume is transformed on restart, activates and runs; a plugin and two
  page templates with their header on the open tag's line
  (`<?php /* Plugin Name: ... */`, `<?php // Template Name: ... ?>`) are listed
  by `get_plugins()` / `get_page_templates()` and the plugin runs; wp-admin
  code installs are refused.
* **`WORDPRESS_CONFIG_EXTRA`** (an `if` and `define`s; the grammar reorders the
  `if`) is translated into the dialect and in effect. A separate CI-wired
  `tests/entrypoint-cli.sh` proves inline and file config on fresh/existing
  volumes, non-Apache startup, and later root/www-data `docker exec`; it also
  asserts exact `0750`/`0640` state permissions, the root startup requirement,
  no secret-bearing logs, mandatory exclusions, and served-tree hardening.
* **Injection (negative):** vanilla PHP planted in the served docroot,
  `uploads/`, `mu-plugins/` and appended to the active theme's `functions.php`
  does not execute (`INJECTED` never appears).
* **Per container:** a second container gets a different fingerprint; a payload
  transformed for container A runs in A (control) and is rejected by B with a
  parse error, and vice versa. `docker restart` keeps the dialect; uploads
  persist; a web shell in uploads is still rejected after the restart.
* **Secret open tags:** served files start with the dialect's secret tag, and
  the planted vanilla probes are trapped at their open tag with an
  `encrypted-execution: vanilla PHP open tag` line in the log.
* **Scrambled grammar:** a probe in the dialect's spelling and secret tag but
  in vanilla statement order, dropped into the docroot, does not run. Its
  parse error is in the log, and nothing is in the response. The same probe
  transformed with the grammar runs (control).
* **Opt-outs:** the full suite runs again with `SCRAMBLE_GRAMMAR=false`, and
  with `SCRAMBLE_OPEN_TAG=false SCRAMBLE_GRAMMAR=false`. Each run checks that
  the layer really is off, and records the timing.
* **The tests can fail:** the unscrambled control run must show `INJECTED` for
  every probe, and serving untransformed sources must fail the success suite
  (`SELFTEST=1`).
* **Compile differential:** every WordPress core file, transformed, compiles to
  the same opcodes under the scrambled interpreter as the original under
  vanilla PHP. The harness requires at least 1,000 core files, at least one
  vanilla lint success, nonempty comparisons, and all result artifacts; an empty
  or undersized corpus fails. `tests/grammar-seeds.sh IMAGE 40` independently
  sweeps 40 seeds × 3 core files and requires exactly 120 grammar-on in-effect
  checks and 120 exact grammar-off controls (240 seed/file assertions total).
  The control must return its exact no-grammar status and message; a
  generator/probe failure, partial count or broad substitute oracle is fatal.

Weekly ([`difftest-full.yml`](.github/workflows/difftest-full.yml)): the compile
differential covers at least 10,000 files from the latest WordPress plus
WooCommerce, Yoast SEO, Jetpack, Elementor, Contact Form 7, Akismet and two block
themes, and records every downloaded ZIP's SHA-256 and all input image digests.
The live differential runs independent stock `wordpress:php8.5-apache`, this
image with scrambling off, and this image scrambled, so scrambling-off is not
the sole oracle. Each mode must become ready, validate installer/login response
bodies, activate exactly those six plugins, create a positive Woo product ID,
and pass representative response-body, REST JSON, product/cart, authenticated
user, plugin, and admin assertions on 17 of the exactly 50 routes exercised
per mode. Status/title/error flags for all 50 routes and normalized PHP logs
are compared, and required result files upload
with `if-no-files-found: error`. The unused, unexecuted PHPUnit convenience
script was removed. The dialect engine's own tests (a regression corpus and
PHP's language test suite) run in [encrypted-execution/php](https://github.com/encrypted-execution/php).

Run the suite locally:

```bash
docker build -t ee-wordpress:test latest/php8.5/apache
SELFTEST=1 tests/test.sh                       # every layer; RESULT must have 0 failed
SCRAMBLE_GRAMMAR=false tests/test.sh           # grammar opt-out; RESULT must have 0 failed
SCRAMBLE_GRAMMAR=false SCRAMBLE_OPEN_TAG=false tests/test.sh   # lexical only; RESULT must have 0 failed
SCRAMBLE_ON_START=false tests/test.sh          # injection-detecting control; RESULT must have 0 failed
tests/entrypoint-cli.sh ee-wordpress:test       # CLI/exec/config: RESULT: 11 entrypoint/security checks passed
tests/grammar-seeds.sh ee-wordpress:test 40     # 40 seeds × 3 files: 120 on + 120 exact off controls
```

## Limitations

The dialect applies to source transformed at container start. Anything that
produces or reads PHP source at runtime sees the difference:

* **`eval()` of vanilla strings** fails with a ParseError (an `eval`'d payload
  is exactly what must not run). `WORDPRESS_CONFIG_EXTRA` is translated for you.
* **PHP files written at runtime** (wp-admin installs, `.l10n.php` language
  packs, caches that `var_export` PHP to disk) are vanilla and do not run: add
  code to `/var/www/html` and restart instead.
* **Code that tokenizes or reads PHP source** (`token_get_all()`,
  `highlight_file()`, regexes over a file's own source) sees the dialect.
* Every start copies and transforms `/var/www/html` except the configured
  `EE_APP_EXCLUDE` data paths (seconds for WordPress plus typical plugins in the
  archived timing table above; the grammar roughly doubled transform time in
  those measurements).
* **Arbitrary file read + public source:** the token map and the scrambled
  binaries are root-only, but `www-data` must read the served (transformed)
  code to run it. An attacker who can read arbitrary files as `www-data`
  (a common class of plugin bug) can line up transformed WordPress files with
  the public WordPress source and recover most of the container's dialect,
  then craft code that parses. The dialect is per container, so that only
  works against the container whose files were read. See
  [Dialect secrecy inside the container](https://github.com/encrypted-execution/php#dialect-secrecy-inside-the-container)
  in the php README.

Details and measurements:
[encrypted-execution/php engine README](https://github.com/encrypted-execution/php/tree/main/engine).

## Deprecated: `ghcr.io/encrypted-execution/encrypted-wordpress`

The previous image name, `ghcr.io/encrypted-execution/encrypted-wordpress:latest`
(PHP 8.3, one dialect baked per build, WordPress copied from a `/wordpress`
volume), is retired. For a transition period its `:latest` tag points at the
same image as `ghcr.io/encrypted-execution/wordpress:php8.5-apache`. Switch to
the new name. **If you mounted a volume at `/wordpress`, mount it at
`/var/www/html` instead** (same contents, upstream's path); otherwise the new
image starts from a fresh copy of WordPress (the database is unaffected).

An earlier `encrypted-wordpress-php8.5-apache` image shipped without a
scrambling dictionary (it served vanilla PHP) and has been deleted.

## Upstream

This repository is a fork of [docker-library/wordpress](https://github.com/docker-library/wordpress).
`latest/php8.5/apache/docker-entrypoint.sh` is upstream's, unmodified.
`wp-config-docker.php` has one clearly marked Encrypted Execution block that
prefers its securely persisted translated config snippet and otherwise retains
upstream's environment-file/inline behavior. The Dockerfile differs only where
its header says. Thanks to the Docker community, the WordPress community and
the PHP community.

## License

GPL-2.0 (see [LICENSE](LICENSE)), as upstream. WordPress is GPL-2.0-or-later;
PHP is under the PHP License.
