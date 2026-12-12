ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
#### This interactive configuration wizard creates the .env_{DOCKER_CONTEXT}_{INSTANCE} config file using .env-dist as the template:
#### reconfigure_ask asks the user a question to set the variable into the .env file, and with a provided default value.
#### reconfigure sets the value of a variable in the .env file without asking.
#### reconfigure_htpasswd will configure the HTTP Basic Authentication setting the var name and with a provided default value.
	@${BIN}/reconfigure_ask ${ENV_FILE} LEMMY_TRAEFIK_HOST "Enter the lemmy domain name" lemmy${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure ${ENV_FILE} LEMMY_INSTANCE=$${instance:-default}
	@echo ""
	@${BIN}/reconfigure_password ${ENV_FILE} LEMMY_POSTGRES_PW 32
	@${BIN}/reconfigure_password ${ENV_FILE} LEMMY_PICTRS_API_KEY 32
	@${BIN}/confirm no "Would you like to reconfigure authentication? (NOTE: this will make your Lemmy instance fully private with no federation features, so don't do this if you want to read from other lemmy instances!)" "" && ${BIN}/reconfigure_auth ${ENV_FILE} LEMMY || true
	@echo ""
	@OPTIONS=("StoreLinkPreviews" "ProxyAllImages" "None"); \
		DEFAULT=$$(${BIN}/dotenv -f ${ENV_FILE} get LEMMY_PICTRS_IMAGE_MODE 2>/dev/null || true); \
		DEFAULT=$${DEFAULT:-StoreLinkPreviews}; \
		PROMPT="How should Lemmy handle images from remote servers? (ProxyAllImages keeps viewers' browsers away from remote servers, but uses more local bandwidth and storage)"; \
		MODE=$$(eval ${BIN}/script-wizard choose $${PROMPT@Q} $${OPTIONS[@]@Q} --default $${DEFAULT@Q}) && \
		${BIN}/reconfigure ${ENV_FILE} LEMMY_PICTRS_IMAGE_MODE=$$MODE
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} LEMMY_PICTRS_PROXY_BYPASS_DOMAINS "Enter comma-separated image hosts to load directly instead of proxying (blank = proxy every host, including imgur)" "i.imgur.com"
	@${BIN}/reconfigure_ask ${ENV_FILE} LEMMY_PICTRS_RETENTION_PROXY "Enter how long pictrs keeps cached proxied images after last access (eg. 31d; units m/h/d/y)" "31d"
	@${BIN}/reconfigure_ask ${ENV_FILE} LEMMY_PICTRS_RETENTION_VARIANTS "Enter how long pictrs keeps generated image variants after last access (eg. 7d; units m/h/d/y)" "7d"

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
	@${BIN}/docker_compose_override ${ENV_FILE} project=:lemmy instance=@LEMMY_INSTANCE traefik_host=@LEMMY_TRAEFIK_HOST http_auth=LEMMY_HTTP_AUTH http_auth_var=@LEMMY_HTTP_AUTH ip_sourcerange=@LEMMY_IP_SOURCERANGE lemmy_private=LEMMY_PRIVATE oauth2=LEMMY_OAUTH2 authorized_group=LEMMY_OAUTH2_AUTHORIZED_GROUP enable_mtls_auth=LEMMY_MTLS_AUTH mtls_authorized_certs=LEMMY_MTLS_AUTHORIZED_CERTS traefik_entrypoint=LEMMY_TRAEFIK_ENTRYPOINT

.PHONY: shell
shell:
	@if [ -z "$(service)" ]; then \
		container=$$(eval "${BIN}/script-wizard choose 'docker exec -it into which container?' 'proxy' 'config' 'lemmy' 'lemmy-ui' 'pictrs' 'postgres' 'postfix' --default 'proxy'") && make --no-print-directory docker-compose-shell SERVICE=$${container}; \
	else \
		make --no-print-directory docker-compose-shell SERVICE=$$(service); \
	fi;

.PHONY: install-hook
install-hook:
#### The `config` service regenerates /etc/pictrs/config.toml and Lemmy's
#### config.hjson on every start, but pict-rs and Lemmy only read those files
#### when their processes start, and Compose does not restart them for a
#### changed file inside a volume. Restart both so changed settings (retention,
#### pictrs API key, etc.) take effect without a manual restart.
	@make --no-print-directory restart service=pictrs
	@make --no-print-directory restart service=lemmy

.PHONY: install-hook-pre
install-hook-pre:
	@echo
