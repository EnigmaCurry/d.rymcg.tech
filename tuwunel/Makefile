ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
#### This interactive configuration wizard creates the .env_{DOCKER_CONTEXT}_{INSTANCE} config file using .env-dist as the template:
#### reconfigure_ask asks the user a question to set the variable into the .env file, and with a provided default value.
#### reconfigure sets the value of a variable in the .env file without asking.
	@${BIN}/reconfigure_ask ${ENV_FILE} TUWUNEL_TRAEFIK_HOST "Enter the Tuwunel homeserver domain name" tuwunel${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure ${ENV_FILE} TUWUNEL_INSTANCE=$${instance:-default}
	@echo ""
	@echo "TUWUNEL_SERVER_NAME is the suffix of every Matrix user ID"
	@echo "(@user:server_name). It is recorded on first boot and cannot be"
	@echo "changed later without wiping the database."
	@${BIN}/reconfigure_ask ${ENV_FILE} TUWUNEL_SERVER_NAME "Enter the Matrix server_name" $$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_TRAEFIK_HOST)
	@echo ""
	@echo "Federation is off by default so this stays a private homeserver."
	#### confirm returns yes when stdin is not a terminal, which would turn
	#### federation on from a script. Only ask a person at a terminal.
	@if [[ -t 0 ]]; then \
		fed_default=no; \
		if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_ALLOW_FEDERATION)" == "true" ]]; then fed_default=yes; fi; \
		if ${BIN}/confirm $${fed_default} "Enable Matrix federation with other homeservers" "?"; then \
			${BIN}/reconfigure ${ENV_FILE} TUWUNEL_ALLOW_FEDERATION=true; \
		else \
			${BIN}/reconfigure ${ENV_FILE} TUWUNEL_ALLOW_FEDERATION=false; \
		fi; \
	fi
	@echo ""
	@server_name=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_SERVER_NAME); \
	host=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_TRAEFIK_HOST); \
	if [[ -t 0 && "$${server_name}" != "$${host}" ]]; then \
		del_default=no; \
		if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_DELEGATE_ROOT_DOMAIN)" == "true" ]]; then del_default=yes; fi; \
		if ${BIN}/confirm $${del_default} "Serve /.well-known/matrix on ROOT_DOMAIN (${ROOT_DOMAIN}) as well" "?"; then \
			${BIN}/reconfigure ${ENV_FILE} TUWUNEL_DELEGATE_ROOT_DOMAIN=true; \
		else \
			${BIN}/reconfigure ${ENV_FILE} TUWUNEL_DELEGATE_ROOT_DOMAIN=false; \
		fi; \
	fi
	@${BIN}/reconfigure_password ${ENV_FILE} TUWUNEL_REGISTRATION_TOKEN
	@${BIN}/reconfigure ${ENV_FILE} TUWUNEL_REGISTRATION_ENABLE=true
	@make --no-print-directory derive-config
	@echo ""
	@echo "Open registration without a token stays off."
	@echo "The registration token is stored in ${ENV_FILE}."
	@echo "Read it with: make dotenv_get var=TUWUNEL_REGISTRATION_TOKEN"
	@echo "The first account registered with that token becomes the server admin."
	@echo "Traefik auth (OAuth2 / HTTP basic) is not applied: Matrix clients"
	@echo "and federation use Matrix authentication on /_matrix and /.well-known/matrix."
	@echo ""

.PHONY: derive-config # Fill server_name, well-known URLs, and ROOT_DOMAIN copies
derive-config:
ifdef DRT_ENV_DIR
	@BIN="${BIN}" ENV_FILE="${ENV_FILE}" ROOT_ENV_FILE="${ROOT_ENV}" \
		bash scripts/derive_config.sh
else
	@BIN="${BIN}" ENV_FILE="${ENV_FILE}" ROOT_ENV_FILE="${ROOT_DIR}/${ROOT_ENV}" \
		bash scripts/derive_config.sh
endif

.PHONY: ensure-token # Generate TUWUNEL_REGISTRATION_TOKEN when it is blank
ensure-token:
	@${BIN}/reconfigure_password ${ENV_FILE} TUWUNEL_REGISTRATION_TOKEN

.PHONY: enable-federation # Turn federation on and reinstall
enable-federation:
	@${BIN}/reconfigure ${ENV_FILE} TUWUNEL_ALLOW_FEDERATION=true
	@make --no-print-directory install

.PHONY: disable-federation # Turn federation off and reinstall
disable-federation:
	@${BIN}/reconfigure ${ENV_FILE} TUWUNEL_ALLOW_FEDERATION=false
	@make --no-print-directory install

.PHONY: enable-registration # Allow token-gated registration and reinstall
enable-registration:
	@make --no-print-directory ensure-token
	@${BIN}/reconfigure ${ENV_FILE} TUWUNEL_REGISTRATION_ENABLE=true
	@make --no-print-directory install

.PHONY: disable-registration # Close registration and reinstall
disable-registration:
	@${BIN}/reconfigure ${ENV_FILE} TUWUNEL_REGISTRATION_ENABLE=false
	@make --no-print-directory install

.PHONY: override-hook
override-hook: derive-config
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
	@${BIN}/docker_compose_override ${ENV_FILE} project=:tuwunel instance=@TUWUNEL_INSTANCE traefik_host=@TUWUNEL_TRAEFIK_HOST ip_sourcerange=@TUWUNEL_IP_SOURCERANGE allow_federation=TUWUNEL_ALLOW_FEDERATION well_known_server=TUWUNEL_WELL_KNOWN_SERVER delegate_root_domain=TUWUNEL_DELEGATE_ROOT_DOMAIN root_domain=TUWUNEL_ROOT_DOMAIN cache_capacity_modifier=TUWUNEL_CACHE_CAPACITY_MODIFIER rocksdb_cache_capacity_mb=TUWUNEL_ROCKSDB_CACHE_CAPACITY_MB runtime_gc_muzzy=TUWUNEL_RUNTIME_GC_MUZZY homepage_labels_enable=TUWUNEL_HOMEPAGE_LABELS_ENABLE homepage_group_tuwunel=TUWUNEL_HOMEPAGE_GROUP_TUWUNEL homepage_name_tuwunel=TUWUNEL_HOMEPAGE_NAME_TUWUNEL homepage_icon_tuwunel=TUWUNEL_HOMEPAGE_ICON_TUWUNEL homepage_description_tuwunel=TUWUNEL_HOMEPAGE_DESCRIPTION_TUWUNEL homepage_show_stats_tuwunel=TUWUNEL_HOMEPAGE_SHOW_STATS_TUWUNEL traefik_entrypoint=TUWUNEL_TRAEFIK_ENTRYPOINT

.PHONY: install-hook
install-hook:
	@echo
	@echo "Tuwunel is installed."
	@echo "  Homeserver URL: https://$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_TRAEFIK_HOST)"
	@echo "  Matrix ID suffix: :$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_SERVER_NAME)"
	@if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_ALLOW_FEDERATION)" == "true" ]]; then \
		echo "  Federation: on (well-known server $$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_WELL_KNOWN_SERVER))"; \
	else \
		echo "  Federation: off (private server)"; \
	fi
	@if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_REGISTRATION_ENABLE)" == "true" ]]; then \
		echo "  Registration: token required. Read the token with:"; \
		echo "    make dotenv_get var=TUWUNEL_REGISTRATION_TOKEN"; \
		echo "  Register the first user, then run: make disable-registration"; \
	else \
		echo "  Registration: closed"; \
	fi
	@echo "  Wait until 'make status' shows healthy. The first start after an"
	@echo "  upgrade can stay 'starting' for up to 30 minutes during a database"
	@echo "  migration. Do not kill the container during that window."
	@echo

.PHONY: install-hook-pre
install-hook-pre: ensure-token derive-config
	@token=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_REGISTRATION_TOKEN); \
	enable=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_REGISTRATION_ENABLE); \
	if [[ "$${enable}" == "true" && -z "$${token}" ]]; then \
		echo "Error: TUWUNEL_REGISTRATION_ENABLE=true requires TUWUNEL_REGISTRATION_TOKEN." >&2; \
		exit 1; \
	fi
	@server_name=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_SERVER_NAME); \
	if [[ -z "$${server_name}" ]]; then \
		echo "Error: TUWUNEL_SERVER_NAME is empty." >&2; \
		exit 1; \
	fi
