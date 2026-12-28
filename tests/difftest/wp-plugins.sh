#!/usr/bin/env bash
# Real-world positive differential: official stock WordPress, the EE image with
# scrambling off, and the same EE image scrambled. Stock is an independent
# oracle; scrambling-off is not the only control. Activate the exact six-plugin
# corpus through wp-admin, create and validate a WooCommerce product, exercise
# 50 front-end/admin/REST routes with body/business-data assertions, and compare
# status/title/error flags plus normalized PHP logs.
#
#   difftest/wp-plugins.sh IMAGE WPDIR OUTDIR [PORT] [STOCK_IMAGE] [DB_IMAGE]
# STOCK_IMAGE/DB_IMAGE default to official tags; CI pins both by digest.
set -Eeuo pipefail
# shellcheck source=tests/difftest/catalog-readiness.sh
source "$(dirname "$0")/catalog-readiness.sh"
IMAGE=$1
WPDIR=$2
OUT=$3
PORT=${4:-18600}
STOCK_IMAGE=${5:-wordpress:php8.5-apache}
DB_IMAGE=${6:-mariadb:11}
P=wpfuzz-plug
NET=$P-net
BASE="http://localhost:$PORT"
ADMIN_PASS='Str0ng!Pass#2026'
EXPECTED_URLS=50
EXPECTED_POSITIVE_ASSERTIONS=17
EXPECTED_PLUGINS=(akismet contact-form-7 elementor jetpack woocommerce wordpress-seo)
mkdir -p "$OUT"

cleanup() {
    docker rm -f $P-wp $P-db >/dev/null 2>&1 || true
    docker network rm $NET >/dev/null 2>&1 || true
}
trap cleanup EXIT

plugins=()
while IFS= read -r plugin; do plugins+=("$plugin"); done < <(
    find "$WPDIR/wp-content/plugins" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort
)
[ "${#plugins[@]}" -eq 6 ] || { echo "FAIL: expected exactly six plugin directories, got ${#plugins[@]}: ${plugins[*]-}" >&2; exit 1; }
[ "$(printf '%s\n' "${plugins[@]}")" = "$(printf '%s\n' "${EXPECTED_PLUGINS[@]}")" ] || {
    echo "FAIL: plugin corpus '${plugins[*]}' != required '${EXPECTED_PLUGINS[*]}'" >&2; exit 1;
}
# The count is guarded below against the actual emitted pages; derive any
# documentation number from this same test rather than a free-running estimate.

retain_failure_response() { # mode response-file
    # Keep just the diagnostic response, rather than uploading every full page.
    cp "$2" "$OUT/$1/failure-response.html" 2>/dev/null || true
}

require_body() { # mode relative-url expected-code body-file regex...
    local mode=$1 url=$2 want=$3 file=$4 re
    shift 4
    [ -s "$file" ] || { retain_failure_response "$mode" "$file"; echo "FAIL[$mode] $url has an empty response body" >&2; return 1; }
    [ "$REPLY_CODE" = "$want" ] || { retain_failure_response "$mode" "$file"; echo "FAIL[$mode] $url HTTP $REPLY_CODE, expected $want" >&2; return 1; }
    for re in "$@"; do
        grep -qE -- "$re" "$file" || { retain_failure_response "$mode" "$file"; echo "FAIL[$mode] $url missing body assertion: $re" >&2; return 1; }
    done
    printf '%s\tbody\t%s\n' "$url" OK >> "$CURRENT_ASSERTIONS"
}

require_json() { # mode relative-url expected-code body-file jq-filter [args...]
    local mode=$1 url=$2 want=$3 file=$4 filter=$5
    shift 5
    [ -s "$file" ] || { retain_failure_response "$mode" "$file"; echo "FAIL[$mode] $url has an empty JSON response" >&2; return 1; }
    [ "$REPLY_CODE" = "$want" ] || { retain_failure_response "$mode" "$file"; echo "FAIL[$mode] $url HTTP $REPLY_CODE, expected $want" >&2; return 1; }
    jq -e "$@" "$filter" "$file" >/dev/null || { retain_failure_response "$mode" "$file"; echo "FAIL[$mode] $url failed JSON assertion: $filter" >&2; head -c 500 "$file" >&2; echo >&2; return 1; }
    printf '%s\tjson\t%s\n' "$url" OK >> "$CURRENT_ASSERTIONS"
}

run_mode() { # label stock|vanilla|scrambled, image, scramble(true|false)
    local label=$1 image=$2 mode=$3 o="$OUT/$1" jar c i ready code nonce pid url f title err positive_count positive_route_count
    CURRENT_ASSERTIONS="$o/assertions.tsv"
    mkdir -p "$o"
    cleanup
    docker network create $NET >/dev/null
    docker run -d --name $P-db --network $NET -e MARIADB_DATABASE=wordpress -e MARIADB_USER=wordpress \
        -e MARIADB_PASSWORD=wordpress -e MARIADB_ROOT_PASSWORD=root "$DB_IMAGE" >/dev/null
    ready=false
    for i in $(seq 60); do
        if docker exec $P-db healthcheck.sh --connect --innodb_initialized >/dev/null 2>&1; then ready=true; break; fi
        sleep 2
    done
    if [ "$ready" != true ]; then
        docker logs $P-db >&2 || true
        echo "FAIL[$label]: database never became healthy" >&2
        return 1
    fi
    # Keep warning/error bodies for every HTML comparison. REST responses must
    # stay machine-readable; their warnings remain in debug.log comparison.
    docker create --name $P-wp --network $NET -p $PORT:80 -e SCRAMBLE_ON_START=$mode \
        -e WORDPRESS_DB_HOST=$P-db -e WORDPRESS_DB_USER=wordpress -e WORDPRESS_DB_PASSWORD=wordpress \
        -e WORDPRESS_DB_NAME=wordpress -e WORDPRESS_DEBUG=1 \
        -e WORDPRESS_CONFIG_EXTRA="define('WP_DEBUG_LOG', '/tmp/wp-debug.log'); define('WP_DEBUG_DISPLAY', ! isset(\$_GET['rest_route'])); define('DISABLE_WP_CRON', true); define('AUTOMATIC_UPDATER_DISABLED', true); define('WP_HTTP_BLOCK_EXTERNAL', true);" \
        "$image" >/dev/null
    docker cp "$WPDIR/." $P-wp:/var/www/html/
    docker start $P-wp >/dev/null
    c=000
    for ((i = 1; i <= 300; i++)); do
        c=$(curl -s -o "$o/ready.html" -w '%{http_code}' "$BASE/wp-admin/install.php" || true)
        [[ "$c" =~ ^200$ ]] && break
        [ "$(docker inspect -f '{{.State.Running}}' $P-wp 2>/dev/null)" = false ] && break
        sleep 2
    done
    if [ "$c" != 200 ] || ! grep -q 'name="weblog_title"' "$o/ready.html"; then
        echo "FAIL[$label]: installer never became ready (HTTP $c)" >&2
        docker logs $P-wp 2>&1 | tail -60 >&2
        return 1
    fi
    docker exec $P-wp chown -R www-data:www-data /var/www/html
    jar=$(mktemp)
    code=$(curl -sS -c "$jar" -b "$jar" -o "$o/install-step1.html" -w '%{http_code}' "$BASE/wp-admin/install.php?step=1")
    if [ "$code" != 200 ] || ! grep -q 'name="weblog_title"' "$o/install-step1.html"; then echo "FAIL[$label]: installer step 1 ($code)" >&2; return 1; fi
    code=$(curl -sS -c "$jar" -b "$jar" -o "$o/install.html" -w '%{http_code}' \
        --data-urlencode "weblog_title=Fuzz WP" --data-urlencode "user_name=admin" \
        --data-urlencode "admin_password=$ADMIN_PASS" --data-urlencode "admin_password2=$ADMIN_PASS" \
        --data-urlencode "pw_weak=1" --data-urlencode "admin_email=admin@example.com" --data-urlencode "blog_public=0" \
        "$BASE/wp-admin/install.php?step=2")
    if [ "$code" != 200 ] || ! grep -q '<h1>Success!</h1>' "$o/install.html"; then echo "FAIL[$label]: installer did not return Success ($code)" >&2; return 1; fi
    code=$(curl -sS -c "$jar" -b "$jar" -o "$o/login-form.html" -w '%{http_code}' "$BASE/wp-login.php")
    if [ "$code" != 200 ] || ! grep -q 'name="log"' "$o/login-form.html"; then echo "FAIL[$label]: login form invalid ($code)" >&2; return 1; fi
    code=$(curl -sS -L -c "$jar" -b "$jar" -o "$o/login.html" -w '%{http_code}' \
        --data-urlencode "log=admin" --data-urlencode "pwd=$ADMIN_PASS" \
        --data-urlencode "testcookie=1" --data-urlencode "redirect_to=$BASE/wp-admin/" "$BASE/wp-login.php")
    if [ "$code" != 200 ] || ! grep -q '<title>Dashboard' "$o/login.html" || ! grep -q 'id="wpadminbar"' "$o/login.html"; then
        echo "FAIL[$label]: login did not reach an authenticated dashboard ($code)" >&2
        return 1
    fi
    printf 'install-login\tvalidated\n' > "$CURRENT_ASSERTIONS"

    # Activate every expected plugin through its wp-admin nonce link, so all
    # activation hooks run under this mode's interpreter.
    : > "$o/activate.tsv"
    local plugin link try
    for plugin in "${EXPECTED_PLUGINS[@]}"; do
        link=""
        for ((try = 1; try <= 3; try++)); do
            link=$(curl -sS -c "$jar" -b "$jar" "$BASE/wp-admin/plugins.php" | grep -oE "plugins\.php\?action=activate&amp;plugin=${plugin}%2F[^\"]+" | head -1 | sed 's/&amp;/\&/g' || true)
            [ -n "$link" ] && break
        done
        if [ -z "$link" ]; then
            printf '%s\tno-activate-link\t\n' "$plugin" >> "$o/activate.tsv"
            echo "FAIL[$label]: no activation link for $plugin" >&2
            return 1
        fi
        code=$(curl -sS -o "$o/activate-$plugin.html" -w '%{http_code}' -c "$jar" -b "$jar" "$BASE/wp-admin/$link")
        err=$(grep -oiE '(Parse|Fatal) error|critical error|could not be activated' "$o/activate-$plugin.html" | head -1 || true)
        printf '%s\t%s\t%s\n' "$plugin" "$code" "$err" >> "$o/activate.tsv"
        [[ "$code" =~ ^(200|302)$ ]] && [ -z "$err" ] || { echo "FAIL[$label]: $plugin activation HTTP $code: $err" >&2; return 1; }
    done
    [ "$(wc -l < "$o/activate.tsv")" -eq 6 ] || { echo "FAIL[$label]: activation is not exactly six records" >&2; return 1; }
    : > "$o/active.txt"
    for ((try = 1; try <= 3; try++)); do
        curl -sS -c "$jar" -b "$jar" "$BASE/wp-admin/plugins.php" | grep -oE 'plugins\.php\?action=deactivate&amp;plugin=[^"&]+' | sed 's/.*plugin=//' | sort > "$o/active.txt" || true
        [ -s "$o/active.txt" ] && break
    done
    sed -E 's/%2[Ff].*$//' "$o/active.txt" | sort -u > "$o/active-dirs.txt"
    [ "$(wc -l < "$o/active-dirs.txt")" -eq 6 ] && [ "$(cat "$o/active-dirs.txt")" = "$(printf '%s\n' "${EXPECTED_PLUGINS[@]}")" ] \
        || { echo "FAIL[$label]: active plugin set is not the exact six-plugin corpus" >&2; cat "$o/active-dirs.txt" >&2; return 1; }

    nonce=$(curl -fsS -c "$jar" -b "$jar" "$BASE/wp-admin/admin-ajax.php?action=rest-nonce")
    [[ "$nonce" =~ ^[[:alnum:]]+$ ]] || { echo "FAIL[$label]: empty/invalid REST nonce" >&2; return 1; }
    make_store_public "$label" "$BASE" "$jar" "$nonce" "$o"
    code=$(curl -sS -c "$jar" -b "$jar" -o "$o/product.json" -w '%{http_code}' \
        -H "X-WP-Nonce: $nonce" -H 'Content-Type: application/json' \
        -d '{"name":"Fuzz Widget","type":"simple","regular_price":"9.99","status":"publish"}' \
        "$BASE/?rest_route=/wc/v3/products")
    [ "$code" = 201 ] || { echo "FAIL[$label]: Woo product creation HTTP $code" >&2; cat "$o/product.json" >&2; return 1; }
    pid=$(jq -er 'select(.name == "Fuzz Widget" and .type == "simple" and .regular_price == "9.99" and .status == "publish" and .catalog_visibility == "visible" and .stock_status == "instock") | .id | select(type == "number" and . > 0)' "$o/product.json")
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || { echo "FAIL[$label]: invalid Woo product ID '$pid'" >&2; return 1; }
    printf '%s\n' "$pid" > "$o/product-id.txt"

    # A valid admin REST create response is not sufficient evidence that the
    # product is publicly discoverable. Wait (bounded) for both the public
    # Store API and shop to expose it, retaining every attempt and the final
    # JSON/HTML response whether this gate succeeds or fails.
    wait_for_public_catalog "$label" "$BASE" "$pid" "$o" 15 2

    : > "$o/pages.tsv"
    while read -r url; do
        [ -z "$url" ] && continue
        url=${url//PID/$pid}
        f="$o/page-$(printf '%s' "$url" | md5sum | cut -c1-10).html"
        REPLY_CODE=$(curl -sS -L -o "$f" -w '%{http_code}' -c "$jar" -b "$jar" -H "X-WP-Nonce: $nonce" "$BASE$url")
        title=$(grep -oE '<title>[^<]{0,80}' "$f" | head -1 | sed 's/<title>//' || true)
        err=$(grep -oiE '(Parse error|Fatal error|<b>Warning</b>|<b>Notice</b>|<b>Deprecated</b>|There has been a critical error)' "$f" | sort | uniq -c | tr -s ' ' | tr '\n' ';' || true)
        printf '%s\t%s\t%s\t%s\n' "$url" "$REPLY_CODE" "$title" "$err" >> "$o/pages.tsv"
        [ "$REPLY_CODE" != 000 ] && [ -s "$f" ] || { echo "FAIL[$label]: empty/unreachable response $url ($REPLY_CODE)" >&2; return 1; }

        # Representative POSITIVE page/REST/business assertions. Identical error
        # pages, blank bodies, or matching titles alone cannot satisfy these.
        # ?post_type=product is the positive catalog route with plain permalinks;
        # ?pagename=shop remains exercised and compared below but can be only a
        # generic WP-page template without the product collection.
        case "$url" in
            /) require_body "$label" "$url" 200 "$f" '<title>Fuzz WP' 'Hello world!' ;;
            '/?p=1') require_body "$label" "$url" 200 "$f" 'Hello world!' 'Welcome to WordPress\. This is your first post\.' ;;
            '/?rest_route=/wp/v2/posts') require_json "$label" "$url" 200 "$f" 'length > 0 and (.[0].title.rendered == "Hello world!") and (.[0].content.rendered | contains("Welcome to WordPress"))' ;;
            '/?post_type=product') require_body "$label" "$url" 200 "$f" 'Fuzz Widget' '9\.99' ;;
            "/?p=$pid") require_body "$label" "$url" 200 "$f" 'Fuzz Widget' '9\.99' ;;
            "/?add-to-cart=$pid") require_body "$label" "$url" 200 "$f" 'Fuzz Widget' ;;
            '/?pagename=cart') require_body "$label" "$url" 200 "$f" 'Fuzz Widget' ;;
            '/?rest_route=/wc/v3/system_status') require_json "$label" "$url" 200 "$f" '.environment and .database and ((.environment.version | length) > 0)' ;;
            '/?rest_route=/wp/v2/plugins') require_json "$label" "$url" 200 "$f" '[.[] | select(.status == "active")] | length == 6' ;;
            '/?rest_route=/wp/v2/users/me&context=edit') require_json "$label" "$url" 200 "$f" '.slug == "admin" and (.roles | index("administrator"))' ;;
            '/?rest_route=/wc/store/v1/products') require_json "$label" "$url" 200 "$f" 'any(.[]; .id == $pid and .name == "Fuzz Widget" and (.prices.price | tonumber) == 999)' --argjson pid "$pid" ;;
            '/?rest_route=/wc/store/v1/cart') require_json "$label" "$url" 200 "$f" 'any(.items[]; .id == $pid and .name == "Fuzz Widget" and .quantity >= 1)' --argjson pid "$pid" ;;
            '/?rest_route=/wc/v3/products') require_json "$label" "$url" 200 "$f" 'any(.[]; .id == $pid and .name == "Fuzz Widget" and .regular_price == "9.99")' --argjson pid "$pid" ;;
            '/wp-admin/') require_body "$label" "$url" 200 "$f" '<title>Dashboard' 'id="wpadminbar"' ;;
            '/wp-admin/plugins.php') require_body "$label" "$url" 200 "$f" 'WooCommerce' 'Yoast SEO' 'Contact Form 7' ;;
            "/wp-admin/post.php?post=$pid&action=edit") require_body "$label" "$url" 200 "$f" 'Fuzz Widget' ;;
            '/wp-admin/edit.php?post_type=product') require_body "$label" "$url" 200 "$f" 'Fuzz Widget' ;;
        esac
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
/?rest_route=/wp/v2/users/me&context=edit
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
    [ "$(wc -l < "$o/pages.tsv")" -eq "$EXPECTED_URLS" ] || { echo "FAIL[$label]: exercised $(wc -l < "$o/pages.tsv") routes, expected $EXPECTED_URLS" >&2; return 1; }
    positive_count=$(grep -c $'\tOK$' "$CURRENT_ASSERTIONS" || true)
    positive_route_count=$(awk -F'\t' '$3 == "OK" { print $1 }' "$CURRENT_ASSERTIONS" | sort -u | wc -l | tr -d ' ')
    [ "$positive_count" -eq "$EXPECTED_POSITIVE_ASSERTIONS" ] && [ "$positive_route_count" -eq "$EXPECTED_POSITIVE_ASSERTIONS" ] || {
        echo "FAIL[$label]: got $positive_count positive assertions over $positive_route_count unique routes, expected exactly $EXPECTED_POSITIVE_ASSERTIONS" >&2
        return 1
    }
    rm -f "$jar"
    docker exec $P-wp sh -c 'cat /tmp/wp-debug.log 2>/dev/null || true' > "$o/debug.log"
    docker logs $P-wp > "$o/container.log" 2>&1
    sed -E 's/^\[[^]]*\] //' "$o/debug.log" | grep -E '^PHP ' | sed -E 's#/var/www/(html|scrambled)#ROOT#g' | sort | uniq -c > "$o/errors.txt" || true
    printf '%s\t%s\t%s\n' "$label" "$image" "$pid" >> "$OUT/modes.tsv"
    cleanup
}

: > "$OUT/modes.tsv"
run_mode stock "$STOCK_IMAGE" false
run_mode vanilla "$IMAGE" false
run_mode scrambled "$IMAGE" true
K="$OUT/stock"; V="$OUT/vanilla"; S="$OUT/scrambled"; bad=0

echo "== stock WordPress control vs EE vanilla =="
for f in active-dirs.txt pages.tsv errors.txt; do
    diff "$K/$f" "$V/$f" || { echo "FAIL: stock and EE vanilla controls differ in $f"; bad=1; }
done

echo "== activation (EE vanilla | scrambled) =="
paste "$V/activate.tsv" "$S/activate.tsv"
echo "== active plugins =="
cat "$S/active.txt"
diff "$V/active.txt" "$S/active.txt" >/dev/null || { echo "FAIL: active plugin sets differ"; bad=1; }
echo "== pages: status/title/error flags that differ (EE vanilla < > scrambled) =="
if diff "$V/pages.tsv" "$S/pages.tsv"; then echo none; else echo "FAIL: pages differ"; bad=1; fi
echo "== pages with PHP errors in body (scrambled run; same in vanilla if not listed above) =="
awk -F'\t' '$4!=""' "$S/pages.tsv"
fatal_pages=$(awk -F'\t' '$4 ~ /Parse|Fatal|critical/' "$S/pages.tsv")
if [ -n "$fatal_pages" ]; then echo "FAIL: fatal/parse error in a scrambled page"; bad=1; fi

echo "== PHP log lines only in the scrambled run =="
new=$({ diff <(sed -E 's/^ *[0-9]+ //' "$V/errors.txt" | sort -u) <(sed -E 's/^ *[0-9]+ //' "$S/errors.txt" | sort -u) || true; } | sed -n 's/^> //p')
allowed="$(sed '/^#/d;/^[[:space:]]*$/d' "$(dirname "$0")/scrambled-only-log-lines.txt")"
[ -z "$new" ] || sed 's/^/> /' <<<"$new"
unexp=$(sed -E 's/ on line [0-9]+$//' <<<"$new" | grep -vxF -f <(sed -E 's/ on line [0-9]+$//' <<<"$allowed") | grep . || true)
if [ -n "$unexp" ]; then echo "FAIL: new PHP log lines (not in scrambled-only-log-lines.txt):"; sed 's/^/  /' <<<"$unexp"; bad=1
elif [ -n "$new" ]; then echo "   (all listed in scrambled-only-log-lines.txt: by design)"; fi
n=$(cat "$S/debug.log" "$S/container.log" | grep -cE 'PHP (Fatal|Parse) error' || true)
echo "== scrambled PHP fatal/parse errors in logs: $n =="
[ "$n" = 0 ] || bad=1

for mode in stock vanilla scrambled; do
    for artifact in install.html login.html activate.tsv active.txt active-dirs.txt product.json product-id.txt store-visibility-update.json store-visibility.json catalog-readiness.tsv catalog-product.json catalog-shop.html pages.tsv assertions.tsv errors.txt debug.log container.log; do
        [ -f "$OUT/$mode/$artifact" ] || { echo "FAIL: required result artifact $OUT/$mode/$artifact missing"; bad=1; }
    done
done
{
    printf 'plugins\t6\nurls_per_mode\t%s\nmodes\tstock,vanilla,scrambled\n' "$EXPECTED_URLS"
    printf 'positive_assertions_per_mode_exact\t%s\n' "$EXPECTED_POSITIVE_ASSERTIONS"
    printf 'result\t%s\n' "$([ "$bad" = 0 ] && echo clean || echo failed)"
} > "$OUT/summary.txt"
[ "$bad" = 0 ] && echo "RESULT: three-way plugin differential clean (6 plugins, $EXPECTED_URLS URLs/mode, stock + EE vanilla + scrambled)" || echo "RESULT: plugin differential FAILED"
exit "$bad"
