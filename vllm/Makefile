ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
#### This interactive configuration wizard creates the .env_{DOCKER_CONTEXT}_{INSTANCE} config file using .env-dist as the template:
#### reconfigure_ask asks the user a question to set the variable into the .env file, and with a provided default value.
#### reconfigure sets the value of a variable in the .env file without asking.
#### reconfigure_htpasswd will configure the HTTP Basic Authentication setting the var name and with a provided default value.
	@${BIN}/reconfigure_ask ${ENV_FILE} VLLM_TRAEFIK_HOST "Enter the vLLM domain name" vllm${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure ${ENV_FILE} VLLM_INSTANCE=$${instance:-default}
	@${BIN}/reconfigure_auth ${ENV_FILE} VLLM
	@echo ""
	@echo "Enter the processing engine to use: cuda (for nvidia GPUs) or rocm (for AMD GPUs)."
	@${BIN}/reconfigure_compose_profiles_choose ${ENV_FILE} cuda="Nvidia GPU" rocm="AMD GPU"
	@echo ""
	@${BIN}/reconfigure_ask ${ENV_FILE} VLLM_IMAGE "Enter the vLLM container image" vllm/vllm-openai:latest
	@echo ""
	@${BIN}/reconfigure_ask ${ENV_FILE} VLLM_MODEL "Enter the HuggingFace model to serve" Qwen/Qwen3-0.6B
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} VLLM_SERVED_MODEL_NAME "Enter a served model name alias (leave blank to use the model name as-is; required for Claude Code if model name contains '/')"
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} VLLM_MAX_MODEL_LEN "Enter the maximum context length (leave blank for model default)"
	@echo ""
	@echo "Tool/function calling requires a tool call parser matching your model's chat template."
	@echo "Common values: qwen3_coder, qwen3_xml, hermes, mistral, llama3_json, deepseek_v3, glm45, kimi_k2, pythonic"
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} VLLM_TOOL_CALL_PARSER "Enter the tool call parser (leave blank to disable tool calling)"
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} VLLM_REASONING_PARSER "Enter the reasoning parser for models with thinking tokens (leave blank to disable)"
	@echo ""
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} VLLM_HF_TOKEN "Enter your HuggingFace token for gated/private models (leave blank for public models)"
	@echo ""
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} VLLM_MODELS_HOST_PATH "If you want to save models in a specific directory on the host, enter the path here, or leave blank to save models to the vLLM container's named Docker volume."
	@echo
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} VLLM_MEM_LIMIT "Enter the maximum memory to be used by the Docker container (e.g., 32g), or leave blank for no limit."
	@echo
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} VLLM_MEMSWAP_LIMIT "Enter the maximum memory + swap the container may use before it gets OOM-killed (e.g., 32g), or leave blank for no limit."
	@echo
	@${BIN}/confirm $$([[ "$$(${BIN}/dotenv -f ${ENV_FILE} get VLLM_PUBLIC_ROUTE)" == "false" ]] && echo no || echo yes) "Publish vLLM through Traefik (no hides the API and requires an API token)" "?" && ( \
	    ${BIN}/reconfigure ${ENV_FILE} VLLM_PUBLIC_ROUTE=true \
	) || ( \
	    ${BIN}/reconfigure ${ENV_FILE} VLLM_PUBLIC_ROUTE=false \
	)
	@echo
	@if [[ "$$(${BIN}/dotenv -f ${ENV_FILE} get VLLM_PUBLIC_ROUTE)" == "false" ]]; then \
		echo "The public route is off, so vLLM must require VLLM_API_TOKEN."; \
		${BIN}/reconfigure_password ${ENV_FILE} VLLM_API_TOKEN 45; \
	else \
		${BIN}/confirm $$(test -n "$$(${BIN}/dotenv -f ${ENV_FILE} get VLLM_API_TOKEN)" && echo yes || echo no) "Do you want to require an API token to access this service" "?" && ( \
		    ${BIN}/reconfigure_password ${ENV_FILE} VLLM_API_TOKEN 45 \
		) || ( \
		    ${BIN}/reconfigure ${ENV_FILE} "VLLM_API_TOKEN=" \
		); \
	fi
	@echo
	@echo "To put Bifrost in front of this server, join a shared Docker network and set VLLM_PUBLIC_ROUTE=false."
	@echo "make config generates VLLM_API_TOKEN when the public route is off. --api-key is passed whenever that token is set."
	@ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} VLLM_BACKEND_NETWORK "Enter an external Docker network to join (for example llm-backends), or leave blank"
	@${BIN}/reconfigure_ask ${ENV_FILE} VLLM_BACKEND_ALIAS "Enter the DNS alias for this backend on that network" vllm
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
	@${BIN}/docker_compose_override ${ENV_FILE} project=:vllm instance=@VLLM_INSTANCE traefik_host=@VLLM_TRAEFIK_HOST http_auth=VLLM_HTTP_AUTH http_auth_var=@VLLM_HTTP_AUTH ip_sourcerange=@VLLM_IP_SOURCERANGE oauth2=VLLM_OAUTH2 authorized_group=VLLM_OAUTH2_AUTHORIZED_GROUP enable_mtls_auth=VLLM_MTLS_AUTH mtls_authorized_certs=VLLM_MTLS_AUTHORIZED_CERTS models_host_path=VLLM_MODELS_HOST_PATH compose_profile=VLLM_DOCKER_COMPOSE_PROFILES api_token=VLLM_API_TOKEN model=VLLM_MODEL served_model_name=VLLM_SERVED_MODEL_NAME max_model_len=VLLM_MAX_MODEL_LEN hf_token=VLLM_HF_TOKEN trust_remote_code=VLLM_TRUST_REMOTE_CODE enable_auto_tool_choice=VLLM_ENABLE_AUTO_TOOL_CHOICE tool_call_parser=VLLM_TOOL_CALL_PARSER reasoning_parser=VLLM_REASONING_PARSER enable_prefix_caching=VLLM_ENABLE_PREFIX_CACHING tensor_parallel_size=VLLM_TENSOR_PARALLEL_SIZE traefik_entrypoint=VLLM_TRAEFIK_ENTRYPOINT gpu_memory_utilization=VLLM_GPU_MEMORY_UTILIZATION speculative_config=VLLM_SPECULATIVE_CONFIG max_num_seqs=VLLM_MAX_NUM_SEQS public_route=VLLM_PUBLIC_ROUTE backend_network=VLLM_BACKEND_NETWORK backend_alias=VLLM_BACKEND_ALIAS

.PHONY: shell
shell:
	@make --no-print-directory docker-compose-shell SERVICE=vllm-$$(${BIN}/dotenv -f ${ENV_FILE} get VLLM_DOCKER_COMPOSE_PROFILES)

.PHONY: install-hook
install-hook:
	@echo

.PHONY: check-private-token # Refuse a private route that has no API token
check-private-token:
	@route="$$(${BIN}/dotenv -f ${ENV_FILE} get VLLM_PUBLIC_ROUTE 2>/dev/null || true)"; \
	case "$$route" in \
		false|0|no) \
			token="$$(${BIN}/dotenv -f ${ENV_FILE} get VLLM_API_TOKEN 2>/dev/null || true)"; \
			if [[ -z "$$token" ]]; then \
				echo "VLLM_PUBLIC_ROUTE is off but VLLM_API_TOKEN is empty." >&2; \
				echo "Set VLLM_API_TOKEN so vLLM rejects anonymous calls on the Docker network." >&2; \
				echo "Run make config, or: make reconfigure var=VLLM_API_TOKEN=..." >&2; \
				exit 1; \
			fi ;; \
	esac

.PHONY: ensure-network # Create VLLM_BACKEND_NETWORK when it is set and missing
ensure-network:
	@name="$$(${BIN}/dotenv -f ${ENV_FILE} get VLLM_BACKEND_NETWORK 2>/dev/null || true)"; \
	if [[ -n "$$name" ]]; then \
		docker network inspect "$$name" >/dev/null 2>&1 || docker network create "$$name" >/dev/null; \
		echo "Docker network $$name is present"; \
	fi

.PHONY: install-hook-pre
install-hook-pre: check-private-token ensure-network
