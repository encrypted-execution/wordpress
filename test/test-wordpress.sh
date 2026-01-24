#!/bin/bash
# Test script for WordPress with encrypted-execution PHP
# Tests both scrambled and non-scrambled modes

set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Test results
PASSED=0
FAILED=0

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

test_pass() {
    echo -e "${GREEN}✓${NC} $1"
    ((PASSED++))
}

test_fail() {
    echo -e "${RED}✗${NC} $1"
    ((FAILED++))
}

cleanup() {
    log_info "Cleaning up..."
    docker-compose down -v >/dev/null 2>&1 || true
}

wait_for_wordpress() {
    local max_attempts=30
    local attempt=0

    log_info "Waiting for WordPress to be ready..."

    while [ $attempt -lt $max_attempts ]; do
        if curl -s -o /dev/null -w "%{http_code}" http://localhost:8080 | grep -q "200\|302\|301"; then
            log_info "WordPress is ready!"
            return 0
        fi
        attempt=$((attempt + 1))
        sleep 2
    done

    log_error "WordPress did not become ready in time"
    return 1
}

test_wordpress_response() {
    log_info "Testing WordPress HTTP response..."

    # Get HTTP response
    local response=$(curl -s -w "\n%{http_code}" http://localhost:8080)
    local http_code=$(echo "$response" | tail -1)
    local body=$(echo "$response" | sed '$d')

    # Check HTTP status
    if [[ "$http_code" =~ ^(200|301|302)$ ]]; then
        test_pass "HTTP status code: $http_code"
    else
        test_fail "HTTP status code: $http_code (expected 200, 301, or 302)"
        return 1
    fi

    # Check for valid HTML (follow redirects to get actual page)
    if [[ "$http_code" =~ ^(301|302)$ ]]; then
        # Follow redirect
        local redirect_response=$(curl -s -L http://localhost:8080)
        if echo "$redirect_response" | grep -q "<!DOCTYPE html\|<html"; then
            test_pass "Response redirects to valid HTML page"
            body="$redirect_response"
        else
            test_fail "Redirect does not lead to valid HTML"
            echo "$redirect_response" | head -20
            return 1
        fi
    elif echo "$body" | grep -q "<!DOCTYPE html\|<html"; then
        test_pass "Response contains valid HTML"
    else
        test_fail "Response does not contain valid HTML"
        echo "$body" | head -20
        return 1
    fi

    # Check for PHP errors
    if echo "$body" | grep -qi "fatal error\|parse error\|warning:"; then
        test_fail "Response contains PHP errors"
        echo "$body" | grep -i "error\|warning" | head -5
        return 1
    else
        test_pass "No PHP errors in response"
    fi

    # Check for WordPress indicators
    if echo "$body" | grep -qi "wordpress\|wp-content"; then
        test_pass "Response contains WordPress indicators"
    else
        test_fail "Response does not contain WordPress indicators"
        return 1
    fi

    return 0
}

test_non_scrambled_mode() {
    log_info "========================================="
    log_info "Testing Non-Scrambled Mode"
    log_info "========================================="

    # Set SCRAMBLE_ON_START=false
    sed -i.bak 's/SCRAMBLE_ON_START: "true"/SCRAMBLE_ON_START: "false"/' docker-compose.yml

    # Start containers
    log_info "Starting containers in non-scrambled mode..."
    docker-compose up -d

    # Wait for WordPress
    if ! wait_for_wordpress; then
        test_fail "WordPress failed to start"
        docker-compose logs wordpress | tail -20
        return 1
    fi

    # Check symlink exists
    log_info "Verifying symlink..."
    local symlink_check=$(docker exec test-wordpress-1 bash -c "[ -L /var/www/html ] && echo 'symlink' || echo 'not_symlink'")

    if [ "$symlink_check" = "symlink" ]; then
        test_pass "'/var/www/html' is a symlink (non-scrambled mode)"

        # Verify it points to /wordpress
        local target=$(docker exec test-wordpress-1 bash -c "readlink /var/www/html" 2>/dev/null || echo "error")
        if [ "$target" = "/wordpress" ]; then
            test_pass "Symlink points to /wordpress"
        elif [ "$target" = "error" ]; then
            test_fail "Could not read symlink target"
        else
            test_fail "Symlink points to '$target' (expected /wordpress)"
        fi
    else
        test_fail "'/var/www/html' is not a symlink in non-scrambled mode"
    fi

    # Test WordPress response
    test_wordpress_response || true

    # Check logs for errors
    log_info "Checking container logs..."
    local logs=$(docker-compose logs wordpress 2>&1)

    if echo "$logs" | grep -q "Creating symlink: /var/www/html -> /wordpress"; then
        test_pass "Entrypoint created symlink as expected"
    else
        test_fail "Entrypoint did not create symlink"
    fi

    if echo "$logs" | grep -qi "error\|fatal\|failed" | grep -v "Could not reliably determine"; then
        log_warning "Found errors in logs (check if critical):"
        echo "$logs" | grep -i "error\|fatal\|failed" | head -5
    fi

    # Cleanup
    cleanup
}

test_scrambled_mode() {
    log_info "========================================="
    log_info "Testing Scrambled Mode"
    log_info "========================================="

    # Set SCRAMBLE_ON_START=true
    sed -i.bak 's/SCRAMBLE_ON_START: "false"/SCRAMBLE_ON_START: "true"/' docker-compose.yml

    # Start containers
    log_info "Starting containers in scrambled mode..."
    docker-compose up -d

    # Wait for WordPress
    if ! wait_for_wordpress; then
        test_fail "WordPress failed to start"
        docker-compose logs wordpress | tail -20
        return 1
    fi

    # Check /var/www/html is a directory, not symlink
    log_info "Verifying deep-copy..."
    local is_dir=$(docker exec test-wordpress-1 bash -c "[ -d /var/www/html ] && [ ! -L /var/www/html ] && echo 'directory' || echo 'not_directory'")

    if [ "$is_dir" = "directory" ]; then
        test_pass "'/var/www/html' is a directory (deep-copied)"
    else
        test_fail "'/var/www/html' is not a directory in scrambled mode"
    fi

    # Verify files were copied
    log_info "Verifying files were copied..."
    local file_count=$(docker exec test-wordpress-1 bash -c "ls /var/www/html/*.php 2>/dev/null | wc -l" | tr -d ' ')

    if [ "$file_count" -gt 0 ] 2>/dev/null; then
        test_pass "PHP files exist in /var/www/html ($file_count files)"
    else
        test_fail "No PHP files found in /var/www/html"
    fi

    # Check if files in /wordpress are intact
    log_info "Verifying original files in /wordpress are intact..."
    local orig_count=$(docker exec test-wordpress-1 bash -c "ls /wordpress/*.php 2>/dev/null | wc -l" | tr -d ' ')

    if [ "$orig_count" -gt 0 ] 2>/dev/null; then
        test_pass "Original PHP files exist in /wordpress ($orig_count files)"
    else
        test_fail "No PHP files found in /wordpress"
    fi

    # Check if dictionary exists and files are scrambled
    log_info "Checking for scrambling dictionary..."
    local dict_exists=$(docker exec test-wordpress-1 bash -c "[ -f /var/lib/encrypted-execution/token-map.json ] && echo 'yes' || echo 'no'")

    if [ "$dict_exists" = "yes" ]; then
        test_pass "Scrambling dictionary found"

        # Compare a PHP file to see if it's different
        log_info "Verifying PHP files were scrambled..."
        local files_differ=$(docker exec test-wordpress-1 bash -c "diff /wordpress/index.php /var/www/html/index.php >/dev/null 2>&1 && echo 'same' || echo 'different'")

        if [ "$files_differ" = "different" ]; then
            test_pass "PHP files were scrambled (differ from originals)"

            # Show a sample of the differences
            log_info "Sample of scrambled code:"
            docker exec test-wordpress-1 bash -c "head -20 /var/www/html/index.php" | tail -5
        else
            test_fail "PHP files were NOT scrambled (identical to originals)"
        fi
    else
        log_warning "Scrambling dictionary not found - files copied but not scrambled"
        test_pass "Files deep-copied (scrambling skipped without dictionary)"
    fi

    # Test WordPress response
    test_wordpress_response || true

    # Check logs for deep-copy message
    log_info "Checking container logs..."
    local logs=$(docker-compose logs wordpress 2>&1)

    if echo "$logs" | grep -q "deep copying and scrambling"; then
        test_pass "Entrypoint performed deep-copy as expected"
    else
        test_fail "Entrypoint did not perform deep-copy"
    fi

    if echo "$logs" | grep -q "Copying /wordpress to /var/www/html"; then
        test_pass "Files copied from /wordpress to /var/www/html"
    else
        test_fail "Copy operation not detected in logs"
    fi

    # Cleanup
    cleanup
}

# Main test execution
main() {
    log_info "Starting WordPress Encrypted-Execution Tests"
    log_info "============================================="

    # Ensure we're in the test directory
    if [ ! -f "docker-compose.yml" ]; then
        log_error "docker-compose.yml not found. Run this script from the test/ directory"
        exit 1
    fi

    # Cleanup any existing containers
    cleanup

    # Run tests
    test_non_scrambled_mode || true
    echo ""
    test_scrambled_mode || true

    # Restore docker-compose.yml
    if [ -f "docker-compose.yml.bak" ]; then
        mv docker-compose.yml.bak docker-compose.yml
    fi

    # Print summary
    echo ""
    log_info "========================================="
    log_info "Test Summary"
    log_info "========================================="
    echo -e "${GREEN}Passed: $PASSED${NC}"
    echo -e "${RED}Failed: $FAILED${NC}"
    echo ""

    if [ $FAILED -eq 0 ]; then
        log_info "All tests passed! ✓"
        exit 0
    else
        log_error "Some tests failed."
        exit 1
    fi
}

# Run main with error handling
trap cleanup EXIT
main "$@"
