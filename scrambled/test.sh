#!/usr/bin/env bash
# Boot scrambled WordPress, run the WP installer over HTTP, and verify the site
# works under the scrambled dialect. Env knobs:
#   SCRAMBLE_FACTORS (default keywords), SCRAMBLE_SEED (wp-demo),
#   SCRAMBLE_ON_START (true)
set -uo pipefail
cd "$(dirname "$0")"

export SCRAMBLE_FACTORS="${SCRAMBLE_FACTORS:-keywords}"
export SCRAMBLE_SEED="${SCRAMBLE_SEED:-wp-demo}"
export SCRAMBLE_ON_START="${SCRAMBLE_ON_START:-true}"
export WP_PORT="${WP_PORT:-8080}"
export WP_IMAGE="${WP_IMAGE:-scrambled-wordpress:latest}"
BASE="http://localhost:${WP_PORT}"
PASS=0; FAIL=0
is_true() { case "${1:-}" in 1|true|TRUE|yes|on) return 0;; *) return 1;; esac; }
pass() { echo "PASS  $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL  $1"; FAIL=$((FAIL+1)); }

echo "== config: factors=$SCRAMBLE_FACTORS seed=$SCRAMBLE_SEED scramble=$SCRAMBLE_ON_START =="
docker compose down -v >/dev/null 2>&1 || true

echo "== build + up =="
docker compose up -d --build || { echo "compose up failed"; docker compose logs wordpress | tail -40; exit 1; }

echo "== wait for apache (scrambled transform can take a minute) =="
ready=0
for i in $(seq 1 90); do
    code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/wp-admin/install.php" || true)
    if [[ "$code" =~ ^(200|302)$ ]]; then ready=1; break; fi
    sleep 2
done
if [ "$ready" = 1 ]; then pass "apache up; install.php returns HTTP ok"; else
    fail "apache never became ready"; docker compose logs wordpress | tail -50; docker compose down -v >/dev/null 2>&1; exit 1
fi

echo "== run WP installer over HTTP =="
jar=$(mktemp)
curl -s -c "$jar" -b "$jar" "$BASE/wp-admin/install.php?step=1" >/dev/null
inst=$(curl -s -c "$jar" -b "$jar" \
    --data-urlencode "weblog_title=Scrambled WP" \
    --data-urlencode "user_name=admin" \
    --data-urlencode "admin_password=Str0ng!Pass#2026" \
    --data-urlencode "admin_password2=Str0ng!Pass#2026" \
    --data-urlencode "pw_weak=1" \
    --data-urlencode "admin_email=admin@example.com" \
    --data-urlencode "blog_public=0" \
    --data-urlencode "Submit=Install WordPress" \
    --data-urlencode "language=" \
    "$BASE/wp-admin/install.php?step=2")
if echo "$inst" | grep -qiE "Success|already been installed|finished"; then
    pass "WP installer completed under the dialect"
else
    fail "WP installer did not report success"
    echo "$inst" | grep -iE "error|fatal|warning" | head -5
fi

echo "== verify front page =="
home=$(curl -s -L "$BASE/")
hcode=$(curl -s -o /dev/null -w '%{http_code}' -L "$BASE/")
if [[ "$hcode" =~ ^200$ ]]; then pass "front page HTTP 200"; else fail "front page HTTP $hcode"; fi
echo "$home" | grep -qiE "<html|<!doctype" && pass "front page is HTML" || fail "front page not HTML"
echo "$home" | grep -qi "Scrambled WP" && pass "front page shows site title" || fail "site title missing"
echo "$home" | grep -qiE "fatal error|parse error|<b>Warning</b>" && fail "front page has PHP errors" || pass "front page free of PHP errors"

echo "== verify admin login page =="
lcode=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/wp-login.php")
[[ "$lcode" =~ ^200$ ]] && pass "wp-login.php HTTP 200" || fail "wp-login.php HTTP $lcode"

echo "== check container logs for PHP fatals =="
fatals=$(docker compose logs wordpress 2>&1 | grep -icE "PHP (Fatal|Parse) error" || true)
[ "$fatals" = "0" ] && pass "no PHP fatal/parse errors in logs" || { fail "$fatals PHP fatal/parse errors in logs"; docker compose logs wordpress 2>&1 | grep -iE "PHP (Fatal|Parse) error" | head -8; }

echo "== image default: a plain docker run must be protected =="
def=$(docker run --rm --entrypoint printenv "$WP_IMAGE" SCRAMBLE_ON_START 2>/dev/null || true)
[ "$def" = "true" ] && pass "image defaults to SCRAMBLE_ON_START=true" || fail "image default SCRAMBLE_ON_START='$def' (plain docker run would be unprotected)"

# Negative control: a vanilla PHP file dropped into the docroot (web shell,
# tampered plugin). Its output is computed, so the marker only appears if the
# file actually EXECUTED. Parse errors render with HTTP 200, so check the body.
docker compose exec -T wordpress sh -c 'printf "%s\n" "<?php echo \"EE-INJ\" . \"ECTED-\" . (6*7);" > /var/www/html/ee-inject-probe.php'
inj=$(curl -s "$BASE/ee-inject-probe.php")
docker compose exec -T wordpress rm -f /var/www/html/ee-inject-probe.php

if is_true "$SCRAMBLE_ON_START"; then
    echo "== verify protection is actually in effect =="
    live=$(docker compose exec -T wordpress sh -c 'm=$(ls /usr/lib/apache2/modules/libphp*.so | head -1); cmp -s "$m" "$m.scrambled" && echo scrambled || echo vanilla')
    [ "$live" = "scrambled" ] && pass "apache is running the scrambled libphp.so" || fail "apache is running the $live libphp.so"
    # Transformed docroot: the keyword 'function' is scrambled in every factor set.
    if docker compose exec -T wordpress sh -c '! cmp -s /var/www/html/wp-includes/load.php /wordpress/wp-includes/load.php && ! grep -q "^function wp_get_server_protocol(" /var/www/html/wp-includes/load.php && grep -q "^function wp_get_server_protocol(" /wordpress/wp-includes/load.php'; then
        pass "docroot PHP is transformed (wp-includes/load.php differs from vanilla source)"
    else
        fail "docroot PHP is NOT transformed"
    fi
    nvan=$(docker compose exec -T wordpress sh -c 'n=0; for f in $(find /var/www/html -name "*.php"); do cmp -s "$f" "/wordpress/${f#/var/www/html/}" && n=$((n+1)); done; echo $n')
    echo "     (docroot .php files byte-identical to vanilla source: $nvan)"
    tlog=$(docker compose logs wordpress 2>&1 | grep -oE "Transformed [0-9]+ PHP file\(s\), [0-9]+ failure" | tail -1)
    [[ "$tlog" =~ Transformed\ ([0-9]+).*\ 0\ failure ]] && [ "${BASH_REMATCH[1]}" -gt 1000 ] \
        && pass "entrypoint transformed ${BASH_REMATCH[1]} files with 0 failures" || fail "transform log: '${tlog:-missing}'"
    if echo "$inj" | grep -q "EE-INJECTED-42"; then
        fail "injected vanilla PHP EXECUTED under the scrambled interpreter"
    elif echo "$inj" | grep -qi "parse error"; then
        pass "injected vanilla PHP rejected (parse error, not executed)"
    else
        fail "injected vanilla PHP: unexpected response: $(echo "$inj" | head -c 200)"
    fi
else
    echo "== vanilla passthrough (SCRAMBLE_ON_START=false): NO protection expected =="
    echo "$inj" | grep -q "EE-INJECTED-42" && pass "vanilla mode executes plain PHP (passthrough works)" || fail "vanilla mode did not execute plain PHP"
fi

echo "== evidence: scrambled docroot sample =="
docker compose exec -T wordpress sh -c 'echo "--- /var/www/html/index.php ---"; tail -n 5 /var/www/html/index.php; echo "--- original /wordpress/index.php ---"; tail -n 5 /wordpress/index.php' 2>/dev/null || true

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
