ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
#### This interactive configuration wizard creates the .env_{DOCKER_CONTEXT}_{INSTANCE} config file using .env-dist as the template:
#### reconfigure_ask asks the user a question to set the variable into the .env file, and with a provided default value.
#### reconfigure sets the value of a variable in the .env file without asking.
#### reconfigure_htpasswd will configure the HTTP Basic Authentication setting the var name and with a provided default value.
	@${BIN}/reconfigure_ask ${ENV_FILE} FORGEJO_TRAEFIK_HOST "Enter your forgejo domain name" git${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure ${ENV_FILE} FORGEJO_INSTANCE=$${instance:-default}
	@${BIN}/reconfigure_ask ${ENV_FILE} APP_NAME "Enter the service description" "$${instance:-default} - git hosting"
	@PUBLIC_HTTPS_PORT="$$(${BIN}/dotenv -f ${ROOT_DIR}/${ROOT_ENV} get PUBLIC_HTTPS_PORT)"; test -n "$${PUBLIC_HTTPS_PORT}" && ${BIN}/reconfigure ${ENV_FILE} "FORGEJO__server__ROOT_URL=https://$$(${BIN}/dotenv -f ${ENV_FILE} get FORGEJO_TRAEFIK_HOST):$${PUBLIC_HTTPS_PORT}" || ${BIN}/reconfigure ${ENV_FILE} "FORGEJO__server__ROOT_URL=https://$$(${BIN}/dotenv -f ${ENV_FILE} get FORGEJO_TRAEFIK_HOST)"
	@${BIN}/reconfigure_ask ${ENV_FILE} FORGEJO_SSH_TRAEFIK_ENTRYPOINT "Enter the Traefik entrypoint for SSH (each instance needs its own)" ssh
	@${BIN}/reconfigure_ask ${ENV_FILE} FORGEJO_SSH_PORT "Enter the public SSH port (must match the entrypoint port)" 2222
	@${BIN}/reconfigure_ask ${ENV_FILE} FORGEJO_ADMIN_USER "Enter the admin username to create on first install" root
	@${BIN}/reconfigure_auth ${ENV_FILE} FORGEJO
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} FORGEJO_WEBHOOK_HOST "Enter the webhook domain (blank to skip)" ""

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
	@${BIN}/docker_compose_override ${ENV_FILE} project=:forgejo instance=@FORGEJO_INSTANCE traefik_host=@FORGEJO_TRAEFIK_HOST ip_sourcerange=@FORGEJO_IP_SOURCERANGE  enable_mtls_auth=FORGEJO_MTLS_AUTH mtls_authorized_certs=FORGEJO_MTLS_AUTHORIZED_CERTS webhook_host=@FORGEJO_WEBHOOK_HOST homepage_labels_enable=FORGEJO_HOMEPAGE_LABELS_ENABLE homepage_group_forgejo=FORGEJO_HOMEPAGE_GROUP_FORGEJO homepage_name_forgejo=FORGEJO_HOMEPAGE_NAME_FORGEJO homepage_icon_forgejo=FORGEJO_HOMEPAGE_ICON_FORGEJO homepage_description_forgejo=FORGEJO_HOMEPAGE_DESCRIPTION_FORGEJO homepage_show_stats_forgejo=FORGEJO_HOMEPAGE_SHOW_STATS_FORGEJO homepage_widget_enable=FORGEJO_HOMEPAGE_WIDGET_ENABLE homepage_widget_api_key=FORGEJO_HOMEPAGE_WIDGET_API_KEY traefik_entrypoint=FORGEJO_TRAEFIK_ENTRYPOINT ssh_entrypoint=FORGEJO_SSH_TRAEFIK_ENTRYPOINT

.PHONY: shell
shell:
	@make --no-print-directory docker-compose-shell SERVICE=forgejo

.PHONY: install-hook
install-hook:
	@make --no-print-directory wait
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./admin_user.sh ensure-root
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./auth_source.sh ensure

.PHONY: admin-user # Create another Forgejo admin account (prints its password)
admin-user:
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./admin_user.sh create "$$(${BIN}/ask_echo "Enter the new admin username")"

.PHONY: admin-password # Reset a Forgejo account password (prints the new one)
admin-password:
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./admin_user.sh reset "$$(${BIN}/ask_echo "Enter the username" "$$(${BIN}/dotenv -f ${ENV_FILE} get FORGEJO_ADMIN_USER)")"

.PHONY: install-hook-pre
install-hook-pre:
	@echo
