#!/bin/bash -e

BLUE='\E[1;34m'
CYAN='\E[1;36m'
YELLOW='\E[1;33m'
GREEN='\E[1;32m'
RESET='\E[0m'

echo -e "${BLUE}❯ ${CYAN}Configuring OpenResty ${YELLOW}${OPENRESTY_VERSION}...${RESET}"

# OpenResty itself was installed in the builder stage and copied in (see build-openresty.sh)
nginx -V

# NPM includes this directory at main scope. Each loader can be disabled independently.
# The pinned GeoIP2 addon registers both modules when configured with --with-stream.
test -s /usr/lib/nginx/modules/ngx_http_geoip2_module.so
test -s /usr/lib/nginx/modules/ngx_stream_geoip2_module.so
mkdir -p /etc/nginx/modules
for module in /usr/lib/nginx/modules/*.so; do
	[ -f "$module" ]
	printf 'load_module %s;\n' "$module" > "/etc/nginx/modules/$(basename "$module" .so).conf"
done
test -s /etc/nginx/rtmp/stat.xsl

echo -e "${BLUE}❯ ${GREEN}OpenResty configured${RESET}"

echo -e "${BLUE}❯ ${CYAN}Installing OpenResty plugins...${RESET}"

cd /
# Pinned: LuaRocks packages can change under the same name (and luarocks.org had a security
# incident in September 2026). Dependencies are installed first at fixed versions, so the
# later rocks reuse them instead of resolving the newest release.
#   resty.jwt + resty.cookie: signed cookies for NPM's password-lock and challenge pages
#   (resty.string, resty.lrucache, resty.limit.* and resty.upstream.healthcheck come with OpenResty)
luarocks install lua-cjson 2.1.0.10-1
luarocks install lua-resty-http 0.17.2-0
luarocks install lua-resty-openssl 1.10.1-1
luarocks install lua-ffi-zlib 0.6-0
luarocks install lua-resty-jwt 0.4.0-1
luarocks install lua-resty-cookie 0.4.1-1
luarocks install lua-resty-session 4.5.1-1
luarocks install lua-resty-openidc 1.9.5-1

# CrowdSec Lua bouncer library (not on LuaRocks). Pinned to the v1.0.19 commit; the build
# fails if that commit can't be checked out. NPM's CrowdSec option loads it from lualib.
CS_BOUNCER_COMMIT=ec94d512927cf70be865686e4eb928d128189633
git clone --quiet https://github.com/crowdsecurity/lua-cs-bouncer.git /tmp/lua-cs-bouncer
git -C /tmp/lua-cs-bouncer -c advice.detachedHead=false checkout --quiet "$CS_BOUNCER_COMMIT"
[ "$(git -C /tmp/lua-cs-bouncer rev-parse HEAD)" = "$CS_BOUNCER_COMMIT" ]
mkdir -p /etc/nginx/lualib
cp -r /tmp/lua-cs-bouncer/lib/. /etc/nginx/lualib/
rm -rf /tmp/lua-cs-bouncer

# OWASP Core Rule Set for ModSecurity, pinned to the v4.31.0 commit. NPM turns ModSecurity on
# per host by loading ngx_http_modsecurity_module and including /etc/nginx/modsec/main.conf.
CRS_COMMIT=af4996c059bb1bdfc269f685b5c816d33027f242
git clone --quiet https://github.com/coreruleset/coreruleset.git /tmp/crs
git -C /tmp/crs -c advice.detachedHead=false checkout --quiet "$CRS_COMMIT"
[ "$(git -C /tmp/crs rev-parse HEAD)" = "$CRS_COMMIT" ]
mkdir -p /etc/nginx/modsec/crs
cp -r /tmp/crs/rules /etc/nginx/modsec/crs/
cp /tmp/crs/crs-setup.conf.example /etc/nginx/modsec/crs/crs-setup.conf
cp /tmp/crs/LICENSE /etc/nginx/modsec/crs/LICENSE
rm -rf /tmp/crs

echo -e "${BLUE}❯ ${GREEN}OpenResty plugins install completed${RESET}"
