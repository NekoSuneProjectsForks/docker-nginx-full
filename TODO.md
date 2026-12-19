# TODO

Plan for the NekoSune fork of `docker-nginx-full`: the base image that
[NekoSuneProjectsForks/nginx-proxy-manager](https://github.com/NekoSuneProjectsForks/nginx-proxy-manager)
builds on (`nginx-full:certbot-node`). Anything that needs a new nginx module
or OS package goes here, not in the NPM Dockerfile.

What's in the image now (from `docker/scripts/build-openresty.sh`):
- OpenResty 1.31.9.1 patched to nginx 1.31.10 (LuaJIT, `headers-more` included)
- `--with-stream`, `stream_ssl`, `stream_ssl_preread`, `stream_realip`
- `--with-http_v3_module` (HTTP/3 is already built in)
- `auth_request`, `realip`, `sub`, `secure_link`, `stub_status`, `slice`, `mp4`, `flv`
- Independent dynamic modules for Brotli (filter and static), RTMP, dav-ext, HTTP and stream GeoIP2, and ModSecurity v3
- OWASP Core Rule Set under `/etc/nginx/modsec/crs` and the CrowdSec Lua bouncer for NPM to enable
- Lua, LuaRocks, lua-cjson, lua-resty-http, lua-resty-openidc and OpenResty's bundled Lua libraries
- GHCR targets for amd64 and arm64 include `latest`, `certbot` and `certbot-node` (NPM). Bake also supports `acmesh` and `acmesh-golang`.

---

## 1. Build on GitHub instead of Jenkins

Upstream builds with Jenkins (`.jenkins/Jenkinsfile`) and pushes to Docker Hub
`nginxproxymanager/nginx-full`. We need our own build.

- [x] GitHub Actions workflow running `docker buildx bake` (`docker/docker-bake.hcl`) for amd64 + arm64
- [x] Push to `ghcr.io/nekosuneprojectsforks/nginx-full` (set `DOCKER_IMAGE` with `--set`/`--var`)
- [x] Only build the targets NPM needs (`base`, `certbot`, `certbot-node`) to save time; acmesh ones optional
- [x] Run `scripts/ci/test.sh` and smoke-test nginx modules and pinned Certbot imports on both architectures before publishing
- [x] Use the GHA cache. The Lua + OpenResty build under QEMU on arm64 is slow; consider the native `ubuntu-24.04-arm` runner
- [x] Weekly scheduled rebuild for Debian security updates (Jenkins does it nightly)
- [x] PRs build and test without publishing
- [ ] Make the GHCR package public

## 2. Point NPM at this image

The NPM Dockerfile already has `ARG BASE_IMAGE=nginxproxymanager/nginx-full:certbot-node`.

- [ ] In the NPM fork's `.github/workflows/docker-build.yml`, pass `BASE_IMAGE=ghcr.io/nekosuneprojectsforks/nginx-full:certbot-node`
- [x] Send `base-image-updated` after publication when `NPM_DISPATCH_TOKEN` is configured
- [x] Confirm the NPM workflow handles `base-image-updated`
- [x] Update the image inventory, labels and README for the fork

## 3. RTMP module (for RTMP forwarding in NPM)

- [x] Add `nginx-rtmp-module` (or the maintained fork `sergey-dryabzhinsky/nginx-rtmp-module`) in `build-openresty.sh` with `--add-dynamic-module`, pinned to a tag or commit
- [x] Ship its `load_module` line in `/etc/nginx/modules/` so NPM's `include /etc/nginx/modules/*.conf` picks it up
- [x] Check it compiles with OpenResty 1.31 on both amd64 and arm64
- [ ] Optional: `ffmpeg` in the final image for HLS transcoding / recordings (big; maybe a separate `certbot-node-rtmp` tag)
- [ ] Test in `test/`: push a short stream with ffmpeg to `rtmp://127.0.0.1/live/test` and check it arrives
- [ ] Add `stat.xsl` for the RTMP stats page

## 4. More modules for missing NPM features

- [x] **Brotli** (`google/ngx_brotli`) for better compression
- [x] **GeoIP2 for streams.** Check the dynamic module also builds the `stream` part (needed for country blocking on port forwards)
- [x] **Load the GeoIP2 module** by default and document where to put the MaxMind `.mmdb` file
- [ ] **`ngx_http_upstream_check`-style health checks** (or do health checks in Lua with `lua-resty-upstream-healthcheck`)
- [x] **Rate-limit/auth helpers in Lua:** add `lua-resty-http`, `lua-resty-jwt`, `lua-resty-cookie` to `install-openresty.sh`. These make the password-lock page in NPM simpler (check a signed cookie in Lua instead of a backend round trip)
- [ ] **`ngx_http_proxy_connect_module`** only if forward-proxy mode is wanted (probably not)
- [ ] **HTTP/3:** already built. Confirm `quic` listen works in the final image and that UDP 443 can be published

## 5. Certbot / SSL (helps the Cloudflare renewal problem)

NPM installs DNS plugins with pip at runtime the first time you pick a provider. If that install fails (network, pip, Python version), the cert and every renewal fail.

- [x] Pre-install `certbot-dns-cloudflare` in `Dockerfile.certbot` so Cloudflare never needs a runtime pip install (pinned to certbot's version, the one NPM requests)
- [ ] Maybe pre-install other common ones you use
- [x] Pin `certbot` and `cryptography` versions so a new release can't break renewals overnight
- [x] Add a test that runs `certbot plugins` and checks `dns-cloudflare` is listed

## 6. Upkeep

- [x] Keep `OPENRESTY_VERSION`, `LUA_VERSION`, `LUAROCKS_VERSION` and `NODE_MAJOR` in `docker/docker-bake.hcl`
- [x] Pin the `ngx_http_geoip2_module` clone to a tag (it clones `master` now, so builds aren't reproducible)
- [x] Verify SHA-256 before extracting OpenResty, Lua and LuaRocks
- [ ] Merge upstream `master` regularly
- [ ] Image size check: `build-essential` leftovers, `gcc`/`g++`/`make` kept in `certbot-node` (needed for native npm modules, but could be removed after `yarn install` in NPM)

## 7. DDoS and exploit protection modules

What the NPM fork's "DDoS and exploit protection" section needs from this image.

- [ ] Check what's already there: `limit_req`/`limit_conn` (core nginx), `lua-resty-limit-traffic` and `lua-resty-lrucache` (bundled with OpenResty), GeoIP2 (dynamic module). Confirm each loads in the final image
- [x] Run live rate-limit (429) and ModSecurity policy (403) checks with CRS loaded, plus Lua limiter imports in both architecture jobs
- [x] **ModSecurity v3** (`libmodsecurity3` + `ModSecurity-nginx` connector) as a dynamic module. Update upstream PR #3 to the current `build-openresty.sh`
- [x] **OWASP Core Rule Set** baked in at a pinned version under `/etc/nginx/modsec/crs`, with a weekly rebuild to pick up new rule releases
- [x] **CrowdSec nginx (Lua) bouncer**: update upstream PR #8 and fix the install script not running (issue #26). Bouncer is off unless an API key is set
- [ ] Lua libraries for the challenge page and ban lists: `lua-resty-http`, `lua-resty-cookie`, `lua-resty-string` (HMAC for signed cookies), `lua-resty-jwt`
- [ ] Optional `testcookie-nginx-module` as a lightweight non-Lua bot filter (only if the Lua challenge is too heavy)
- [ ] Test in `test/`: hit a `limit_req` location fast and check for `429`; send a CRS test payload and check for `403`; check the Lua challenge returns a cookie
- [x] Keep the extra modules dynamic so the image still runs without them loaded
- [ ] Watch image size; ModSecurity + CRS add a lot. Maybe a separate `certbot-node-waf` tag

### Hardening the image itself
- [x] Trivy reports high and critical findings in GitHub Actions, including weekly rebuilds
- [ ] Sign images with cosign, publish SBOM + provenance
- [ ] Verify checksums/signatures of everything downloaded during the build (OpenResty tarball, Lua, LuaRocks, rustup, get-pip, NodeSource script)
- [ ] Remove build tools from final images where possible (`gcc`, `make`, `git` are left in `certbot-node`)
- [ ] Optional ClamAV (`clamd`) in a separate `waf` tag for ModSecurity upload scanning, with `freshclam` updates
- [ ] Make sure nginx worker processes don't run as root and the image works with `no-new-privileges` and a read-only root filesystem

## 8. Upstream open issues and PRs (checked 2026-12-05)

From [NginxProxyManager/docker-nginx-full](https://github.com/NginxProxyManager/docker-nginx-full): all 12 open issues and all 13 open PRs.
Cherry-pick a PR with `git fetch upstream pull/<n>/head:pr-<n>`.

### Security first
- [x] (superseded: we build OpenResty 1.31.9.1 and patch it to nginx 1.31.10 ourselves) PR #45 Apply nginx 1.31.9's full source diff instead of three picked patches. Related NPM issue #5963 (base image CVEs, 24 comments). Do this before anything else
- [x] PR #46 Pin the geoip2 module to a fixed commit (same as section 6)
- [x] Issue #24 Certbot `AttributeError: module 'lib' has no attribute 'X509_V_FLAG_CB_ISSUER_CHECK'` (pyOpenSSL/cryptography mismatch; same root as NPM pinned issue #5606). Pin compatible versions (section 5)

### Modules people asked for
- [x] Brotli: issue #20, PRs #39 (add brotli support) and #21 (brotli as git submodule). Take #39 (same as section 4)
- [x] ModSecurity WAF: issue #17, PR #3 (from 2022, needs updating to the current build scripts)
- [x] CrowdSec bouncer: issue #26 (install script not run), PR #8 (bouncer 1.1.0)
- [x] `ngx_stream_log_module` / stream logging: issue #30 (already built in with --with-stream; NPM streams already log)
- [x] WebDAV `PROPFIND`: issue #11 (nginx-dav-ext-module added) (needs `nginx-dav-ext-module`)

### Image / runtime
- [x] Run nginx as a configurable user with `PUID`/`PGID`: issue #23 (handled by NPM: PUID/PGID + `user npm`)
- [ ] Alpine variant for a smaller image: issue #9 (low priority; Debian is what NPM tests on)
- [ ] Issue #37 Reliability complaint (title cut off; read it)
- [ ] Old support-type issues, probably NPM config problems rather than the image: #18 (502 Bad Gateway), #5 (can't add custom SSL), #2 (nginx test failed)

### Old PRs (2022–2024), likely already covered or outdated
- [ ] #12 echo fix, #13/#16 certbot cryptography versions, #14/#15 version bumps, #31 wrong build arg, #32 formatting in `build-openresty`. Check each against current files; most only need closing
