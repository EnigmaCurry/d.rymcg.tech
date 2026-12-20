#!/bin/bash
## oauth2_router_live.sh - Traefik-level checks for PRs #815, #816, and #817.
##
## Renders the real ytt templates and serves them with Traefik v3.7, a stub
## forward-auth, whoami (explicit service port 8000), an unprotected whoami,
## a second whoami on the image's default port wearing datetime's labels
## (no traefik.http.services port), and a stub Grimoire. No droplet
## and no DigitalOcean. The droplet suite covers the same HTTP checks
## against Forgejo when oauth2-proxy is in the app list; it does not start
## this stack.
##
## Usage: _e2e/oauth2_router_live.sh
## Env:   OAUTH2_LIVE_KEEP=1   leave the stack and workdir in place
##        OAUTH2_LIVE_HTTP_PORT (default 18080)
##        OAUTH2_LIVE_HTTPS_PORT (default 18443)
##
set -euo pipefail

ROOT=$(readlink -f "$(dirname "${BASH_SOURCE[0]}")/..")
HTTP_PORT="${OAUTH2_LIVE_HTTP_PORT:-18080}"
HTTPS_PORT="${OAUTH2_LIVE_HTTPS_PORT:-18443}"
D=$(mktemp -d "${TMPDIR:-/tmp}/oauth2-router-live.XXXXXX")
PASS=0
FAIL=0
CODE=""
HDR=""
BODY=""
ERRF=""

cleanup() {
    if [[ -f "${D}/compose.yaml" ]]; then
        if [[ "${OAUTH2_LIVE_KEEP:-}" == "1" ]]; then
            echo "kept stack in ${D} (project oauth2live)"
            return
        fi
        docker compose -p oauth2live -f "${D}/compose.yaml" down -v --remove-orphans >/dev/null 2>&1 || true
    fi
    [[ "${OAUTH2_LIVE_KEEP:-}" == "1" ]] || rm -rf "${D}"
}
trap cleanup EXIT

check() {
    local name="$1" ok="$2" detail="$3"
    detail=$(printf '%s' "${detail}" | tr '\n' ' ' | cut -c1-220)
    if [[ "${ok}" == "1" ]]; then
        echo "CHECK ${name} PASS ${detail}"
        PASS=$((PASS + 1))
    else
        echo "CHECK ${name} FAIL ${detail}"
        FAIL=$((FAIL + 1))
    fi
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

command -v docker >/dev/null || die "docker is not on PATH"
command -v ytt >/dev/null || die "ytt is not on PATH (need v0.44.3)"
docker info >/dev/null 2>&1 || die "docker daemon is not reachable"

TRAEFIK_VERSION=$(docker image inspect traefik:v3.7 --format '{{index .Config.Labels "org.opencontainers.image.version"}}' 2>/dev/null || true)
WHOAMI_EXPOSE=$(docker image inspect traefik/whoami:v1.12.0 --format '{{json .Config.ExposedPorts}}' 2>/dev/null || echo unknown)
echo "workdir ${D}"
echo "traefik image org.opencontainers.image.version=${TRAEFIK_VERSION:-unknown} whoami ExposedPorts=${WHOAMI_EXPOSE}"

## --- render the project templates ------------------------------------------------

render() {
    local template="$1" out="$2"
    shift 2
    ytt -f "${template}" "$@" > "${out}"
}

WHOAMI_COMMON=(
    --data-value project=whoami
    --data-value context=live
    --data-value traefik_entrypoint=web
    --data-value ip_sourcerange=0.0.0.0/0
    --data-value 'http_auth='
    --data-value oauth2=true
    --data-value enable_mtls_auth=false
    --data-value 'mtls_authorized_certs='
    --data-value homepage_labels_enable=false
    --data-value 'homepage_group_whoami='
    --data-value 'homepage_name_whoami='
    --data-value 'homepage_icon_whoami='
    --data-value 'homepage_description_whoami='
    --data-value 'homepage_show_stats_whoami='
    --data-value homepage_widget_enable=false
    --data-value 'homepage_widget_api_key='
)

render "${ROOT}/whoami/docker-compose.instance.yaml" "${D}/whoami.yaml" \
    "${WHOAMI_COMMON[@]}" \
    --data-value instance=group \
    --data-value traefik_host=whoami-group.live.test \
    --data-value authorized_group=e2e:allowed

render "${ROOT}/whoami/docker-compose.instance.yaml" "${D}/whoami-open.yaml" \
    "${WHOAMI_COMMON[@]}" \
    --data-value instance=open \
    --data-value traefik_host=whoami-open.live.test \
    --data-value 'authorized_group='
sed -i 's/^  whoami:$/  whoami-open:/' "${D}/whoami-open.yaml"
grep -q '^  whoami-open:' "${D}/whoami-open.yaml" || die "could not rename the blank-group service"

render "${ROOT}/whoami/docker-compose.instance.yaml" "${D}/whoami-public.yaml" \
    "${WHOAMI_COMMON[@]}" \
    --data-value instance=public \
    --data-value traefik_host=whoami-public.live.test \
    --data-value oauth2=false \
    --data-value traefik_plugins=true \
    --data-value 'authorized_group='
sed -i 's/^  whoami:$/  whoami-public:/' "${D}/whoami-public.yaml"
grep -q '^  whoami-public:' "${D}/whoami-public.yaml" || die "could not rename the unprotected whoami service"

render "${ROOT}/whoami/docker-compose.instance.yaml" "${D}/whoami-ws.yaml" \
    "${WHOAMI_COMMON[@]}" \
    --data-value instance=ws \
    --data-value traefik_host=whoami-ws.live.test \
    --data-value-yaml 'authorized_group="   "'

render "${ROOT}/datetime/docker-compose.instance.yaml" "${D}/datetime.yaml" \
    --data-value project=datetime \
    --data-value instance=oauth \
    --data-value context=live \
    --data-value traefik_host=datetime.live.test \
    --data-value traefik_entrypoint=web \
    --data-value ip_sourcerange=0.0.0.0/0 \
    --data-value 'http_auth=' \
    --data-value oauth2=true \
    --data-value authorized_group=e2e:allowed \
    --data-value enable_mtls_auth=false \
    --data-value 'mtls_authorized_certs='

render "${ROOT}/grimoire/docker-compose.instance.yaml" "${D}/grimoire.yaml" \
    --data-value project=grimoire \
    --data-value instance=default \
    --data-value context=live \
    --data-value traefik_host=grimoire.live.test \
    --data-value traefik_entrypoint=websecure \
    --data-value ip_sourcerange=0.0.0.0/0 \
    --data-value 'http_auth=' \
    --data-value oauth2=true \
    --data-value 'authorized_group=' \
    --data-value enable_mtls_auth=true \
    --data-value 'mtls_authorized_certs=' \
    --data-value mcp_bypass_auth=true \
    --data-value homepage_labels_enable=false \
    --data-value 'homepage_group_grimoire=' \
    --data-value 'homepage_name_grimoire=' \
    --data-value 'homepage_icon_grimoire=' \
    --data-value 'homepage_description_grimoire=' \
    --data-value 'homepage_show_stats_grimoire='

ENVF="${D}/oauth.env"
printf '%s\n' 'OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=false' 'OAUTH2_PROXY_SET_BASIC_AUTH=false' > "${ENVF}"
HEADERS=$(bash "${ROOT}/oauth2-proxy/forward-auth-headers.sh" "${ENVF}")
case ",${HEADERS}," in
    *,Authorization,*) check forward-auth-default-omits-authorization 0 "list contains Authorization: ${HEADERS}" ;;
    *) check forward-auth-default-omits-authorization 1 "identity headers only" ;;
esac

if grep -q 'headauth.allowed\[0\]=e2e:allowed' "${D}/whoami.yaml"; then
    check render-group-headauth 1 "whoami group router defines headauth"
else
    check render-group-headauth 0 "headauth allow list missing"
fi
if grep -q headauth "${D}/whoami-open.yaml"; then
    check render-blank-group-no-headauth 0 "blank group still renders headauth"
else
    check render-blank-group-no-headauth 1 "blank group omits headauth"
fi
if grep -q headauth "${D}/whoami-ws.yaml"; then
    check render-whitespace-group-no-headauth 0 "whitespace group still renders headauth"
else
    check render-whitespace-group-no-headauth 1 "whitespace group omits headauth"
fi
if grep -q 'traefik.http.services.whoami-group-whoami.loadbalancer.server.port=8000' "${D}/whoami.yaml"; then
    check render-whoami-explicit-service 1 "whoami sets loadbalancer port 8000"
else
    check render-whoami-explicit-service 0 "whoami service port label missing"
fi
if grep -q 'traefik.http.services.' "${D}/datetime.yaml"; then
    check render-datetime-no-service-label 0 "datetime rendered a traefik.http.services label"
else
    check render-datetime-no-service-label 1 "datetime has no traefik.http.services label"
fi
if grep -q 'datetime-oauth-datetime-browser.service=' "${D}/datetime.yaml" || \
   grep -q 'datetime-oauth-datetime-options.service=' "${D}/datetime.yaml"; then
    check render-datetime-omits-service-ref 0 "browser or OPTIONS router still sets service="
else
    check render-datetime-omits-service-ref 1 "implicit routers omit service= and use the container default"
fi
if grep -q 'traefik.http.routers.grimoire-default-grimoire-mcp.tls.options=step_ca_mTLS@file' "${D}/grimoire.yaml"; then
    check render-mcp-tls-options 1 "mcp router sets the same step_ca_mTLS options"
else
    check render-mcp-tls-options 0 "mcp router missing tls.options while mTLS is on"
fi
if grep -q 'traefik.http.routers.grimoire-default-grimoire.tls.options=step_ca_mTLS@file' "${D}/grimoire.yaml"; then
    check render-main-tls-options 1 "main router sets step_ca_mTLS@file"
else
    check render-main-tls-options 0 "main router missing tls.options"
fi
if grep -q 'forward-auth@docker' "${D}/whoami.yaml" && \
   grep 'whoami-group-whoami-options.middlewares=' "${D}/whoami.yaml" | grep -qv 'forward-auth'; then
    check render-options-skips-forward-auth 1 "OPTIONS middleware list has no forward-auth"
else
    check render-options-skips-forward-auth 0 "OPTIONS router still has forward-auth"
fi
if grep -q 'strip-oauth2-cookie@file' "${D}/whoami-public.yaml" && \
   ! grep -q 'forward-auth@docker' "${D}/whoami-public.yaml"; then
    check render-public-whoami-strips-cookie 1 "unprotected whoami attaches strip-oauth2-cookie@file"
else
    check render-public-whoami-strips-cookie 0 "unprotected whoami missing cookie strip"
fi
if grep 'whoami-group-whoami.middlewares=' "${D}/whoami.yaml" | grep -q 'forward-auth@docker'; then
    check render-oauth-whoami-keeps-forward-auth 1 "OAuth2 whoami keeps forward-auth@docker"
else
    check render-oauth-whoami-keeps-forward-auth 0 "OAuth2 whoami middleware list changed"
fi
if grep 'whoami-group-whoami-options.middlewares=' "${D}/whoami.yaml" | grep -q 'strip-oauth2-cookie@file'; then
    check render-oauth-options-strips-cookie 1 "OAuth2 OPTIONS router attaches strip-oauth2-cookie@file"
else
    check render-oauth-options-strips-cookie 0 "OAuth2 OPTIONS router missing cookie strip"
fi

## --- stubs, certs, traefik -------------------------------------------------------

cat > "${D}/auth.py" << 'PY'
#!/usr/bin/env python3
"""Stand-in for oauth2-proxy /oauth2/auth and /oauth2/start."""
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

USERS = {
    "member": {
        "user": "e2e-member",
        "email": "member@live.test",
        "groups": "e2e:allowed",
    },
    "outsider": {
        "user": "e2e-outsider",
        "email": "outsider@live.test",
        "groups": "e2e:other",
    },
}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _user(self):
        raw = self.headers.get("Cookie", "")
        for part in raw.split(";"):
            key, _, value = part.strip().partition("=")
            if key == "e2e_session":
                return USERS.get(value)
        return None

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/oauth2/auth":
            with open("/state/last-auth-cookie", "w", encoding="utf-8") as fh:
                fh.write(self.headers.get("Cookie", ""))
            user = self._user()
            if user is None:
                self.send_response(401)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            self.send_response(202)
            pairs = (
                ("X-Auth-Request-User", user["user"]),
                ("X-Auth-Request-Email", user["email"]),
                ("X-Auth-Request-Preferred-Username", user["user"]),
                ("X-Auth-Request-Groups", user["groups"]),
                ("X-Forwarded-User", user["user"]),
                ("X-Forwarded-Email", user["email"]),
                ("X-Forwarded-Preferred-Username", user["user"]),
                ("X-Forwarded-Groups", user["groups"]),
                ("Remote-User", user["user"]),
                ("Remote-Email", user["email"]),
                ("Remote-Groups", user["groups"]),
            )
            for name, value in pairs:
                self.send_header(name, value)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if path == "/oauth2/start":
            # Echo the request Traefik made so the test can see rd={url}.
            body = self.path.encode()
            self.send_response(302)
            self.send_header("Location", "https://login.live.test/login")
            self.send_header("X-Test-Raw-Path", self.path)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(body)
            return
        cookie = self.headers.get("Cookie", "")
        body = cookie.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):
        sys.stderr.write("%s\n" % (fmt % args))


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 4180), Handler).serve_forever()
PY

cat > "${D}/grimoire_stub.py" << 'PY'
#!/usr/bin/env python3
"""Stand-in for Grimoire: /mcp requires a Bearer token, everything else is 200."""
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _handle(self):
        path = self.path.split("?", 1)[0]
        auth = self.headers.get("Authorization", "")
        if path == "/mcp" or path.startswith("/mcp/"):
            if auth.startswith("Bearer "):
                body = f"bearer-ok {auth}\n".encode()
                status = 200
            else:
                body = b"missing-bearer\n"
                status = 401
        else:
            body = f"{self.command} {self.path}\nAuthorization: {auth}\n".encode()
            status = 200
        self.send_response(status)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self._handle()

    def do_POST(self):
        self._handle()

    def do_OPTIONS(self):
        self._handle()

    def log_message(self, fmt, *args):
        sys.stderr.write("%s\n" % (fmt % args))


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 3210), Handler).serve_forever()
PY

mkdir -p "${D}/certs" "${D}/dynamic" "${D}/auth-state" "${D}/plugins-local/src/github.com/enigmacurry"
if [[ -f /tmp/traefik-header-authorization/.traefik.yml ]]; then
    cp -a /tmp/traefik-header-authorization "${D}/plugins-local/src/github.com/enigmacurry/traefik-header-authorization"
    rm -rf "${D}/plugins-local/src/github.com/enigmacurry/traefik-header-authorization/.git"
else
    git clone --depth 1 https://github.com/enigmacurry/traefik-header-authorization.git \
        "${D}/plugins-local/src/github.com/enigmacurry/traefik-header-authorization"
    rm -rf "${D}/plugins-local/src/github.com/enigmacurry/traefik-header-authorization/.git"
fi
cp -a "${ROOT}/traefik/traefik/plugins/strip-oauth2-cookie" \
    "${D}/plugins-local/src/github.com/enigmacurry/traefik-plugin-strip-oauth2-cookie"

openssl req -x509 -newkey rsa:2048 -nodes -keyout "${D}/certs/ca.key" -out "${D}/certs/ca.crt" \
    -days 2 -subj /CN=e2e-live-ca >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "${D}/certs/server.key" -out "${D}/certs/server.csr" \
    -subj /CN=grimoire.live.test >/dev/null 2>&1
cat > "${D}/certs/server.ext" << 'EOF'
subjectAltName=DNS:grimoire.live.test
basicConstraints=CA:FALSE
keyUsage=digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
EOF
openssl x509 -req -in "${D}/certs/server.csr" -CA "${D}/certs/ca.crt" -CAkey "${D}/certs/ca.key" \
    -CAcreateserial -out "${D}/certs/server.crt" -days 2 -extfile "${D}/certs/server.ext" >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "${D}/certs/client.key" -out "${D}/certs/client.csr" \
    -subj /CN=e2e-client >/dev/null 2>&1
cat > "${D}/certs/client.ext" << 'EOF'
basicConstraints=CA:FALSE
keyUsage=digitalSignature
extendedKeyUsage=clientAuth
EOF
openssl x509 -req -in "${D}/certs/client.csr" -CA "${D}/certs/ca.crt" -CAkey "${D}/certs/ca.key" \
    -CAcreateserial -out "${D}/certs/client.crt" -days 2 -extfile "${D}/certs/client.ext" >/dev/null 2>&1

## mtls-header@file is the real deployment's plugin middleware. A pass-through
## headers middleware lets the main router load so the tls.options difference
## is what is under test, not a missing plugin.
cat > "${D}/dynamic/tls.yml" << 'EOF'
http:
  routers:
    strip-oauth2-cookie-probe:
      entryPoints:
        - traefik
      rule: Path(`/strip-oauth2-cookie-probe`)
      service: ping@internal
      middlewares:
        - strip-oauth2-cookie@file
  middlewares:
    mtls-header:
      headers:
        customRequestHeaders:
          X-E2E-Mtls: "1"
    strip-oauth2-cookie:
      plugin:
        stripoauth2cookie:
          cookieName: _oauth2_proxy
tls:
  certificates:
    - certFile: /certs/server.crt
      keyFile: /certs/server.key
  options:
    step_ca_mTLS:
      clientAuth:
        caFiles:
          - /certs/ca.crt
        clientAuthType: RequireAndVerifyClientCert
EOF

cat > "${D}/traefik.yml" << 'EOF'
log:
  level: INFO
ping:
  entryPoint: web
entryPoints:
  web:
    address: ":80"
  websecure:
    address: ":443"
    http:
      tls: {}
  traefik:
    address: "127.0.0.1:8080"
providers:
  docker:
    exposedByDefault: false
    network: oauth2live
  file:
    filename: /etc/traefik/dynamic/tls.yml
experimental:
  localPlugins:
    headauth:
      moduleName: github.com/enigmacurry/traefik-header-authorization
    stripoauth2cookie:
      moduleName: github.com/enigmacurry/traefik-plugin-strip-oauth2-cookie
EOF

cat > "${D}/compose.yaml" << EOF
name: oauth2live
networks:
  oauth2live:
    name: oauth2live
services:
  traefik:
    image: traefik:v3.7
    command: ["--configFile=/etc/traefik/traefik.yml"]
    networks: [oauth2live]
    ports:
      - "${HTTP_PORT}:80"
      - "${HTTPS_PORT}:443"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock:ro
      - ${D}/traefik.yml:/etc/traefik/traefik.yml:ro
      - ${D}/dynamic:/etc/traefik/dynamic:ro
      - ${D}/certs:/certs:ro
      - ${D}/plugins-local:/plugins-local:ro
  auth:
    image: python:3.12-alpine
    command: ["python3", "/opt/auth.py"]
    networks: [oauth2live]
    volumes:
      - ${D}/auth.py:/opt/auth.py:ro
      - ${D}/auth-state:/state
    labels:
      - traefik.enable=true
      - traefik.docker.network=oauth2live
      - traefik.http.middlewares.forward-auth-check.forwardAuth.address=http://auth:4180/oauth2/auth
      - traefik.http.middlewares.forward-auth-check.forwardAuth.trustForwardHeader=true
      - traefik.http.middlewares.forward-auth-check.forwardAuth.maxResponseBodySize=8192
      - "traefik.http.middlewares.forward-auth-check.forwardAuth.authResponseHeaders=${HEADERS}"
      - traefik.http.middlewares.forward-auth.chain.middlewares=forward-auth-check@docker,strip-oauth2-cookie@file
      - traefik.http.services.oauth2-proxy.loadbalancer.server.port=4180
      - traefik.http.routers.oauth2-proxy.rule=Host(\`oauth.live.test\`)
      - traefik.http.routers.oauth2-proxy.entrypoints=web
      - traefik.http.routers.oauth2-proxy.service=oauth2-proxy
  whoami:
    image: traefik/whoami:v1.12.0
    command: ["--port", "8000", "--name", "group"]
    networks: [oauth2live]
  whoami-open:
    image: traefik/whoami:v1.12.0
    command: ["--port", "8000", "--name", "open"]
    networks: [oauth2live]
  whoami-public:
    image: traefik/whoami:v1.12.0
    command: ["--port", "8000", "--name", "public"]
    networks: [oauth2live]
  datetime:
    # datetime's labels declare no service port. whoami's default listen
    # port is the image EXPOSE (80), and it answers OPTIONS with 200.
    image: traefik/whoami:v1.12.0
    networks: [oauth2live]
  grimoire:
    image: python:3.12-alpine
    command: ["python3", "/opt/grimoire_stub.py"]
    networks: [oauth2live]
    volumes:
      - ${D}/grimoire_stub.py:/opt/grimoire_stub.py:ro
EOF

docker compose -p oauth2live -f "${D}/compose.yaml" \
    -f "${D}/whoami.yaml" -f "${D}/whoami-open.yaml" \
    -f "${D}/whoami-public.yaml" \
    -f "${D}/datetime.yaml" -f "${D}/grimoire.yaml" config >/dev/null

docker compose -p oauth2live -f "${D}/compose.yaml" \
    -f "${D}/whoami.yaml" -f "${D}/whoami-open.yaml" \
    -f "${D}/whoami-public.yaml" \
    -f "${D}/datetime.yaml" -f "${D}/grimoire.yaml" up -d --force-recreate

## --- requests --------------------------------------------------------------------

HDR="${D}/hdr"
BODY="${D}/body"
ERRF="${D}/err"

curl_do() {
    local method="$1" url="$2"
    shift 2
    CODE=$(curl -4 -sS -D "${HDR}" -o "${BODY}" -w '%{http_code}' --max-time 20 \
        -X "${method}" "$@" "${url}" 2>"${ERRF}" || true)
    [[ -n "${CODE}" ]] || CODE=000
}

hdr() {
    awk -v name="$1" 'BEGIN { lname=tolower(name) }
        { line=$0; sub(/\r$/, "", line); n=tolower(line)
          if (index(n, lname ":") == 1) {
            sub(/^[^:]*:[[:space:]]*/, "", line); print line
          }
        }' "${HDR}" | tail -n 1
}

resolve() {
    ## curl 8 rejects --resolve=host:port:ip as one option. Pass the spec
    ## to a separate --resolve argument.
    printf '%s:%s:127.0.0.1' "$1" "$2"
}

wait_ready() {
    local i code
    for i in $(seq 1 60); do
        code=$(curl -4 -s -o /dev/null -w '%{http_code}' --max-time 2 \
            "http://127.0.0.1:${HTTP_PORT}/ping" || true)
        [[ "${code}" == "200" ]] && break
        sleep 1
    done
    for i in $(seq 1 30); do
        curl_do GET "http://whoami-group.live.test:${HTTP_PORT}/" \
            --resolve "$(resolve whoami-group.live.test "${HTTP_PORT}")" \
            -H 'Accept: application/json'
        [[ "${CODE}" == "401" || "${CODE}" == "200" || "${CODE}" == "403" ]] && return 0
        sleep 1
    done
    echo "traefik did not become ready; last HTTP ${CODE}" >&2
    docker compose -p oauth2live logs traefik 2>&1 | tail -n 80 >&2 || true
    return 1
}

wait_ready

probe_code=$(docker compose -p oauth2live exec -T traefik \
    wget -q -O /dev/null -S "http://127.0.0.1:8080/strip-oauth2-cookie-probe" 2>&1 \
    | awk '/HTTP\// { print $2; exit }' || true)
if [[ "${probe_code}" == "200" ]]; then
    check live-strip-oauth2-cookie-probe 1 "probe returned HTTP 200"
else
    check live-strip-oauth2-cookie-probe 0 "probe returned HTTP ${probe_code:-none}"
fi

auth_challenge() {
    ## 1 when this response is forward-auth or a login redirect
    local loc
    loc=$(hdr Location)
    if [[ "${CODE}" == "401" ]]; then
        return 0
    fi
    if [[ "${CODE}" =~ ^30 ]] && grep -qiE 'oauth2|/login|rd=' <<< "${loc}"; then
        return 0
    fi
    return 1
}

## Explicit service (whoami port label) and implicit service (datetime labels, nginx EXPOSE).
probe_host() {
    local kind="$1" host="$2"
    local base="http://${host}:${HTTP_PORT}"
    local url="${base}/return?x=1&y=two"
    local res loc raw rd_info

    res=$(resolve "${host}" "${HTTP_PORT}")

    curl_do GET "${url}" --resolve "${res}" \
        -H 'Accept: text/html' -H 'Sec-Fetch-Mode: navigate' -H 'Sec-Fetch-Dest: document'
    loc=$(hdr Location)
    raw=$(hdr X-Test-Raw-Path)
    if [[ "${CODE}" =~ ^30[12378]$ ]]; then
        check "${kind}-browser-302" 1 "HTTP ${CODE} location=${loc:0:80} raw=${raw:0:80}"
    else
        check "${kind}-browser-302" 0 "HTTP ${CODE} body=$(head -c 80 "${BODY}" | tr '\n' ' ')"
    fi

    if [[ "${kind}" == "explicit" ]]; then
        if [[ -z "${raw}" ]]; then
            check explicit-browser-rd 0 "no X-Test-Raw-Path (HTTP ${CODE} location=${loc:0:80})"
        else
            rd_info=$(RAW="${raw}" HTTP_PORT="${HTTP_PORT}" python3 - << 'PY'
import os
from urllib.parse import parse_qs, unquote, urlparse
raw = os.environ["RAW"]
rd = unquote(parse_qs(urlparse(raw).query).get("rd", [""])[0])
got = urlparse(rd)
ok = (
    got.scheme == "http"
    and got.hostname == "whoami-group.live.test"
    and (got.port in (None, int(os.environ["HTTP_PORT"])))
    and got.path == "/return"
    and "x=1" in got.query
    and "y=two" in got.query
)
print(("1" if ok else "0") + " " + rd)
PY
)
            if [[ "${rd_info}" == 1* ]]; then
                check explicit-browser-rd 1 "${rd_info#1 }"
            else
                check explicit-browser-rd 0 "${rd_info#0 }"
            fi
        fi
    fi

    curl_do GET "${url}" --resolve "${res}" -H 'Accept: application/json'
    if [[ "${CODE}" == "401" ]] && ! auth_challenge || [[ "${CODE}" == "401" ]]; then
        check "${kind}-api-json-401" 1 "HTTP ${CODE}"
    else
        check "${kind}-api-json-401" 0 "HTTP ${CODE} location=$(hdr Location)"
    fi

    curl_do GET "${url}" --resolve "${res}" -H 'Accept: */*'
    if [[ "${CODE}" == "401" ]]; then
        check "${kind}-api-star-401" 1 "HTTP ${CODE}"
    else
        check "${kind}-api-star-401" 0 "HTTP ${CODE}"
    fi

    curl_do GET "${url}" --resolve "${res}" -H 'Accept: text/html'
    if [[ "${CODE}" =~ ^30 ]]; then
        check "${kind}-accept-html-302" 1 "HTTP ${CODE}"
    else
        check "${kind}-accept-html-302" 0 "HTTP ${CODE}"
    fi

    curl_do OPTIONS "${base}/" --resolve "${res}" \
        -H 'Origin: https://example.com' \
        -H 'Access-Control-Request-Method: POST' \
        -H 'Access-Control-Request-Headers: authorization,content-type'
    if [[ "${CODE}" == "200" ]]; then
        check "${kind}-options-preflight" 1 "HTTP 200"
    else
        check "${kind}-options-preflight" 0 "HTTP ${CODE} location=$(hdr Location) body=$(head -c 60 "${BODY}" | tr '\n' ' ')"
    fi

    curl_do OPTIONS "${base}/not-preflight" --resolve "${res}" -H 'Accept: */*'
    if [[ "${CODE}" == "401" ]]; then
        check "${kind}-options-non-preflight" 1 "HTTP 401"
    else
        check "${kind}-options-non-preflight" 0 "HTTP ${CODE} $(head -c 80 "${BODY}" | tr '\n' ' ')"
    fi
}

probe_host explicit whoami-group.live.test
probe_host implicit datetime.live.test

## #816 passthrough and spoof, #817 group vs blank group.
TOKEN="Bearer client-token-816"
curl_do GET "http://whoami-group.live.test:${HTTP_PORT}/" \
    --resolve "$(resolve whoami-group.live.test "${HTTP_PORT}")" \
    -H 'Accept: application/json' \
    -H 'Cookie: e2e_session=member' \
    -H "Authorization: ${TOKEN}" \
    -H 'X-Auth-Request-Email: attacker@example.com' \
    -H 'X-Auth-Request-User: attacker' \
    -H 'X-Forwarded-User: attacker' \
    -H 'X-Forwarded-Email: attacker@example.com'
body=$(cat "${BODY}")
if [[ "${CODE}" == "200" && "${body}" == *"${TOKEN}"* && "${body}" == *"member@live.test"* && "${body}" != *"attacker@example.com"* ]]; then
    check authorization-passthrough 1 "HTTP ${CODE} bearer kept, spoofed email replaced"
else
    check authorization-passthrough 0 "HTTP ${CODE} body=$(printf '%s' "${body}" | tr '\n' ' ' | cut -c1-160)"
fi

if [[ "${CODE}" == "200" && "${body}" == *"member@live.test"* && "${body}" != *"attacker@example.com"* && "${body}" != *"X-Forwarded-User: attacker"* ]]; then
    check spoofed-identity-replaced 1 "HTTP ${CODE}"
else
    check spoofed-identity-replaced 0 "HTTP ${CODE}"
fi

curl_do GET "http://whoami-group.live.test:${HTTP_PORT}/" \
    --resolve "$(resolve whoami-group.live.test "${HTTP_PORT}")" \
    -H 'Accept: */*' \
    -H 'X-Auth-Request-Email: attacker@example.com' \
    -H 'X-Forwarded-User: attacker'
if [[ "${CODE}" == "401" ]]; then
    check spoofed-identity-no-session 1 "HTTP ${CODE}"
else
    check spoofed-identity-no-session 0 "HTTP ${CODE}"
fi

## Cookie stripping runs after the spoofed-identity checks so those
## assertions still read the spoofed request's CODE and body.
curl_do GET "http://whoami-group.live.test:${HTTP_PORT}/" \
    --resolve "$(resolve whoami-group.live.test "${HTTP_PORT}")" \
    -H 'Accept: application/json' \
    -H 'Cookie: e2e_session=member; _oauth2_proxy=session-secret; _oauth2_proxy_0=split; _oauth2_proxy_csrf=csrf; app=keep; my_oauth2_proxy=similar'
body=$(cat "${BODY}")
auth_cookie=$(cat "${D}/auth-state/last-auth-cookie" 2>/dev/null || true)
if [[ "${auth_cookie}" == *"_oauth2_proxy=session-secret"* && "${auth_cookie}" == *"e2e_session=member"* ]]; then
    check forward-auth-sees-oauth-cookie 1 "auth subrequest kept _oauth2_proxy"
else
    check forward-auth-sees-oauth-cookie 0 "auth cookie=${auth_cookie}"
fi
if [[ "${CODE}" == "200" && "${body}" == *"member@live.test"* && "${body}" == *"app=keep"* && "${body}" == *"my_oauth2_proxy=similar"* && "${body}" == *"e2e_session=member"* && "${body}" != *"_oauth2_proxy=session-secret"* && "${body}" != *"_oauth2_proxy_0=split"* && "${body}" != *"_oauth2_proxy_csrf=csrf"* ]]; then
    check backend-cookie-stripped 1 "HTTP ${CODE} backend kept app cookies and dropped oauth2-proxy cookies"
else
    check backend-cookie-stripped 0 "HTTP ${CODE} body=$(printf '%s' "${body}" | tr '\n' ' ' | cut -c1-200)"
fi
if [[ "${CODE}" == "200" && "${body}" == *"X-Auth-Request-Email: member@live.test"* ]]; then
    check backend-auth-headers 1 "identity headers reached the backend"
else
    check backend-auth-headers 0 "HTTP ${CODE} missing X-Auth-Request-Email"
fi

curl_do GET "http://oauth.live.test:${HTTP_PORT}/cookie-echo" \
    --resolve "$(resolve oauth.live.test "${HTTP_PORT}")" \
    -H 'Cookie: _oauth2_proxy=session-secret; app=keep'
if [[ "${CODE}" == "200" ]] && grep -q '_oauth2_proxy=session-secret' "${BODY}" && grep -q 'app=keep' "${BODY}"; then
    check public-auth-router-keeps-cookie 1 "oauth2-proxy public router still received _oauth2_proxy"
else
    check public-auth-router-keeps-cookie 0 "HTTP ${CODE} body=$(head -c 80 "${BODY}" | tr '\n' ' ')"
fi

curl_do GET "http://whoami-public.live.test:${HTTP_PORT}/" \
    --resolve "$(resolve whoami-public.live.test "${HTTP_PORT}")" \
    -H 'Cookie: _oauth2_proxy=session-secret; _oauth2_proxy_0=split; _oauth2_proxy_csrf=csrf; app=keep; my_oauth2_proxy=similar'
body=$(cat "${BODY}")
if [[ "${CODE}" == "200" && "${body}" == *"app=keep"* && "${body}" == *"my_oauth2_proxy=similar"* && "${body}" != *"_oauth2_proxy=session-secret"* && "${body}" != *"_oauth2_proxy_0=split"* && "${body}" != *"_oauth2_proxy_csrf=csrf"* ]]; then
    check public-whoami-cookie-stripped 1 "HTTP ${CODE} unprotected whoami kept app cookies and dropped oauth2-proxy cookies"
else
    check public-whoami-cookie-stripped 0 "HTTP ${CODE} body=$(printf '%s' "${body}" | tr '\n' ' ' | cut -c1-200)"
fi

curl_do GET "http://whoami-group.live.test:${HTTP_PORT}/" \
    --resolve "$(resolve whoami-group.live.test "${HTTP_PORT}")" \
    -H 'Accept: application/json' -H 'Cookie: e2e_session=member'
if [[ "${CODE}" == "200" ]] && grep -q 'member@live.test' "${BODY}"; then
    check group-member-200 1 "HTTP ${CODE}"
else
    check group-member-200 0 "HTTP ${CODE} $(head -c 80 "${BODY}" | tr '\n' ' ')"
fi
curl_do GET "http://whoami-group.live.test:${HTTP_PORT}/" \
    --resolve "$(resolve whoami-group.live.test "${HTTP_PORT}")" \
    -H 'Accept: application/json' -H 'Cookie: e2e_session=outsider'
if [[ "${CODE}" == "403" ]]; then
    check group-outsider-403 1 "HTTP ${CODE}"
else
    check group-outsider-403 0 "HTTP ${CODE} $(head -c 80 "${BODY}" | tr '\n' ' ')"
fi

curl_do GET "http://whoami-open.live.test:${HTTP_PORT}/" \
    --resolve "$(resolve whoami-open.live.test "${HTTP_PORT}")" \
    -H 'Accept: application/json' -H 'Cookie: e2e_session=outsider'
if [[ "${CODE}" == "200" ]] && grep -q 'outsider@live.test' "${BODY}"; then
    check blank-group-outsider-200 1 "HTTP ${CODE}"
else
    check blank-group-outsider-200 0 "HTTP ${CODE} $(head -c 80 "${BODY}" | tr '\n' ' ')"
fi
curl_do GET "http://whoami-open.live.test:${HTTP_PORT}/" \
    --resolve "$(resolve whoami-open.live.test "${HTTP_PORT}")" \
    -H 'Accept: application/json' -H 'Cookie: e2e_session=member'
if [[ "${CODE}" == "200" ]] && grep -q 'member@live.test' "${BODY}"; then
    check blank-group-member-200 1 "HTTP ${CODE}"
else
    check blank-group-member-200 0 "HTTP ${CODE}"
fi

## #815 /mcp bypass, and mTLS tls.options on the main router only.
GRESOLVE=$(resolve grimoire.live.test "${HTTPS_PORT}")
GCURL=(--cacert "${D}/certs/ca.crt" --cert "${D}/certs/client.crt" --key "${D}/certs/client.key" --resolve "${GRESOLVE}")
GBASE="https://grimoire.live.test:${HTTPS_PORT}"

curl_do POST "${GBASE}/mcp" "${GCURL[@]}" -H 'Authorization: Bearer limp_it_test'
if [[ "${CODE}" == "200" ]] && grep -q 'limp_it_test' "${BODY}"; then
    check mcp-bearer-bypasses-oauth 1 "HTTP ${CODE} $(head -c 60 "${BODY}" | tr '\n' ' ')"
else
    check mcp-bearer-bypasses-oauth 0 "HTTP ${CODE} $(head -c 80 "${BODY}" | tr '\n' ' ') err=$(head -c 80 "${ERRF}" | tr '\n' ' ')"
fi
curl_do POST "${GBASE}/mcp" "${GCURL[@]}"
if [[ "${CODE}" == "401" ]] && grep -q 'missing-bearer' "${BODY}"; then
    check mcp-without-bearer-reaches-app 1 "HTTP ${CODE} app 401, not oauth2-proxy"
else
    check mcp-without-bearer-reaches-app 0 "HTTP ${CODE} $(head -c 80 "${BODY}" | tr '\n' ' ')"
fi
curl_do POST "${GBASE}/mcp-other" "${GCURL[@]}" -H 'Authorization: Bearer limp_it_test' -H 'Accept: application/json'
if [[ "${CODE}" == "401" ]] && ! grep -q 'bearer-ok' "${BODY}"; then
    check mcp-sibling-still-requires-oauth 1 "HTTP ${CODE}"
else
    check mcp-sibling-still-requires-oauth 0 "HTTP ${CODE} $(head -c 80 "${BODY}" | tr '\n' ' ')"
fi
curl_do GET "${GBASE}/return?x=1&y=two" "${GCURL[@]}" \
    -H 'Accept: text/html' -H 'Sec-Fetch-Mode: navigate' -H 'Sec-Fetch-Dest: document'
if [[ "${CODE}" =~ ^30 ]]; then
    check mcp-root-browser-still-oauth 1 "HTTP ${CODE} raw=$(hdr X-Test-Raw-Path)"
else
    check mcp-root-browser-still-oauth 0 "HTTP ${CODE} $(head -c 80 "${BODY}" | tr '\n' ' ')"
fi
curl_do GET "${GBASE}/" "${GCURL[@]}" -H 'Accept: application/json'
if [[ "${CODE}" == "401" ]]; then
    check mcp-root-api-still-401 1 "HTTP ${CODE}"
else
    check mcp-root-api-still-401 0 "HTTP ${CODE} $(head -c 60 "${BODY}" | tr '\n' ' ')"
fi

## No client cert. TLS is before routing, so a missing tls.options on /mcp can
## drop the requirement for the whole Host.
curl_do GET "${GBASE}/" --cacert "${D}/certs/ca.crt" --resolve "${GRESOLVE}" -H 'Accept: text/html'
root_err=$(head -c 180 "${ERRF}" | tr '\n' ' ')
if [[ "${CODE}" == "000" ]]; then
    check mtls-root-without-cert 1 "TLS rejected (${root_err})"
else
    check mtls-root-without-cert 0 "HTTP ${CODE} without a client cert (${root_err})"
fi
curl_do POST "${GBASE}/mcp" --cacert "${D}/certs/ca.crt" --resolve "${GRESOLVE}" \
    -H 'Authorization: Bearer limp_it_test'
mcp_err=$(head -c 180 "${ERRF}" | tr '\n' ' ')
if [[ "${CODE}" == "000" ]]; then
    check mtls-mcp-without-cert 1 "TLS rejected (${mcp_err})"
else
    check mtls-mcp-without-cert 0 "HTTP ${CODE} without a client cert (${mcp_err})"
fi

docker compose -p oauth2live logs traefik > "${D}/traefik.log" 2>&1 || true
## Traefik's console logger prints "ERR"/"WRN", not level=error, and wraps them in color.
sed 's/\x1b\[[0-9;]*m//g' "${D}/traefik.log" > "${D}/traefik.plain"
tls_lines=$(grep -E ' ERR | WRN ' "${D}/traefik.plain" | grep -iE 'TLS option|different TLS|default TLSOptions' | head -n 5 || true)
if [[ -n "${tls_lines}" ]]; then
    check mtls-traefik-log 0 "${tls_lines}"
else
    check mtls-traefik-log 1 "no TLS-options error or warning in the Traefik log"
fi
err_lines=$(grep ' ERR ' "${D}/traefik.plain" | head -n 8 || true)
if [[ -n "${err_lines}" ]]; then
    check traefik-errors 0 "${err_lines}"
else
    check traefik-errors 1 "no ERR lines"
fi

echo
echo "PASS ${PASS}  FAIL ${FAIL}"
if [[ "${FAIL}" -gt 0 ]]; then
    echo "--- traefik log (ERR/WRN) ---"
    grep -E ' ERR | WRN ' "${D}/traefik.plain" | head -n 40 || true
fi
exit $([[ "${FAIL}" -eq 0 ]] && echo 0 || echo 1)
