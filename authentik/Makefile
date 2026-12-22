ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
#### This interactive configuration wizard creates the .env_{DOCKER_CONTEXT}_{INSTANCE} config file using .env-dist as the template.
#### reconfigure_ask asks the user a question to set the variable into the .env file, and with a provided default value.
#### reconfigure sets the value of a variable in the .env file without asking.
	@instance="$${instance:-default}"; instance="$${instance//\"/}"; \
		ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} instance="$$instance" bash ./bootstrap.sh one-instance
	@${BIN}/reconfigure_ask ${ENV_FILE} AUTHENTIK_TRAEFIK_HOST "Enter the Authentik domain name" id${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure ${ENV_FILE} AUTHENTIK_INSTANCE=default
	@${BIN}/reconfigure_ask_email_address ${ENV_FILE} AUTHENTIK_BOOTSTRAP_EMAIL "Enter the akadmin email address" akadmin@$$(${BIN}/dotenv -f ${ENV_FILE} get AUTHENTIK_TRAEFIK_HOST)
	@${BIN}/reconfigure_ask ${ENV_FILE} AUTHENTIK_OAUTH2_PROXY_HOST "Enter the oauth2-proxy auth domain (redirect target)" auth.${ROOT_DOMAIN}
	@${BIN}/reconfigure_ask ${ENV_FILE} AUTHENTIK_FORGEJO_HOST "Enter the Forgejo domain (OIDC redirect target)" git.${ROOT_DOMAIN}
	@${BIN}/reconfigure_choose ${ENV_FILE} AUTHENTIK_REQUIRE_MFA "Require every user to enroll WebAuthn or TOTP?" "false" "true"
	@${BIN}/reconfigure_ask ${ENV_FILE} AUTHENTIK_ADMIN_IP_SOURCERANGE "CIDR allowlist for /if/admin and /api/v3/admin (in addition to the main allowlist)" "0.0.0.0/0"
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./bootstrap.sh ensure-secrets
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} bash ./bootstrap.sh sync
	@echo
	@echo "The akadmin password is generated on the first 'make install' and printed once."
	@echo "There is no basic-auth, OAuth2, or mTLS in front of Authentik."
	@echo

.PHONY: override-hook
override-hook:
#### This sets the override template variables for docker-compose.instance.yaml:
#### The template dynamically renders to docker-compose.override_{DOCKER_CONTEXT}_{INSTANCE}.yaml
	@${BIN}/docker_compose_override ${ENV_FILE} project=:authentik instance=@AUTHENTIK_INSTANCE traefik_host=@AUTHENTIK_TRAEFIK_HOST ip_sourcerange=@AUTHENTIK_IP_SOURCERANGE admin_ip_sourcerange=@AUTHENTIK_ADMIN_IP_SOURCERANGE homepage_labels_enable=AUTHENTIK_HOMEPAGE_LABELS_ENABLE homepage_group_authentik=AUTHENTIK_HOMEPAGE_GROUP_AUTHENTIK homepage_name_authentik=AUTHENTIK_HOMEPAGE_NAME_AUTHENTIK homepage_icon_authentik=AUTHENTIK_HOMEPAGE_ICON_AUTHENTIK homepage_description_authentik=AUTHENTIK_HOMEPAGE_DESCRIPTION_AUTHENTIK homepage_show_stats_authentik=AUTHENTIK_HOMEPAGE_SHOW_STATS_AUTHENTIK traefik_entrypoint=AUTHENTIK_TRAEFIK_ENTRYPOINT

.PHONY: shell # Enter a container shell (server, worker, or postgres)
shell:
	@if [ -z "$(service)" ]; then \
		container=$$(eval "${BIN}/script-wizard choose 'docker exec -it into which container?' 'server' 'worker' 'postgres' --default 'server'") && make --no-print-directory docker-compose-shell SERVICE=$${container}; \
	else \
		make --no-print-directory docker-compose-shell SERVICE=$${service:-$${SERVICE}}; \
	fi;

.PHONY: open-hook
open-hook:
	@${BIN}/open /if/admin/

.PHONY: install-hook-pre
install-hook-pre:
	@instance="$${instance:-default}"; instance="$${instance//\"/}"; \
		ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} instance="$$instance" bash ./bootstrap.sh one-instance
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./bootstrap.sh ensure-secrets
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} bash ./bootstrap.sh sync
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} PROJECT_NAME=${PROJECT_NAME} bash ./bootstrap.sh ensure-password

.PHONY: install-hook
install-hook:
	@make --no-print-directory wait
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} PROJECT_NAME=${PROJECT_NAME} bash ./bootstrap.sh apply
	@echo
	@echo "Authentik admin UI: $$(${BIN}/dotenv -f ${ENV_FILE} get AUTHENTIK_PUBLIC_URL)/if/admin/"
	@echo "Username: akadmin"
	@echo "OIDC discovery: $$(${BIN}/dotenv -f ${ENV_FILE} get AUTHENTIK_PUBLIC_URL)/application/o/oauth2-proxy/.well-known/openid-configuration"
	@if [[ -n "$$(${BIN}/dotenv -f ${ENV_FILE} get AUTHENTIK_BOOTSTRAP_PASSWORD)" ]]; then ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./bootstrap.sh warn-plaintext; fi
	@echo

.PHONY: ensure-invalidation-flow # Point oauth2-proxy and forgejo logout at default-invalidation-flow
ensure-invalidation-flow:
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} PROJECT_NAME=${PROJECT_NAME} bash ./bootstrap.sh ensure-invalidation-flow

.PHONY: ensure-oidc-client # Create or update an OIDC provider from AUTHENTIK_OIDC_* environment variables
ensure-oidc-client:
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} PROJECT_NAME=${PROJECT_NAME} bash ./bootstrap.sh ensure-oidc-client

.PHONY: rotate-token # Replace the akadmin API token and recreate server and worker
rotate-token:
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} PROJECT_NAME=${PROJECT_NAME} bash ./bootstrap.sh rotate-token

.PHONY: clear-bootstrap-password # Remove a plaintext akadmin password from .env and the containers
clear-bootstrap-password:
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} PROJECT_NAME=${PROJECT_NAME} bash ./bootstrap.sh clear-bootstrap-password

.PHONY: recovery-link # Print a one-time recovery link (user=NAME minutes=1440)
recovery-link:
	@user="$(user)"; minutes="$(minutes)"; \
		if [[ -z "$$user" ]]; then user="$$(${BIN}/ask_echo "Enter the authentik username")"; fi; \
		minutes="$${minutes:-1440}"; \
		ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} DOCKER_CONTEXT=${DOCKER_CONTEXT} PROJECT_NAME=${PROJECT_NAME} bash ./bootstrap.sh recovery-link "$$user" "$$minutes"

.PHONY: smoke # Boot a throwaway stack, check OIDC discovery and the blueprint, then remove it
smoke:
	@bash ./smoke.sh
