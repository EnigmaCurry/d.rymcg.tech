ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects

.PHONY: config-hook
config-hook:
	@${BIN}/reconfigure_ask ${ENV_FILE} OAUTH2_PROXY_HOST "Enter the oauth2-proxy host domain name" auth.${ROOT_DOMAIN}
	@${BIN}/reconfigure_ask ${ENV_FILE} OAUTH2_PROXY_COOKIE_DOMAIN "Enter the cookie domain name (ie ROOT domain)" ${ROOT_DOMAIN}
	@${BIN}/reconfigure_password ${ENV_FILE} OAUTH2_PROXY_COOKIE_SECRET 32
	@echo
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./configure_https_port.sh || true
	@ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./configure_step_ca.sh

	@echo
	@${BIN}/reconfigure_choose ${ENV_FILE} OAUTH2_PROXY_SELECTED_PROVIDER "Select the OIDC provider to use" "authentik" "forgejo" "other-oidc"
	@provider=$$(${BIN}/dotenv -f ${ENV_FILE} get OAUTH2_PROXY_SELECTED_PROVIDER); \
	if [ "$$provider" = "authentik" ]; then ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./configure_authentik.sh; \
	elif [ "$$provider" = "forgejo" ]; then ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./configure_forgejo.sh; \
	elif [ "$$provider" = "other-oidc" ]; then ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./configure_other_oidc.sh; \
	else echo "Unknown OIDC provider '$$provider'." >&2; exit 1; fi

.PHONY: logout-url # Print the browser logout URL for the selected provider
logout-url:
	@provider=$$(${BIN}/dotenv -f ${ENV_FILE} get OAUTH2_PROXY_SELECTED_PROVIDER); \
	if [ "$$provider" = "authentik" ]; then ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./configure_authentik.sh logout-url; \
	else ENV_FILE=${ENV_FILE} ROOT_DIR=${ROOT_DIR} bash ./configure_forgejo.sh logout-url; fi

.PHONY: override-hook
override-hook:
#### forward-auth authResponseHeaders. Identity headers always; Authorization
#### only when oauth2-proxy will set that header (forward-auth-headers.sh).
	@headers=$$(bash ./forward-auth-headers.sh "${ENV_FILE}"); \
	${BIN}/docker_compose_override "${ENV_FILE}" "auth_response_headers=:$${headers}"

.PHONY: shell
shell:
	@make --no-print-directory docker-compose-shell SERVICE=oauth2-proxy

.PHONY: install-hook
install-hook:
	@echo

.PHONY: install-hook-pre
install-hook-pre:
	@bash ./check-traefik-stripoauth2cookie.sh
