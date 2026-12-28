#!/usr/bin/env bash
# Native tests for the bounded public-catalog readiness gate. Mock every HTTP
# result so success-after-failure and both independent timeout paths are proved
# without a browser, WordPress install, Docker image, or full two-arch run.
set -Eeuo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/difftest/catalog-readiness.sh
source "$HERE/catalog-readiness.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
checks=0

fail() {
    echo "FAIL: $*" >&2
    exit 1
}
pass() {
    checks=$((checks + 1))
    echo "PASS: $*"
}

mkdir "$TMP/bin"
cat > "$TMP/product.json" <<'JSON'
[{"id":13,"name":"Fuzz Widget","prices":{"price":"999"}}]
JSON
cat > "$TMP/shop.html" <<'HTML'
<html><title>Shop - Fuzz WP</title><h2>Fuzz Widget</h2><span>9.99</span></html>
HTML
cat > "$TMP/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -u
out=
url=
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        -w) shift 2 ;;
        http://*|https://*) url=$1; shift ;;
        *) shift ;;
    esac
done
[ -n "$out" ] || exit 90
: > "$out"
attempt=$(cat "$MOCK_STATE/attempt")
if [[ "$url" == *'rest_route=/wc-admin/options'* ]]; then
    if [[ "$url" == *'options=woocommerce_coming_soon,woocommerce_store_pages_only'* ]]; then
        if [ "$MOCK_SCENARIO" = visibility-readback-fail ]; then
            printf '{"woocommerce_coming_soon":"yes","woocommerce_store_pages_only":"yes"}' > "$out"
        else
            printf '{"woocommerce_coming_soon":"no","woocommerce_store_pages_only":"no"}' > "$out"
        fi
    elif [ "$MOCK_SCENARIO" = visibility-post-fail ]; then
        printf '{"code":"woocommerce_rest_cannot_update"}' > "$out"
        printf '403'
        exit 0
    else
        printf '{"woocommerce_coming_soon":true,"woocommerce_store_pages_only":true}' > "$out"
    fi
    printf '200'
elif [[ "$url" == *'rest_route=/wc/store/v1/products'* ]]; then
    attempt=$((attempt + 1))
    printf '%s\n' "$attempt" > "$MOCK_STATE/attempt"
    case "$MOCK_SCENARIO:$attempt" in
        eventual:1) printf '000'; exit 7 ;;
        eventual:*|shop-timeout:*) cat "$MOCK_STATE/product.json" > "$out"; printf '200' ;;
        store-timeout:*) printf '[]' > "$out"; printf '200' ;;
        *) exit 91 ;;
    esac
elif [[ "$url" == *'post_type=product'* ]]; then
    case "$MOCK_SCENARIO:$attempt" in
        eventual:1) printf 'temporarily unavailable' > "$out"; printf '503' ;;
        eventual:2|shop-timeout:*) printf '<title>Shop</title><p>No products yet</p>' > "$out"; printf '200' ;;
        eventual:*|store-timeout:*) cat "$MOCK_STATE/shop.html" > "$out"; printf '200' ;;
        *) exit 92 ;;
    esac
else
    exit 93
fi
MOCK
chmod +x "$TMP/bin/curl"
export PATH="$TMP/bin:$PATH"

run_case() {
    local name=$1 attempts=$2
    MOCK_STATE="$TMP/$name"
    MOCK_SCENARIO=$name
    export MOCK_STATE MOCK_SCENARIO
    mkdir "$MOCK_STATE"
    cp "$TMP/product.json" "$TMP/shop.html" "$MOCK_STATE/"
    printf '0\n' > "$MOCK_STATE/attempt"
    set +e
    wait_for_public_catalog stock http://wordpress.test 13 "$MOCK_STATE/out" "$attempts" 0 > "$MOCK_STATE/log" 2>&1
    RESULT=$?
    set -e
}

run_case eventual 3
[ "$RESULT" -eq 0 ] || { cat "$TMP/eventual/log" >&2; fail 'success-after-failure returned nonzero'; }
[ "$(cat "$TMP/eventual/attempt")" = 3 ] || fail 'eventual readiness did not make exactly three attempts'
[ "$(wc -l < "$TMP/eventual/out/catalog-readiness.tsv" | tr -d ' ')" = 4 ] || fail 'eventual readiness did not retain every attempt and its header'
grep -q 'attempt=1/3 product_http=000 product=not-ready shop_http=503 shop=not-ready' "$TMP/eventual/log" || fail 'first transport/HTTP failures were hidden'
grep -q 'attempt=2/3 product_http=200 product=ready shop_http=200 shop=not-ready' "$TMP/eventual/log" || fail 'independent shop failure was hidden'
grep -q 'READY\[stock\].*attempt 3/3' "$TMP/eventual/log" || fail 'successful readiness was not reported'
grep -qF 'Fuzz Widget' "$TMP/eventual/out/catalog-product.json" || fail 'successful product readback was not retained'
grep -qF 'Fuzz Widget' "$TMP/eventual/out/catalog-shop.html" || fail 'successful shop response was not retained'
pass 'failed attempts remain visible and only the third fully ready attempt succeeds'

run_case store-timeout 2
[ "$RESULT" -ne 0 ] || fail 'Store API timeout returned success'
[ "$(cat "$TMP/store-timeout/attempt")" = 2 ] || fail 'Store API timeout was not bounded to two attempts'
[ "$(wc -l < "$TMP/store-timeout/out/catalog-readiness.tsv" | tr -d ' ')" = 3 ] || fail 'Store API timeout attempts were not retained'
grep -q 'FAIL\[stock\]: public catalog readiness failed after 2 attempts for product 13' "$TMP/store-timeout/log" || fail 'Store API timeout lacked a precise failure'
grep -qF 'Fuzz Widget' "$TMP/store-timeout/out/catalog-shop.html" || fail 'Store API timeout lost ready shop evidence'
grep -q '^\[\]$' "$TMP/store-timeout/out/catalog-product.json" || fail 'Store API timeout lost the final product readback'
pass 'ready shop cannot hide persistent Store API failure; timeout retains evidence'

run_case shop-timeout 2
[ "$RESULT" -ne 0 ] || fail 'shop timeout returned success'
[ "$(cat "$TMP/shop-timeout/attempt")" = 2 ] || fail 'shop timeout was not bounded to two attempts'
[ "$(wc -l < "$TMP/shop-timeout/out/catalog-readiness.tsv" | tr -d ' ')" = 3 ] || fail 'shop timeout attempts were not retained'
grep -q 'FAIL\[stock\]: public catalog readiness failed after 2 attempts for product 13' "$TMP/shop-timeout/log" || fail 'shop timeout lacked a precise failure'
grep -qF 'Fuzz Widget' "$TMP/shop-timeout/out/catalog-product.json" || fail 'shop timeout lost ready product evidence'
! grep -qF 'Fuzz Widget' "$TMP/shop-timeout/out/catalog-shop.html" || fail 'shop-timeout fixture unexpectedly contains the product'
pass 'ready Store API cannot hide persistent shop failure; timeout retains evidence'

run_visibility_case() {
    local name=$1
    MOCK_STATE="$TMP/$name"
    MOCK_SCENARIO=$name
    export MOCK_STATE MOCK_SCENARIO
    mkdir "$MOCK_STATE"
    printf '0\n' > "$MOCK_STATE/attempt"
    : > "$MOCK_STATE/cookies"
    set +e
    make_store_public stock http://wordpress.test "$MOCK_STATE/cookies" test-nonce "$MOCK_STATE/out" > "$MOCK_STATE/log" 2>&1
    RESULT=$?
    set -e
}

run_visibility_case visibility-post-fail
[ "$RESULT" -ne 0 ] || fail 'failed visibility update returned success'
grep -q 'HTTP 403' "$TMP/visibility-post-fail/log" || fail 'visibility update did not report its HTTP failure'
grep -q 'cannot_update' "$TMP/visibility-post-fail/out/store-visibility-update.json" || fail 'visibility update error response was not retained'
pass 'failed coming-soon update fails closed with its response retained'

run_visibility_case visibility-readback-fail
[ "$RESULT" -ne 0 ] || fail 'failed visibility readback returned success'
grep -q 'public-store readback failed' "$TMP/visibility-readback-fail/log" || fail 'visibility readback failure lacked precise evidence'
grep -q '"woocommerce_coming_soon":"yes"' "$TMP/visibility-readback-fail/out/store-visibility.json" || fail 'failed visibility readback was not retained'
pass 'a successful POST cannot hide a coming-soon readback mismatch'

run_visibility_case visibility-success
[ "$RESULT" -eq 0 ] || { cat "$TMP/visibility-success/log" >&2; fail 'successful store launch returned nonzero'; }
grep -q '"woocommerce_coming_soon":"no"' "$TMP/visibility-success/out/store-visibility.json" || fail 'live coming-soon readback was not retained'
grep -q '"woocommerce_store_pages_only":"no"' "$TMP/visibility-success/out/store-visibility.json" || fail 'live store-pages-only readback was not retained'
grep -q 'independently verified' "$TMP/visibility-success/log" || fail 'verified live-store success was not reported'
pass 'public-store setup requires and retains a matching option readback'

routes=$(sed -n "/done <<'URLS'/,/^URLS$/p" "$HERE/wp-plugins.sh" | sed '1d;$d' | grep -c .)
positives=$(sed -n '/case "$url" in/,/^[[:space:]]*esac$/p' "$HERE/wp-plugins.sh" | grep -cE 'require_(body|json) ')
[ "$routes" = 50 ] || fail "route sweep has $routes routes instead of 50"
[ "$positives" = 17 ] || fail "route sweep has $positives positive assertions instead of 17"
grep -Fq 'EXPECTED_POSITIVE_ASSERTIONS=17' "$HERE/wp-plugins.sh" || fail 'exact positive assertion constant is missing'
grep -Fq '[ "$positive_count" -eq "$EXPECTED_POSITIVE_ASSERTIONS" ]' "$HERE/wp-plugins.sh" || fail 'minimum-only positive assertion enforcement remains'
grep -Fq '[ "$positive_route_count" -eq "$EXPECTED_POSITIVE_ASSERTIONS" ]' "$HERE/wp-plugins.sh" || fail 'unique positive route enforcement is missing'
grep -Fq "'/?post_type=product') require_body" "$HERE/wp-plugins.sh" || fail 'the actual product archive no longer has the positive catalog assertion'
! grep -Fq "'/?pagename=shop') require_body" "$HERE/wp-plugins.sh" || fail 'the plain-permalink page-scaffold route was restored as the product-catalog oracle'
pass 'route sweep retains exactly 50 routes and exactly 17 positively asserted routes'

grep -Fxq '/?pagename=shop' "$HERE/wp-plugins.sh" || fail 'the plain-permalink shop page disappeared from the route sweep'
grep -Fxq '/?post_type=product' "$HERE/wp-plugins.sh" || fail 'the product archive disappeared from the route sweep'
grep -Fxq '/?rest_route=/wp/v2/users/me&context=edit' "$HERE/wp-plugins.sh" || fail 'administrator role assertion no longer requests the edit context'
grep -Fq '((.environment.version | length) > 0)' "$HERE/wp-plugins.sh" || fail 'system-status jq grouping regressed'
if grep -Fq '"$f" --argjson' "$HERE/wp-plugins.sh"; then
    fail 'a require_json call places optional jq arguments before its filter'
fi
jq -en '{environment:{version:"11.4.1"},database:{}} | .environment and .database and ((.environment.version | length) > 0)' >/dev/null || fail 'system-status filter rejects valid data'
grep -Fq "WP_DEBUG_DISPLAY', ! isset(" "$HERE/wp-plugins.sh" || fail 'REST/HTML debug-display contract is missing'
pass 'REST checks retain their routes, jq grouping, edit context, optional argument order, and logging contract'

printf 'RESULT: catalog readiness and differential contracts: %s checks passed\n' "$checks"
