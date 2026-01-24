# WordPress with Encrypted-Execution PHP - Testing Status

## Current Status: ⚠️ BLOCKED

The WordPress Docker image successfully builds but **cannot run WordPress properly** because the encrypted-execution PHP 8.5 base image is missing required WordPress extensions.

## Build Status

✅ **Docker Image Builds Successfully**
- `latest/php8.5/apache` builds without errors
- Uses `ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest` as base
- WordPress 6.9 files are correctly downloaded and installed

## Missing PHP Extensions

❌ **Required WordPress Extensions NOT Present:**

The encrypted-execution PHP 8.5 image currently only includes basic PHP core modules. WordPress requires the following extensions that are **currently missing**:

| Extension | Purpose | Status |
|-----------|---------|--------|
| `mysqli` | MySQL database connectivity | ❌ Missing |
| `gd` | Image manipulation (thumbnails, resizing) | ❌ Missing |
| `intl` | Internationalization support | ❌ Missing |
| `bcmath` | Arbitrary precision math | ❌ Missing |
| `exif` | Image metadata reading | ❌ Missing |
| `zip` | Plugin/theme installation | ❌ Missing |
| `imagick` | Advanced image processing (PECL) | ❌ Missing |

### Extensions Currently Available

The encrypted-execution PHP image includes:
```
Core, ctype, curl, date, dom, fileinfo, filter, hash, iconv, json, lexbor,
libxml, mbstring, mysqlnd, openssl, pcre, PDO, pdo_sqlite, Phar, posix,
random, readline, Reflection, session, SimpleXML, SPL, sqlite3, standard,
tokenizer, uri, xml, xmlreader, xmlwriter, Zend OPcache, zlib
```

## Impact

Without these extensions, WordPress will:
- ❌ Fail to connect to MySQL database (no `mysqli`)
- ❌ Unable to generate thumbnails or process images (no `gd`)
- ❌ Cannot install plugins/themes (no `zip`)
- ❌ Miss internationalization features (no `intl`)
- ❌ Lack image metadata support (no `exif`, no `imagick`)

## Solution Required

### Option 1: Update Encrypted-Execution PHP Build (Recommended)

Modify `/Users/archisgore/github/encrypted-execution/php/8.5/bookworm/apache/Dockerfile` to include WordPress extensions during PHP compilation:

```dockerfile
./configure \
    --build="$gnuArch" \
    --with-config-file-path="$PHP_INI_DIR" \
    --with-config-file-scan-dir="$PHP_INI_DIR/conf.d" \
    # ... existing options ...
    \
    # Add WordPress-required extensions
    --enable-bcmath \
    --enable-exif \
    --enable-gd \
    --with-avif \
    --with-freetype \
    --with-jpeg \
    --with-webp \
    --enable-intl \
    --with-mysqli=mysqlnd \
    --with-pdo-mysql=mysqlnd \
    --enable-zip \
```

Then install additional dependencies:
```dockerfile
RUN apt-get install -y \
    libavif-dev \
    libfreetype6-dev \
    libicu-dev \
    libjpeg-dev \
    libmagickwand-dev \
    libpng-dev \
    libwebp-dev \
    libzip-dev
```

And install imagick via PECL:
```dockerfile
RUN pecl install imagick-3.8.1 && docker-php-ext-enable imagick
```

### Option 2: Create WordPress-Specific PHP Image

Create a separate Dockerfile that builds on encrypted-execution PHP and adds WordPress extensions:
```dockerfile
FROM ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest

# Install WordPress PHP extension dependencies
RUN cd $PHP_SRC_PATH && \
    ./configure --with-mysqli --enable-gd ... && \
    make && make install
```

## Testing Commands

### Check Available PHP Extensions
```bash
docker run --rm ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest php -m
```

### Check for WordPress Extensions
```bash
docker run --rm ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest \
    php -m | grep -E "(mysqli|gd|intl|bcmath|exif|zip|imagick)"
```

Expected output: (currently empty - all missing)

### Build WordPress Image
```bash
cd /Users/archisgore/github/encrypted-execution/wordpress/latest/php8.5/apache
docker build -f Dockerfile.simple -t wordpress-encrypted:test .
```

### Test WordPress (will fail without extensions)
```bash
cd /Users/archisgore/github/encrypted-execution/wordpress/test
docker-compose up
# Visit http://localhost:8080 - will show database connection errors
```

## Next Steps

1. ✅ Update encrypted-execution PHP build to include WordPress extensions
2. ⏳ Rebuild and publish encrypted-php8.5-apache-debian:latest image
3. ⏳ Test WordPress installation and basic functionality
4. ⏳ Test with both scrambled and non-scrambled modes
5. ⏳ Update GitHub Actions workflows
6. ⏳ Create comprehensive test suite

## Files Modified

- `/Users/archisgore/github/encrypted-execution/wordpress/versions.json` - PHP 8.5 only
- `/Users/archisgore/github/encrypted-execution/wordpress/Dockerfile.template` - Use encrypted base images
- `/Users/archisgore/github/encrypted-execution/wordpress/latest/php8.5/apache/Dockerfile` - Generated from template
- `/Users/archisgore/github/encrypted-execution/wordpress/latest/php8.5/apache/Dockerfile.simple` - Simplified version without extension installation

## Branch

`upgrade-to-php8.5` - https://github.com/encrypted-execution/wordpress/tree/upgrade-to-php8.5

## References

- WordPress PHP requirements: https://make.wordpress.org/hosting/handbook/handbook/server-environment/#php-extensions
- Encrypted-execution PHP repository: `/Users/archisgore/github/encrypted-execution/php`
- WordPress repository: `/Users/archisgore/github/encrypted-execution/wordpress`
