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
	lua_shared_dict healthcheck 1m;
	init_by_lua_block {
		require("resty.limit.req")
		require("resty.limit.conn")
		require("resty.limit.traffic")
		require("resty.lrucache")
		require("resty.string")
		require("resty.sha256")
		require("resty.http")
		require("resty.jwt")
		require("resty.cookie")
		require("resty.session")
		require("resty.openidc")
		require("resty.upstream.healthcheck")
	}
	upstream smoke_backend {
		server 127.0.0.1:8080;
	}
	# Active health checks in Lua (in place of the ngx_http_upstream_check C module)
	init_worker_by_lua_block {
		local ok, err = require("resty.upstream.healthcheck").spawn_checker({
			shm = "healthcheck", upstream = "smoke_backend", type = "http",
			http_req = "GET /health HTTP/1.0\r\nHost: localhost\r\n\r\n",
			interval = 2000, timeout = 1000, valid_statuses = {204},
		})
		if not ok then ngx.log(ngx.ERR, "healthcheck: ", err) error(err) end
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
		# Challenge page pattern: first visit gets a signed cookie, later visits pass with it
		location = /challenge {
			content_by_lua_block {
				local jwt = require("resty.jwt")
				local cookie = assert(require("resty.cookie"):new())
				local secret = "smoke-test-secret"
				local token = cookie:get("npm_challenge")
				if token then
					local checked = jwt:verify(secret, token)
					if checked.verified and checked.payload.sub == ngx.var.remote_addr then
						return ngx.say("passed")
					end
					return ngx.exit(403)
				end
				local signed = jwt:sign(secret, {
					header = { typ = "JWT", alg = "HS256" },
					payload = { sub = ngx.var.remote_addr, exp = ngx.time() + 60 },
				})
				assert(cookie:set({ key = "npm_challenge", value = signed, path = "/", httponly = true }))
				ngx.say("challenge")
			}
		}
		location = /health { return 204; }
		location = /upstreams {
			content_by_lua_block {
				ngx.print(require("resty.upstream.healthcheck").status_page())
			}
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

jar=/tmp/challenge.jar
curl -4fsS -c "$jar" "$url/challenge" | grep -qx challenge
grep -q 'npm_challenge' "$jar"
curl -4fsS -b "$jar" "$url/challenge" | grep -qx passed
test "$(curl -4sS -b 'npm_challenge=forged.token.value' -o /dev/null -w '%{http_code}' "$url/challenge")" = 403

# The checker runs every 2 s; wait for it to report the peer
for _ in $(seq 1 10); do
	curl -4fsS "$url/upstreams" | grep -qiE '127\.0\.0\.1:8080 up$' && break
	sleep 1
done
curl -4fsS "$url/upstreams" | tee /dev/stderr | grep -qiE '127\.0\.0\.1:8080 up$'
kill -QUIT "$pid"
wait "$pid"
trap - EXIT

# HTTP/3: a QUIC listener must start next to TLS on the same port (NPM publishes UDP 443)
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=localhost \
	-keyout /tmp/h3.key -out /tmp/h3.crt 2>/dev/null
cat >/tmp/h3.conf <<'CONF'
user root;
events {}
http {
	server {
		listen 127.0.0.1:8443 ssl;
		listen 127.0.0.1:8443 quic reuseport;
		http2 on;
		http3 on;
		ssl_certificate /tmp/h3.crt;
		ssl_certificate_key /tmp/h3.key;
		add_header Alt-Svc 'h3=":8443"; ma=60' always;
		location / { return 200 "$server_protocol\n"; }
	}
}
CONF
nginx -t -c /tmp/h3.conf
nginx -c /tmp/h3.conf -g 'daemon off;' &
pid=$!
trap 'kill -QUIT "$pid" 2>/dev/null || true' EXIT
h3=https://127.0.0.1:8443/
curl -ksS --retry 4 --retry-connrefused --retry-delay 1 -D /tmp/h3.headers "$h3" | grep -q '^HTTP/'
grep -qi '^alt-svc: h3=":8443"' /tmp/h3.headers
# UDP socket bound on 127.0.0.1:8443 (hex 0100007F:20FB)
awk '$2 == "0100007F:20FB" { found = 1 } END { exit !found }' /proc/net/udp
if curl -V | grep -qw HTTP3; then
	curl -ksS --http3-only "$h3" | grep -qx 'HTTP/3.0'
else
	echo "curl in the image has no HTTP/3 support; checked the QUIC listener only"
fi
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
