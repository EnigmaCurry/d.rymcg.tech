ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
#### This interactive configuration wizard creates the .env_{DOCKER_CONTEXT}_{INSTANCE} config file using .env-dist as the template:
#### reconfigure_ask asks the user a question to set the variable into the .env file, and with a provided default value.
#### reconfigure sets the value of a variable in the .env file without asking.
#### reconfigure_htpasswd will configure the HTTP Basic Authentication setting the var name and with a provided default value.
	@${BIN}/reconfigure_ask ${ENV_FILE} COMFYUI_TRAEFIK_HOST "Enter the comfyui domain name" comfyui${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure ${ENV_FILE} COMFYUI_INSTANCE=$${instance:-default}
	@${BIN}/reconfigure_auth ${ENV_FILE} COMFYUI
	@echo
	@echo "Enter the processing engine to use: cuda (for nvidia GPUs), rocm (for AMD GPUs), intel (for Intel GPUs), or cpu (for CPU only)."
	@${BIN}/reconfigure_compose_profiles_choose ${ENV_FILE} rocm="AMD GPU" cuda="Nvidia GPU" intel="Intel GPU" cpu="CPU only"
	@echo
	@if [[ $$(${BIN}/dotenv -f ${ENV_FILE} get COMFYUI_DOCKER_COMPOSE_PROFILES) == 'rocm' ]]; then \
		${BIN}/reconfigure_ask ${ENV_FILE} COMFYUI_ROCM_VERSION "Enter the version of ROCm to install (e.g., 6.4 or 6.4.3)" ; \
	elif [[ $$(${BIN}/dotenv -f ${ENV_FILE} get COMFYUI_DOCKER_COMPOSE_PROFILES) == 'cuda' ]]; then \
		${BIN}/reconfigure_ask ${ENV_FILE} COMFYUI_CUDA_WHEEL_VERSION "Enter the version of the CUDA wheel to install (e.g., cu129)" 	; \
	fi
	@echo
	@echo "If you enter your token in the COMFYUI_HUGGING_FACE_TOKEN or COMFYUI_CIVITAI_TOKEN variables, it will automatically be entered for you when you download models from those sources. Each time you download a model, you will have the opportunity to enter a different token if you want."
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} COMFYUI_HUGGING_FACE_TOKEN "Enter your Hugging Face token (or leave blank)"
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} COMFYUI_CIVITAI_TOKEN "Enter your CIVITAI token (or leave blank)"
	@echo
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} COMFYUI_MODELS_HOST_PATH "If you want to save models in a specific directory on the host, enter the absolute path here, or leave blank to save models to the ComfyUI container's named Docker volume."
	@echo
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} COMFYUI_OUTPUT_HOST_PATH "If you want to save output files (e.g., images, video, audio) in a specific directory on the host, enter the absolute path here, or leave blank to save them to the ComfyUI container's named Docker volume. NOTE: This path on the host should be different than the path you use for the models."
	@echo
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} COMFYUI_MEM_LIMIT "Enter the maximum memory to be used by the Docker container (e.g., 32g), or leave blank for no limit."
	@echo
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} COMFYUI_MEMSWAP_LIMIT "Enter the maximum memory + swap the container may use before it gets OOM-killed (e.g., 32g), or leave blank for no limit."
	@echo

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
	@${BIN}/docker_compose_override ${ENV_FILE} project=:comfyui instance=@COMFYUI_INSTANCE traefik_host=@COMFYUI_TRAEFIK_HOST http_auth=COMFYUI_HTTP_AUTH http_auth_var=@COMFYUI_HTTP_AUTH ip_sourcerange=@COMFYUI_IP_SOURCERANGE oauth2=COMFYUI_OAUTH2 authorized_group=COMFYUI_OAUTH2_AUTHORIZED_GROUP enable_mtls_auth=COMFYUI_MTLS_AUTH mtls_authorized_certs=COMFYUI_MTLS_AUTHORIZED_CERTS compose_profile=COMFYUI_DOCKER_COMPOSE_PROFILES models_host_path=COMFYUI_MODELS_HOST_PATH output_host_path=COMFYUI_OUTPUT_HOST_PATH traefik_entrypoint=COMFYUI_TRAEFIK_ENTRYPOINT

.PHONY: shell # Enter container shell
shell:
	@make --no-print-directory docker-compose-shell SERVICE=comfyui-$$(${BIN}/dotenv -f ${ENV_FILE} get COMFYUI_DOCKER_COMPOSE_PROFILES)

.PHONY: install-hook
install-hook:
	@echo

.PHONY: install-hook-pre
install-hook-pre:
	@echo

.PHONY: add-models # Add model(s) into ComfyUI
add-models:
	@BIN="${BIN}" ENV_FILE="${ENV_FILE}" COMFYUI_HUGGING_FACE_TOKEN="${COMFYUI_HUGGING_FACE_TOKEN}" COMFYUI_CIVITAI_TOKEN="${COMFYUI_CIVITAI_TOKEN}" ./model-manager.sh

.PHONY: clear-output # Delete all generated output files (images, video, audio) from ComfyUI
clear-output:
	@CONTAINER="comfyui-comfyui-$$(${BIN}/dotenv -f ${ENV_FILE} get COMFYUI_DOCKER_COMPOSE_PROFILES)-1"; \
	output_count=$$(docker exec "$${CONTAINER}" sh -c 'find /ComfyUI/output -type f | wc -l' 2>/dev/null || echo 0); \
	output_size=$$(docker exec "$${CONTAINER}" sh -c 'du -sh /ComfyUI/output 2>/dev/null | cut -f1' || echo "unknown"); \
	echo "This will permanently delete all generated output files (images, video, audio) from the ComfyUI output directory."; \
	echo "Found $${output_count} file(s) in /ComfyUI/output ($${output_size})."; \
	${BIN}/confirm no "Do you want to delete all output files" "?" && \
	docker exec "$${CONTAINER}" sh -c 'find /ComfyUI/output -type f -delete && find /ComfyUI/output -mindepth 1 -type d -empty -delete' && \
	echo "All output files have been deleted."

.PHONY: clear-input # Delete all uploaded input files from ComfyUI
clear-input:
	@CONTAINER="comfyui-comfyui-$$(${BIN}/dotenv -f ${ENV_FILE} get COMFYUI_DOCKER_COMPOSE_PROFILES)-1"; \
	input_count=$$(docker exec "$${CONTAINER}" sh -c 'find /ComfyUI/input -type f | wc -l' 2>/dev/null || echo 0); \
	input_size=$$(docker exec "$${CONTAINER}" sh -c 'du -sh /ComfyUI/input 2>/dev/null | cut -f1' || echo "unknown"); \
	echo "This will permanently delete all uploaded input files from the ComfyUI input directory."; \
	echo "Found $${input_count} file(s) in /ComfyUI/input ($${input_size})."; \
	${BIN}/confirm no "Do you want to delete all input files" "?" && \
	docker exec "$${CONTAINER}" sh -c 'find /ComfyUI/input -type f -delete && find /ComfyUI/input -mindepth 1 -type d -empty -delete' && \
	echo "All input files have been deleted."

.PHONY: remove-model # Permanently delete a model from ComfyUI
remove-model:
	@choices="audio_encoders checkpoints clip clip_vision configs controlnet diffusers diffusion_models embeddings gligen hypernetworks ipadapter loras model_patches photomaker style_models text_encoders unet upscale_models vae vae_approx"; \
	model_type=$$("${BIN}/script-wizard" choose "What type of model are you removing?" $$choices --default "checkpoints"); \
	models=$$(docker exec "comfyui-comfyui-$$(${BIN}/dotenv -f ${ENV_FILE} get COMFYUI_DOCKER_COMPOSE_PROFILES)-1" ls /ComfyUI/models/$${model_type} 2>/dev/null); \
	if [ -z "$${models}" ]; then \
		echo "No models found in /ComfyUI/models/$${model_type}\n"; \
		exit 0; \
	fi; \
	selected_model=$$("${BIN}/script-wizard" choose "Which model do you want to remove?" $$models); \
	if [ -n "$${selected_model}" ]; then \
		echo "Removing /ComfyUI/models/$${model_type}/$${selected_model}"; \
docker exec -it "comfyui-comfyui-$$(${BIN}/dotenv -f ${ENV_FILE} get COMFYUI_DOCKER_COMPOSE_PROFILES)-1" rm -rf "/ComfyUI/models/$${model_type}/$${selected_model}"; \
	else \
		echo "No model selected, operation cancelled."; \
	fi
