# WordPress Testing

This directory contains tests for the WordPress encrypted-execution Docker image.

## Test Suite

The `test-wordpress.sh` script provides comprehensive testing for both scrambled and non-scrambled modes.

### What It Tests

**Non-Scrambled Mode (`SCRAMBLE_ON_START=false`)**:
- ✓ Creates symlink from `/var/www/html` to `/wordpress`
- ✓ Symlink points to correct target
- ✓ WordPress responds with valid HTTP status
- ✓ Response contains valid HTML (follows redirects)
- ✓ No PHP errors in response
- ✓ Response contains WordPress indicators

**Scrambled Mode (`SCRAMBLE_ON_START=true`)**:
- ✓ Deep-copies files from `/wordpress` to `/var/www/html`
- ✓ `/var/www/html` is a directory (not symlink)
- ✓ PHP files exist in `/var/www/html`
- ✓ Original files in `/wordpress` remain intact
- ✓ Files are scrambled if dictionary exists (gracefully skips if not)
- ✓ WordPress responds with valid HTTP status
- ✓ Response contains valid HTML (follows redirects)
- ✓ No PHP errors in response
- ✓ Response contains WordPress indicators

### Running Tests

```bash
cd test
./test-wordpress.sh
```

### Test Output

The script provides colored output:
- 🟢 Green: Informational messages
- ✓ Green checkmark: Test passed
- ✗ Red X: Test failed
- 🟡 Yellow: Warnings

### Example Output

```
[INFO] Starting WordPress Encrypted-Execution Tests
[INFO] =============================================
[INFO] =========================================
[INFO] Testing Non-Scrambled Mode
[INFO] =========================================
✓ '/var/www/html' is a symlink (non-scrambled mode)
✓ Symlink points to /wordpress
✓ HTTP status code: 302
✓ Response redirects to valid HTML page
✓ No PHP errors in response
✓ Response contains WordPress indicators
✓ Entrypoint created symlink as expected

[INFO] =========================================
[INFO] Testing Scrambled Mode
[INFO] =========================================
✓ '/var/www/html' is a directory (deep-copied)
✓ PHP files exist in /var/www/html (16 files)
✓ Original PHP files exist in /wordpress (15 files)
✓ Files deep-copied (scrambling skipped without dictionary)
✓ HTTP status code: 302
✓ Response redirects to valid HTML page
✓ No PHP errors in response
✓ Response contains WordPress indicators
✓ Entrypoint performed deep-copy as expected
✓ Files copied from /wordpress to /var/www/html

[INFO] =========================================
[INFO] Test Summary
[INFO] =========================================
Passed: 17
Failed: 0

[INFO] All tests passed! ✓
```

### Manual Testing

You can also test manually using Docker Compose:

**Non-Scrambled Mode:**
```bash
# Edit docker-compose.yml: SCRAMBLE_ON_START: "false"
docker-compose up -d

# Verify symlink
docker exec test-wordpress-1 ls -la /var/www/html

# Test endpoint
curl -L http://localhost:8080

# Cleanup
docker-compose down -v
```

**Scrambled Mode:**
```bash
# Edit docker-compose.yml: SCRAMBLE_ON_START: "true"
docker-compose up -d

# Verify deep-copy
docker exec test-wordpress-1 ls -la /var/www/html

# Check original files intact
docker exec test-wordpress-1 ls -la /wordpress

# Test endpoint
curl -L http://localhost:8080

# Cleanup
docker-compose down -v
```

## Test Requirements

- Docker and Docker Compose installed
- `curl` command available
- Port 8080 available

## Continuous Integration

These tests can be integrated into CI/CD pipelines:

```yaml
# Example GitHub Actions workflow
- name: Run WordPress Tests
  run: |
    cd test
    ./test-wordpress.sh
```

## Scrambling Dictionary Note

The test script validates that:
- Files are deep-copied when `SCRAMBLE_ON_START=true`
- If scrambling dictionary exists (`/var/lib/encrypted-execution/token-map.json`), files are scrambled
- If dictionary doesn't exist, files are copied but not scrambled (with warning)
- WordPress functions correctly in both cases

To test actual scrambling, the dictionary must be generated during PHP compilation with the scrambler enabled.

## Troubleshooting

**Port already in use:**
```bash
docker-compose down -v  # Clean up any existing containers
```

**Tests timing out:**
```bash
# Check container logs
docker-compose logs wordpress
docker-compose logs db
```

**Platform warnings:**
Platform mismatch warnings (e.g., amd64 on arm64) are informational and don't affect tests.
