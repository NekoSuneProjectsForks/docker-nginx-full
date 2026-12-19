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

The image includes the OWASP Core Rule Set and the CrowdSec Lua bouncer.
Protection stays off until NPM enables it.

Lua libraries, pinned in [install-openresty.sh](docker/scripts/install-openresty.sh):
lua-cjson, lua-resty-http, lua-resty-openssl, lua-resty-jwt, lua-resty-cookie,
lua-resty-session and lua-resty-openidc. OpenResty adds its bundled libraries,
including `resty.string`, `resty.lrucache`, `resty.limit.*` and
`resty.upstream.healthcheck` for active upstream health checks.

### RTMP

The RTMP module relays and multistreams live video. For the statistics page,
serve `/etc/nginx/rtmp/stat.xsl` next to a `rtmp_stat all;` location and set
`rtmp_stat_stylesheet stat.xsl;`. Publish TCP port 1935. ffmpeg is not
included; CI installs it in a throwaway container to test publishing and playback.

### HTTP/3

`--with-http_v3_module` is built in. Add `listen 443 quic reuseport;` next to
`listen 443 ssl;`, send an `Alt-Svc` header, and publish UDP 443 as well as TCP 443.

### Hardened runtime

CI runs the image with a read-only root filesystem, `no-new-privileges`, and
only the `CHOWN`, `SETUID`, `SETGID` and `NET_BIND_SERVICE` capabilities.
Workers run as an unprivileged user, and nginx needs writable tmpfs mounts at
`/run`, `/tmp`, `/var/cache/nginx` and `/var/log/nginx`. See
[hardened.sh](scripts/ci/hardened.sh).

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
image=ghcr.io/nekosuneprojectsforks/nginx-full:certbot-node
docker run --rm -i -v "$PWD/docker/certbot-constraints.txt:/constraints:ro" --entrypoint bash "$image" -s < scripts/ci/smoke.sh
docker run --rm -i --entrypoint bash "$image" -s < scripts/ci/rtmp.sh
scripts/ci/test.sh "$image"
scripts/ci/hardened.sh "$image"
```

### Publishing

Pull requests and manual runs build and test without pushing. Pushes to
`master` and weekly rebuilds publish only after both architectures pass.
Set `NPM_DISPATCH_TOKEN` with access to dispatch events to the NPM repository
to send `base-image-updated` after publishing. Without the secret, CI skips
the notification. Weekly runs also warn when upstream
[NginxProxyManager/docker-nginx-full](https://github.com/NginxProxyManager/docker-nginx-full)
has commits that haven't been merged.

### Verifying images

Published images are signed with keyless cosign. Each architecture has an
SPDX SBOM attached, and GitHub build provenance is stored next to the image.

```bash
image=ghcr.io/nekosuneprojectsforks/nginx-full:certbot-node
cosign verify "$image" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity https://github.com/NekoSuneProjectsForks/docker-nginx-full/.github/workflows/build.yml@refs/heads/master
gh attestation verify "oci://$image" -R NekoSuneProjectsForks/docker-nginx-full
cosign download attestation --predicate-type https://spdx.dev/Document "$image@sha256:<per-arch digest>"
```
