#!/usr/bin/env bash
# Real-world differential: run WordPress + popular plugins under the
# encrypted-execution WordPress image in BOTH modes (SCRAMBLE_ON_START=false = vanilla oracle, true =
# scrambled), activate every plugin through wp-admin (so activation hooks run
# under the interpreter being tested), seed a WooCommerce product, exercise
# front-end, admin and REST pages, and compare per-URL status/title/error flags
# plus the PHP error logs between the two modes.
#
#   difftest/wp-plugins.sh IMAGE WPDIR OUTDIR [PORT]
# WPDIR: a WordPress tree with the plugins/themes already unpacked into
# wp-content (it is copied into the container's /var/www/html volume, the way
# an operator adds code, and never modified). Plugins: every dir in
# wp-content/plugins is activated.
set -uo pipefail
IMAGE=$1; WPDIR=$2; OUT=$3; PORT=${4:-18600}
P=wpfuzz-plug; NET=$P-net; BASE="http://localhost:$PORT"
ADMIN_PASS='Str0ng!Pass#2026'
mkdir -p "$OUT"
cleanup() { docker rm -f $P-wp $P-db >/dev/null 2>&1; docker network rm $NET >/dev/null 2>&1; }

run_mode() { # mode(true|false)
    local mode=$1 o="$OUT/scramble-$1" jar
    mkdir -p "$o"; cleanup
    docker network create $NET >/dev/null
    docker run -d --name $P-db --network $NET -e MARIADB_DATABASE=wordpress -e MARIADB_USER=wordpress \
        -e MARIADB_PASSWORD=wordpress -e MARIADB_ROOT_PASSWORD=root mariadb:11 >/dev/null
    for i in $(seq 60); do docker exec $P-db healthcheck.sh --connect --innodb_initialized >/dev/null 2>&1 && break; sleep 2; done
    docker create --name $P-wp --network $NET -p $PORT:80 -e SCRAMBLE_ON_START=$mode \
        -e WORDPRESS_DB_HOST=$P-db -e WORDPRESS_DB_USER=wordpress -e WORDPRESS_DB_PASSWORD=wordpress \
        -e WORDPRESS_DB_NAME=wordpress -e WORDPRESS_DEBUG=1 \
        -e WORDPRESS_CONFIG_EXTRA="define('WP_DEBUG_LOG', '/tmp/wp-debug.log'); define('WP_DEBUG_DISPLAY', true); define('DISABLE_WP_CRON', true); define('AUTOMATIC_UPDATER_DISABLED', true); define('WP_HTTP_BLOCK_EXTERNAL', true);" \
        "$IMAGE" >/dev/null
    docker cp "$WPDIR/." $P-wp:/var/www/html/
    docker start $P-wp >/dev/null
    for i in $(seq 300); do c=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/wp-admin/install.php"); [[ $c =~ ^(200|302)$ ]] && break; sleep 2; done
    if ! [[ $c =~ ^(200|302)$ ]]; then
        echo "== scramble=$mode: WordPress never became ready (install.php: $c; running: $(docker inspect -f '{{.State.Running}}' $P-wp 2>&1)) =="
        docker logs $P-wp 2>&1 | tail -40
    fi
    docker exec $P-wp chown -R www-data:www-data /var/www/html 2>/dev/null
    jar=$(mktemp)
    curl -s -c $jar -b $jar "$BASE/wp-admin/install.php?step=1" >/dev/null
    curl -s -c $jar -b $jar --data-urlencode "weblog_title=Fuzz WP" --data-urlencode "user_name=admin" \
        --data-urlencode "admin_password=$ADMIN_PASS" --data-urlencode "admin_password2=$ADMIN_PASS" \
        --data-urlencode "pw_weak=1" --data-urlencode "admin_email=admin@example.com" --data-urlencode "blog_public=0" \
        "$BASE/wp-admin/install.php?step=2" > "$o/install.html"
    curl -s -c $jar -b $jar "$BASE/wp-login.php" >/dev/null
    curl -s -L -c $jar -b $jar --data-urlencode "log=admin" --data-urlencode "pwd=$ADMIN_PASS" \
        --data-urlencode "testcookie=1" --data-urlencode "redirect_to=$BASE/wp-admin/" "$BASE/wp-login.php" > "$o/login.html"
    # activate every plugin through its wp-admin activate link (nonce scraped)
    for plug in $(ls "$WPDIR/wp-content/plugins" | grep -v '\.php$'); do
        # retry: some plugins redirect the first admin load after activation
        # to their onboarding screen (no plugin list in that response)
        link=""
        for try in 1 2 3; do
            link=$(curl -s -c $jar -b $jar "$BASE/wp-admin/plugins.php" | grep -oE "plugins\.php\?action=activate&amp;plugin=${plug}%2F[^\"]+" | head -1 | sed 's/&amp;/\&/g')
            [ -n "$link" ] && break
        done
        if [ -z "$link" ]; then echo "$plug	no-activate-link" >> "$o/activate.tsv"; continue; fi
        code=$(curl -s -o "$o/activate-$plug.html" -w '%{http_code}' -c $jar -b $jar "$BASE/wp-admin/$link")
        echo "$plug	$code	$(grep -oiE '(Parse|Fatal) error|critical error|could not be activated' "$o/activate-$plug.html" | head -1)" >> "$o/activate.tsv"
    done
    for try in 1 2 3; do   # (an activation may redirect the next admin load to onboarding)
        curl -s -c $jar -b $jar "$BASE/wp-admin/plugins.php" | grep -oE 'plugins\.php\?action=deactivate&amp;plugin=[^"&]+' | sed 's/.*plugin=//' | sort > "$o/active.txt"
        [ -s "$o/active.txt" ] && break
    done
    # seed a WooCommerce product with the cookie-authenticated REST API
    nonce=$(curl -s -c $jar -b $jar "$BASE/wp-admin/admin-ajax.php?action=rest-nonce")
    curl -s -c $jar -b $jar -H "X-WP-Nonce: $nonce" -H 'Content-Type: application/json' \
        -d '{"name":"Fuzz Widget","type":"simple","regular_price":"9.99","status":"publish"}' \
        "$BASE/?rest_route=/wc/v3/products" > "$o/product.json"
    pid=$(grep -oE '"id":[0-9]+' "$o/product.json" | head -1 | cut -d: -f2)
    : > "$o/pages.tsv"
    while read -r url; do
        [ -z "$url" ] && continue
        url=${url//PID/${pid:-0}}
        f="$o/page-$(echo "$url" | md5sum | cut -c1-10).html"
        code=$(curl -s -L -o "$f" -w '%{http_code}' -c $jar -b $jar -H "X-WP-Nonce: $nonce" "$BASE$url")
        title=$(grep -oE '<title>[^<]{0,80}' "$f" | head -1 | sed 's/<title>//')
        err=$(grep -oiE '(Parse error|Fatal error|<b>Warning</b>|<b>Notice</b>|<b>Deprecated</b>|There has been a critical error)' "$f" | sort | uniq -c | tr -s ' ' | tr '\n' ';')
        printf '%s\t%s\t%s\t%s\n' "$url" "$code" "$title" "$err" >> "$o/pages.tsv"
    done <<'URLS'
/
/?p=1
/?rest_route=/
/?rest_route=/wp/v2/posts
/?rest_route=/wp/v2/types
/?pagename=shop
/?post_type=product
/?p=PID
/?add-to-cart=PID
/?pagename=cart
/?rest_route=/wc/v3/system_status
/?rest_route=/wp/v2/plugins
/?rest_route=/wp/v2/users/me
/?pagename=checkout
/?pagename=my-account
/?rest_route=/wc/store/v1/products
/?rest_route=/wc/store/v1/cart
/?rest_route=/wc/v3/products
/?sitemap=1
/?rest_route=/yoast/v1/get_head&url=/
/?rest_route=/contact-form-7/v1/contact-forms
/?rest_route=/jetpack/v4/connection
/?rest_route=/elementor/v1/globals
/wp-admin/
/wp-admin/plugins.php
/wp-admin/admin.php?page=wc-admin
/wp-admin/admin.php?page=wc-settings
/wp-admin/admin.php?page=wc-status
/wp-admin/edit.php?post_type=product
/wp-admin/post.php?post=PID&action=edit
/wp-admin/edit.php?post_type=shop_order
/wp-admin/admin.php?page=wpseo_dashboard
/wp-admin/admin.php?page=wpseo_page_settings
/wp-admin/admin.php?page=jetpack
/wp-admin/admin.php?page=elementor
/wp-admin/admin.php?page=elementor-settings
/wp-admin/edit.php?post_type=elementor_library
/wp-admin/admin.php?page=wpcf7
/wp-admin/admin.php?page=wpcf7-new
/wp-admin/options-general.php?page=akismet-key-config
/wp-admin/post-new.php
/wp-admin/site-editor.php
/wp-admin/themes.php
/wp-admin/options-general.php
/wp-admin/tools.php
/wp-admin/site-health.php
/wp-admin/users.php
/wp-admin/edit-comments.php
/wp-admin/upload.php
/wp-admin/customize.php
URLS
    rm -f $jar
    docker exec $P-wp sh -c 'cat /tmp/wp-debug.log 2>/dev/null' > "$o/debug.log"
    docker logs $P-wp > "$o/container.log" 2>&1
    # normalized error log: drop timestamps, keep "PHP <level>: <msg> in <file> on line N"
    sed -E 's/^\[[^]]*\] //' "$o/debug.log" | grep -E '^PHP ' | sed -E 's#/var/www/(html|scrambled)#ROOT#g' | sort | uniq -c > "$o/errors.txt"
    cleanup
}
run_mode false
run_mode true
V="$OUT/scramble-false"; S="$OUT/scramble-true"; bad=0
echo "== activation (vanilla | scrambled) =="; paste "$V/activate.tsv" "$S/activate.tsv"
# activation answers 200, or 302 to the plugin's onboarding screen
grep -qvE '	(200|302)	$' "$S/activate.tsv" && { echo "FAIL: a plugin did not activate cleanly under scrambled"; bad=1; }
[ "$(wc -l < "$S/active.txt")" -ge "$(grep -c . "$S/activate.tsv")" ] || { echo "FAIL: not every plugin is active under scrambled"; bad=1; }
echo "== active plugins =="; cat "$S/active.txt"
diff "$V/active.txt" "$S/active.txt" >/dev/null || { echo "FAIL: active plugin sets differ"; bad=1; }
echo "== pages: status/title/error flags that differ (vanilla < > scrambled) =="
if diff "$V/pages.tsv" "$S/pages.tsv"; then echo none; else echo "FAIL: pages differ"; bad=1; fi
echo "== pages with PHP errors in body (scrambled run; same in vanilla if not listed above) =="
awk -F'\t' '$4!=""' "$S/pages.tsv"
awk -F'\t' '$4 ~ /Parse|Fatal|critical/' "$S/pages.tsv" | grep -q . && { echo "FAIL: fatal/parse error in a scrambled page"; bad=1; }
echo "== PHP log lines only in the scrambled run =="
# (diff exits 1 when there ARE differences: `|| true`, or pipefail would hide them)
new=$({ diff <(sed -E 's/^ *[0-9]+ //' "$V/errors.txt" | sort -u) <(sed -E 's/^ *[0-9]+ //' "$S/errors.txt" | sort -u) || true; } \
      | sed -n 's/^> //p')
allowed="$(grep -v '^#' "$(dirname "$0")/scrambled-only-log-lines.txt" | grep .)"
[ -n "$new" ] && sed 's/^/> /' <<<"$new"
# (compared without "on line N": core line numbers move between WordPress releases)
unexp=$(sed -E 's/ on line [0-9]+$//' <<<"$new" | grep -vxF -f <(sed -E 's/ on line [0-9]+$//' <<<"$allowed") | grep . || true)
if [ -n "$unexp" ]; then echo "FAIL: new PHP log lines (not in scrambled-only-log-lines.txt):"; sed 's/^/  /' <<<"$unexp"; bad=1
elif [ -n "$new" ]; then echo "   (all listed in scrambled-only-log-lines.txt: by design)"; fi
n=$(cat "$S/debug.log" "$S/container.log" | grep -cE 'PHP (Fatal|Parse) error' || true)
echo "== scrambled PHP fatal/parse errors in logs: $n =="; [ "$n" = 0 ] || bad=1
[ $bad = 0 ] && echo "RESULT: plugin differential clean" || echo "RESULT: plugin differential FAILED"
exit $bad
