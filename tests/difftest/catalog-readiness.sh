#!/usr/bin/env bash
# Wait until a newly created WooCommerce product is visible through both public
# discovery (Store API) and the public shop page. Every attempt is recorded;
# the latest JSON and HTML responses remain available on success and failure.

make_store_public() { # label base-url cookie-jar rest-nonce output-dir
    local label=$1 base=$2 jar=$3 nonce=$4 out=$5
    local endpoint="$base/?rest_route=/wc-admin/options"
    local update_response="$out/store-visibility-update.json"
    local readback="$out/store-visibility.json"
    local code

    mkdir -p "$out"
    # Fresh WooCommerce installs default to a public coming-soon placeholder.
    # Exercise the real shop instead, using WooCommerce's authenticated options
    # API, then independently read back the values rather than trusting POST.
    code=$(curl -sS -c "$jar" -b "$jar" -o "$update_response" -w '%{http_code}' \
        -H "X-WP-Nonce: $nonce" -H 'Content-Type: application/json' \
        -d '{"woocommerce_coming_soon":"no","woocommerce_store_pages_only":"no"}' \
        "$endpoint")
    [ "$code" = 200 ] || {
        echo "FAIL[$label]: could not disable WooCommerce coming-soon mode (HTTP $code); retained $update_response" >&2
        head -c 1000 "$update_response" >&2
        printf '\n' >&2
        return 1
    }
    code=$(curl -sS -c "$jar" -b "$jar" -o "$readback" -w '%{http_code}' \
        -H "X-WP-Nonce: $nonce" "$endpoint&options=woocommerce_coming_soon,woocommerce_store_pages_only")
    if [ "$code" != 200 ] || ! jq -e '
        .woocommerce_coming_soon == "no"
        and .woocommerce_store_pages_only == "no"
    ' "$readback" >/dev/null 2>&1; then
        echo "FAIL[$label]: WooCommerce public-store readback failed (HTTP $code); retained $readback" >&2
        head -c 1000 "$readback" >&2
        printf '\n' >&2
        return 1
    fi
    printf 'READY[%s]: WooCommerce coming-soon mode disabled and independently verified\n' "$label"
}

wait_for_public_catalog() { # label base-url product-id output-dir attempts delay-seconds
    local label=$1 base=$2 pid=$3 out=$4 attempts=$5 delay=$6
    local product_url="$base/?rest_route=/wc/store/v1/products&include=$pid"
    # With plain permalinks, ?post_type=product is the product archive;
    # ?pagename=shop can render only the WP page's template scaffolding.
    local shop_url="$base/?post_type=product"
    local product_response="$out/catalog-product.json"
    local shop_response="$out/catalog-shop.html"
    local evidence="$out/catalog-readiness.tsv"
    local attempt product_code shop_code product_status shop_status

    [[ "$attempts" =~ ^[1-9][0-9]*$ ]] || { echo "FAIL[$label]: invalid catalog readiness attempt count '$attempts'" >&2; return 2; }
    [[ "$delay" =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo "FAIL[$label]: invalid catalog readiness delay '$delay'" >&2; return 2; }
    mkdir -p "$out"
    printf 'attempt\tproduct_http\tproduct_status\tshop_http\tshop_status\n' > "$evidence"

    for ((attempt = 1; attempt <= attempts; attempt++)); do
        # These are deliberately unauthenticated requests: a valid create
        # response alone does not prove the public catalog is ready.
        : > "$product_response"
        product_code=$(curl -sS -o "$product_response" -w '%{http_code}' "$product_url" || true)
        product_status=not-ready
        if [ "$product_code" = 200 ] && jq -e --argjson pid "$pid" '
            length == 1
            and .[0].id == $pid
            and .[0].name == "Fuzz Widget"
            and ((.[0].prices.price | tonumber) == 999)
        ' "$product_response" >/dev/null 2>&1; then
            product_status=ready
        fi

        : > "$shop_response"
        shop_code=$(curl -sS -L -o "$shop_response" -w '%{http_code}' "$shop_url" || true)
        shop_status=not-ready
        if [ "$shop_code" = 200 ] && grep -qF 'Fuzz Widget' "$shop_response" && grep -qE '9\.99' "$shop_response"; then
            shop_status=ready
        fi

        printf '%s\t%s\t%s\t%s\t%s\n' "$attempt" "$product_code" "$product_status" "$shop_code" "$shop_status" >> "$evidence"
        printf 'catalog-readiness[%s] attempt=%s/%s product_http=%s product=%s shop_http=%s shop=%s\n' \
            "$label" "$attempt" "$attempts" "$product_code" "$product_status" "$shop_code" "$shop_status"

        if [ "$product_status" = ready ] && [ "$shop_status" = ready ]; then
            printf 'READY[%s]: public Store API and shop expose product %s (attempt %s/%s)\n' \
                "$label" "$pid" "$attempt" "$attempts"
            return 0
        fi
        if [ "$attempt" -lt "$attempts" ]; then
            sleep "$delay"
        fi
    done

    printf 'FAIL[%s]: public catalog readiness failed after %s attempts for product %s; retained %s, %s and %s\n' \
        "$label" "$attempts" "$pid" "$product_response" "$shop_response" "$evidence" >&2
    printf 'Last public product readback (first 1000 bytes):\n' >&2
    head -c 1000 "$product_response" >&2
    printf '\n' >&2
    return 1
}
