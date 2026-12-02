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
	@${BIN}/reconfigure_auth ${ENV_FILE} GRIMOIRE
	#### GRIMOIRE_CORS_ORIGINS = traefik host + PUBLIC_HTTPS_PORT (omit the
	#### port when it is 443). Grimoire rejects writes whose Origin is not
	#### listed here, so this has to match the browser-facing URL exactly:
	@PUBLIC_HTTPS_PORT="$$(${BIN}/dotenv -f ${ROOT_DIR}/${ROOT_ENV} get PUBLIC_HTTPS_PORT)"; if [[ -n "$${PUBLIC_HTTPS_PORT}" && "$${PUBLIC_HTTPS_PORT}" != "443" ]]; then ${BIN}/reconfigure ${ENV_FILE} "GRIMOIRE_CORS_ORIGINS=https://$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_TRAEFIK_HOST):$${PUBLIC_HTTPS_PORT}"; else ${BIN}/reconfigure ${ENV_FILE} "GRIMOIRE_CORS_ORIGINS=https://$$(${BIN}/dotenv -f ${ENV_FILE} get GRIMOIRE_TRAEFIK_HOST)"; fi
	@echo ""
	@echo "Grimoire has NO built-in login. Choose an authentication method above"
	@echo "unless you are the only person who can reach the URL."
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
	@${BIN}/docker_compose_override ${ENV_FILE} project=:grimoire instance=@GRIMOIRE_INSTANCE traefik_host=@GRIMOIRE_TRAEFIK_HOST http_auth=GRIMOIRE_HTTP_AUTH http_auth_var=@GRIMOIRE_HTTP_AUTH ip_sourcerange=@GRIMOIRE_IP_SOURCERANGE oauth2=GRIMOIRE_OAUTH2 authorized_group=GRIMOIRE_OAUTH2_AUTHORIZED_GROUP enable_mtls_auth=GRIMOIRE_MTLS_AUTH mtls_authorized_certs=GRIMOIRE_MTLS_AUTHORIZED_CERTS homepage_labels_enable=GRIMOIRE_HOMEPAGE_LABELS_ENABLE homepage_group_grimoire=GRIMOIRE_HOMEPAGE_GROUP_GRIMOIRE homepage_name_grimoire=GRIMOIRE_HOMEPAGE_NAME_GRIMOIRE homepage_icon_grimoire=GRIMOIRE_HOMEPAGE_ICON_GRIMOIRE homepage_description_grimoire=GRIMOIRE_HOMEPAGE_DESCRIPTION_GRIMOIRE homepage_show_stats_grimoire=GRIMOIRE_HOMEPAGE_SHOW_STATS_GRIMOIRE traefik_entrypoint=GRIMOIRE_TRAEFIK_ENTRYPOINT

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
	@echo

.PHONY: install-hook-pre
install-hook-pre:
	@echo
