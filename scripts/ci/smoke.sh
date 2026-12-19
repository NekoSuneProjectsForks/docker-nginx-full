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
modules=/usr/lib/nginx/modules
loaders=/etc/nginx/modules
for name in \
	ngx_http_brotli_filter_module \
	ngx_http_brotli_static_module \
	ngx_http_dav_ext_module \
	ngx_stream_geoip2_module \
	ngx_http_geoip2_module \
	ngx_http_modsecurity_module \
	ngx_rtmp_module; do
	test -s "$modules/$name.so"
done
for module in "$modules"/*.so; do
	grep -Fxq "load_module $module;" "$loaders/$(basename "$module" .so).conf"
done

cat >/tmp/smoke.conf <<'CONF'
user root;
include /etc/nginx/modules/*.conf;
events {}
stream {}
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

# Exercise the request phases: a rewrite-phase return would skip the limiters.
echo ok >/tmp/ready.txt
cat >/tmp/protection.conf <<'CONF'
user root;
include /etc/nginx/modules/*.conf;
events {}
http {
	limit_req_zone $binary_remote_addr zone=smoke_requests:1m rate=1r/m;
	limit_conn_zone $binary_remote_addr zone=smoke_connections:1m;
	init_by_lua_block {
		require("resty.limit.req")
		require("resty.limit.conn")
		require("resty.lrucache")
		require("resty.string")
		require("resty.http")
	}
	server {
		listen 127.0.0.1:8080;
		server_name localhost;
		root /tmp;
		location = /ready.txt {
			limit_conn smoke_connections 2;
			limit_req zone=smoke_requests;
			limit_req_status 429;
		}
		location = /policy {
			modsecurity on;
			modsecurity_rules_file /etc/nginx/modsec/main.conf;
			modsecurity_rules 'SecRule REQUEST_HEADERS:X-Smoke "@streq deny" "id:10001,phase:1,deny,status:403,nolog"';
			alias /tmp/ready.txt;
		}
	}
}
CONF
nginx -c /tmp/protection.conf -g 'daemon off;' &
pid=$!
trap 'kill -QUIT "$pid" 2>/dev/null || true' EXIT
url=http://localhost:8080
curl -4fsS --retry 4 --retry-connrefused --retry-delay 1 "$url/ready.txt" | grep -qx ok
test "$(curl -4sS -o /dev/null -w '%{http_code}' "$url/ready.txt")" = 429
curl -4fsS "$url/policy" | grep -qx ok
test "$(curl -4sS -H 'X-Smoke: deny' -o /dev/null -w '%{http_code}' "$url/policy")" = 403
kill -QUIT "$pid"
wait "$pid"
trap - EXIT

# Start a minimal NPM-style config with each optional loader absent in turn.
cat >/tmp/optional.conf <<'CONF'
user root;
include /etc/nginx/modules/*.conf;
events {}
http { server { listen 127.0.0.1:8080; return 204; } }
stream {}
CONF
for loader in "$loaders"/*.conf; do
	mv "$loader" /tmp/disabled.conf
	nginx -c /tmp/optional.conf -g 'daemon off;' &
	pid=$!
	curl -fsS --retry 4 --retry-connrefused --retry-delay 1 http://127.0.0.1:8080/
	kill -QUIT "$pid"
	wait "$pid"
	mv /tmp/disabled.conf "$loader"
done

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
