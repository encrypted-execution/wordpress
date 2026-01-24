# Action Plan: Enable WordPress on Encrypted-Execution PHP

## Current Situation

✅ **Completed:**
1. WordPress repository updated to PHP 8.5 only
2. WordPress repository updated to Apache variant only
3. WordPress 6.9 with latest dependencies
4. Docker image builds successfully
5. Testing infrastructure created
6. Blocker identified and documented

❌ **Blocker:**
- Encrypted-execution PHP 8.5 image lacks WordPress-required extensions
- WordPress **cannot run** without these extensions

## Required Actions

### 1. Update Encrypted-Execution PHP Build ⚠️ CRITICAL

**Location:** `/Users/archisgore/github/encrypted-execution/php/8.5/bookworm/apache/Dockerfile`

**Required Changes:**

#### A. Add Extension Dependencies (before PHP build)
```dockerfile
RUN set -eux; \
	savedAptMark="$(apt-mark showmanual)"; \
	apt-get update; \
	apt-get install -y --no-install-recommends \
		# WordPress required dependencies
		libavif-dev \
		libfreetype6-dev \
		libicu-dev \
		libjpeg-dev \
		libmagickwand-dev \
		libpng-dev \
		libwebp-dev \
		libzip-dev \
	; \
	# ... rest of build
```

#### B. Update PHP Configure Flags
Find the `./configure` section and add:
```dockerfile
./configure \
	--build="$gnuArch" \
	# ... existing flags ...
	\
	# WordPress required extensions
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
	\
	# ... rest of configure
```

#### C. Install imagick PECL Extension (after PHP install)
```dockerfile
RUN set -eux; \
	pecl install imagick-3.8.1; \
	docker-php-ext-enable imagick; \
	rm -r /tmp/pear
```

### 2. Rebuild and Publish Image

**Location:** `/Users/archisgore/github/encrypted-execution/php/8.5/bookworm/apache/`

```bash
cd /Users/archisgore/github/encrypted-execution/php/8.5/bookworm/apache
docker build -t ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest .
docker push ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest
```

### 3. Verify Extensions

```bash
docker run --rm ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:latest \
	php -m | grep -E "(mysqli|gd|intl|bcmath|exif|zip|imagick)"
```

Expected output:
```
bcmath
exif
gd
imagick
intl
mysqli
zip
```

### 4. Test WordPress - Non-Scrambled Mode

```bash
cd /Users/archisgore/github/encrypted-execution/wordpress/test
docker-compose down -v
docker-compose up -d

# Wait for MySQL to be ready
sleep 10

# Visit http://localhost:8080
# Should see WordPress installation screen
```

**Expected:** WordPress installation wizard loads successfully

### 5. Test WordPress - Scrambled Mode

Update `test/docker-compose.yml`:
```yaml
wordpress:
  environment:
    SCRAMBLE_ON_START: "true"
    # ... other env vars
```

```bash
docker-compose down -v
docker-compose up -d
# Visit http://localhost:8080
```

**Expected:** WordPress installation wizard loads with scrambled PHP

### 6. Update GitHub Actions

The existing GitHub Actions should work once the base image has WordPress extensions:

**.github/workflows/ci.yml** - Uses bashbrew to auto-generate builds (should work as-is)

**.github/workflows/verify-templating.yml** - Verifies templates are applied (already working)

**Optional:** Add WordPress functional test workflow:

```yaml
name: Test WordPress

on:
  pull_request:
  push:
    branches: [main]

jobs:
  test-wordpress:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Build WordPress Image
        run: |
          cd latest/php8.5/apache
          docker build -t wordpress-test:latest .

      - name: Test PHP Extensions
        run: |
          docker run --rm wordpress-test:latest php -m | grep mysqli
          docker run --rm wordpress-test:latest php -m | grep gd
          docker run --rm wordpress-test:latest php -m | grep intl

      - name: Start WordPress
        run: |
          cd test
          docker-compose up -d
          sleep 30

      - name: Check WordPress Health
        run: |
          curl -f http://localhost:8080 || exit 1
```

### 7. Final Verification Checklist

- [ ] PHP extensions present: `mysqli`, `gd`, `intl`, `bcmath`, `exif`, `zip`, `imagick`
- [ ] WordPress installation screen loads
- [ ] Database connection succeeds
- [ ] Image upload works (tests `gd`, `exif`)
- [ ] Plugin installation works (tests `zip`)
- [ ] Works in non-scrambled mode (`SCRAMBLE_ON_START=false`)
- [ ] Works in scrambled mode (`SCRAMBLE_ON_START=true`)
- [ ] GitHub Actions pass

## Timeline

1. **Day 1:** Update PHP Dockerfile with WordPress extensions
2. **Day 1:** Rebuild and publish encrypted-php8.5-apache-debian:latest
3. **Day 2:** Test WordPress non-scrambled mode
4. **Day 2:** Test WordPress scrambled mode
5. **Day 3:** Update GitHub Actions if needed
6. **Day 3:** Merge to main branch

## Risk Mitigation

**Risk:** PHP recompilation might break existing functionality

**Mitigation:**
- Tag current image as `:pre-wordpress` before rebuilding
- Test existing examples/apps after adding extensions
- Can rollback if issues occur

**Risk:** Scrambled mode might not work with WordPress

**Mitigation:**
- Test thoroughly in both modes
- Document any limitations found
- May need adjustments to scrambler for WordPress-specific patterns

## Success Criteria

✅ WordPress installs successfully
✅ All required PHP extensions present
✅ Works in both scrambled and non-scrambled modes
✅ GitHub Actions workflows pass
✅ Documentation updated
✅ Changes merged to main branch

## Notes

- The WordPress Dockerfile template is already correct - it just needs a proper base image
- No changes to WordPress repository needed once PHP image is updated
- This approach maintains the encrypted-execution architecture - WordPress code can still be scrambled
