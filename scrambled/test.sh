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
BASE="http://localhost:8080"
PASS=0; FAIL=0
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

echo "== evidence: scrambled docroot sample =="
docker compose exec -T wordpress sh -c 'echo "--- /var/www/html/index.php ---"; cat /var/www/html/index.php; echo "--- original /wordpress/index.php ---"; cat /wordpress/index.php' 2>/dev/null || true

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
