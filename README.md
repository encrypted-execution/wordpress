[![pr-validation](https://github.com/encrypted-execution/wordpress/actions/workflows/pr-validation.yml/badge.svg)](https://github.com/encrypted-execution/wordpress/actions/workflows/pr-validation.yml)
[![publish](https://github.com/encrypted-execution/wordpress/actions/workflows/publish.yml/badge.svg)](https://github.com/encrypted-execution/wordpress/actions/workflows/publish.yml)
[![difftest-full](https://github.com/encrypted-execution/wordpress/actions/workflows/difftest-full.yml/badge.svg)](https://github.com/encrypted-execution/wordpress/actions/workflows/difftest-full.yml)

# WordPress on Encrypted Execution PHP

A drop-in for the official [`wordpress:php8.5-apache`](https://hub.docker.com/_/wordpress/)
image whose PHP interpreter only understands a **private dialect of PHP, generated
for each container** when it first starts. At start-up WordPress core, your
plugins and your themes are rewritten into that dialect; anything that was not,
such as an uploaded web shell, a tampered plugin file or an `eval`'d payload, is
rejected by the parser and never runs. Code written for one container is
rejected by every other container, including another container of the same image.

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
docker logs ee-wp 2>&1 | grep -E 'built in|fingerprint|app: Transformed'
```

```
[encrypted-execution] per-container dialect built in 5.0s
[encrypted-execution] dialect fingerprint: 3e89e7e8cf0f6dde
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

Every publish also pushes an immutable `<git-sha>-php8.5-apache` tag (plus
`-amd64` / `-arm64`). The base image the build used is recorded in the
`org.opencontainers.image.base.name` / `org.opencontainers.image.base.digest`
labels:

```bash
docker buildx imagetools inspect ghcr.io/encrypted-execution/wordpress:php8.5-apache \
  --format '{{json .Image}}' | jq '.["linux/amd64"].config.Labels'
```

The image is rebuilt, re-tested and re-published whenever the base image
changes (a `php-base-updated` dispatch from the php repository, plus a daily
digest check).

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
   (here always `wp-content/uploads`) are not copied: the copy gets a symlink
   to the volume instead, so media persist, start-up does not grow with the
   media library, and uploads are **never** transformed: a PHP file that lands
   there stays vanilla and is rejected, also after a restart. Dialect
   material (token map, scrambled binaries, build tree) is readable by root
   only.
3. **WordPress specifics** (`ee-wordpress-post-transform`):
   * checks that the served `wp-content/uploads` is that link (fail closed).
   * `DISALLOW_FILE_MODS` is set by an mu-plugin (unless your config already
     defines it): see [Plugins and themes](#plugins-and-themes).
   * `WORDPRESS_CONFIG_EXTRA` / `WORDPRESS_CONFIG_EXTRA_FILE`, which
     `wp-config.php` `eval()`s on every request, are translated into the dialect.
4. `apache2-foreground`.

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
| `EE_APP_EXCLUDE` | `wp-content/uploads` | Paths under `/var/www/html` (`:`-separated) served from the volume as-is: not copied, not transformed, so PHP in them does not run. Use it for data directories (e.g. a cache that writes no PHP). Your entries are **added** to `wp-content/uploads`; uploads cannot be dropped from the list. |
| `EE_WORDPRESS_ALLOW_FILE_MODS` | `false` | `true` re-enables installing/updating code from wp-admin (see below). |
| `SCRAMBLE_OPEN_TAG` | `false` | Opt-in (base image feature): the dialect also gets secret open tags, so a vanilla `<?php`/`<?=` file is trapped at its open tag and logged (`encrypted-execution: vanilla PHP open tag ... rejected`). `WORDPRESS_CONFIG_EXTRA` keeps working. **Caveat:** WordPress reads plugin and page-template headers with a regex that expects a literal `<?php`, so a header on the **same line** as the open tag (`<?php /* Template Name: Wide */ ?>`, `<?php // Plugin Name: X`) is no longer found and that template/plugin disappears from wp-admin. Put such headers on their own line (the usual docblock) before turning this on. See [the base image](https://github.com/encrypted-execution/php#secret-open-tags-opt-in-scramble_open_tag). |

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
* **Invariants:** a plain `docker run` is protected (`SCRAMBLE_ON_START=true`,
  `SCRAMBLE_DIALECT=per-container`); Apache and the CLI run the scrambled
  builds; Apache serves the transformed copy; >1000 files transformed with 0
  failures; uploads are the persistent, untransformed volume directory (also
  when `EE_APP_EXCLUDE` is set by the user), owned by `www-data`; `www-data`
  cannot read the token map.
* **Extensions:** gd, mysqli, zip, intl, exif, imagick, bcmath and opcache are
  loaded by the scrambled CLI and the scrambled Apache module.
* **Plugins:** Hello Dolly activates from wp-admin and runs; a plugin added to
  the volume is transformed on restart, activates and runs; wp-admin code
  installs are refused.
* **Injection (negative):** vanilla PHP planted in the served docroot,
  `uploads/`, `mu-plugins/` and appended to the active theme's `functions.php`
  does not execute (`INJECTED` never appears).
* **Per container:** a second container gets a different fingerprint; a payload
  transformed for container A runs in A (control) and is rejected by B with a
  parse error, and vice versa. `docker restart` keeps the dialect; uploads
  persist; a web shell in uploads is still rejected after the restart.
* **Secret open tags:** the suite runs again with `SCRAMBLE_OPEN_TAG=true`:
  everything above, plus served files start with the dialect's secret tag,
  `WORDPRESS_CONFIG_EXTRA` is in effect, and the planted vanilla probes are
  trapped at their open tag with an `encrypted-execution: vanilla PHP open
  tag` line in the log (control: unscrambled, every probe executes).
* **The tests can fail:** the unscrambled control run must show `INJECTED` for
  every probe, and serving untransformed sources must fail the success suite
  (`SELFTEST=1`).
* **Compile differential:** every WordPress core file, transformed, compiles to
  the same opcodes under the scrambled interpreter as the original under
  vanilla PHP.

Weekly ([`difftest-full.yml`](.github/workflows/difftest-full.yml)): the compile
differential over the latest WordPress plus WooCommerce, Yoast SEO, Jetpack,
Elementor, Contact Form 7, Akismet and two block themes, and a live
differential that activates every plugin and compares 48 pages and the PHP
logs between vanilla and scrambled runs. The dialect engine's own tests (a
regression corpus and PHP's language test suite) run in
[encrypted-execution/php](https://github.com/encrypted-execution/php).

Run the suite locally:

```bash
docker build -t ee-wordpress:test latest/php8.5/apache
SELFTEST=1 tests/test.sh                       # => RESULT: 35 passed, 0 failed
SCRAMBLE_ON_START=false tests/test.sh          # control => RESULT: 10 passed, 0 failed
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
* Every start copies and transforms `/var/www/html` except uploads (seconds
  for WordPress plus typical plugins).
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

This repository is a fork of [docker-library/wordpress](https://github.com/docker-library/wordpress);
`latest/php8.5/apache/docker-entrypoint.sh` and `wp-config-docker.php` are
upstream's, unmodified, and the Dockerfile differs only where its header says.
Thanks to the Docker community, the WordPress community and the PHP community.

## License

GPL-2.0 (see [LICENSE](LICENSE)), as upstream. WordPress is GPL-2.0-or-later;
PHP is under the PHP License.
