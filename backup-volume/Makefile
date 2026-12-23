ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
#### This interactive configuration wizard creates the .env_{DOCKER_CONTEXT}_{INSTANCE} config file using .env-dist as the template:
#### reconfigure_ask asks the user a question to set the variable into the .env file, and with a provided default value.
#### reconfigure sets the value of a variable in the .env file without asking.
#### reconfigure_htpasswd will configure the HTTP Basic Authentication setting the var name and with a provided default value.
	@${BIN}/reconfigure ${ENV_FILE} BACKUP_INSTANCE=$${instance:-default}
	@PROJECT_INSTANCE=${PROJECT_INSTANCE} ROOT_DIR=${ROOT_DIR} ROOT_ENV=${ROOT_ENV} ENV_FILE=${ENV_FILE} ./setup.sh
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
	@${BIN}/docker_compose_override ${ENV_FILE} project=:backup instance=@BACKUP_INSTANCE use_docker=BACKUP_USE_DOCKER backup_volumes=BACKUP_VOLUMES backup_archive=BACKUP_ARCHIVE aws_part_size=BACKUP_AWS_PART_SIZE use_postfix_relay=BACKUP_NOTIFICATION_USE_POSTFIX_RELAY backup_tmp_host_path=BACKUP_TMP_HOST_PATH azure_storage_endpoint=BACKUP_AZURE_STORAGE_ENDPOINT

.PHONY: shell
shell:
	@make --no-print-directory docker-compose-shell SERVICE=backup

.PHONY: install-hook
install-hook:
	@echo

.PHONY: install-hook-pre
install-hook-pre:
	@echo
