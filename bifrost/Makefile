ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
	@${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_TRAEFIK_HOST "Enter the Bifrost inference domain name" bifrost${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure ${ENV_FILE} BIFROST_INSTANCE=$${instance:-default}
	@echo
	@${BIN}/confirm $$([[ "$$(${BIN}/dotenv -f ${ENV_FILE} get BIFROST_ADMIN_ENABLED)" == "true" ]] && echo yes || echo no) "Publish the Bifrost admin UI on its own hostname" "?" && ( \
		${BIN}/reconfigure ${ENV_FILE} BIFROST_ADMIN_ENABLED=true; \
		${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_ADMIN_TRAEFIK_HOST "Enter the Bifrost admin domain name" bifrost-admin${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}; \
		${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_ADMIN_IP_SOURCERANGE "Enter the CIDR allowlist for the admin host only (0.0.0.0/0 allows any source; narrow this)" 0.0.0.0/0; \
		${BIN}/reconfigure_auth ${ENV_FILE} BIFROST "Admin host authentication. Choose OAuth2 or mTLS, or leave the admin host limited to the IP allowlist." oauth,mtls \
	) || ${BIN}/reconfigure ${ENV_FILE} BIFROST_ADMIN_ENABLED=false
	@echo
	@host_default=$$(DOCKER_CONTEXT='${DOCKER_CONTEXT}' python3 -c 'import os,sys; sys.path.insert(0,"scripts"); import backend_config as b; print(b.default_provider_host(os.environ.get("DOCKER_CONTEXT","")))'); \
	${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_PROVIDER_HOST "Enter the host label for model names (default is this Docker context; clients send <label>-llama/<model>)" "$$host_default"
	@echo
	@echo "Bifrost v2.9.0 rejects log retention below 1 day. Omitting the field counts as 0."
	@${BIN}/reconfigure_ask_validate_regex ${ENV_FILE} BIFROST_LOG_RETENTION_DAYS "Enter how many days to keep request logs (at least 1)" 7 '^[1-9][0-9]*$$'
	@echo
	@status_file=$$(mktemp); \
	DOCKER_CONTEXT="${DOCKER_CONTEXT}" ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DRT_ENV_DIR="${DRT_ENV_DIR}" STATUS_FILE="$$status_file" \
		python3 scripts/discover_backends.py configure || true; \
	llama=$$(sed -n 's/^llama=//p' "$$status_file"); \
	vllm=$$(sed -n 's/^vllm=//p' "$$status_file"); \
	rm -f "$$status_file"; \
	if [[ "$$llama" != configured ]]; then \
		echo "Enter a llama.cpp origin, or leave it blank to skip it."; \
		echo "Use the origin only, for example http://llama:8080 (a trailing /v1 is removed)."; \
		ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_LLAMA_URL "Enter the llama.cpp origin, or leave blank"; \
		ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_LLAMA_API_TOKEN "Enter the llama.cpp API token, or leave blank if llama.cpp has none"; \
	fi; \
	if [[ "$$vllm" != configured ]]; then \
		echo; \
		echo "Enter a vLLM origin, or leave it blank to skip it."; \
		ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_VLLM_URL "Enter the vLLM origin (for example http://vllm:8000), or leave blank"; \
		ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_VLLM_MODEL "Enter the vLLM served model name (required when the URL is set)"; \
		ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_VLLM_API_TOKEN "Enter the vLLM API token, or leave blank if vLLM has none"; \
	fi
	@echo
	@if [[ -t 0 ]]; then \
		while ${BIN}/confirm no "Add a remote backend (a llama.cpp or vLLM server on another host)?" "?"; do \
			NAME= URL= TOKEN= APP= PRIVATE= MODEL= $(MAKE) --no-print-directory backend-add; \
		done; \
	fi
	@echo
	@echo "Join the same Docker network as llama.cpp and vLLM so Bifrost can reach their aliases."
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_BACKEND_NETWORK "Enter the external Docker network name (for example llm-backends), or leave blank"
	@${BIN}/reconfigure_ask ${ENV_FILE} BIFROST_BACKEND_ALIAS "Enter this container's DNS alias on that network" bifrost
	@echo
	@$(MAKE) --no-print-directory ensure-secrets
	@echo "Admin username, password, and setup token are in ${ENV_FILE}. The password and setup token were not printed."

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

.PHONY: key-create # Create a virtual key: NAME=bob TTL=7d TOKENS=1000000 [MODELS=a,b]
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

.PHONY: key-list # List virtual keys without their secret values
key-list:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}"; \
	python3 scripts/bifrost_admin.py key-list

.PHONY: key-info # Show one virtual key: NAME=bob (name or id)
key-info:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}" NAME="$(NAME)"; \
	python3 scripts/bifrost_admin.py key-info

.PHONY: key-extend # Add TTL to a key's expiry: NAME=bob TTL=7d
key-extend:
	@export ENV_FILE="${ENV_FILE}" PROJECT_NAME="${PROJECT_NAME}" DOCKER_COMPOSE_FILE_ARGS="${DOCKER_COMPOSE_FILE_ARGS}" NAME="$(NAME)" TTL="$(TTL)"; \
	python3 scripts/bifrost_admin.py key-extend

.PHONY: key-topup # Add TOKENS to a key's lifetime cap: NAME=bob TOKENS=100000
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
