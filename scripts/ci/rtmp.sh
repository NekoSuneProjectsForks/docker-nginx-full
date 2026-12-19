#!/bin/bash
# Runs inside a throwaway container of the image: pushes a short test stream with ffmpeg to the
# RTMP module, reads it back, and checks the statistics page and its stylesheet.
# ffmpeg is installed only in this container; it is not part of the published image.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends ffmpeg >/dev/null

mkdir -p /var/log/nginx /var/cache/nginx
cat >/tmp/rtmp.conf <<'CONF'
user root;
include /etc/nginx/modules/*.conf;
error_log stderr warn;
events {}
rtmp {
	server {
		listen 127.0.0.1:1935;
		application live {
			live on;
			record off;
		}
	}
}
http {
	access_log off;
	server {
		listen 127.0.0.1:8080;
		location = /stat {
			rtmp_stat all;
			rtmp_stat_stylesheet stat.xsl;
		}
		location = /stat.xsl {
			root /etc/nginx/rtmp;
		}
	}
}
CONF
nginx -t -c /tmp/rtmp.conf
nginx -c /tmp/rtmp.conf -g 'daemon off;' &
nginx_pid=$!
publisher_pid=
cleanup() {
	[ -n "$publisher_pid" ] && kill "$publisher_pid" 2>/dev/null || true
	kill -QUIT "$nginx_pid" 2>/dev/null || true
}
trap cleanup EXIT

stat=http://127.0.0.1:8080/stat
curl -fsS --retry 4 --retry-connrefused --retry-delay 1 http://127.0.0.1:8080/stat.xsl | grep -q 'xsl:stylesheet'
curl -fsS "$stat" | grep -q '<rtmp>'

# Publish 30 seconds of generated video and audio to rtmp://127.0.0.1/live/test
ffmpeg -hide_banner -loglevel error -re \
	-f lavfi -i testsrc=size=320x240:rate=15 -f lavfi -i sine=frequency=440 -t 30 \
	-c:v libx264 -preset ultrafast -tune zerolatency -g 15 -c:a aac \
	-f flv rtmp://127.0.0.1/live/test &
publisher_pid=$!

for _ in $(seq 1 20); do
	curl -fsS "$stat" | grep -q '<name>test</name>' && break
	sleep 1
done
curl -fsS "$stat" | grep -q '<name>test</name>'
curl -fsS "$stat" | grep -q '<publishing/>'

# Play it back: decoding frames proves the stream arrived and is relayed to viewers
frames=$(timeout 30 ffprobe -v error -rw_timeout 15000000 -select_streams v:0 -count_packets \
	-read_intervals '%+3' -show_entries stream=nb_read_packets -of csv=p=0 rtmp://127.0.0.1/live/test)
echo "Read ${frames} video packets from the relayed stream"
[ "${frames:-0}" -gt 0 ]

echo "RTMP publish, playback and statistics page work"
