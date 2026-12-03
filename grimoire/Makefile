ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
#### This interactive configuration wizard creates the .env_{DOCKER_CONTEXT}_{INSTANCE} config file using .env-dist as the template:
#### reconfigure_ask asks the user a question to set the variable into the .env file, and with a provided default value.
#### reconfigure sets the value of a variable in the .env file without asking.
#### reconfigure_htpasswd will configure the HTTP Basic Authentication setting the var name and with a provided default value.
	@${BIN}/reconfigure_ask ${ENV_FILE} GRIMOIRE_TRAEFIK_HOST "Enter the grimoire domain name" grimoire${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure ${ENV_FILE} GRIMOIRE_INSTANCE=$${instance:-default}
	#### --require omits "No". Grimoire has no built-in login, so sentry auth
	#### (HTTP Basic Auth, OAuth2, or mTLS) is the only access control.
	@${BIN}/reconfigure_auth ${ENV_FILE} GRIMOIRE "Grimoire has no built-in login: anyone who can reach the URL has full read/write access to every bookmark. Choose a sentry auth method (HTTP Basic Auth, OAuth2, or mTLS)" --require
	#### Older env files predate GRIMOIRE_MCP_BYPASS_AUTH. Add the safe
	#### default so `reconfigure` can see the key. `confirm` returns yes
	#### when stdin is not a terminal, which would turn the bypass on
	#### from a script, so only ask a person at a terminal.
	@if ! grep -q '^GRIMOIRE_MCP_BYPASS_AUTH=' ${ENV_FILE}; then ${BIN}/dotenv -f ${ENV_FILE} puts 'GRIMOIRE_MCP_BYPASS_AUTH=false'; fi
	@if [[ -t 0 ]]; then ${BIN}/confirm $$([[ "$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_MCP_BYPASS_AUTH)" == "true" ]] && echo "yes" || echo "no") "Allow headless clients to call /mcp with a Grimoire Bearer token, skipping sentry auth on that path only" "?" && ${BIN}/reconfigure ${ENV_FILE} GRIMOIRE_MCP_BYPASS_AUTH=true || ${BIN}/reconfigure ${ENV_FILE} GRIMOIRE_MCP_BYPASS_AUTH=false; fi
	#### GRIMOIRE_CORS_ORIGINS = traefik host + PUBLIC_HTTPS_PORT (omit the
	#### port when it is 443). Grimoire rejects writes whose Origin is not
	#### listed here, so this has to match the browser-facing URL exactly:
	@PUBLIC_HTTPS_PORT="$$(${BIN}/dotenv -f ${ROOT_DIR}/${ROOT_ENV} get PUBLIC_HTTPS_PORT)"; if [[ -n "$${PUBLIC_HTTPS_PORT}" && "$${PUBLIC_HTTPS_PORT}" != "443" ]]; then ${BIN}/reconfigure ${ENV_FILE} "GRIMOIRE_CORS_ORIGINS=https://$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_TRAEFIK_HOST):$${PUBLIC_HTTPS_PORT}"; else ${BIN}/reconfigure ${ENV_FILE} "GRIMOIRE_CORS_ORIGINS=https://$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_TRAEFIK_HOST)"; fi
	@echo ""
	@echo "Grimoire has no built-in login. The sentry auth method above is the"
	@echo "only access control, and everyone it admits can read and change the"
	@echo "whole library."
	@echo ""

.PHONY: override-hook
override-hook:
#### This sets the override template variables for docker-compose.instance.yaml:
#### The template dynamically renders to docker-compose.override_{DOCKER_CONTEXT}_{INSTANCE}.yaml
#### These settings are used to automatically generate the service container labels, and traefik config, inside the template.
#### The variable arguments have three forms: `=` `=:` `=@`
####   name=VARIABLE_NAME    # sets the template 'name' field to the value of VARIABLE_NAME found in the .env file
####                         # (this hardcodes the value into docker-compose.override.yaml)
####   name=:VARIABLE_NAME   # sets the template 'name' field to the literal string 'VARIABLE_NAME'
####                         # (this hardcodes the string into docker-compose.override.yaml)
####   name=@VARIABLE_NAME   # sets the template 'name' field to the literal string '${VARIABLE_NAME}'
####                         # (used for regular docker-compose expansion of env vars by name.)
	@if ! grep -q '^GRIMOIRE_MCP_BYPASS_AUTH=' ${ENV_FILE}; then ${BIN}/dotenv -f ${ENV_FILE} puts 'GRIMOIRE_MCP_BYPASS_AUTH=false'; fi
	@${BIN}/docker_compose_override ${ENV_FILE} project=:grimoire instance=@GRIMOIRE_INSTANCE traefik_host=@GRIMOIRE_TRAEFIK_HOST http_auth=GRIMOIRE_HTTP_AUTH http_auth_var=@GRIMOIRE_HTTP_AUTH ip_sourcerange=@GRIMOIRE_IP_SOURCERANGE oauth2=GRIMOIRE_OAUTH2 authorized_group=GRIMOIRE_OAUTH2_AUTHORIZED_GROUP enable_mtls_auth=GRIMOIRE_MTLS_AUTH mtls_authorized_certs=GRIMOIRE_MTLS_AUTHORIZED_CERTS mcp_bypass_auth=GRIMOIRE_MCP_BYPASS_AUTH homepage_labels_enable=GRIMOIRE_HOMEPAGE_LABELS_ENABLE homepage_group_grimoire=GRIMOIRE_HOMEPAGE_GROUP_GRIMOIRE homepage_name_grimoire=GRIMOIRE_HOMEPAGE_NAME_GRIMOIRE homepage_icon_grimoire=GRIMOIRE_HOMEPAGE_ICON_GRIMOIRE homepage_description_grimoire=GRIMOIRE_HOMEPAGE_DESCRIPTION_GRIMOIRE homepage_show_stats_grimoire=GRIMOIRE_HOMEPAGE_SHOW_STATS_GRIMOIRE traefik_entrypoint=GRIMOIRE_TRAEFIK_ENTRYPOINT

.PHONY: shell # Enter container shell
shell:
	@make --no-print-directory docker-compose-shell SERVICE=grimoire

.PHONY: install-hook
install-hook:
	@echo
	@echo "Next steps:"
	@echo "  1. Open https://$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_TRAEFIK_HOST) in your browser."
	@echo "  2. Save a bookmark; the UI's writes go to the daemon API on the same origin"
	@echo "     (GRIMOIRE_CORS_ORIGINS must match that URL, or saving fails)."
	@echo "  3. Optional: configure an OpenAI-compatible AI provider and embeddings"
	@echo "     in Settings -> AI for summaries, tags and semantic search."
	@echo "  4. Back up the 'grimoire-data' volume: the SQLite database, settings"
	@echo "     and in-app backup snapshots all live in /data."
	@MCP_BYPASS=$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_MCP_BYPASS_AUTH 2>/dev/null || true); \
	OAUTH2=$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_OAUTH2 2>/dev/null || true); \
	HOST=$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_TRAEFIK_HOST); \
	if [[ "$${MCP_BYPASS}" == "true" ]]; then \
		echo "  5. Headless MCP is on: clients call https://$${HOST}/mcp with"; \
		echo "     Authorization: Bearer <integration token>. That path skips sentry auth."; \
	elif [[ "$${OAUTH2}" == "true" ]]; then \
		echo "  5. Headless MCP clients are redirected by oauth2-proxy. Set"; \
		echo "     GRIMOIRE_MCP_BYPASS_AUTH=true and reinstall to let /mcp through"; \
		echo "     with a Grimoire Bearer integration token. See the README."; \
	fi
	@echo

.PHONY: install-hook-pre
install-hook-pre:
	#### Grimoire has no built-in login. Refuse to deploy while HTTP basic
	#### auth, OAuth2, and mTLS are all unset, unless GRIMOIRE_ALLOW_NO_AUTH
	#### is true in the env file or passed as a make/environment variable.
	@ALLOW_NO_AUTH="$(GRIMOIRE_ALLOW_NO_AUTH)"; \
	if [[ -z "$${ALLOW_NO_AUTH}" ]]; then \
		ALLOW_NO_AUTH=$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_ALLOW_NO_AUTH 2>/dev/null || true); \
	fi; \
	if [[ "$${ALLOW_NO_AUTH}" != "true" ]]; then \
		HTTP_AUTH=$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_HTTP_AUTH 2>/dev/null || true); \
		OAUTH2=$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_OAUTH2 2>/dev/null || true); \
		MTLS_AUTH=$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_MTLS_AUTH 2>/dev/null || true); \
		if [[ -z "$${HTTP_AUTH}" && "$${OAUTH2}" != "true" && "$${MTLS_AUTH}" != "true" ]]; then \
			echo "Error: Grimoire has no built-in login. Choose sentry auth before installing:" >&2; \
			echo "  GRIMOIRE_HTTP_AUTH (HTTP Basic Auth), GRIMOIRE_OAUTH2=true, or GRIMOIRE_MTLS_AUTH=true." >&2; \
			echo "Run 'make config' to choose one. To deploy it open on purpose, set GRIMOIRE_ALLOW_NO_AUTH=true." >&2; \
			exit 1; \
		fi; \
	fi; \
	MCP_BYPASS=$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_MCP_BYPASS_AUTH 2>/dev/null || true); \
	IP_RANGE=$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_IP_SOURCERANGE 2>/dev/null || true); \
	if [[ "$${MCP_BYPASS}" == "true" && ( "$${IP_RANGE}" == *"0.0.0.0/0"* || "$${IP_RANGE}" == *"::/0"* ) ]]; then \
		echo "Warning: GRIMOIRE_MCP_BYPASS_AUTH=true and GRIMOIRE_IP_SOURCERANGE allows every IPv4 or IPv6 address (0.0.0.0/0 or ::/0)." >&2; \
		echo "  /mcp skips sentry auth. A Grimoire Bearer integration token is the only check on that path." >&2; \
		echo "  Set GRIMOIRE_IP_SOURCERANGE to your LAN or VPN if this host is reachable from the internet." >&2; \
	fi
