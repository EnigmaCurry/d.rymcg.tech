ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
	@BIN="${BIN}" ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DOCKER_CONTEXT="${DOCKER_CONTEXT}" ROOT_DOMAIN="${ROOT_DOMAIN}" INSTANCE_URL_SUFFIX="${INSTANCE_URL_SUFFIX}" DRT_ENV_DIR="${DRT_ENV_DIR}" instance="$${instance:-}" MAKE="$(MAKE)" \
		bash scripts/config_hook.sh

.PHONY: override-hook
override-hook:
	@${BIN}/docker_compose_override ${ENV_FILE} project=:bifrost instance=@BIFROST_INSTANCE traefik_host=@BIFROST_TRAEFIK_HOST ip_sourcerange=@BIFROST_IP_SOURCERANGE admin_ip_sourcerange=@BIFROST_ADMIN_IP_SOURCERANGE oauth2=BIFROST_OAUTH2 authorized_group=BIFROST_OAUTH2_AUTHORIZED_GROUP enable_mtls_auth=BIFROST_MTLS_AUTH mtls_authorized_certs=BIFROST_MTLS_AUTHORIZED_CERTS traefik_entrypoint=BIFROST_TRAEFIK_ENTRYPOINT admin_enabled=BIFROST_ADMIN_ENABLED admin_host=@BIFROST_ADMIN_TRAEFIK_HOST backend_network=BIFROST_BACKEND_NETWORK backend_alias=BIFROST_BACKEND_ALIAS

.PHONY: ensure-secrets # Generate the admin password and setup token when they are blank
ensure-secrets:
	@ENV_FILE="${ENV_FILE}" python3 scripts/bifrost_admin.py ensure-secrets

.PHONY: ensure-network # Create BIFROST_BACKEND_NETWORK when it is set and missing
ensure-network:
	@name="$$(${BIN}/dotenv -f ${ENV_FILE} get BIFROST_BACKEND_NETWORK 2>/dev/null || true)"; \
	if [[ -n "$$name" ]]; then \
		docker network inspect "$$name" >/dev/null 2>&1 || docker network create "$$name" >/dev/null; \
		echo "Docker network $$name is present"; \
	fi

.PHONY: provision # Create the admin account and upsert the llama.cpp and vLLM providers
provision:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}"; \
	python3 scripts/bifrost_admin.py provision

.PHONY: keys # Menu to create, list, or change virtual keys
.PHONY: key # Same as make keys
keys key:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}"; \
	python3 scripts/bifrost_admin.py keys

.PHONY: key-create # Create a virtual key: NAME=bob TTL=7d TOKENS=1000000 [MODELS=a,b] (TTL=forever, TOKENS=unlimited; TTL=never is an alias)
key-create:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}" NAME="$(NAME)" TTL="$(TTL)" TOKENS="$(TOKENS)" MODELS="$(MODELS)"; \
	python3 scripts/bifrost_admin.py key-create

.PHONY: models # List routable model names (<provider>/<model>) for each backend
.PHONY: backend-add # Add a remote backend: URL=https://vllm.host.example.com TOKEN=... [NAME=host-vllm] [APP=vllm]
.PHONY: backend-list # List backends without their tokens
.PHONY: backend-remove # Remove a backend from the env file: NAME=host-vllm
models:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}"; \
	python3 scripts/bifrost_admin.py models

backend-add:
	@export ENV_FILE="${ENV_FILE}" NAME="$(NAME)" URL="$(URL)" TOKEN="$(TOKEN)" APP="$(APP)" PRIVATE="$(PRIVATE)" MODEL="$(MODEL)"; \
	python3 scripts/bifrost_admin.py backend-add

backend-list:
	@export ENV_FILE="${ENV_FILE}"; \
	python3 scripts/bifrost_admin.py backend-list

backend-remove:
	@export ENV_FILE="${ENV_FILE}" NAME="$(NAME)"; \
	python3 scripts/bifrost_admin.py backend-remove

# The shared env check runs before config-hook and deletes keys that are
# not in .env-dist. Fold per-backend keys into BIFROST_BACKENDS first.
check-dist-vars: fold-backend-keys

.PHONY: fold-backend-keys
fold-backend-keys:
	@if [[ -f "${ENV_FILE}" ]]; then \
		ENV_FILE="${ENV_FILE}" python3 scripts/bifrost_admin.py fold-backend-keys; \
	fi

.PHONY: key-list # List virtual keys without their secret values
key-list:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}"; \
	python3 scripts/bifrost_admin.py key-list

.PHONY: key-info # Show one virtual key: NAME=bob (name or id)
key-info:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}" NAME="$(NAME)"; \
	python3 scripts/bifrost_admin.py key-info

.PHONY: key-extend # Add TTL to a key's expiry: NAME=bob TTL=7d (TTL=forever clears expiry; TTL=never is an alias)
key-extend:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}" NAME="$(NAME)" TTL="$(TTL)"; \
	python3 scripts/bifrost_admin.py key-extend

.PHONY: key-topup # Add TOKENS to a key's lifetime cap: NAME=bob TOKENS=100000 (TOKENS=unlimited removes the cap)
key-topup:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}" NAME="$(NAME)" TOKENS="$(TOKENS)"; \
	python3 scripts/bifrost_admin.py key-topup

.PHONY: key-revoke # Delete a virtual key: NAME=bob (name or id)
key-revoke:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}" NAME="$(NAME)"; \
	python3 scripts/bifrost_admin.py key-revoke

.PHONY: shell
shell:
	@make --no-print-directory docker-compose-shell SERVICE=bifrost

.PHONY: install-hook
install-hook: provision

.PHONY: install-hook-pre
install-hook-pre: ensure-secrets ensure-network
