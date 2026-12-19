# nginx-full

This [fork](https://github.com/NekoSuneProjectsForks/docker-nginx-full) builds
the OpenResty base image for [Nginx Proxy Manager](https://github.com/NekoSuneProjectsForks/nginx-proxy-manager).

```dockerfile
FROM ghcr.io/nekosuneprojectsforks/nginx-full:certbot-node
```

The [GHCR package](https://github.com/orgs/NekoSuneProjectsForks/packages/container/package/nginx-full)
has three targets for Linux amd64 and arm64.

| Tag | Contents |
| --- | --- |
| `latest` | OpenResty patched to nginx 1.31.10, Lua, LuaRocks and the modules below |
| `certbot` | Base plus Python, pip, Certbot and the Cloudflare DNS plugin |
| `certbot-node` | Certbot image plus Node.js and Yarn for NPM |

### Modules

NPM includes `/etc/nginx/modules/*.conf` at main scope. Each shared object
has its own loader for Brotli filter and static compression, RTMP, dav-ext,
ModSecurity v3, or HTTP and stream GeoIP2. To disable one, remove its
`.conf` and any configuration that uses its directives.

The image includes the OWASP Core Rule Set, CrowdSec Lua bouncer, lua-cjson,
lua-resty-http and lua-resty-openidc. Enable protection in NPM as needed.

### GeoIP2

Mount your MaxMind database read-only at `/etc/nginx/geoip/GeoLite2-Country.mmdb`
inside the container. The database is not bundled. Reference that path in a
`geoip2` block in `http` or `stream`. NPM loads both modules through
`include /etc/nginx/modules/*.conf;` at the top level.

### Building locally

Run from the repository root. Use `linux/arm64` on an ARM64 host.
The [Bake file](docker/docker-bake.hcl) defines version defaults and also
provides the optional `acmesh` and `acmesh-golang` targets.

```bash
docker buildx bake -f docker/docker-bake.hcl --load --set '*.platform=linux/amd64' certbot-node
scripts/ci/test.sh ghcr.io/nekosuneprojectsforks/nginx-full:certbot-node
```

### Publishing

Pull requests and manual runs build and test without pushing. Pushes to
`master` and weekly rebuilds publish only after both architectures pass.
Set `NPM_DISPATCH_TOKEN` with access to dispatch events to the NPM repository
to send `base-image-updated` after publishing. Without the secret, CI skips
the notification.
