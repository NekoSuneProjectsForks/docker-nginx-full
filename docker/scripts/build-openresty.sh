#!/bin/bash -e

BLUE='\E[1;34m'
CYAN='\E[1;36m'
YELLOW='\E[1;33m'
GREEN='\E[1;32m'
RESET='\E[0m'

echo -e "${BLUE}❯ ${CYAN}Building OpenResty ${YELLOW}${OPENRESTY_VERSION} with nginx_http_geoip2 module...${RESET}"

cd /tmp

# Use the complete release bundle so the digest also covers the bundled nginx and LuaJIT.
archive="openresty-${OPENRESTY_VERSION}.tar.gz"
wget "https://openresty.org/download/$archive" -O "$archive"
echo "71d49935bdc186dafc1f4b0a8ba44dba1bf4abc8ca52d4621f2039ec8fdcc95f  $archive" | sha256sum -c -
mkdir /tmp/openresty
tar -xzf "$archive" -C /tmp/openresty

# Pinned, so a new push to that repo can't change what gets compiled into nginx.
# To update: review the module's changes, then replace the hash. The build fails
# if this commit can't be checked out. (Upstream PR #46)
GEOIP2_COMMIT=445df24ef3781e488cee3dfe8a1e111997fc1dfe
git clone 'https://github.com/leev/ngx_http_geoip2_module.git'
git -C /tmp/ngx_http_geoip2_module -c advice.detachedHead=false checkout "$GEOIP2_COMMIT"
[ "$(git -C /tmp/ngx_http_geoip2_module rev-parse HEAD)" = "$GEOIP2_COMMIT" ]
mv /tmp/ngx_http_geoip2_module /tmp/openresty/ngx_http_geoip2_module

# Brotli compression (upstream PR #39) and RTMP (live stream relay/multistream for NPM).
# Built as dynamic modules, so nothing changes unless NPM loads them. Pinned like geoip2;
# both were test-compiled, loaded and run against nginx 1.31.9 at these commits.
BROTLI_COMMIT=53e0fb55f250f48fe80c0ddbf6c0f7103cdbaae1
git clone 'https://github.com/google/ngx_brotli.git'
git -C /tmp/ngx_brotli -c advice.detachedHead=false checkout "$BROTLI_COMMIT"
[ "$(git -C /tmp/ngx_brotli rev-parse HEAD)" = "$BROTLI_COMMIT" ]
# ngx_brotli needs the headers from its deps/brotli submodule (at the commit it records), but
# links the brotli library from Debian (libbrotli-dev here, libbrotli1 at runtime) so it gets
# Debian's security updates; the submodule's own library would need a separate cmake build.
git -C /tmp/ngx_brotli submodule update --init --recursive
mv /tmp/ngx_brotli /tmp/openresty/ngx_brotli

RTMP_COMMIT=6c7719d0ba32e00b563ec70bd43dad11960fa9c4
git clone 'https://github.com/arut/nginx-rtmp-module.git'
git -C /tmp/nginx-rtmp-module -c advice.detachedHead=false checkout "$RTMP_COMMIT"
[ "$(git -C /tmp/nginx-rtmp-module rev-parse HEAD)" = "$RTMP_COMMIT" ]
mv /tmp/nginx-rtmp-module /tmp/openresty/nginx-rtmp-module

# ModSecurity WAF connector (libmodsecurity3 comes from Debian). Pinned to the v1.0.4 commit,
# which was test-compiled against nginx 1.31.9 and blocked SQLi/scanners/path traversal with CRS.
MODSEC_NGINX_COMMIT=3f4b57df10ce43b1f1c722141f7621dc64838be8
git clone 'https://github.com/owasp-modsecurity/ModSecurity-nginx.git'
git -C /tmp/ModSecurity-nginx -c advice.detachedHead=false checkout "$MODSEC_NGINX_COMMIT"
[ "$(git -C /tmp/ModSecurity-nginx rev-parse HEAD)" = "$MODSEC_NGINX_COMMIT" ]
mv /tmp/ModSecurity-nginx /tmp/openresty/ModSecurity-nginx

# WebDAV PROPFIND/OPTIONS for serving WebDAV from nginx (upstream #11; proxying WebDAV already
# works without it). Pinned to the v3.0.0 commit; test-compiled against nginx 1.31.9 and
# answered PROPFIND with 207. Uses libxml2, which libmodsecurity3 already pulls in at runtime.
DAV_EXT_COMMIT=f5e30888a256136d9c550bf1ada77d6ea78a48af
git clone 'https://github.com/arut/nginx-dav-ext-module.git'
git -C /tmp/nginx-dav-ext-module -c advice.detachedHead=false checkout "$DAV_EXT_COMMIT"
[ "$(git -C /tmp/nginx-dav-ext-module rev-parse HEAD)" = "$DAV_EXT_COMMIT" ]
mv /tmp/nginx-dav-ext-module /tmp/openresty/nginx-dav-ext-module

# Bring the nginx 1.31.9 bundled in OpenResty 1.31.9.1 up to nginx 1.31.10's source
# (CVE-2026-132779 and a CPU hog with SSL backends). The patch is the unmodified diff
# between the nginx release tags (see its header); no OpenResty patch touches those files.
# git apply allows no fuzz, so a mismatch fails the build. `nginx -V` shows the patch level.
git -C "/tmp/openresty/openresty-${OPENRESTY_VERSION}/bundle/nginx-1.31.9" apply /tmp/openresty-patches/nginx-1.31.10.patch

cd "/tmp/openresty/openresty-${OPENRESTY_VERSION}"

./configure \
	--build=with-nginx-1.31.10.patch \
	--prefix=/etc/nginx \
	--sbin-path=/usr/sbin/nginx \
	--modules-path=/usr/lib/nginx/modules \
	--conf-path=/etc/nginx/nginx.conf \
	--error-log-path=/var/log/nginx/error.log \
	--http-log-path=/var/log/nginx/access.log \
	--pid-path=/var/run/nginx.pid \
	--lock-path=/var/run/nginx.lock \
	--http-client-body-temp-path=/var/cache/nginx/client_temp \
	--http-proxy-temp-path=/var/cache/nginx/proxy_temp \
	--http-fastcgi-temp-path=/var/cache/nginx/fastcgi_temp \
	--http-uwsgi-temp-path=/var/cache/nginx/uwsgi_temp \
	--http-scgi-temp-path=/var/cache/nginx/scgi_temp \
	--user=nginx \
	--group=nginx \
	--with-compat \
	--with-threads \
	--with-http_addition_module \
	--with-http_auth_request_module \
	--with-http_dav_module \
	--with-http_flv_module \
	--with-http_gunzip_module \
	--with-http_gzip_static_module \
	--with-http_mp4_module \
	--with-http_random_index_module \
	--with-http_realip_module \
	--with-http_secure_link_module \
	--with-http_slice_module \
	--with-http_ssl_module \
	--with-http_stub_status_module \
	--with-http_sub_module \
	--with-http_v2_module \
	--with-mail \
	--with-mail_ssl_module \
	--with-stream \
	--with-stream_realip_module \
	--with-stream_ssl_module \
	--with-stream_ssl_preread_module \
	--with-http_v3_module \
	--add-dynamic-module=/tmp/openresty/ngx_http_geoip2_module \
	--add-dynamic-module=/tmp/openresty/ngx_brotli \
	--add-dynamic-module=/tmp/openresty/nginx-rtmp-module \
	--add-dynamic-module=/tmp/openresty/ModSecurity-nginx \
	--add-dynamic-module=/tmp/openresty/nginx-dav-ext-module

make -j"$(nproc)"

# Install into a staging root here, so the final image copies only the installed files.
# Copying the whole build tree and deleting it later shipped ~135 MB of sources and object
# files in a lower layer (upstream issue #37: "almost 1gb of storage").
STAGE=/tmp/openresty-root
make install DESTDIR="$STAGE"
# /var/run is a symlink to /run in Debian; the final image creates its runtime dirs itself
rm -rf "$STAGE/var"

# Stylesheet for the RTMP statistics page (`rtmp_stat_stylesheet stat.xsl;`)
install -D -m 644 /tmp/openresty/nginx-rtmp-module/stat.xsl "$STAGE/etc/nginx/rtmp/stat.xsl"

echo -e "${BLUE}❯ ${GREEN}OpenResty build completed${RESET}"
