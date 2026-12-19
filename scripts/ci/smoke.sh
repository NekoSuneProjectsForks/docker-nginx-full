#!/bin/bash
set -euo pipefail

build=$(nginx -V 2>&1)
echo "$build"
grep -Fq 'with-nginx-1.31.10.patch' <<< "$build"
for module in ngx_brotli nginx-rtmp-module nginx-dav-ext-module ModSecurity-nginx ngx_http_geoip2_module; do
	grep -Fq -- "--add-dynamic-module=/tmp/openresty/$module" <<< "$build" || {
		echo "Missing dynamic module in nginx -V: $module" >&2
		exit 1
	}
done

mkdir -p /var/log/nginx /var/cache/nginx
cat >/tmp/smoke.conf <<'CONF'
user root;
load_module /usr/lib/nginx/modules/ngx_http_brotli_filter_module.so;
load_module /usr/lib/nginx/modules/ngx_http_brotli_static_module.so;
load_module /usr/lib/nginx/modules/ngx_http_dav_ext_module.so;
load_module /usr/lib/nginx/modules/ngx_http_geoip2_module.so;
load_module /usr/lib/nginx/modules/ngx_http_modsecurity_module.so;
load_module /usr/lib/nginx/modules/ngx_rtmp_module.so;
events {}
rtmp { server { listen 1935; application live { live on; } } }
http {
	brotli on;
	brotli_static on;
	lua_shared_dict crowdsec_cache 1m;
	init_by_lua_block { require("cjson"); require("resty.http"); require("crowdsec") }
	server {
		listen 8080;
		modsecurity on;
		modsecurity_rules_file /etc/nginx/modsec/main.conf;
	}
}
CONF
nginx -t -c /tmp/smoke.conf

plugins=$(certbot plugins)
echo "$plugins"
grep -Eq '^\* dns-cloudflare[[:space:]]*$' <<< "$plugins"

/opt/certbot/bin/python - <<'PY'
from importlib.metadata import version
import certbot
import cryptography
from OpenSSL import crypto
from acme import crypto_util

with open("/constraints") as pins:
    expected = dict(line.strip().split("==") for line in pins if "==" in line)
for name in ("certbot", "cryptography", "pyOpenSSL", "acme"):
    actual = version(name)
    if actual != expected[name]:
        raise SystemExit(f"{name}: expected {expected[name]}, got {actual}")
    print(name, actual)
PY
