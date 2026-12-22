ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
#### This interactive configuration wizard creates the .env_{DOCKER_CONTEXT}_{INSTANCE} config file using .env-dist as the template:
#### reconfigure_ask asks the user a question to set the variable into the .env file, and with a provided default value.
#### reconfigure sets the value of a variable in the .env file without asking.
#### reconfigure_htpasswd will configure the HTTP Basic Authentication setting the var name and with a provided default value.
	@${BIN}/reconfigure_ask ${ENV_FILE} ELEMENT_WEB_TRAEFIK_HOST "Enter the Element Web domain name" element${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure ${ENV_FILE} ELEMENT_WEB_INSTANCE=$${instance:-default}
	@hs_port="${PUBLIC_HTTPS_PORT}"; \
	if [[ -z "$${hs_port}" || "$${hs_port}" == "443" ]]; then \
		hs_url="https://matrix${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}"; \
	else \
		hs_url="https://matrix${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}:$${hs_port}"; \
	fi; \
	${BIN}/reconfigure_ask ${ENV_FILE} ELEMENT_WEB_HOMESERVER_BASE_URL "Enter the Matrix homeserver client URL (include PUBLIC_HTTPS_PORT when it is not 443)" "$${hs_url}"; \
	${BIN}/reconfigure_ask ${ENV_FILE} ELEMENT_WEB_HOMESERVER_SERVER_NAME "Enter the Matrix server name (the domain in user IDs, which may differ from the homeserver host)" "${ROOT_DOMAIN}"
	@${BIN}/reconfigure_auth ${ENV_FILE} ELEMENT_WEB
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
	@${BIN}/docker_compose_override ${ENV_FILE} project=:element_web instance=@ELEMENT_WEB_INSTANCE traefik_host=@ELEMENT_WEB_TRAEFIK_HOST http_auth=ELEMENT_WEB_HTTP_AUTH http_auth_var=@ELEMENT_WEB_HTTP_AUTH ip_sourcerange=@ELEMENT_WEB_IP_SOURCERANGE oauth2=ELEMENT_WEB_OAUTH2 authorized_group=ELEMENT_WEB_OAUTH2_AUTHORIZED_GROUP enable_mtls_auth=ELEMENT_WEB_MTLS_AUTH mtls_authorized_certs=ELEMENT_WEB_MTLS_AUTHORIZED_CERTS traefik_entrypoint=ELEMENT_WEB_TRAEFIK_ENTRYPOINT homeserver_base_url=ELEMENT_WEB_HOMESERVER_BASE_URL homeserver_server_name=ELEMENT_WEB_HOMESERVER_SERVER_NAME disable_custom_urls=ELEMENT_WEB_DISABLE_CUSTOM_URLS disable_guests=ELEMENT_WEB_DISABLE_GUESTS disable_3pid_login=ELEMENT_WEB_DISABLE_3PID_LOGIN brand=ELEMENT_WEB_BRAND

.PHONY: shell # Enter container shell
shell:
	@make --no-print-directory docker-compose-shell SERVICE=element-web

.PHONY: install-hook
install-hook:
	@echo

.PHONY: install-hook-pre
install-hook-pre:
#### BUILD=false skips the build target, which is what normally regenerates
#### the compose override. Recreate it here so Traefik labels and the
#### private config.json Compose config stay in sync with the env file.
	@make --no-print-directory override instance=${INSTANCE}
