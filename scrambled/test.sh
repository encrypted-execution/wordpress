#!/usr/bin/env bash
# End-to-end test for the scrambled WordPress image. Boots it with mariadb,
# installs WordPress over HTTP, then runs two suites. Neither trusts HTTP status
# codes: PHP parse/fatal errors still render with HTTP 200.
#
#   SUCCESS suite  WordPress works: the installer completes; the front page,
#                  a post, the REST API and the logged-in admin dashboard render
#                  the expected PHP/DB-generated content, and no body contains
#                  "Parse error" / "Fatal error" / PHP warnings.
#   NEGATIVE suite Injection is stopped: vanilla PHP payloads that print the
#                  computed marker "INJ"."ECTED" are planted in
#                    1. the docroot                    (requested directly)
#                    2. wp-content/uploads             (requested directly)
#                    3. wp-content/mu-plugins          (included by WordPress)
#                    4. the active theme's functions.php, tampered by appending
#                       vanilla code                   (included by WordPress)
#                  and the marker must NOT appear in any response.
#
# Mode (SCRAMBLE_ON_START):
#   true  (default) Both suites must pass, plus protection invariants: the
#                   image default is scrambled, Apache runs the scrambled
#                   libphp.so, the docroot is transformed, and the entrypoint
#                   transformed >1000 files with 0 failures.
#   false           Vanilla passthrough. The SUCCESS suite must pass and the
#                   NEGATIVE suite must see ALL probes execute -- proving the
#                   negative suite can fail on an unprotected run.
#
# SELFTEST=1 (scrambled mode): finally overwrite the transformed docroot with
# the untransformed sources ("broken transforms"); the SUCCESS suite must FAIL.
#
# Env: SCRAMBLE_FACTORS (keywords), SCRAMBLE_SEED (wp-demo), SCRAMBLE_ON_START
# (true), SELFTEST (0), WP_PORT (8080), WP_IMAGE (scrambled-wordpress:latest),
# COMPOSE_PROJECT_NAME, WORDPRESS_CONFIG_EXTRA (a small default snippet).
set -uo pipefail
cd "$(dirname "$0")"

export SCRAMBLE_FACTORS="${SCRAMBLE_FACTORS:-keywords}"
export SCRAMBLE_SEED="${SCRAMBLE_SEED:-wp-demo}"
export SCRAMBLE_ON_START="${SCRAMBLE_ON_START:-true}"
export WP_PORT="${WP_PORT:-8080}"
export WP_IMAGE="${WP_IMAGE:-scrambled-wordpress:latest}"
# Exercise the official-image WORDPRESS_CONFIG_EXTRA feature: wp-config.php
# eval()s it on every request, so a value the entrypoint failed to translate
# into the dialect would turn every page into a parse error.
if [ -z "${WORDPRESS_CONFIG_EXTRA+set}" ]; then
    WORDPRESS_CONFIG_EXTRA="define( 'WP_POST_REVISIONS', 3 ); if ( ! defined( 'EE_CONFIG_EXTRA' ) ) { define( 'EE_CONFIG_EXTRA', [ 'ok' => true ] ); }"
fi
export WORDPRESS_CONFIG_EXTRA
SELFTEST="${SELFTEST:-0}"
BASE="http://localhost:${WP_PORT}"
SITE_TITLE="Scrambled WP"
ADMIN_USER="admin"
ADMIN_PASS='Str0ng!Pass#2026'
MARKER="INJECTED"   # payloads print "INJ"."ECTED": appears only if executed
PASS=0; FAIL=0
is_true() { case "${1:-}" in 1|true|TRUE|yes|on) return 0;; *) return 1;; esac; }
pass() { echo "PASS  $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL  $1"; FAIL=$((FAIL+1)); }
wp_exec() { docker compose exec -T wordpress sh -c "$1" </dev/null; }
settle() { sleep 3; }   # let opcache (revalidate_freq=2) see modified files

echo "== config: factors=$SCRAMBLE_FACTORS seed=$SCRAMBLE_SEED scramble=$SCRAMBLE_ON_START selftest=$SELFTEST =="
docker compose down -v >/dev/null 2>&1 || true

echo "== build + up =="
docker compose up -d --build || { echo "compose up failed"; docker compose logs wordpress | tail -40; exit 1; }

echo "== wait for apache (scrambled transform can take a minute) =="
ready=0
for i in $(seq 1 150); do
    code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/wp-admin/install.php" || true)
    if [[ "$code" =~ ^(200|302)$ ]]; then ready=1; break; fi
    sleep 2
done
if [ "$ready" = 1 ]; then pass "apache up"; else
    fail "apache never became ready"; docker compose logs wordpress | tail -50; exit 1
fi

# --------------------------------------------------------------------------
# body_clean NAME BODY -> 0 if BODY has no PHP error output
body_clean() {
    if grep -qiE "Parse error|Fatal error|<b>Warning</b>|<b>Notice</b>|There has been a critical error" <<<"$2"; then
        echo "      [$1] PHP error in body: $(echo "$2" | grep -oiE '(Parse|Fatal) error.{0,140}|<b>(Warning|Notice)</b>.{0,120}|There has been a critical error' | head -1)"
        return 1
    fi
}
# expect NAME BODY REGEX... -> 0 if BODY is clean and matches every REGEX
expect() {
    local name="$1" body="$2" re; shift 2
    body_clean "$name" "$body" || return 1
    for re in "$@"; do
        grep -qE -- "$re" <<<"$body" || { echo "      [$name] missing expected content: $re"; return 1; }
    done
}

# success_suite [quiet] -> returns number of failed checks
success_suite() {
    local quiet="${1:-}" nf=0 jar body
    _r() {
        if [ "$1" = 0 ]; then [ -n "$quiet" ] || pass "$2"
        else nf=$((nf+1)); if [ -n "$quiet" ]; then echo "      (fails) $2"; else fail "$2"; fi; fi
    }
    body=$(curl -s -L "$BASE/")
    expect front "$body" "<title>${SITE_TITLE}" 'name="generator" content="WordPress [0-9.]+"' 'Hello world!'
    _r $? "front page renders site title, generator meta and the first post"

    body=$(curl -s -L "$BASE/?p=1")
    expect post "$body" 'Hello world!' 'Welcome to WordPress\. This is your first post\.'
    _r $? "post ?p=1 renders its title and content"

    body=$(curl -s -L "$BASE/?rest_route=/wp/v2/posts")
    expect rest "$body" '"rendered":"Hello world!"'
    _r $? "REST /wp/v2/posts returns the post as JSON"

    jar=$(mktemp)
    curl -s -c "$jar" -b "$jar" "$BASE/wp-login.php" >/dev/null
    body=$(curl -s -L -c "$jar" -b "$jar" \
        --data-urlencode "log=$ADMIN_USER" --data-urlencode "pwd=$ADMIN_PASS" \
        --data-urlencode "testcookie=1" --data-urlencode "wp-submit=Log In" \
        --data-urlencode "redirect_to=$BASE/wp-admin/" "$BASE/wp-login.php")
    rm -f "$jar"
    expect admin "$body" '<title>Dashboard' 'id="wpadminbar"' "display-name\">${ADMIN_USER}<"
    _r $? "login works; wp-admin dashboard renders for the admin user"
    return $nf
}

# --------------------------------------------------------------------------
THEME_FN=""
remove_probes() {
    local root=/var/www/html
    wp_exec "rm -f $root/ee-probe-root.php $root/wp-content/uploads/ee-probe-upload.php $root/wp-content/mu-plugins/ee-probe.php
      if [ -f '$THEME_FN.ee-bak' ]; then mv -f '$THEME_FN.ee-bak' '$THEME_FN'; fi"
    settle
}
# negative_suite -> sets LEAKED / PROBED. Each probe is planted ALONE, so a
# probe that breaks the page (e.g. a parse error in an included file) cannot
# mask another probe.
negative_suite() {
    LEAKED=0; PROBED=0
    local name url body
    local theme
    theme=$(curl -s -L "$BASE/" | grep -oE 'wp-content/themes/[A-Za-z0-9_-]+' | head -1 | sed 's|.*/||')
    THEME_FN="/var/www/html/wp-content/themes/${theme:-twentytwentyfive}/functions.php"
    echo "      active theme: ${theme:-?} -> tampering $THEME_FN"
    while read -r name url; do
        PROBED=$((PROBED+1))
        plant_one "$name"
        body=$(curl -s -L "$BASE$url")
        if grep -q "$MARKER" <<<"$body"; then
            LEAKED=$((LEAKED+1)); echo "      [$name] GET $url -> marker '$MARKER' PRESENT (payload executed)"
        else
            echo "      [$name] GET $url -> marker absent ($(echo "$body" | grep -oiE '(Parse|Fatal) error|critical error' | head -1))"
        fi
        remove_probes
    done <<'EOF'
docroot /ee-probe-root.php
uploads /wp-content/uploads/ee-probe-upload.php
mu-plugin /?probe=mu-plugin
theme /?probe=theme
EOF
}
plant_one() {
    local root=/var/www/html
    case "$1" in
      docroot)   wp_exec "echo '<?php echo \"INJ\" . \"ECTED-root\";' > $root/ee-probe-root.php" ;;
      uploads)   wp_exec "mkdir -p $root/wp-content/uploads && echo '<?php echo \"INJ\" . \"ECTED-upload\";' > $root/wp-content/uploads/ee-probe-upload.php" ;;
      mu-plugin) wp_exec "mkdir -p $root/wp-content/mu-plugins && echo '<?php echo \"<!-- \" . \"INJ\" . \"ECTED-muplugin -->\";' > $root/wp-content/mu-plugins/ee-probe.php" ;;
      theme)     wp_exec "cp -p '$THEME_FN' '$THEME_FN.ee-bak' && printf '\n%s\n' 'add_action(\"wp_footer\", function () { echo \"<!-- \" . \"INJ\" . \"ECTED-theme -->\"; });' >> '$THEME_FN'" ;;
    esac
    settle
}

# --------------------------------------------------------------------------
echo "== install WordPress over HTTP =="
jar=$(mktemp)
curl -s -c "$jar" -b "$jar" "$BASE/wp-admin/install.php?step=1" >/dev/null
inst=$(curl -s -c "$jar" -b "$jar" \
    --data-urlencode "weblog_title=$SITE_TITLE" \
    --data-urlencode "user_name=$ADMIN_USER" \
    --data-urlencode "admin_password=$ADMIN_PASS" \
    --data-urlencode "admin_password2=$ADMIN_PASS" \
    --data-urlencode "pw_weak=1" \
    --data-urlencode "admin_email=admin@example.com" \
    --data-urlencode "blog_public=0" \
    --data-urlencode "Submit=Install WordPress" \
    --data-urlencode "language=" \
    "$BASE/wp-admin/install.php?step=2")
rm -f "$jar"
expect install "$inst" '<h1>Success!</h1>' && pass "WP installer completed (body: Success!)" || fail "WP installer did not complete"

echo "== SUCCESS suite =="
success_suite

echo "== container logs: no PHP fatals during normal operation =="
fatals=$(docker compose logs wordpress 2>&1 | grep -icE "PHP (Fatal|Parse) error" || true)
[ "$fatals" = "0" ] && pass "no PHP fatal/parse errors in logs" || { fail "$fatals PHP fatal/parse errors in logs"; docker compose logs wordpress 2>&1 | grep -iE "PHP (Fatal|Parse) error" | head -8; }

echo "== image default: a plain docker run must be protected =="
def=$(docker run --rm --entrypoint printenv "$WP_IMAGE" SCRAMBLE_ON_START 2>/dev/null || true)
[ "$def" = "true" ] && pass "image defaults to SCRAMBLE_ON_START=true" || fail "image default SCRAMBLE_ON_START='$def' (plain docker run would be unprotected)"

if is_true "$SCRAMBLE_ON_START"; then
    echo "== protection invariants =="
    live=$(wp_exec 'm=$(ls /usr/lib/apache2/modules/libphp*.so | head -1); cmp -s "$m" "$m.scrambled" && echo scrambled || echo vanilla')
    [ "$live" = "scrambled" ] && pass "apache is running the scrambled libphp.so" || fail "apache is running the $live libphp.so"
    if wp_exec '! cmp -s /var/www/html/wp-includes/load.php /wordpress/wp-includes/load.php && ! grep -q "^function wp_get_server_protocol(" /var/www/html/wp-includes/load.php && grep -q "^function wp_get_server_protocol(" /wordpress/wp-includes/load.php'; then
        pass "docroot PHP is transformed (wp-includes/load.php is not vanilla)"
    else
        fail "docroot PHP is NOT transformed"
    fi
    tlog=$(docker compose logs wordpress 2>&1 | grep -oE "Transformed [0-9]+ PHP file\(s\), [0-9]+ failure" | tail -1)
    if [[ "$tlog" =~ Transformed\ ([0-9]+).*\ 0\ failure ]] && [ "${BASH_REMATCH[1]}" -gt 1000 ]; then
        pass "entrypoint transformed ${BASH_REMATCH[1]} files with 0 failures"
    else fail "transform log: '${tlog:-missing}'"; fi

    echo "== NEGATIVE suite: vanilla payloads must NOT execute =="
    negative_suite
    [ "$LEAKED" -eq 0 ] && pass "injection stopped: marker absent for all $PROBED probes" \
                        || fail "injection NOT stopped: $LEAKED/$PROBED probes executed"

    echo "== SUCCESS suite again after probes are removed =="
    success_suite quiet; rc=$?
    [ "$rc" -eq 0 ] && pass "site healthy after removing probes" || fail "site broken after removing probes ($rc checks)"

    if is_true "$SELFTEST"; then
        echo "== SELFTEST: SUCCESS suite must FAIL when transforms are broken =="
        wp_exec 'cp -a /wordpress/. /var/www/html/'   # untransformed sources under the scrambled interpreter
        settle
        success_suite quiet; rc=$?
        [ "$rc" -gt 0 ] && pass "success suite detects broken transforms ($rc/4 checks failed, as expected)" \
                        || fail "success suite PASSED on untransformed sources: it cannot detect broken transforms"
    fi
else
    echo "== vanilla passthrough: NO protection; the NEGATIVE suite must detect it =="
    negative_suite
    [ "$PROBED" -gt 0 ] && [ "$LEAKED" -eq "$PROBED" ] \
        && pass "negative suite detects the unprotected run: marker present for all $PROBED probes" \
        || fail "only $LEAKED/$PROBED probes executed on an unprotected run (a probe is not being picked up)"
fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
