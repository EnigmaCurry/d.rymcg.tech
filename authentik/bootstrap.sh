#!/bin/bash
## bootstrap.sh - one-instance guard, derived URLs, akadmin password, blueprints.
##
## Usage (the Makefile sets ENV_FILE, ROOT_DIR, DOCKER_CONTEXT):
##   bootstrap.sh one-instance
##   bootstrap.sh sync
##   bootstrap.sh ensure-secrets
##   bootstrap.sh ensure-password
##   bootstrap.sh apply
##   bootstrap.sh ensure-invalidation-flow
##   bootstrap.sh ensure-oidc-client
##   bootstrap.sh recovery-link USER [MINUTES]
##   bootstrap.sh api /api/v3/core/users/
##   bootstrap.sh compose <docker compose args...>

BIN=${ROOT_DIR:-..}/_scripts
# shellcheck source=/dev/null
source "${BIN}/funcs.sh"
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

DOCKER_CONTEXT="${DOCKER_CONTEXT:-$(${BIN}/docker_context)}"
instance="${instance:-${INSTANCE:-default}}"
instance="${instance//\"/}"
ENV_FILE="${ENV_FILE:-.env_${DOCKER_CONTEXT}_${instance}}"
PROJECT_NAME="${PROJECT_NAME:-authentik}"
if [[ -n "${DRT_ENV_DIR:-}" ]]; then
    ROOT_ENV="${DRT_ENV_DIR}/.env_${DOCKER_CONTEXT}"
    OVERRIDE_FILE="${DRT_ENV_DIR}/authentik/docker-compose.override_${DOCKER_CONTEXT}_${instance}.yaml"
else
    ROOT_ENV="${ROOT_DIR}/.env_${DOCKER_CONTEXT}"
    OVERRIDE_FILE="docker-compose.override_${DOCKER_CONTEXT}_${instance}.yaml"
fi

compose() {
    local -a files=(-f docker-compose.yaml)
    if [[ -f "${OVERRIDE_FILE}" ]]; then
        files+=(-f "${OVERRIDE_FILE}")
    fi
    docker compose --project-name "${PROJECT_NAME}" --env-file "${ENV_FILE}" "${files[@]}" "$@"
}

one_instance() {
    if [[ "${instance}" != "default" ]]; then
        fault "Authentik allows only one instance per Docker context. Refusing instance '${instance}'."
    fi
    local dir extra base rest
    dir="$(dirname "${ENV_FILE}")"
    shopt -s nullglob
    for extra in "${dir}/.env_${DOCKER_CONTEXT}_"*; do
        base="$(basename "${extra}")"
        # reconfigure keeps a .bak beside the env file.
        [[ "${base}" == *.bak ]] && continue
        rest="${base#.env_${DOCKER_CONTEXT}_}"
        [[ "${rest}" == "default" ]] && continue
        # Context "stage" must not treat .env_stage_prod_default as a
        # second instance: that file belongs to context stage_prod.
        # A remainder with an underscore is that longer-context shape
        # (or an instance name containing an underscore, which config
        # still refuses before a file is written).
        [[ "${rest}" == *_* ]] && continue
        [[ "${rest}" == *.* ]] && continue
        fault "Authentik allows only one instance per Docker context. Refusing because ${extra} exists."
    done
    shopt -u nullglob
}

port_suffix() {
    local port=""
    if [[ -f "${ROOT_ENV}" ]]; then
        port="$(${BIN}/dotenv -f "${ROOT_ENV}" get PUBLIC_HTTPS_PORT 2>/dev/null || true)"
    fi
    if [[ -z "${port}" || "${port}" == "443" ]]; then
        printf ''
    else
        printf ':%s' "${port}"
    fi
}

sync_env() {
    local suffix host oauth forgejo mfa
    suffix="$(port_suffix)"
    host="$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_TRAEFIK_HOST)"
    oauth="$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_OAUTH2_PROXY_HOST)"
    forgejo="$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_FORGEJO_HOST)"
    ${BIN}/reconfigure "${ENV_FILE}" \
        "AUTHENTIK_INSTANCE=default" \
        "AUTHENTIK_HTTPS_PORT=${suffix}" \
        "AUTHENTIK_PUBLIC_URL=https://${host}${suffix}" \
        "AUTHENTIK_OAUTH2_PROXY_URL=https://${oauth}${suffix}" \
        "AUTHENTIK_OAUTH2_PROXY_REDIRECT_URI=https://${oauth}${suffix}/oauth2/callback" \
        "AUTHENTIK_FORGEJO_URL=https://${forgejo}${suffix}" \
        "AUTHENTIK_FORGEJO_REDIRECT_URI=https://${forgejo}${suffix}/user/oauth2/authentik/callback"
    mfa="$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_REQUIRE_MFA || true)"
    mfa="${mfa,,}"
    # !Env / !If treat any non-empty string, including "false", as true.
    # The blueprint therefore reads AUTHENTIK_MFA_CONFIGURE, which is "yes" or empty.
    if [[ "${mfa}" == "true" || "${mfa}" == "yes" || "${mfa}" == "1" ]]; then
        ${BIN}/reconfigure "${ENV_FILE}" "AUTHENTIK_MFA_CONFIGURE=yes"
    else
        ${BIN}/reconfigure "${ENV_FILE}" "AUTHENTIK_MFA_CONFIGURE="
    fi
}

ensure_secrets() {
    local spec name length
    for spec in \
        "AUTHENTIK_SECRET_KEY 60" \
        "AUTHENTIK_POSTGRES_PASSWORD 40" \
        "AUTHENTIK_BOOTSTRAP_TOKEN 40" \
        "AUTHENTIK_OAUTH2_PROXY_CLIENT_ID 40" \
        "AUTHENTIK_OAUTH2_PROXY_CLIENT_SECRET 60" \
        "AUTHENTIK_FORGEJO_CLIENT_ID 40" \
        "AUTHENTIK_FORGEJO_CLIENT_SECRET 60"
    do
        # shellcheck disable=SC2086
        set -- ${spec}
        name="$1"
        length="$2"
        ${BIN}/reconfigure_password "${ENV_FILE}" "${name}" "${length}"
    done
}

hash_round_trip() {
    local expected="$1" rendered
    rendered="$(compose config --format json | jq -r '
        .services.worker.environment
        | if type == "array" then
            (.[] | select(startswith("AUTHENTIK_BOOTSTRAP_PASSWORD_HASH=")) | sub("^AUTHENTIK_BOOTSTRAP_PASSWORD_HASH="; ""))
          elif type == "object" then
            .AUTHENTIK_BOOTSTRAP_PASSWORD_HASH // ""
          else "" end
    ')"
    # `compose config` writes $$ for every $ so the output can be parsed
    # again. The container receives a single $.
    rendered="${rendered//\$\$/\$}"
    [[ "${rendered}" == "${expected}" ]]
}

store_hash() {
    local hash="$1" escaped
    # Compose interpolates $name in an env file. A Django hash contains
    # $iterations and $salt. $$ is the escape this repository already uses
    # in _scripts/reconfigure_password_bcrypt, and Compose 2.40 delivers a
    # single $ to the container. Single quotes also work; unquoted does not.
    escaped="$(printf '%s' "${hash}" | sed 's/\$/$$/g')"
    ${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_BOOTSTRAP_PASSWORD_HASH=${escaped}"
    ${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_BOOTSTRAP_PASSWORD="
}

store_password() {
    local password="$1"
    ${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_BOOTSTRAP_PASSWORD_HASH="
    ${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_BOOTSTRAP_PASSWORD=${password}"
}

print_password() {
    local password="$1" mode="$2" url
    url="$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_PUBLIC_URL)"
    echo
    echo "## Authentik akadmin account ready (${mode}):"
    echo "##   URL:      ${url}/if/admin/"
    echo "##   Username: akadmin"
    echo "##   Password: ${password}"
    echo "## Save this password now; it is not stored in the clear."
    echo "## (A new login link, without the password, is: make recovery-link user=akadmin)"
    echo
}

warn_plaintext_password() {
    cat <<EOF

################################################################
## WARNING: AUTHENTIK_BOOTSTRAP_PASSWORD is in ${ENV_FILE}
## and in the server container environment (docker inspect).
## Authentik reads it only on the first startup. After akadmin
## has logged in once, remove it:
##
##   make clear-bootstrap-password
##
## Do not leave the plaintext password in the env file.
################################################################

EOF
}

ensure_password() {
    local existing_hash existing_password password log hash
    existing_hash="$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_BOOTSTRAP_PASSWORD_HASH || true)"
    existing_password="$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_BOOTSTRAP_PASSWORD || true)"
    if [[ -n "${existing_hash}" || -n "${existing_password}" ]]; then
        echo "# akadmin password already recorded; not generating a new one."
        return 0
    fi
    password="$(gen_password 40)"
    # ak hash_password in 2026.8.7 waits for PostgreSQL (lifecycle +
    # authentik.lib.config) before it hashes. Start only the database,
    # hash, then let `make install` start server and worker with the hash
    # already in the env file. The hash is read only on first startup.
    make --no-print-directory start service=postgres
    local i status
    for i in $(seq 1 40); do
        status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "${PROJECT_NAME}-postgres-1" 2>/dev/null || true)"
        [[ "${status}" == "healthy" ]] && break
        sleep 2
    done
    if [[ "${status}" != "healthy" ]]; then
        echo "# Postgres did not become healthy; storing the akadmin password instead of a hash." >&2
        store_password "${password}"
        print_password "${password}" "plaintext fallback"
        warn_plaintext_password
        return 0
    fi
    log="$(mktemp)"
    set +e
    printf '%s\n' "${password}" | compose run --no-deps --rm -T server hash_password >"${log}" 2>&1
    status=$?
    set -e
    hash="$(grep -E '^(pbkdf2_sha256|argon2|bcrypt_sha256|scrypt)\$' "${log}" | tail -n 1 || true)"
    if [[ "${status}" -eq 0 && -n "${hash}" ]]; then
        store_hash "${hash}"
        if hash_round_trip "${hash}"; then
            rm -f "${log}"
            echo "# Stored akadmin password as AUTHENTIK_BOOTSTRAP_PASSWORD_HASH."
            print_password "${password}" "hash"
            return 0
        fi
        echo "# The hashed password did not survive Compose env interpolation; storing the password instead." >&2
    else
        echo "# hash_password failed (exit ${status}); storing the akadmin password instead." >&2
        tail -n 20 "${log}" >&2 || true
    fi
    rm -f "${log}"
    store_password "${password}"
    print_password "${password}" "plaintext fallback"
    warn_plaintext_password
}

clear_bootstrap_password() {
    local current
    current="$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_BOOTSTRAP_PASSWORD || true)"
    if [[ -z "${current}" ]]; then
        echo "# AUTHENTIK_BOOTSTRAP_PASSWORD is already empty."
        return 0
    fi
    ${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_BOOTSTRAP_PASSWORD="
    echo "# Cleared AUTHENTIK_BOOTSTRAP_PASSWORD from ${ENV_FILE}."
    echo "# Recreating server and worker so docker inspect drops it."
    compose up -d --no-deps --force-recreate server worker
}

apply_blueprints() {
    local i
    for i in $(seq 1 24); do
        if compose exec -T worker ak apply_blueprint \
            /blueprints/custom/d-rymcg-tech.yaml \
            /blueprints/custom/optional/require-mfa.yaml
        then
            if signing_key_present; then
                echo "# Blueprints applied."
                ensure_invalidation_flows
                return 0
            fi
            echo "# Blueprints applied before the self-signed certificate existed; retrying." >&2
        else
            echo "# Blueprint apply failed (try ${i}); retrying." >&2
        fi
        sleep 5
    done
    fault "Authentik blueprints did not apply."
}

signing_key_present() {
    local body
    body="$(api_get "/api/v3/providers/oauth2/?search=oauth2-proxy" || true)"
    [[ -n "${body}" ]] || return 1
    printf '%s' "${body}" | jq -e '
        [.results[]? | select(.name == "oauth2-proxy") | .signing_key] | .[0] != null
    ' >/dev/null
}

api_token() {
    local token
    token="$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_BOOTSTRAP_TOKEN || true)"
    [[ -n "${token}" ]] || fault "AUTHENTIK_BOOTSTRAP_TOKEN is empty. Authentik must be up; then run: make rotate-token"
    printf '%s' "${token}"
}

api_get() {
    local path="$1" token
    token="$(api_token)"
    # Pass the key from the env file, not the copy baked into the
    # container at start, so api.sh works as soon as rotate-token
    # writes the new key.
    compose exec -T -e "AUTHENTIK_BOOTSTRAP_TOKEN=${token}" server python -c '
import os, sys, urllib.request
path = sys.argv[1]
token = os.environ.get("AUTHENTIK_BOOTSTRAP_TOKEN", "")
req = urllib.request.Request(
    "http://127.0.0.1:9000" + path,
    headers={"Authorization": "Bearer " + token, "Accept": "application/json"},
)
print(urllib.request.urlopen(req, timeout=30).read().decode())
' "${path}"
}

ensure_invalidation_flows() {
    # Point oauth2-proxy and forgejo at default-invalidation-flow (the flow
    # with the User Logout stage). Idempotent. Blueprint apply sets the same
    # value; this PATCH also fixes an already-running stack whose image still
    # has the older blueprint (default-provider-invalidation-flow, which does
    # not end the Authentik session).
    local token
    token="$(api_token)"
    compose exec -T -e "AUTHENTIK_BOOTSTRAP_TOKEN=${token}" server python -c '
import json, os, urllib.request
base = "http://127.0.0.1:9000"
token = os.environ["AUTHENTIK_BOOTSTRAP_TOKEN"]

def call(method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(
        base + path,
        data=data,
        method=method,
        headers={
            "Authorization": "Bearer " + token,
            "Accept": "application/json",
            "Content-Type": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        raw = resp.read()
        return json.loads(raw) if raw else None

def rows(payload):
    if isinstance(payload, dict) and "results" in payload:
        return payload["results"]
    if isinstance(payload, list):
        return payload
    return []

flows = rows(call("GET", "/api/v3/flows/instances/?slug=default-invalidation-flow&page_size=20"))
flow = next((item for item in flows if item.get("slug") == "default-invalidation-flow"), None)
if flow is None:
    raise SystemExit("default-invalidation-flow was not found")
flow_pk = flow["pk"]
providers = rows(call("GET", "/api/v3/providers/oauth2/?page_size=50"))
for name in ("oauth2-proxy", "forgejo"):
    matches = [item for item in providers if item.get("name") == name]
    if not matches:
        print(name + ": provider not created yet; skip")
        continue
    provider = matches[0]
    current = provider.get("invalidation_flow")
    current_pk = current.get("pk") if isinstance(current, dict) else current
    if current_pk == flow_pk:
        print(name + ": invalidation flow is already default-invalidation-flow")
        continue
    call("PATCH", "/api/v3/providers/oauth2/" + str(provider["pk"]) + "/", {"invalidation_flow": flow_pk})
    print(name + ": invalidation flow set to default-invalidation-flow")
'
}

ensure_oidc_client() {
    # Create or update a confidential OAuth2/OIDC provider and application.
    # Inputs come from the environment so the client secret is not on argv:
    #   AUTHENTIK_OIDC_NAME, AUTHENTIK_OIDC_SLUG, AUTHENTIK_OIDC_REDIRECT_URI,
    #   AUTHENTIK_OIDC_CLIENT_ID, AUTHENTIK_OIDC_CLIENT_SECRET,
    #   AUTHENTIK_OIDC_LAUNCH_URL (optional).
    # Prints a status line and the client id. Never prints the secret.
    local token name slug redirect client_id secret launch
    name="${AUTHENTIK_OIDC_NAME:-}"
    slug="${AUTHENTIK_OIDC_SLUG:-}"
    redirect="${AUTHENTIK_OIDC_REDIRECT_URI:-}"
    client_id="${AUTHENTIK_OIDC_CLIENT_ID:-}"
    secret="${AUTHENTIK_OIDC_CLIENT_SECRET:-}"
    launch="${AUTHENTIK_OIDC_LAUNCH_URL:-}"
    [[ -n "${name}" ]] || fault "AUTHENTIK_OIDC_NAME is empty."
    [[ "${slug}" =~ ^[-a-zA-Z0-9_]+$ ]] || fault "AUTHENTIK_OIDC_SLUG must be a short slug (letters, digits, hyphen, underscore)."
    [[ "${redirect}" == https://* ]] || fault "AUTHENTIK_OIDC_REDIRECT_URI must be an https URL."
    [[ -n "${client_id}" ]] || fault "AUTHENTIK_OIDC_CLIENT_ID is empty."
    [[ -n "${secret}" ]] || fault "AUTHENTIK_OIDC_CLIENT_SECRET is empty."
    token="$(api_token)"
    # Forward secrets from this process environment. `compose exec -e VAR`
    # (no =value) keeps them off the docker argv.
    AUTHENTIK_BOOTSTRAP_TOKEN="${token}" \
    AUTHENTIK_OIDC_NAME="${name}" \
    AUTHENTIK_OIDC_SLUG="${slug}" \
    AUTHENTIK_OIDC_REDIRECT_URI="${redirect}" \
    AUTHENTIK_OIDC_CLIENT_ID="${client_id}" \
    AUTHENTIK_OIDC_CLIENT_SECRET="${secret}" \
    AUTHENTIK_OIDC_LAUNCH_URL="${launch}" \
    compose exec -T \
        -e AUTHENTIK_BOOTSTRAP_TOKEN \
        -e AUTHENTIK_OIDC_NAME \
        -e AUTHENTIK_OIDC_SLUG \
        -e AUTHENTIK_OIDC_REDIRECT_URI \
        -e AUTHENTIK_OIDC_CLIENT_ID \
        -e AUTHENTIK_OIDC_CLIENT_SECRET \
        -e AUTHENTIK_OIDC_LAUNCH_URL \
        server python -c '
import json, os, urllib.error, urllib.parse, urllib.request

base = "http://127.0.0.1:9000"
token = os.environ["AUTHENTIK_BOOTSTRAP_TOKEN"]
name = os.environ["AUTHENTIK_OIDC_NAME"]
slug = os.environ["AUTHENTIK_OIDC_SLUG"]
redirect = os.environ["AUTHENTIK_OIDC_REDIRECT_URI"]
client_id = os.environ["AUTHENTIK_OIDC_CLIENT_ID"]
client_secret = os.environ["AUTHENTIK_OIDC_CLIENT_SECRET"]
launch = os.environ.get("AUTHENTIK_OIDC_LAUNCH_URL", "")

def call(method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(
        base + path,
        data=data,
        method=method,
        headers={
            "Authorization": "Bearer " + token,
            "Accept": "application/json",
            "Content-Type": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
            return json.loads(raw) if raw else None
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode()
        raise SystemExit("%s %s failed: HTTP %s %s" % (method, path, exc.code, detail))

def rows(payload):
    if isinstance(payload, dict) and "results" in payload:
        return payload["results"]
    if isinstance(payload, list):
        return payload
    return []

def pk_of(value):
    if isinstance(value, dict):
        return value.get("pk")
    return value

def find_named(path, key, want):
    query = urllib.parse.urlencode({key: want, "page_size": 100})
    matches = [item for item in rows(call("GET", path + "?" + query)) if item.get(key) == want]
    if len(matches) > 1:
        raise SystemExit("multiple %s objects named %s" % (path, want))
    return matches[0] if matches else None

auth_flow = find_named("/api/v3/flows/instances/", "slug", "default-provider-authorization-implicit-consent")
if auth_flow is None:
    raise SystemExit("default-provider-authorization-implicit-consent was not found")
inval_flow = find_named("/api/v3/flows/instances/", "slug", "default-invalidation-flow")
if inval_flow is None:
    raise SystemExit("default-invalidation-flow was not found")
signing = find_named("/api/v3/crypto/certificatekeypairs/", "name", "authentik Self-signed Certificate")
if signing is None:
    raise SystemExit("authentik Self-signed Certificate was not found")

scopes = rows(call("GET", "/api/v3/propertymappings/provider/scope/?page_size=100"))
def mapping_pk(predicate, label):
    found = [item["pk"] for item in scopes if predicate(item)]
    if not found:
        raise SystemExit(label + " scope mapping was not found")
    return found[0]

openid_pk = mapping_pk(lambda item: item.get("managed") == "goauthentik.io/providers/oauth2/scope-openid", "openid")
profile_pk = mapping_pk(lambda item: item.get("managed") == "goauthentik.io/providers/oauth2/scope-profile", "profile")
email_custom = [item["pk"] for item in scopes if item.get("name") == "d-rymcg-tech email"]
if email_custom:
    email_pk = email_custom[0]
else:
    email_pk = mapping_pk(lambda item: item.get("managed") == "goauthentik.io/providers/oauth2/scope-email", "email")

provider_body = {
    "name": name,
    "authorization_flow": auth_flow["pk"],
    "invalidation_flow": inval_flow["pk"],
    "client_type": "confidential",
    "client_id": client_id,
    "client_secret": client_secret,
    "grant_types": ["authorization_code", "refresh_token"],
    "redirect_uris": [{
        "matching_mode": "strict",
        "url": redirect,
        "redirect_uri_type": "authorization",
    }],
    "signing_key": signing["pk"],
    "include_claims_in_id_token": True,
    "issuer_mode": "per_provider",
    "sub_mode": "hashed_user_id",
    "property_mappings": [openid_pk, profile_pk, email_pk],
}

provider = find_named("/api/v3/providers/oauth2/", "name", name)
created_provider = False
if provider is None:
    provider = call("POST", "/api/v3/providers/oauth2/", provider_body)
    created_provider = True
else:
    existing_id = provider.get("client_id") or ""
    if existing_id and existing_id != client_id:
        raise SystemExit(
            "Authentik provider %s already uses a different client id. "
            "Keep TUWUNEL_OIDC_CLIENT_ID unchanged after users have signed in."
            % name
        )
    provider = call("PATCH", "/api/v3/providers/oauth2/%s/" % provider["pk"], provider_body)

if not provider.get("signing_key"):
    raise SystemExit("provider %s has no signing key" % name)

app_body = {
    "name": name,
    "slug": slug,
    "provider": provider["pk"],
    "meta_launch_url": launch,
    "policy_engine_mode": "any",
}
application = find_named("/api/v3/core/applications/", "slug", slug)
created_app = False
if application is None:
    application = call("POST", "/api/v3/core/applications/", app_body)
    created_app = True
else:
    bound = pk_of(application.get("provider"))
    if bound not in (None, provider["pk"]):
        raise SystemExit("Authentik application %s is bound to a different provider" % slug)
    application = call("PATCH", "/api/v3/core/applications/%s/" % slug, app_body)

action = "created" if created_provider or created_app else "updated"
print("%s OIDC provider and application %s (client id %s)" % (action, slug, client_id))
'
}

rotate_token() {
    local current new status
    current="$(api_token)"
    new="$(gen_password 40)"
    # Replaces the key of the first-start token (identifier
    # authentik-bootstrap-token). The old key stops working. Blueprint
    # apply uses `ak apply_blueprint` and does not need this token.
    set +e
    compose exec -T \
        -e "AUTHENTIK_BOOTSTRAP_TOKEN=${current}" \
        -e "AUTHENTIK_NEW_TOKEN=${new}" \
        server python -c '
import json, os, urllib.error, urllib.request
req = urllib.request.Request(
    "http://127.0.0.1:9000/api/v3/core/tokens/authentik-bootstrap-token/set_key/",
    data=json.dumps({"key": os.environ["AUTHENTIK_NEW_TOKEN"]}).encode(),
    method="POST",
    headers={
        "Authorization": "Bearer " + os.environ["AUTHENTIK_BOOTSTRAP_TOKEN"],
        "Content-Type": "application/json",
        "Accept": "application/json",
    },
)
try:
    resp = urllib.request.urlopen(req, timeout=30)
except urllib.error.HTTPError as exc:
    raise SystemExit("set_key failed: HTTP %s %s" % (exc.code, exc.read().decode()))
if resp.status not in (200, 204):
    raise SystemExit("set_key failed: HTTP %s" % resp.status)
'
    status=$?
    set -e
    [[ "${status}" -eq 0 ]] || fault "Could not rotate the Authentik API token."
    ${BIN}/dotenv -f "${ENV_FILE}" set "AUTHENTIK_BOOTSTRAP_TOKEN=${new}"
    echo "# Rotated authentik-bootstrap-token. The previous key no longer works."
    echo "# The new key is AUTHENTIK_BOOTSTRAP_TOKEN in ${ENV_FILE}. It is not printed."
    echo "# Recreating server and worker so docker inspect drops the old key."
    compose up -d --no-deps --force-recreate server worker
    echo "# api.sh reads the key from the env file. make apply does not use it."
}

recovery_link() {
    local user="$1" minutes="${2:-1440}" output url public
    [[ "${user}" =~ ^[A-Za-z0-9_.@+-]+$ ]] || fault "Refusing unusual username: ${user}"
    [[ "${minutes}" =~ ^[0-9]+$ ]] || fault "minutes must be an integer (authentik 2025.10+ counts minutes, not years)."
    output="$(compose exec -T worker ak create_recovery_key "${minutes}" "${user}")"
    printf '%s\n' "${output}"
    public="$(${BIN}/dotenv -f "${ENV_FILE}" get AUTHENTIK_PUBLIC_URL)"
    url="$(printf '%s\n' "${output}" | grep -E '/recovery/' | tail -n 1 || true)"
    if [[ -n "${url}" && "${url}" == /* && -n "${public}" ]]; then
        echo
        echo "## Recovery link: ${public}${url}"
    fi
}

case "${1:-}" in
    one-instance) one_instance ;;
    sync) sync_env ;;
    ensure-secrets) ensure_secrets ;;
    ensure-password) ensure_password ;;
    clear-bootstrap-password) clear_bootstrap_password ;;
    warn-plaintext) warn_plaintext_password ;;
    apply) apply_blueprints ;;
    ensure-invalidation-flow) ensure_invalidation_flows ;;
    ensure-oidc-client) ensure_oidc_client ;;
    recovery-link)
        [[ -n "${2:-}" ]] || fault "Usage: bootstrap.sh recovery-link USER [MINUTES]"
        recovery_link "$2" "${3:-1440}"
        ;;
    api)
        [[ -n "${2:-}" ]] || fault "Usage: bootstrap.sh api /api/v3/..."
        api_get "$2"
        ;;
    rotate-token) rotate_token ;;
    compose)
        shift
        compose "$@"
        ;;
    *)
        fault "Usage: bootstrap.sh one-instance|sync|ensure-secrets|ensure-password|clear-bootstrap-password|warn-plaintext|rotate-token|apply|ensure-invalidation-flow|ensure-oidc-client|recovery-link|api|compose"
        ;;
esac
