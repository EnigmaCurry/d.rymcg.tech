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
	if [[ "$${server_name}" == "$${host}" ]]; then \
		${BIN}/reconfigure ${ENV_FILE} TUWUNEL_DELEGATE_ROOT_DOMAIN=false; \
	elif [[ -t 0 ]]; then \
		del_default=yes; \
		if ${BIN}/confirm $${del_default} "Serve /.well-known/matrix on $${server_name} as well" "?"; then \
			${BIN}/reconfigure ${ENV_FILE} TUWUNEL_DELEGATE_ROOT_DOMAIN=true; \
		else \
			${BIN}/reconfigure ${ENV_FILE} TUWUNEL_DELEGATE_ROOT_DOMAIN=false; \
		fi; \
	fi
	@if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_REGISTRATION_ENABLE)" == "true" ]]; then \
		make --no-print-directory ensure-token instance=${INSTANCE}; \
	fi
	@make --no-print-directory derive-config
	@echo ""
	@echo "Open registration without a token stays off."
	@if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_REGISTRATION_ENABLE)" == "true" ]]; then \
		echo "The registration token is stored in ${ENV_FILE}."; \
		if [[ "${INSTANCE}" == "default" ]]; then \
			echo "Read it with: make dotenv_get var=TUWUNEL_REGISTRATION_TOKEN"; \
		else \
			echo "Read it with: make dotenv_get var=TUWUNEL_REGISTRATION_TOKEN instance=${INSTANCE}"; \
		fi; \
		echo "Register your own admin account before sharing that token."; \
		echo "The first account registered with the token becomes the server admin."; \
	else \
		echo "Registration starts closed. After install, create the first admin with:"; \
		if [[ "${INSTANCE}" == "default" ]]; then \
			echo "  make create-admin user=<name>"; \
		else \
			echo "  make create-admin user=<name> instance=${INSTANCE}"; \
		fi; \
		if [[ "${INSTANCE}" == "default" ]]; then \
			echo "Then add more users from the admin room, or with make create-user."; \
			echo "Optional token signup: make enable-registration"; \
		else \
			echo "Then add more users from the admin room, or with make create-user instance=${INSTANCE}."; \
			echo "Optional token signup: make enable-registration instance=${INSTANCE}"; \
		fi; \
	fi
	@echo "Traefik auth (OAuth2 / HTTP basic) is not applied: Matrix clients"
	@echo "and federation use Matrix authentication on /_matrix and /.well-known/matrix."
	@echo "Matrix room aliases need Traefik to allow encoded hash and slash."
	@echo "See tuwunel/README.md for TRAEFIK_ALLOW_ENCODED_HASH and TRAEFIK_ALLOW_ENCODED_SLASH."
	@echo ""

.PHONY: derive-config # Fill instance, server_name, well-known URLs, and delegation host
derive-config:
ifdef DRT_ENV_DIR
	@BIN="${BIN}" ENV_FILE="${ENV_FILE}" ROOT_ENV_FILE="${ROOT_ENV}" INSTANCE="${INSTANCE}" \
		bash scripts/derive_config.sh
else
	@BIN="${BIN}" ENV_FILE="${ENV_FILE}" ROOT_ENV_FILE="${ROOT_DIR}/${ROOT_ENV}" INSTANCE="${INSTANCE}" \
		bash scripts/derive_config.sh
endif

.PHONY: ensure-token # Generate TUWUNEL_REGISTRATION_TOKEN when registration is on and the token is blank
ensure-token:
	@if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_REGISTRATION_ENABLE)" == "true" ]]; then \
		if [[ -z "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_REGISTRATION_TOKEN)" ]]; then \
			${BIN}/reconfigure_password ${ENV_FILE} TUWUNEL_REGISTRATION_TOKEN >/dev/null && \
				echo "Generated TUWUNEL_REGISTRATION_TOKEN" || \
				{ echo "Error: failed to generate TUWUNEL_REGISTRATION_TOKEN" >&2; exit 1; }; \
		else \
			echo "Using existing TUWUNEL_REGISTRATION_TOKEN"; \
		fi; \
	fi

.PHONY: enable-federation # Turn federation on and apply
enable-federation:
	@${BIN}/reconfigure ${ENV_FILE} TUWUNEL_ALLOW_FEDERATION=true
	@make --no-print-directory install instance=${INSTANCE}

.PHONY: disable-federation # Turn federation off and apply
disable-federation:
	@${BIN}/reconfigure ${ENV_FILE} TUWUNEL_ALLOW_FEDERATION=false
	@make --no-print-directory install instance=${INSTANCE}

.PHONY: enable-registration # Allow token-gated registration and apply
enable-registration:
	@${BIN}/reconfigure ${ENV_FILE} TUWUNEL_REGISTRATION_ENABLE=true
	@make --no-print-directory ensure-token instance=${INSTANCE}
	@make --no-print-directory install instance=${INSTANCE}

.PHONY: disable-registration # Close registration and apply
disable-registration:
	@${BIN}/reconfigure ${ENV_FILE} TUWUNEL_REGISTRATION_ENABLE=false
	@make --no-print-directory install instance=${INSTANCE}

.PHONY: create-user # Create a local account without opening registration
create-user: check-instance-project derive-config
#### Do not interpolate user= or password= into this recipe. GNU Make
#### expands $... in those values, and the shell would expand backticks.
#### create_user.sh reads the raw make command line instead.
	@MODE=user BIN="${BIN}" ENV_FILE="${ENV_FILE}" INSTANCE="${INSTANCE}" \
		DOCKER_CONTEXT="${DOCKER_CONTEXT}" PROJECT_NAME="${PROJECT_NAME}" \
		DRT_ENV_DIR="${DRT_ENV_DIR}" \
		bash scripts/create_user.sh

.PHONY: set-oidc-secret # Prompt for TUWUNEL_OIDC_CLIENT_SECRET without echo
set-oidc-secret: check-instance-project
	@BIN="${BIN}" ENV_FILE="${ENV_FILE}" bash scripts/oidc_secret.sh

.PHONY: configure-authentik # Create or update the Authentik OIDC app for this homeserver
configure-authentik: check-instance-project derive-config
	@BIN="${BIN}" ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" INSTANCE="${INSTANCE}" \
		DOCKER_CONTEXT="${DOCKER_CONTEXT}" DRT_ENV_DIR="${DRT_ENV_DIR}" \
		bash scripts/configure_authentik.sh

.PHONY: show-oidc-secret # Print TUWUNEL_OIDC_CLIENT_SECRET without the Compose quotes
show-oidc-secret: check-instance-project
	@BIN="${BIN}" ENV_FILE="${ENV_FILE}" bash scripts/oidc_secret.sh decode

.PHONY: create-admin # Create a local admin account without opening registration
create-admin: check-instance-project derive-config
#### Do not interpolate user= or password= into this recipe. GNU Make
#### expands $... in those values, and the shell would expand backticks.
#### create_user.sh reads the raw make command line instead.
	@MODE=admin BIN="${BIN}" ENV_FILE="${ENV_FILE}" INSTANCE="${INSTANCE}" \
		DOCKER_CONTEXT="${DOCKER_CONTEXT}" PROJECT_NAME="${PROJECT_NAME}" \
		DRT_ENV_DIR="${DRT_ENV_DIR}" \
		bash scripts/create_user.sh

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
	@${BIN}/docker_compose_override ${ENV_FILE} project=:tuwunel instance=@TUWUNEL_INSTANCE traefik_host=@TUWUNEL_TRAEFIK_HOST ip_sourcerange=@TUWUNEL_IP_SOURCERANGE allow_federation=TUWUNEL_ALLOW_FEDERATION registration_enable=TUWUNEL_REGISTRATION_ENABLE oidc_enable=TUWUNEL_OIDC_ENABLE oidc_brand=TUWUNEL_OIDC_BRAND oidc_client_id=TUWUNEL_OIDC_CLIENT_ID oidc_issuer_url=TUWUNEL_OIDC_ISSUER_URL oidc_callback_url=TUWUNEL_OIDC_CALLBACK_URL oidc_trusted=TUWUNEL_OIDC_TRUSTED oidc_unique_id_fallbacks=TUWUNEL_OIDC_UNIQUE_ID_FALLBACKS oidc_registration=TUWUNEL_OIDC_REGISTRATION oidc_login_with_password=TUWUNEL_OIDC_LOGIN_WITH_PASSWORD oidc_aware_preferred=TUWUNEL_OIDC_AWARE_PREFERRED well_known_server=TUWUNEL_WELL_KNOWN_SERVER delegate_host=TUWUNEL_DELEGATE_HOST root_redirect_url=TUWUNEL_ROOT_REDIRECT_URL cache_capacity_modifier=TUWUNEL_CACHE_CAPACITY_MODIFIER rocksdb_cache_capacity_mb=TUWUNEL_ROCKSDB_CACHE_CAPACITY_MB runtime_gc_muzzy=TUWUNEL_RUNTIME_GC_MUZZY homepage_labels_enable=TUWUNEL_HOMEPAGE_LABELS_ENABLE homepage_group_tuwunel=TUWUNEL_HOMEPAGE_GROUP_TUWUNEL homepage_name_tuwunel=TUWUNEL_HOMEPAGE_NAME_TUWUNEL homepage_icon_tuwunel=TUWUNEL_HOMEPAGE_ICON_TUWUNEL homepage_description_tuwunel=TUWUNEL_HOMEPAGE_DESCRIPTION_TUWUNEL homepage_show_stats_tuwunel=TUWUNEL_HOMEPAGE_SHOW_STATS_TUWUNEL traefik_entrypoint=TUWUNEL_TRAEFIK_ENTRYPOINT

.PHONY: install-hook
install-hook:
	@echo
	@echo "Tuwunel is installed."
	@echo "  Homeserver URL: $$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_WELL_KNOWN_CLIENT)"
	@echo "  Matrix ID suffix: :$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_SERVER_NAME)"
	@if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_ALLOW_FEDERATION)" == "true" ]]; then \
		echo "  Federation: on (well-known server $$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_WELL_KNOWN_SERVER))"; \
		wk_server=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_WELL_KNOWN_SERVER); \
		if [[ "$${wk_server}" != *:443 ]]; then \
			echo "  Federation discovery fetches /.well-known/matrix/server on port 443."; \
			echo "  well_known.server is $${wk_server}, so other homeservers still need that file on port 443."; \
		fi; \
	else \
		echo "  Federation: off (private server)"; \
	fi
	@if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_REGISTRATION_ENABLE)" == "true" ]]; then \
		echo "  Registration: token required. Read the token with:"; \
		if [[ "${INSTANCE}" == "default" ]]; then \
			echo "    make dotenv_get var=TUWUNEL_REGISTRATION_TOKEN"; \
			echo "  Register your own admin account first, then share the token."; \
			echo "  Then run: make disable-registration"; \
		else \
			echo "    make dotenv_get var=TUWUNEL_REGISTRATION_TOKEN instance=${INSTANCE}"; \
			echo "  Register your own admin account first, then share the token."; \
			echo "  Then run: make disable-registration instance=${INSTANCE}"; \
		fi; \
	else \
		echo "  Registration: closed"; \
		echo "  Create the first admin without opening registration:"; \
		if [[ "${INSTANCE}" == "default" ]]; then \
			echo "    make create-admin user=<name>"; \
			echo "  Then add users from the admin room:"; \
			echo "    !admin users create-user <name>"; \
			echo "  Optional token signup: make enable-registration"; \
		else \
			echo "    make create-admin user=<name> instance=${INSTANCE}"; \
			echo "  Then add users from the admin room:"; \
			echo "    !admin users create-user <name>"; \
			echo "  Optional token signup: make enable-registration instance=${INSTANCE}"; \
		fi; \
	fi
	@if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_OIDC_ENABLE 2>/dev/null || true)" == "true" ]]; then \
		echo "  OIDC SSO: on ($$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_OIDC_BRAND))"; \
		echo "  Callback URL: $$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_OIDC_CALLBACK_URL)"; \
		echo "  Register that callback URL with the identity provider."; \
		echo "  Never change TUWUNEL_OIDC_CLIENT_ID or TUWUNEL_OIDC_ISSUER_URL after users sign in."; \
	else \
		echo "  OIDC SSO: off"; \
	fi
	@root_redirect_url=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_ROOT_REDIRECT_URL 2>/dev/null || true); \
	if [[ -n "$${root_redirect_url}" ]]; then \
		echo "  Root redirect: / -> $${root_redirect_url}"; \
	fi
	@echo "  Matrix clients send room aliases with encoded '#' (%23). Default"
	@echo "  Traefik in this repo rejects those requests until you set"
	@echo "  TRAEFIK_ALLOW_ENCODED_HASH=true and TRAEFIK_ALLOW_ENCODED_SLASH=true"
	@echo "  in the traefik project and reinstall Traefik. See tuwunel/README.md."
	@echo "  Wait until 'make status' shows healthy. The first start after an"
	@echo "  upgrade can stay 'starting' for up to 30 minutes during a database"
	@echo "  migration. Do not kill the container during that window."
	@echo

.PHONY: install-hook-pre
install-hook-pre: ensure-token derive-config
	@root_redirect_url=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_ROOT_REDIRECT_URL 2>/dev/null || true); \
	if [[ -n "$${root_redirect_url}" ]]; then \
		if [[ ! "$${root_redirect_url}" =~ ^https?://[^[:space:]]+$$ ]]; then \
			echo "Error: TUWUNEL_ROOT_REDIRECT_URL must start with http:// or https:// and contain no whitespace." >&2; \
			exit 1; \
		fi; \
	fi
#### BUILD=false skips the build target, which is what normally
#### regenerates docker-compose.override. Federation, well-known, and
#### the conditional registration-token env entry are controlled by that override.
	@if [[ -z "$(BUILD)" ]]; then make -e --no-print-directory override instance=${INSTANCE}; fi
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
	@instance_name=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_INSTANCE); \
	if [[ -z "$${instance_name}" ]]; then \
		echo "Error: TUWUNEL_INSTANCE is empty." >&2; \
		exit 1; \
	fi
	@oidc_enable=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_OIDC_ENABLE 2>/dev/null || true); \
	if [[ "$${oidc_enable}" == "true" ]]; then \
		missing=; \
		for key in TUWUNEL_OIDC_BRAND TUWUNEL_OIDC_CLIENT_ID TUWUNEL_OIDC_CLIENT_SECRET TUWUNEL_OIDC_CALLBACK_URL; do \
			value=$$(${BIN}/dotenv -f ${ENV_FILE} get "$${key}" 2>/dev/null || true); \
			if [[ -z "$${value}" ]]; then missing="$${missing} $${key}"; fi; \
		done; \
		if [[ -n "$${missing}" ]]; then \
			echo "Error: TUWUNEL_OIDC_ENABLE=true requires$${missing}." >&2; \
			exit 1; \
		fi; \
		BIN="${BIN}" ENV_FILE="${ENV_FILE}" bash scripts/oidc_secret.sh check || exit 1; \
		brand=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_OIDC_BRAND); \
		issuer=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_OIDC_ISSUER_URL 2>/dev/null || true); \
		brand_lc=$$(printf '%s' "$${brand}" | tr '[:upper:]' '[:lower:]'); \
		case "$${brand_lc}" in \
			github|gitlab|google) ;; \
			*) \
				if [[ -z "$${issuer}" ]]; then \
					echo "Error: TUWUNEL_OIDC_ISSUER_URL is required for brand $${brand}." >&2; \
					exit 1; \
				fi; \
				;; \
		esac; \
		trusted=$$(${BIN}/dotenv -f ${ENV_FILE} get TUWUNEL_OIDC_TRUSTED 2>/dev/null || true); \
		if [[ "$${trusted}" == "true" ]]; then \
			case "$${brand_lc}" in \
				github|gitlab|google|apple|facebook|twitter) \
					echo "Error: TUWUNEL_OIDC_TRUSTED=true is unsafe for public brand $${brand}." >&2; \
					exit 1; \
					;; \
			esac; \
		fi; \
	fi
