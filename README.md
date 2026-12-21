# WordPress with Encrypted-Execution PHP

[![Build, Test, and Publish](https://github.com/encrypted-execution/wordpress/actions/workflows/publish.yml/badge.svg)](https://github.com/encrypted-execution/wordpress/actions/workflows/publish.yml)

## Maintained by: [Archis Gore](https://github.com/archisgore)

WordPress on a PHP interpreter that only understands a **per-build scrambled
dialect**. At container start every WordPress `.php` file is rewritten into that
dialect; anything that was *not* rewritten — an uploaded web shell, an `eval`'d
payload, a tampered plugin file — fails to parse and never runs.

This is a moving-target / code-diversity defense, not a confidentiality
boundary. Full details: [`scrambled/README.md`](scrambled/README.md).

## Quick start (published image)

```bash
docker network create ee-wp
docker run -d --name ee-db --network ee-wp \
  -e MARIADB_DATABASE=wordpress -e MARIADB_USER=wordpress \
  -e MARIADB_PASSWORD=wordpress -e MARIADB_ROOT_PASSWORD=rootpass mariadb:11
docker run -d --name ee-wp --network ee-wp -p 8080:80 \
  -e WORDPRESS_DB_HOST=ee-db -e WORDPRESS_DB_USER=wordpress \
  -e WORDPRESS_DB_PASSWORD=wordpress -e WORDPRESS_DB_NAME=wordpress \
  ghcr.io/encrypted-execution/encrypted-wordpress:latest
# open http://localhost:8080 and run the normal WordPress install
```

Scrambling is **on by default** (`SCRAMBLE_ON_START=true`). The published image
is built with all scrambling factors (keywords, operators, symbols, close tag)
and is multi-arch (`linux/amd64` and `linux/arm64`: x86 servers, Apple Silicon,
ARM servers). Each architecture is built and passes the full test suite
natively before `:latest` moves.

### See the defense work

```bash
# WordPress source is served in the scrambled dialect ...
docker exec ee-wp grep -n wp_get_server_protocol /var/www/html/wp-includes/load.php | head -2
# ... and vanilla PHP dropped into the docroot does not execute:
docker exec ee-wp sh -c 'echo "<?php echo \"pwned-\" . (6*7);" > /var/www/html/shell.php'
curl -s http://localhost:8080/shell.php     # => Parse error ... (no "pwned-42")
```

> **Security caveat.** A *published* image bakes one dialect, and its
> transformer and `token-map.json` ship inside the image, so the dialect is
> recoverable by anyone who can pull it. Treat the published image as a demo /
> drop-in. For real protection **build your own with a private seed**:

```bash
git clone https://github.com/encrypted-execution/wordpress.git
cd wordpress/scrambled
SCRAMBLE_FACTORS=all SCRAMBLE_SEED=my-private-seed docker compose up --build
# one-command end-to-end proof (build, boot, install WP, verify protection):
SCRAMBLE_FACTORS=all SCRAMBLE_SEED=my-private-seed ./test.sh
```

`SCRAMBLE_ON_START=false` turns the image into an **unprotected** vanilla
WordPress passthrough (useful only for comparison/debugging).

## What CI proves

Every change to `scrambled/` is gated by [`scrambled/test.sh`](scrambled/test.sh)
(all factors, fresh seed), and on `main` the image is pushed only after it passes.
It checks response bodies, never just HTTP status:

- **Success:** the installer, front page, a post, REST and the logged-in admin
  dashboard render the expected PHP-generated content with no PHP errors.
- **Negative:** vanilla PHP planted in the docroot, `uploads/`, `mu-plugins/` and
  a tampered theme `functions.php` does not execute (`INJECTED` never appears).
- **The tests can fail:** an unscrambled control run must show `INJECTED` for
  every probe, and serving untransformed sources must fail the success suite.

## Legacy images (deprecated, unprotected)

The older `ghcr.io/encrypted-execution/encrypted-wordpress-php8.5-apache` image
and the `latest/`, `beta/` and `wordpress-php-base/` trees it was built from are
**superseded and provide no protection**: that image ships no scrambling
dictionary, and with `SCRAMBLE_ON_START=true` it logs
`WARNING: Dictionary file not found ... PHP files copied but NOT scrambled` and
serves vanilla PHP (injected code executes). That image has been **deleted from
GHCR** and is no longer built by CI; the legacy trees above can no longer be
built. `SOLUTION.md`, `TESTING_STATUS.md`, `ACTION_PLAN.md` and
`DELETE_OLD_IMAGES.md` describe that legacy effort.

This repository started from the [Docker Official WordPress Image](https://github.com/docker-library/wordpress);
thanks to the Docker Community for it.

## Credits

### Maintainer

**Archis Gore**
- GitHub: [@archisgore](https://github.com/archisgore)
- Repository: [encrypted-execution/wordpress](https://github.com/encrypted-execution/wordpress)

### Acknowledgments

This project builds upon the excellent work of:

- **Docker Community** - For creating and maintaining the [Docker Official WordPress Image](https://github.com/docker-library/wordpress)
- **WordPress Community** - For the amazing WordPress CMS
- **PHP Community** - For the PHP language and ecosystem

We are grateful for the solid foundation provided by these communities, which made this encrypted-execution variant possible.

## License

This project inherits the license from the upstream Docker WordPress repository.

The encrypted-execution modifications are maintained separately and are subject to their own licensing terms.

## Links

- **This Repository**: https://github.com/encrypted-execution/wordpress
- **Encrypted-Execution PHP**: https://github.com/encrypted-execution/php
- **Upstream WordPress Image**: https://github.com/docker-library/wordpress
- **WordPress**: https://wordpress.org
- **Docker Hub (Upstream)**: https://hub.docker.com/_/wordpress/

## Support

For support with:
- **Encrypted-execution features**: Open an issue in this repository
- **WordPress functionality**: Refer to [WordPress Support](https://wordpress.org/support/)
- **Docker base image**: Refer to [Docker WordPress Issues](https://github.com/docker-library/wordpress/issues)

---

**Note**: This is a specialized WordPress image for encrypted-execution use cases. For standard WordPress deployments, we recommend using the [official WordPress Docker image](https://hub.docker.com/_/wordpress/).
