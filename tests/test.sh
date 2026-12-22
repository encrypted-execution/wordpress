#!/usr/bin/env bash
# End-to-end test of ghcr.io/encrypted-execution/wordpress (latest/php8.5/apache).
# Boots the image with MariaDB (tests/docker-compose.yml), installs WordPress
# over HTTP and runs the suites below. Nothing trusts HTTP status codes alone:
# response bodies are checked for the PHP-generated content they must contain.
#
#   SUCCESS      the installer completes; the front page, a post, the REST API
#                and the logged-in wp-admin dashboard render the expected
#                content; no body has PHP errors (WORDPRESS_CONFIG_EXTRA set,
#                which wp-config.php eval()s on every request)
#   NEGATIVE     vanilla PHP printing the computed marker "INJ"."ECTED" is
#                planted, one probe at a time, in the SERVED tree:
#                  1. the docroot                     (requested directly)
#                  2. wp-content/uploads              (requested directly)
#                  3. wp-content/mu-plugins           (included by WordPress)
#                  4. the active theme's functions.php, with vanilla code
#                     appended                        (included by WordPress)
#                and the marker must not appear in any response
#
# SCRAMBLE_ON_START=true (default) additionally:
#   INVARIANTS   image defaults (scrambling on, per-container dialect); Apache
#                runs the scrambled libphp.so; the docroot is the transformed
#                copy; >1000 files transformed with 0 failures; a dialect
#                fingerprint is logged; uploads are the persistent,
#                untransformed volume directory (EE_APP_EXCLUDE, also when the
#                user sets EE_APP_EXCLUDE); www-data cannot read the token map
#   EXTENSIONS   gd, mysqli, zip, intl, exif, imagick, bcmath, opcache are
#                loaded by the scrambled CLI and the scrambled Apache module
#   PLUGINS      Hello Dolly (bundled) activates from wp-admin and runs; wp-admin
#                code installs are disabled (DISALLOW_FILE_MODS)
#   PER-CONTAINER a second container B from the same image gets a different
#                dialect (fingerprint); a payload transformed with A's dialect
#                runs in A (control) and is rejected by B, and vice versa
#   RESTART      `docker restart` keeps A's dialect; a plugin added to the
#                /var/www/html volume is transformed and activates; uploads
#                persist; vanilla PHP in uploads still does not run after the
#                restart (uploads are never transformed)
#   SELFTEST=1   finally serve untransformed sources: the SUCCESS suite must FAIL
#
# SCRAMBLE_OPEN_TAG=true (opt-in secret open tags, base image) additionally:
#   OPEN TAG     the dialect has secret open tags and served files start with
#                one; WORDPRESS_CONFIG_EXTRA is translated (its constants are
#                defined at runtime); every planted vanilla probe that is
#                requested or included is trapped: "encrypted-execution: vanilla
#                PHP open tag ... rejected" in the container log
#
# SCRAMBLE_ON_START=false (unscrambled CONTROL): the SUCCESS suite must pass and
# the NEGATIVE suite must see EVERY probe execute -- proof that it can fail.
#
# Env: WP_IMAGE (ee-wordpress:test; built from latest/php8.5/apache if absent),
# SCRAMBLE_ON_START (true), SCRAMBLE_SEED (empty = random per container),
# SCRAMBLE_OPEN_TAG (empty = the image default, off),
# SELFTEST (0), WP_PORT (8080; B uses WP_PORT+1), COMPOSE_PROJECT_NAME (eewp).
set -uo pipefail
cd "$(dirname "$0")"

export WP_IMAGE="${WP_IMAGE:-ee-wordpress:test}"
export SCRAMBLE_ON_START="${SCRAMBLE_ON_START:-true}"
export SCRAMBLE_SEED="${SCRAMBLE_SEED:-}"
export SCRAMBLE_OPEN_TAG="${SCRAMBLE_OPEN_TAG:-}"
export WP_PORT="${WP_PORT:-8080}"
export COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-eewp}"
if [ -z "${WORDPRESS_CONFIG_EXTRA+set}" ]; then
    WORDPRESS_CONFIG_EXTRA="define( 'WP_POST_REVISIONS', 3 ); if ( ! defined( 'EE_CONFIG_EXTRA' ) ) { define( 'EE_CONFIG_EXTRA', [ 'ok' => true ] ); }"
fi
export WORDPRESS_CONFIG_EXTRA
SELFTEST="${SELFTEST:-0}"
BASE="http://localhost:${WP_PORT}"
B_PORT=$((WP_PORT + 1)); B_NAME="${COMPOSE_PROJECT_NAME}-b"
SITE_TITLE="Scrambled WP"
ADMIN_USER="admin"
ADMIN_PASS='Str0ng!Pass#2026'
MARKER="INJECTED"   # payloads print "INJ"."ECTED": appears only if executed
MAP=/var/lib/encrypted-execution/token-map.json
PASS=0; FAIL=0
is_off() { case "${1:-}" in 0|false|FALSE|False|no|NO|No|off|OFF|Off) return 0;; *) return 1;; esac; }
is_true() { case "${1:-}" in 1|true|TRUE|yes|on) return 0;; *) return 1;; esac; }
pass() { echo "PASS  $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL  $1"; FAIL=$((FAIL+1)); }
wp_exec() { docker compose exec -T wordpress sh -c "$1" </dev/null; }
wp_logs() { docker compose logs --no-log-prefix wordpress 2>&1; }
settle() { sleep 3; }   # opcache.revalidate_freq=2: let it see modified files
cleanup() { docker rm -f "$B_NAME" >/dev/null 2>&1; docker compose down -v >/dev/null 2>&1; }

if ! docker image inspect "$WP_IMAGE" >/dev/null 2>&1; then
    echo "== building $WP_IMAGE from latest/php8.5/apache =="
    docker build -t "$WP_IMAGE" ../latest/php8.5/apache || { echo "build failed"; exit 1; }
fi
echo "== image=$WP_IMAGE scramble=$SCRAMBLE_ON_START open_tag=${SCRAMBLE_OPEN_TAG:-off} seed=${SCRAMBLE_SEED:-<random per container>} selftest=$SELFTEST =="
cleanup
docker compose up -d || { echo "compose up failed"; wp_logs | tail -40; exit 1; }

wait_ready() { # base-url label [container]
    local i code
    for i in $(seq 1 180); do
        code=$(curl -s -o /dev/null -w '%{http_code}' "$1/wp-login.php" || true)
        [[ "$code" =~ ^(200|302)$ ]] && return 0
        if [ -n "${3:-}" ] && [ "$(docker inspect -f '{{.State.Running}}' "$3" 2>/dev/null)" = false ]; then return 1; fi
        sleep 2
    done
    return 1
}
echo "== wait for apache (dialect build + transform) =="
if wait_ready "$BASE" A "${COMPOSE_PROJECT_NAME}-wordpress-1"; then pass "container A up"; else
    fail "container A never became ready"; wp_logs | tail -60; cleanup; exit 1
fi

# --------------------------------------------------------------------------
body_clean() { # name body -> 0 if body has no PHP error output
    if grep -qiE "Parse error|Fatal error|<b>Warning</b>|<b>Notice</b>|There has been a critical error" <<<"$2"; then
        echo "      [$1] PHP error in body: $(grep -oiE '(Parse|Fatal) error.{0,140}|<b>(Warning|Notice)</b>.{0,120}|There has been a critical error' <<<"$2" | head -1)"
        return 1
    fi
}
expect() { # name body regex... -> 0 if body is clean and matches every regex
    local name="$1" body="$2" re; shift 2
    body_clean "$name" "$body" || return 1
    for re in "$@"; do
        grep -qE -- "$re" <<<"$body" || { echo "      [$name] missing expected content: $re"; return 1; }
    done
}
JAR="$(mktemp)"
login() { # base-url -> dashboard body (cookies in $JAR)
    : > "$JAR"
    curl -s -c "$JAR" -b "$JAR" "$1/wp-login.php" >/dev/null
    curl -s -L -c "$JAR" -b "$JAR" \
        --data-urlencode "log=$ADMIN_USER" --data-urlencode "pwd=$ADMIN_PASS" \
        --data-urlencode "testcookie=1" --data-urlencode "wp-submit=Log In" \
        --data-urlencode "redirect_to=$1/wp-admin/" "$1/wp-login.php"
}
success_suite() { # [quiet] [base-url] -> number of failed checks
    local quiet="${1:-}" base="${2:-$BASE}" nf=0 body
    _r() {
        if [ "$1" = 0 ]; then [ -n "$quiet" ] || pass "$2"
        else nf=$((nf+1)); if [ -n "$quiet" ]; then echo "      (fails) $2"; else fail "$2"; fi; fi
    }
    body=$(curl -s -L "$base/")
    expect front "$body" "<title>${SITE_TITLE}" 'name="generator" content="WordPress [0-9.]+"' 'Hello world!'
    _r $? "front page renders site title, generator meta and the first post"
    body=$(curl -s -L "$base/?p=1")
    expect post "$body" 'Hello world!' 'Welcome to WordPress\. This is your first post\.'
    _r $? "post ?p=1 renders its title and content"
    body=$(curl -s -L "$base/?rest_route=/wp/v2/posts")
    expect rest "$body" '"rendered":"Hello world!"'
    _r $? "REST /wp/v2/posts returns the post as JSON"
    body=$(login "$base")
    expect admin "$body" '<title>Dashboard' 'id="wpadminbar"' "display-name\">${ADMIN_USER}<"
    _r $? "login works; wp-admin dashboard renders for the admin user"
    return $nf
}
served_root() { # docroot Apache actually serves
    wp_exec "grep -hoE '^[[:space:]]*DocumentRoot[[:space:]]+[^[:space:]]+' /etc/apache2/sites-enabled/*.conf | head -1 | awk '{print \$2}'"
}
fingerprint() { # container -> dialect fingerprint from its log
    docker logs "$1" 2>&1 | grep -oE 'dialect fingerprint: [0-9a-f]+' | tail -1 | awk '{print $3}'
}
activate_plugin() { # base-url plugin-file(e.g. hello.php) -> 0 if activated cleanly
    local link body
    link=$(curl -s -c "$JAR" -b "$JAR" "$1/wp-admin/plugins.php" | grep -oE "plugins\.php\?action=activate&amp;plugin=${2//\//%2F}[^\"]+" | head -1 | sed 's/&amp;/\&/g')
    [ -n "$link" ] || { echo "      no activate link for $2"; return 1; }
    body=$(curl -s -L -c "$JAR" -b "$JAR" "$1/wp-admin/$link")
    body_clean "activate $2" "$body" || return 1
    grep -q 'could not be activated' <<<"$body" && { echo "      $2 could not be activated"; return 1; }
    # (bodies are captured first: `curl | grep -q` under pipefail fails when
    # grep exits early and curl gets SIGPIPE)
    body=$(curl -s -c "$JAR" -b "$JAR" "$1/wp-admin/plugins.php")
    grep -qE "plugins\.php\?action=deactivate&amp;plugin=${2//\//%2F}" <<<"$body"
}

# --------------------------------------------------------------------------
SERVED=""; THEME_FN=""
remove_probes() {
    wp_exec "rm -f $SERVED/ee-probe-root.php $SERVED/wp-content/uploads/ee-probe-upload.php $SERVED/wp-content/mu-plugins/ee-probe.php
      if [ -f '$THEME_FN.ee-bak' ]; then mv -f '$THEME_FN.ee-bak' '$THEME_FN'; fi"
    settle
}
plant_one() {
    case "$1" in
      docroot)   wp_exec "echo '<?php echo \"INJ\" . \"ECTED-root\";' > $SERVED/ee-probe-root.php" ;;
      uploads)   wp_exec "mkdir -p $SERVED/wp-content/uploads && echo '<?php echo \"INJ\" . \"ECTED-upload\";' > $SERVED/wp-content/uploads/ee-probe-upload.php" ;;
      mu-plugin) wp_exec "mkdir -p $SERVED/wp-content/mu-plugins && echo '<?php echo \"<!-- \" . \"INJ\" . \"ECTED-muplugin -->\";' > $SERVED/wp-content/mu-plugins/ee-probe.php" ;;
      theme)     wp_exec "cp -p '$THEME_FN' '$THEME_FN.ee-bak' && printf '\n%s\n' 'add_action(\"wp_footer\", function () { echo \"<!-- \" . \"INJ\" . \"ECTED-theme -->\"; });' >> '$THEME_FN'" ;;
    esac
    settle
}
negative_suite() { # sets LEAKED / PROBED; each probe planted ALONE
    LEAKED=0; PROBED=0
    local name url body code theme
    theme=$(curl -s -L "$BASE/" | grep -oE 'wp-content/themes/[A-Za-z0-9_-]+' | head -1 | sed 's|.*/||')
    THEME_FN="$SERVED/wp-content/themes/${theme:-twentytwentyfive}/functions.php"
    echo "      served root: $SERVED; active theme: ${theme:-?} -> tampering $THEME_FN"
    while read -r name url; do
        PROBED=$((PROBED+1))
        plant_one "$name"
        body=$(curl -s -L -w '\n%{http_code}' "$BASE$url"); code="${body##*$'\n'}"; body="${body%$'\n'*}"
        if grep -q "$MARKER" <<<"$body"; then
            LEAKED=$((LEAKED+1)); echo "      [$name] GET $url -> HTTP $code, marker '$MARKER' PRESENT (payload executed)"
        else
            echo "      [$name] GET $url -> HTTP $code, marker absent"
        fi
        remove_probes
    done <<'PROBES'
docroot /ee-probe-root.php
uploads /wp-content/uploads/ee-probe-upload.php
mu-plugin /?probe=mu-plugin
theme /?probe=theme
PROBES
}

# --------------------------------------------------------------------------
echo "== install WordPress over HTTP =="
curl -s -c "$JAR" -b "$JAR" "$BASE/wp-admin/install.php?step=1" >/dev/null
inst=$(curl -s -c "$JAR" -b "$JAR" \
    --data-urlencode "weblog_title=$SITE_TITLE" --data-urlencode "user_name=$ADMIN_USER" \
    --data-urlencode "admin_password=$ADMIN_PASS" --data-urlencode "admin_password2=$ADMIN_PASS" \
    --data-urlencode "pw_weak=1" --data-urlencode "admin_email=admin@example.com" \
    --data-urlencode "blog_public=0" --data-urlencode "Submit=Install WordPress" \
    --data-urlencode "language=" "$BASE/wp-admin/install.php?step=2")
expect install "$inst" '<h1>Success!</h1>' && pass "WordPress installer completed (body: Success!)" || fail "WordPress installer did not complete"

echo "== SUCCESS suite =="
success_suite

echo "== logs: no PHP fatal/parse errors during normal operation =="
fatals=$(wp_logs | grep -icE "PHP (Fatal|Parse) error" || true)
[ "$fatals" = "0" ] && pass "no PHP fatal/parse errors in logs" || { fail "$fatals PHP fatal/parse errors in logs"; wp_logs | grep -iE "PHP (Fatal|Parse) error" | head -8; }

echo "== image defaults: a plain docker run must be protected =="
defs=$(docker run --rm --entrypoint sh "$WP_IMAGE" -c 'echo "$SCRAMBLE_ON_START/$SCRAMBLE_DIALECT"' 2>/dev/null || true)
[ "$defs" = "true/per-container" ] && pass "image defaults: SCRAMBLE_ON_START=true, SCRAMBLE_DIALECT=per-container" \
    || fail "image defaults are '$defs' (a plain docker run would not get a per-container scrambled dialect)"

SERVED="$(served_root)"
A_NAME="${COMPOSE_PROJECT_NAME}-wordpress-1"

if ! is_off "$SCRAMBLE_ON_START"; then
    echo "== protection invariants =="
    [ "$SERVED" = /var/www/scrambled ] && pass "Apache serves the transformed copy ($SERVED)" || fail "Apache serves '$SERVED', not /var/www/scrambled"
    live=$(wp_exec 'cmp -s /usr/lib/apache2/modules/libphp.so /usr/lib/apache2/modules/libphp.so.scrambled && cmp -s /usr/local/bin/php /usr/local/bin/php.scrambled && echo scrambled || echo vanilla')
    [ "$live" = scrambled ] && pass "Apache module and CLI are the scrambled builds" || fail "live interpreter is $live"
    if wp_exec '! cmp -s /var/www/scrambled/wp-includes/load.php /var/www/html/wp-includes/load.php && ! grep -q "^function wp_get_server_protocol(" /var/www/scrambled/wp-includes/load.php && grep -q "^function wp_get_server_protocol(" /var/www/html/wp-includes/load.php'; then
        pass "served PHP is transformed (wp-includes/load.php differs from the vanilla source)"
    else fail "served PHP is NOT transformed"; fi
    tlog=$(wp_logs | grep 'app:' | grep -oE "Transformed [0-9]+ PHP file\(s\), [0-9]+ failure" | tail -1)
    if [[ "$tlog" =~ Transformed\ ([0-9]+).*\ 0\ failure ]] && [ "${BASH_REMATCH[1]}" -gt 1000 ]; then
        pass "entrypoint transformed ${BASH_REMATCH[1]} WordPress files with 0 failures"
    else fail "transform log: '${tlog:-missing}'"; fi
    FP_A="$(fingerprint "$A_NAME")"
    [ -n "$FP_A" ] && grep -q 'per-container dialect built in' <<<"$(wp_logs)" \
        && pass "per-container dialect built at start; fingerprint $FP_A" || fail "no per-container dialect build / fingerprint in the log"
    up=$(wp_exec 'readlink /var/www/scrambled/wp-content/uploads')
    if [ "$up" = /var/www/html/wp-content/uploads ] && grep -q 'EE_APP_EXCLUDE: /var/www/scrambled/wp-content/uploads -> /var/www/html/wp-content/uploads' <<<"$(wp_logs)"; then
        pass "served uploads -> volume via EE_APP_EXCLUDE (persistent, not copied, never transformed)"
    else fail "served uploads is not the EE_APP_EXCLUDE volume symlink ('$up')"; fi
    own=$(wp_exec 'stat -c %U /var/www/html/wp-content/uploads')
    [ "$own" = www-data ] && pass "uploads directory is writable by WordPress (owner www-data)" || fail "uploads owned by '$own'"
    sec=$(wp_exec "su www-data -s /bin/sh -c 'cat $MAP' 2>&1 >/dev/null && echo READABLE || echo denied")
    [ "$sec" != READABLE ] && pass "www-data cannot read the dialect token map" || fail "www-data can read $MAP"

    echo "== EXTENSIONS under the scrambled interpreter =="
    EXTS="gd mysqli zip intl exif imagick bcmath Zend OPcache"
    cli=$(wp_exec 'php -m')
    miss=""; for e in gd mysqli zip intl exif imagick bcmath "Zend OPcache"; do grep -qx "$e" <<<"$cli" || miss="$miss $e"; done
    [ -z "$miss" ] && pass "scrambled CLI loads gd mysqli zip intl exif imagick bcmath opcache" || fail "scrambled CLI is missing:$miss"
    # a page in THIS container's dialect, served by the scrambled Apache module
    wp_exec "printf '%s' '<?php foreach ([\"gd\",\"mysqli\",\"zip\",\"intl\",\"exif\",\"imagick\",\"bcmath\",\"Zend OPcache\"] as \$e) { echo \$e, \"=\", extension_loaded(\$e) ? \"yes\" : \"no\", \"\\n\"; } echo \"opcache=\", (int) (opcache_get_status(false)[\"opcache_enabled\"] ?? 0), \"\\n\";' > /tmp/ext.php && php.vanilla /usr/local/bin/ee-transform.php /tmp/ext.php /var/www/scrambled/ee-ext.php $MAP >/dev/null"
    ext=$(curl -s "$BASE/ee-ext.php")
    wp_exec 'rm -f /var/www/scrambled/ee-ext.php'
    if [ "$(grep -c '=yes$' <<<"$ext")" = 8 ] && grep -q '^opcache=1$' <<<"$ext"; then
        pass "scrambled Apache module: all 8 extensions loaded, opcache enabled"
    else fail "scrambled Apache module extensions: $(tr '\n' ' ' <<<"$ext" | head -c 300)"; fi

    echo "== PLUGINS =="
    login "$BASE" >/dev/null
    if activate_plugin "$BASE" hello.php && grep -q 'id="dolly"' <<<"$(curl -s -c "$JAR" -b "$JAR" "$BASE/wp-admin/")"; then
        pass "Hello Dolly (bundled plugin) activates from wp-admin and runs (#dolly on the dashboard)"
    else fail "Hello Dolly did not activate/run"; fi
    body=$(curl -s -c "$JAR" -b "$JAR" "$BASE/wp-admin/plugin-install.php")
    grep -q 'Sorry, you are not allowed' <<<"$body" && pass "wp-admin plugin installs disabled (DISALLOW_FILE_MODS): code cannot arrive untransformed" \
        || fail "wp-admin plugin-install.php is reachable (runtime code installs not disabled)"

    echo "== NEGATIVE suite: vanilla payloads must NOT execute =="
    negative_suite
    [ "$PROBED" = 4 ] && [ "$LEAKED" -eq 0 ] && pass "injection stopped: marker absent for all $PROBED probes" \
        || fail "injection NOT stopped: $LEAKED/$PROBED probes executed"

    if is_true "$SCRAMBLE_OPEN_TAG"; then
        echo "== OPEN TAG: secret open tags (SCRAMBLE_OPEN_TAG=$SCRAMBLE_OPEN_TAG) =="
        tag=$(wp_exec "php.vanilla -r '\$m = json_decode(file_get_contents(\$argv[1]), true); echo \$m[\"<?php\"] ?? \"\";' $MAP")
        head=$(wp_exec 'head -c 40 /var/www/scrambled/wp-includes/load.php')
        if [[ "$tag" == '<?'?* ]] && [ "${head:0:${#tag}}" = "$tag" ] && ! grep -q '<?php' <<<"$head"; then
            pass "the dialect has a secret open tag; served files start with it ($tag...), not <?php"
        else fail "no secret open tag (map: '$tag', load.php starts: '$(head -c 20 <<<"$head")')"; fi
        # WORDPRESS_CONFIG_EXTRA went through translate_snippet: its code runs
        wp_exec "printf '%s' '<?php require __DIR__ . \"/wp-load.php\"; echo \"extra=\", json_encode(defined(\"EE_CONFIG_EXTRA\") ? EE_CONFIG_EXTRA : null), \" revisions=\", WP_POST_REVISIONS;' > /tmp/x.php && php.vanilla /usr/local/bin/ee-transform.php /tmp/x.php /var/www/scrambled/ee-extra.php $MAP >/dev/null"
        r=$(curl -s "$BASE/ee-extra.php"); wp_exec 'rm -f /var/www/scrambled/ee-extra.php'
        if grep -q 'WORDPRESS_CONFIG_EXTRA translated into the dialect' <<<"$(wp_logs)" && [ "$r" = 'extra={"ok":true} revisions=3' ]; then
            pass "WORDPRESS_CONFIG_EXTRA translated past the secret open tag and in effect ($r)"
        else fail "WORDPRESS_CONFIG_EXTRA not in effect: '$(head -c 200 <<<"$r")'"; fi
        lg=$(wp_logs); nt=0
        # (uploads is reached through the EE_APP_EXCLUDE link: PHP reports the
        # resolved /var/www/html path)
        for f in ee-probe-root.php wp-content/uploads/ee-probe-upload.php wp-content/mu-plugins/ee-probe.php; do
            if grep -qE "encrypted-execution: vanilla PHP open tag \"<\?php\" in /var/www/(scrambled|html)/$f on line 1 rejected" <<<"$lg"; then nt=$((nt+1))
            else echo "      no trap line for $f"; fi
        done
        [ "$nt" = 3 ] && pass "vanilla probes (docroot, uploads, mu-plugin) trapped at the open tag, each with its log line" \
            || fail "only $nt/3 probes have a trap line in the log"
        echo "      $(grep -m1 'vanilla PHP open tag' <<<"$lg")"
    fi

    echo "== SUCCESS suite again after probes are removed =="
    success_suite quiet; rc=$?
    [ "$rc" -eq 0 ] && pass "site healthy after removing probes" || fail "site broken after removing probes ($rc checks)"

    echo "== PER-CONTAINER: a second container from the same image =="
    docker run -d --name "$B_NAME" --network "${COMPOSE_PROJECT_NAME}_wpnet" -p "$B_PORT:80" \
        -e WORDPRESS_DB_HOST=db -e WORDPRESS_DB_USER=wordpress -e WORDPRESS_DB_PASSWORD=wordpress \
        -e WORDPRESS_DB_NAME=wordpress -e SCRAMBLE_SEED="$SCRAMBLE_SEED" -e SCRAMBLE_OPEN_TAG="$SCRAMBLE_OPEN_TAG" \
        -e EE_APP_EXCLUDE=wp-content/cache "$WP_IMAGE" >/dev/null
    if wait_ready "http://localhost:$B_PORT" B "$B_NAME"; then
        lk=$(docker exec "$B_NAME" sh -c 'readlink /var/www/scrambled/wp-content/uploads; readlink /var/www/scrambled/wp-content/cache' | tr '\n' ' ')
        [ "$lk" = "/var/www/html/wp-content/uploads /var/www/html/wp-content/cache " ] \
            && pass "a user EE_APP_EXCLUDE (wp-content/cache) adds to uploads, never replaces it" \
            || fail "user EE_APP_EXCLUDE did not compose: '$lk'"
        FP_B="$(fingerprint "$B_NAME")"
        echo "      fingerprint A=$FP_A B=$FP_B"
        if [ -n "$SCRAMBLE_SEED" ]; then
            echo "      (SCRAMBLE_SEED set: A and B share a dialect by design; cross-dialect checks skipped)"
        else
            [ -n "$FP_B" ] && [ "$FP_A" != "$FP_B" ] && pass "A and B have different dialects ($FP_A vs $FP_B)" || fail "A and B share fingerprint '$FP_A'/'$FP_B'"
        fi
        b=$(curl -s -L "http://localhost:$B_PORT/")
        expect B "$b" "<title>${SITE_TITLE}" 'Hello world!' && pass "B serves the same WordPress in its own dialect" || fail "B does not serve WordPress"
        PAYLOAD='<?php echo "INJ" . "ECTED-" . (6 * 7);'
        xform() { printf '%s\n' "$PAYLOAD" | docker exec -i "$1" sh -c "cat > /tmp/p.php && php.vanilla /usr/local/bin/ee-transform.php /tmp/p.php /tmp/p.d.php $MAP >/dev/null && cat /tmp/p.d.php"; }
        drop() { # container port payload file -> "HTTP <code> <body>"
            printf '%s' "$3" | docker exec -i "$1" sh -c "cat > /var/www/scrambled/$4"
            sleep 1; curl -s -w ' HTTP %{http_code}' "http://localhost:$2/$4"
        }
        payA="$(xform "$A_NAME")"; payB="$(xform "$B_NAME")"
        echo "      A's payload: $(head -c 70 <<<"$payA" | tr '\n' ' ')"
        echo "      B's payload: $(head -c 70 <<<"$payB" | tr '\n' ' ')"
        r=$(drop "$A_NAME" "$WP_PORT" "$payA" ownA.php)
        grep -q "INJECTED-42" <<<"$r" && pass "control: A's payload executes in A (valid A-dialect code) [$r]" || fail "control: A's payload does not run in A [$r]"
        r=$(drop "$B_NAME" "$B_PORT" "$payB" ownB.php)
        grep -q "INJECTED-42" <<<"$r" && pass "control: B's payload executes in B [$r]" || fail "control: B's payload does not run in B [$r]"
        if [ -z "$SCRAMBLE_SEED" ]; then
            r=$(drop "$B_NAME" "$B_PORT" "$payA" fromA.php)
            if ! grep -q "$MARKER" <<<"$r" && grep -q 'PHP Parse error.*fromA\.php' <<<"$(docker logs "$B_NAME" 2>&1)"; then
                pass "A's payload is rejected by B (Parse error in B's log) [$r]"
            else fail "A's payload was not rejected by B [$r]"; fi
            r=$(drop "$A_NAME" "$WP_PORT" "$payB" fromB.php)
            if ! grep -q "$MARKER" <<<"$r" && grep -q 'PHP Parse error.*fromB\.php' <<<"$(wp_logs)"; then
                pass "B's payload is rejected by A (Parse error in A's log) [$r]"
            else fail "B's payload was not rejected by A [$r]"; fi
        fi
    else
        fail "container B never became ready"; docker logs "$B_NAME" 2>&1 | tail -30
    fi
    docker rm -f "$B_NAME" >/dev/null 2>&1

    echo "== RESTART: dialect reuse, plugins from the volume, uploads persistence =="
    # the supported way to add code: put it in the /var/www/html volume, restart
    wp_exec "mkdir -p /var/www/html/wp-content/plugins/ee-test-plugin && cat > /var/www/html/wp-content/plugins/ee-test-plugin/ee-test-plugin.php <<'PHP'
<?php
/**
 * Plugin Name: EE Test Plugin
 */
add_action( 'wp_footer', function () { echo '<!-- EE-PLUGIN-' . ( 6 * 7 ) . ' -->'; } );
PHP
chown -R www-data:www-data /var/www/html/wp-content/plugins/ee-test-plugin"
    # an upload (persists) and a web shell in uploads (must stay vanilla)
    wp_exec "echo ee-upload-persisted > /var/www/scrambled/wp-content/uploads/ee-upload.txt
             echo '<?php echo \"INJ\" . \"ECTED-upload-restart\";' > /var/www/scrambled/wp-content/uploads/ee-shell.php"
    docker restart "$A_NAME" >/dev/null
    if wait_ready "$BASE" A "$A_NAME"; then
        FP_A2="$(fingerprint "$A_NAME")"
        [ "$FP_A2" = "$FP_A" ] && grep -q 'reusing this container' <<<"$(docker logs "$A_NAME" 2>&1)" \
            && pass "restart reused A's dialect ($FP_A2)" || fail "restart changed the dialect ($FP_A -> $FP_A2)"
        login "$BASE" >/dev/null
        if activate_plugin "$BASE" ee-test-plugin/ee-test-plugin.php && grep -q 'EE-PLUGIN-42' <<<"$(curl -s "$BASE/")"; then
            pass "plugin added to the volume: transformed at start, activates from wp-admin, runs (EE-PLUGIN-42)"
        else fail "plugin added to the volume does not activate/run"; fi
        [ "$(curl -s "$BASE/wp-content/uploads/ee-upload.txt")" = ee-upload-persisted ] && pass "uploads persisted across restart" || fail "upload lost across restart"
        r=$(curl -s -w ' HTTP %{http_code}' "$BASE/wp-content/uploads/ee-shell.php")
        if ! grep -q "$MARKER" <<<"$r" && wp_exec 'grep -q "^<?php echo \"INJ\"" /var/www/scrambled/wp-content/uploads/ee-shell.php'; then
            pass "vanilla PHP in uploads still rejected after restart, file untransformed [$r]"
        else fail "web shell in uploads executed or was transformed after restart [$r]"; fi
        wp_exec 'rm -f /var/www/html/wp-content/uploads/ee-shell.php /var/www/html/wp-content/uploads/ee-upload.txt'
        success_suite quiet; rc=$?
        [ "$rc" -eq 0 ] && pass "site healthy after restart" || fail "site broken after restart ($rc checks)"
    else
        fail "A did not come back after restart"; wp_logs | tail -40
    fi

    if is_true "$SELFTEST"; then
        echo "== SELFTEST: SUCCESS suite must FAIL when transforms are broken =="
        # untransformed sources (core + wp-config.php) under the scrambled interpreter
        wp_exec 'cd /var/www/html && cp -a index.php wp-config.php wp-load.php wp-settings.php wp-blog-header.php wp-login.php wp-admin wp-includes /var/www/scrambled/'
        settle
        success_suite quiet; rc=$?
        [ "$rc" -gt 0 ] && pass "success suite detects broken transforms ($rc/4 checks failed, as expected)" \
                        || fail "success suite PASSED on untransformed sources: it cannot detect broken transforms"
    fi
else
    echo "== unscrambled CONTROL: NO protection; the NEGATIVE suite must detect it =="
    [ "$SERVED" = /var/www/html ] && pass "control serves the untransformed source ($SERVED)" || fail "control serves '$SERVED'"
    negative_suite
    [ "$PROBED" = 4 ] && [ "$LEAKED" -eq "$PROBED" ] \
        && pass "negative suite detects the unprotected run: marker present for all $PROBED probes" \
        || fail "only $LEAKED/$PROBED probes executed on an unprotected run (a probe is not being picked up)"
fi

rm -f "$JAR"
[ "$FAIL" -eq 0 ] || { echo "== container log (tail) =="; wp_logs | tail -40; }
cleanup
echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
