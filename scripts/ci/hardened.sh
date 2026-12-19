#!/bin/bash
# Runs the image the way a hardened deployment would: read-only root filesystem,
# no-new-privileges, all capabilities dropped except the few nginx's master process needs,
# and worker processes as an unprivileged user. Checks nginx and Lua still serve requests.
set -euo pipefail

if [ -z "${1:-}" ]; then
	echo "Usage: $0 <image>"
	exit 1
fi
image="$1"
name="nginxfull-hardened-$$"
conf="$(mktemp)"

cat >"$conf" <<'CONF'
user nobody nogroup;
worker_processes 2;
include /etc/nginx/modules/*.conf;
events {}
http {
	access_log off;
	lua_shared_dict hardened 1m;
	server {
		listen 80;
		location = / { return 200 "ok\n"; }
		location = /lua {
			content_by_lua_block {
				ngx.shared.hardened:incr("hits", 1, 0)
				ngx.say("lua ", ngx.shared.hardened:get("hits"))
			}
		}
		location = /upload {
			client_body_in_file_only on;
			content_by_lua_block {
				ngx.req.read_body()
				ngx.say("stored ", ngx.req.get_body_file() and "file" or "memory")
			}
		}
	}
}
CONF
chmod 644 "$conf"

cleanup() {
	if [ "$?" -ne 0 ]; then
		docker logs "$name" 2>&1 || true
	fi
	docker rm -f "$name" >/dev/null 2>&1 || true
	rm -f "$conf"
}
trap cleanup EXIT

docker run -d --name "$name" --pull=never \
	--read-only \
	--tmpfs /run --tmpfs /tmp --tmpfs /var/cache/nginx --tmpfs /var/log/nginx \
	--security-opt no-new-privileges:true \
	--cap-drop ALL --cap-add CHOWN --cap-add SETUID --cap-add SETGID --cap-add NET_BIND_SERVICE \
	-v "$conf:/etc/nginx/hardened.conf:ro" \
	--entrypoint nginx "$image" -e stderr -c /etc/nginx/hardened.conf -g 'daemon off;' >/dev/null

in_container() {
	docker exec "$name" "$@"
}

in_container curl -fsS --retry 10 --retry-connrefused --retry-delay 1 http://127.0.0.1/ | grep -qx ok
in_container curl -fsS http://127.0.0.1/lua | grep -q '^lua [0-9]'
# Request bodies are written to the client_temp tmpfs by an unprivileged worker
in_container curl -fsS --data-binary 'hello' http://127.0.0.1/upload | grep -qx 'stored file'

# Root filesystem is read-only
if in_container touch /etc/nginx/should-fail 2>/dev/null; then
	echo "Root filesystem is writable" >&2
	exit 1
fi

# no-new-privileges is in effect, the master runs as root and every worker as nobody
in_container grep -Eq '^NoNewPrivs:[[:space:]]+1$' /proc/1/status
in_container bash -c '
	nobody=$(id -u nobody)
	workers=0
	for status in /proc/[0-9]*/status; do
		grep -q "^Name:[[:space:]]*nginx$" "$status" 2>/dev/null || continue
		pid=${status#/proc/}; pid=${pid%/status}
		uid=$(awk "/^Uid:/ {print \$2}" "$status")
		if [ "$pid" = 1 ]; then
			[ "$uid" = 0 ] || { echo "master runs as uid $uid"; exit 1; }
		else
			[ "$uid" = "$nobody" ] || { echo "worker $pid runs as uid $uid"; exit 1; }
			workers=$((workers + 1))
		fi
	done
	[ "$workers" -ge 2 ] || { echo "expected 2 workers, found $workers"; exit 1; }
	echo "master uid 0, $workers workers as nobody ($nobody)"
'

echo "Hardened run passed: read-only root, no-new-privileges, minimal capabilities"
