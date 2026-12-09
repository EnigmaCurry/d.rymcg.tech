ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
	@${BIN}/reconfigure_ask ${ENV_FILE} POOL_TRAEFIK_HOST "Enter the pool health hostname" pool${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure_ask ${ENV_FILE} POOL_BRIDGE_URL "Enter the bridge worker WebSocket URL" wss://bridge.${ROOT_DOMAIN}/worker
	@${BIN}/reconfigure_ask ${ENV_FILE} POOL_MODEL_BASE_URL "Enter the OpenAI-compatible base URL" https://api.example.com/v1
	@${BIN}/reconfigure_ask ${ENV_FILE} POOL_MODEL "Enter the model name" example-model
	@${BIN}/reconfigure ${ENV_FILE} POOL_INSTANCE=$${instance:-default}
	@${BIN}/reconfigure_auth ${ENV_FILE} POOL
	@echo ""
	@echo "Set POOL_WORKER_SECRET here and MCP_BRIDGE_WORKER_AUTH_HASH on the bridge to its SHA-256."
	@echo "Profiles live in POOL_PROFILES_JSON. The page cannot set the system prompt."

.PHONY: override-hook
override-hook:
	@${BIN}/docker_compose_override ${ENV_FILE} project=:mcp-agent-pool instance=@POOL_INSTANCE traefik_host=@POOL_TRAEFIK_HOST http_auth=POOL_HTTP_AUTH http_auth_var=@POOL_HTTP_AUTH ip_sourcerange=@POOL_IP_SOURCERANGE oauth2=POOL_OAUTH2 authorized_group=POOL_OAUTH2_AUTHORIZED_GROUP enable_mtls_auth=POOL_MTLS_AUTH mtls_authorized_certs=POOL_MTLS_AUTHORIZED_CERTS traefik_entrypoint=POOL_TRAEFIK_ENTRYPOINT

.PHONY: build-image # Build the local image (no registry push)
build-image:
	docker compose build mcp-agent-pool

.PHONY: shell
shell:
	@make --no-print-directory docker-compose-shell SERVICE=mcp-agent-pool

.PHONY: install-hook
install-hook:
	@echo

.PHONY: install-hook-pre
install-hook-pre:
	@echo
