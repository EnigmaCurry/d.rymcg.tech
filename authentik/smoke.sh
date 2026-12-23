#!/bin/bash
## smoke.sh - boot Authentik, confirm the blueprint and the OIDC discovery
## document, then remove the stack. Non-interactive. Refuses to touch an
## existing authentik env file.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
ROOT_DIR="$(cd .. && pwd)"
BIN="${ROOT_DIR}/_scripts"
# shellcheck source=/dev/null
source "${BIN}/funcs.sh"

if ! docker info >/dev/null 2>&1; then
    fault "Docker is not available."
fi

CONTEXT="$(${BIN}/docker_context)"
ROOT_ENV="${ROOT_DIR}/.env_${CONTEXT}"
ENV_FILE=".env_${CONTEXT}_default"
OVERRIDE="docker-compose.override_${CONTEXT}_default.yaml"
created_root=0
created_env=0
install_log=""

cleanup() {
    local status=$?
    if [[ "${status}" -ne 0 ]]; then
        echo "# smoke failed; last logs:" >&2
        ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
            bash ./bootstrap.sh compose logs --tail 60 >&2 || true
    fi
    if [[ "${created_env}" -eq 1 || -f "${ENV_FILE}" ]]; then
        ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
            bash ./bootstrap.sh compose down -v --remove-orphans >&2 || true
    fi
    if [[ "${created_env}" -eq 1 ]]; then
        rm -f "${ENV_FILE}" "${ENV_FILE}.bak" "${OVERRIDE}"
    fi
    if [[ "${created_root}" -eq 1 ]]; then
        rm -f "${ROOT_ENV}" "${ROOT_ENV}.bak"
    fi
    [[ -n "${install_log}" ]] && rm -f "${install_log}"
    exit "${status}"
}
trap cleanup EXIT

echo "# one instance per context"
if ENV_FILE="/tmp/does-not-matter" DOCKER_CONTEXT="${CONTEXT}" instance=other ROOT_DIR="${ROOT_DIR}" \
    bash ./bootstrap.sh one-instance
then
    fault "one-instance allowed a second instance"
fi
tmp="$(mktemp -d)"
touch "${tmp}/.env_${CONTEXT}_second"
if ENV_FILE="${tmp}/.env_${CONTEXT}_default" DOCKER_CONTEXT="${CONTEXT}" instance=default ROOT_DIR="${ROOT_DIR}" \
    bash ./bootstrap.sh one-instance
then
    rm -rf "${tmp}"
    fault "one-instance allowed an extra env file"
fi
rm -rf "${tmp}"
echo "# one-instance refusals ok"

echo "# compose dollar quoting"
qdir="$(mktemp -d)"
hash='pbkdf2_sha256$1000000$xKKFuYtJEE27km09BD49x2$4+Z6j3utmouPF5mik0Z21L2P0og5IlmMmIJ46Tj3zCM='
printf '%s\n' "HASH_DD=$(printf '%s' "${hash}" | sed 's/\$/$$/g')" > "${qdir}/.env"
cat > "${qdir}/compose.yaml" <<'EOF'
services:
  t:
    image: busybox
    command: ["printenv", "HASH_DD"]
    environment:
      HASH_DD: ${HASH_DD}
EOF
got="$(docker compose --env-file "${qdir}/.env" -f "${qdir}/compose.yaml" run --rm t | tr -d '\r')"
rm -rf "${qdir}"
[[ "${got}" == "${hash}" ]] || fault "Compose did not deliver the escaped hash (got: ${got})"
echo "# dollar quoting ok"

if [[ -e "${ENV_FILE}" ]]; then
    fault "Refusing to smoke-test over existing ${ENV_FILE}"
fi
if [[ ! -f "${ROOT_ENV}" ]]; then
    cp "${ROOT_DIR}/.env-dist" "${ROOT_ENV}"
    created_root=1
fi

cp .env-dist "${ENV_FILE}"
created_env=1
${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_REQUIRE_MFA=true"
${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_TRAEFIK_HOST=id.example.com"
${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_OAUTH2_PROXY_HOST=auth.example.com"
${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_FORGEJO_HOST=git.example.com"
${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_BOOTSTRAP_EMAIL=akadmin@id.example.com"
${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_ADMIN_IP_SOURCERANGE=10.0.0.0/8"
${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_INSTANCE=default"

echo "# make install (build, hash akadmin, boot, apply blueprints)"
install_log="$(mktemp)"
TIMEOUT=600 make --no-print-directory install 2>&1 | tee "${install_log}"
password="$(awk '/^##   Password: / { print $3 }' "${install_log}" | tail -n 1)"
rm -f "${install_log}"
install_log=""
[[ -n "${password}" ]] || fault "install did not print an akadmin password"

echo "# traefik admin router (rendered labels, not a live Traefik request)"
admin_rule="$(grep 'admin.rule=' "${OVERRIDE}")"
printf '%s\n' "${admin_rule}" | grep -q 'PathPrefix(`/if/admin`)'
printf '%s\n' "${admin_rule}" | grep -q 'PathPrefix(`/api/v3/admin`)'
if printf '%s\n' "${admin_rule}" | grep -Eq 'PathPrefix\(`/api(/v3)?/?`\)'; then
    fault "admin router matches all of /api; login uses /api/v3/flows/executor/"
fi
grep -q 'server-admin-ipallowlist' "${OVERRIDE}"
# No sentry middleware on this app.
if grep -q 'basicauth\|forward-auth@docker\|oauth2-errors\|step_ca_mTLS' "${OVERRIDE}"; then
    fault "override added sentry auth in front of Authentik"
fi
echo "# admin allowlist rendered"

echo "# OIDC discovery"
discovery="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api /application/o/oauth2-proxy/.well-known/openid-configuration)"
printf '%s' "${discovery}" | jq -e '.issuer | test("/application/o/oauth2-proxy/?$")' >/dev/null
echo "# issuer $(printf '%s' "${discovery}" | jq -r .issuer)"

echo "# blueprint objects"
# jq's contains() on an array is order-sensitive, so membership is
# index(...) != null. A bare index() cannot be the left side of `and`:
# index 0 is false.
# The applications list is the end-user launcher unless superuser_full_list
# is set. forgejo is bound to forgejo-users, so akadmin would not see it.
apps="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api "/api/v3/core/applications/?page_size=50&superuser_full_list=true")"
if ! printf '%s' "${apps}" | jq -e '
    (.results | map(.slug)) as $have
    | (["oauth2-proxy", "forgejo"] | all(. as $want | $have | index($want) != null))
' >/dev/null; then
    echo "# application slugs: $(printf '%s' "${apps}" | jq -r '[.results[]?.slug] | join(" ")')" >&2
    fault "oauth2-proxy and forgejo applications were not both created"
fi
groups="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api "/api/v3/core/groups/?page_size=50")"
if ! printf '%s' "${groups}" | jq -e '
    (if type == "array" then . else (.results // []) end | map(.name)) as $have
    | (["forgejo-users", "forgejo-admins"] | all(. as $want | $have | index($want) != null))
' >/dev/null; then
    echo "# group names: $(printf '%s' "${groups}" | jq -r '(if type == "array" then . else (.results // []) end | map(.name) | join(" "))')" >&2
    fault "forgejo-users and forgejo-admins were not both created"
fi
scopes="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api "/api/v3/propertymappings/provider/scope/?page_size=50")"
printf '%s' "${scopes}" | jq -e '
    [((if type == "array" then . else (.results // []) end)
      | .[] | select(.name == "d-rymcg-tech email") | .expression)]
    | .[0] | contains("email_verified") and contains("True")
' >/dev/null
providers="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api "/api/v3/providers/oauth2/?page_size=50")"
printf '%s' "${providers}" | jq -e '
    (if type == "array" then . else (.results // []) end) as $rows
    | ([$rows[] | select(.name == "oauth2-proxy")] | .[0].signing_key != null)
      and ([$rows[] | select(.name == "forgejo")] | .[0].signing_key != null)
' >/dev/null
flows="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api "/api/v3/flows/instances/?slug=default-invalidation-flow&page_size=20")"
printf '%s\n%s' "${flows}" "${providers}" | jq -se '
    (.[0] | if type == "array" then . else (.results // []) end
      | map(select(.slug == "default-invalidation-flow")) | .[0].pk) as $flow
    | (.[1] | if type == "array" then . else (.results // []) end) as $rows
    | $flow != null
      and (["oauth2-proxy", "forgejo"] | all(. as $name
            | [$rows[] | select(.name == $name) | .invalidation_flow][0] == $flow))
' >/dev/null || fault "oauth2-proxy and forgejo must use default-invalidation-flow"
stages="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api "/api/v3/stages/authenticator/validate/?page_size=20")"
printf '%s' "${stages}" | jq -e '
    any((if type == "array" then . else (.results // []) end)[];
        .name == "default-authentication-mfa-validation"
        and .not_configured_action == "configure"
        and ((.device_classes // []) | index("totp") != null)
        and ((.device_classes // []) | index("webauthn") != null))
' >/dev/null
echo "# blueprint objects ok (MFA configure, both providers signed)"

echo "# optional Tuwunel OIDC client"
tuwunel_client_id="tuwunel-smoke-client"
tuwunel_secret="$(openssl rand -hex 24)"
tuwunel_redirect="https://matrix.example.com/_tuwunel/sso/callback/${tuwunel_client_id}"
ensure_tuwunel_oidc() {
    AUTHENTIK_OIDC_NAME=tuwunel \
    AUTHENTIK_OIDC_SLUG=tuwunel \
    AUTHENTIK_OIDC_REDIRECT_URI="${tuwunel_redirect}" \
    AUTHENTIK_OIDC_CLIENT_ID="${tuwunel_client_id}" \
    AUTHENTIK_OIDC_CLIENT_SECRET="${tuwunel_secret}" \
    AUTHENTIK_OIDC_LAUNCH_URL="https://matrix.example.com" \
    ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
        bash ./bootstrap.sh ensure-oidc-client
}
first_oidc="$(ensure_tuwunel_oidc)"
printf '%s\n' "${first_oidc}" | grep -q 'tuwunel' || fault "ensure-oidc-client did not report the tuwunel application"
if printf '%s\n' "${first_oidc}" | grep -q -F -- "${tuwunel_secret}"; then
    fault "ensure-oidc-client printed the client secret"
fi
second_oidc="$(ensure_tuwunel_oidc)"
printf '%s\n' "${second_oidc}" | grep -q 'updated OIDC provider and application tuwunel' \
    || fault "ensure-oidc-client was not idempotent"
if printf '%s\n' "${second_oidc}" | grep -q -F -- "${tuwunel_secret}"; then
    fault "ensure-oidc-client re-run printed the client secret"
fi
apps="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api "/api/v3/core/applications/?page_size=50&superuser_full_list=true")"
printf '%s' "${apps}" | jq -e '.results | map(.slug) | index("tuwunel") != null' >/dev/null \
    || fault "tuwunel application was not created"
providers="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api "/api/v3/providers/oauth2/?page_size=50")"
flows="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api "/api/v3/flows/instances/?slug=default-invalidation-flow&page_size=20")"
printf '%s\n%s' "${flows}" "${providers}" | jq -se --arg redirect "${tuwunel_redirect}" --arg client_id "${tuwunel_client_id}" '
    (.[0] | if type == "array" then . else (.results // []) end
      | map(select(.slug == "default-invalidation-flow")) | .[0].pk) as $flow
    | (.[1] | if type == "array" then . else (.results // []) end
      | map(select(.name == "tuwunel")) | .[0]) as $provider
    | $provider != null
      and $provider.client_type == "confidential"
      and $provider.client_id == $client_id
      and $provider.signing_key != null
      and $provider.invalidation_flow == $flow
      and ([$provider.redirect_uris[]?.url] | index($redirect) != null)
' >/dev/null || fault "tuwunel provider is missing confidential client settings"
discovery="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh api /application/o/tuwunel/.well-known/openid-configuration)"
printf '%s' "${discovery}" | jq -e '.issuer | test("/application/o/tuwunel/?$")' >/dev/null \
    || fault "tuwunel OIDC discovery did not return a valid issuer"
echo "# issuer $(printf '%s' "${discovery}" | jq -r .issuer)"

tuwunel_env="$(mktemp)"
cp "${ROOT_DIR}/tuwunel/.env-dist" "${tuwunel_env}"
${BIN}/dotenv -f "${tuwunel_env}" set "TUWUNEL_TRAEFIK_HOST=matrix.example.com"
${BIN}/dotenv -f "${tuwunel_env}" set "TUWUNEL_SERVER_NAME=matrix.example.com"
${BIN}/dotenv -f "${tuwunel_env}" set "TUWUNEL_INSTANCE=default"
${BIN}/dotenv -f "${tuwunel_env}" set "TUWUNEL_OIDC_ENABLE=true"
${BIN}/dotenv -f "${tuwunel_env}" set "TUWUNEL_OIDC_BRAND=Authentik"
${BIN}/dotenv -f "${tuwunel_env}" set "TUWUNEL_OIDC_CLIENT_ID=${tuwunel_client_id}"
${BIN}/dotenv -f "${tuwunel_env}" set "TUWUNEL_OIDC_ISSUER_URL=https://id.example.com/application/o/tuwunel/"
BIN="${BIN}" ENV_FILE="${tuwunel_env}" ROOT_ENV_FILE="${ROOT_ENV}" INSTANCE=default \
    bash "${ROOT_DIR}/tuwunel/scripts/derive_config.sh"
derived_callback="$(${BIN}/dotenv -f "${tuwunel_env}" get TUWUNEL_OIDC_CALLBACK_URL)"
rm -f "${tuwunel_env}" "${tuwunel_env}.bak"
[[ "${derived_callback}" == "${tuwunel_redirect}" ]] \
    || fault "tuwunel derive_config callback '${derived_callback}' does not match the Authentik redirect"
unset tuwunel_secret
echo "# tuwunel OIDC client ok"

echo "# recovery link"
link="$(ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh recovery-link akadmin 10)"
printf '%s\n' "${link}" | grep -q '/recovery/' || fault "create_recovery_key did not print a recovery path"
echo "# recovery link ok"

mode="hash"
if [[ -z "$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_BOOTSTRAP_PASSWORD_HASH || true)" ]]; then
    mode="plaintext-fallback"
fi
echo "# akadmin credential stored as ${mode}"

# Flow executor: identification, then password. Prints only the component name.
login_component() {
    ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
        bash ./bootstrap.sh compose exec -T -e "AUTHENTIK_SMOKE_PASSWORD=${password}" server python -c '
import json, os, http.cookiejar, urllib.request
base = "http://127.0.0.1:9000/api/v3/flows/executor/default-authentication-flow/"
jar = http.cookiejar.CookieJar()
opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))

def call(method, payload=None):
    data = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request(base, data=data, method=method)
    req.add_header("Accept", "application/json")
    if payload is not None:
        req.add_header("Content-Type", "application/json")
    with opener.open(req, timeout=30) as resp:
        return json.loads(resp.read().decode())

state = call("GET")
if state.get("component") == "ak-stage-identification":
    state = call("POST", {"uid_field": "akadmin"})
if state.get("component") == "ak-stage-password":
    state = call("POST", {"password": os.environ["AUTHENTIK_SMOKE_PASSWORD"]})
print(state.get("component", ""))
if state.get("response_errors"):
    raise SystemExit("login rejected")
'
}

echo "# login with MFA required"
component="$(login_component)"
echo "# login component (mfa required): ${component}"
case "${component}" in
    ak-stage-password|ak-stage-identification|ak-stage-access-denied|ak-stage-flow-error|"")
        fault "akadmin password was not accepted (component: ${component})"
        ;;
esac

echo "# second pass with AUTHENTIK_REQUIRE_MFA=false"
${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_REQUIRE_MFA=false"
ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh sync
ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh compose up -d --no-deps --force-recreate server worker
# The MFA flag is read from the worker environment when the blueprint is applied.
for _i in $(seq 1 30); do
    st="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' authentik-server-1 2>/dev/null || true)"
    [[ "${st}" == "healthy" ]] && break
    sleep 2
done
ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${CONTEXT}" PROJECT_NAME=authentik \
    bash ./bootstrap.sh apply
component="$(login_component)"
echo "# login component (mfa off): ${component}"
[[ "${component}" == "xak-flow-redirect" ]] || fault "login with MFA off did not finish (component: ${component})"
echo "# smoke ok"
