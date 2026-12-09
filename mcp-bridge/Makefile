ROOT_DIR = ..
include ${ROOT_DIR}/_scripts/Makefile.projects
include ${ROOT_DIR}/_scripts/Makefile.instance

.PHONY: config-hook
config-hook:
#### This interactive configuration wizard creates the .env_{DOCKER_CONTEXT}_{INSTANCE} config file using .env-dist as the template.
	@${BIN}/reconfigure_ask ${ENV_FILE} MCP_BRIDGE_TRAEFIK_HOST "Enter the mcp-bridge domain name" mcp-bridge${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}
	@${BIN}/reconfigure_ask ${ENV_FILE} MCP_BRIDGE_ALLOWED_ORIGINS "Enter allowed page origins (comma-separated, no wildcard)" https://pages.example.com
	@${BIN}/reconfigure ${ENV_FILE} MCP_BRIDGE_INSTANCE=$${instance:-default}
	@${BIN}/reconfigure_auth ${ENV_FILE} MCP_BRIDGE
	@echo ""
	@echo "Leave HTTP auth, OAuth2, and mTLS off. MCP agents cannot log in through them."

.PHONY: override-hook
override-hook:
	@${BIN}/docker_compose_override ${ENV_FILE} project=:mcp-bridge instance=@MCP_BRIDGE_INSTANCE traefik_host=@MCP_BRIDGE_TRAEFIK_HOST http_auth=MCP_BRIDGE_HTTP_AUTH http_auth_var=@MCP_BRIDGE_HTTP_AUTH ip_sourcerange=@MCP_BRIDGE_IP_SOURCERANGE oauth2=MCP_BRIDGE_OAUTH2 authorized_group=MCP_BRIDGE_OAUTH2_AUTHORIZED_GROUP enable_mtls_auth=MCP_BRIDGE_MTLS_AUTH mtls_authorized_certs=MCP_BRIDGE_MTLS_AUTHORIZED_CERTS homepage_labels_enable=MCP_BRIDGE_HOMEPAGE_LABELS_ENABLE homepage_group_mcp_bridge=MCP_BRIDGE_HOMEPAGE_GROUP_MCP_BRIDGE homepage_name_mcp_bridge=MCP_BRIDGE_HOMEPAGE_NAME_MCP_BRIDGE homepage_icon_mcp_bridge=MCP_BRIDGE_HOMEPAGE_ICON_MCP_BRIDGE homepage_description_mcp_bridge=MCP_BRIDGE_HOMEPAGE_DESCRIPTION_MCP_BRIDGE homepage_show_stats_mcp_bridge=MCP_BRIDGE_HOMEPAGE_SHOW_STATS_MCP_BRIDGE traefik_entrypoint=MCP_BRIDGE_TRAEFIK_ENTRYPOINT ratelimit_average=MCP_BRIDGE_RATELIMIT_AVERAGE ratelimit_burst=MCP_BRIDGE_RATELIMIT_BURST inflight_max=MCP_BRIDGE_INFLIGHT_MAX max_body_bytes=MCP_BRIDGE_MAX_BODY_BYTES hosted=MCP_BRIDGE_HOSTED_POOL

.PHONY: build-image # Build the local scratch image (no registry push)
build-image:
	docker compose build mcp-bridge

.PHONY: test # Run Go unit tests and the end-to-end bridge test
test:
	go test ./...

.PHONY: test-e2e # Run the fake-page / fake-agent end-to-end test verbosely
test-e2e:
	go test -count=1 -timeout 180s -v ./e2e

.PHONY: test-client # Run the TypeScript client library tests
test-client:
	cd client && npm install && npm test

.PHONY: keygen # Write invite.key and print the public key
keygen:
	go run ./cmd/mcp-bridge keygen -out $${key:-invite.key}

.PHONY: mint-invite # Mint a signed invite. Example: make mint-invite app=synth budget=50k ttl=7d
mint-invite:
	go run ./cmd/mcp-bridge mint-invite -key $${key:-invite.key} -app $(app) -profile $${profile:-default} -budget $${budget:-} -turns $${turns:-0} -minutes $${minutes:-0} -ttl $${ttl:-7d} -redemptions $${redemptions:-1}

.PHONY: revoke-invite # Revoke a jti in the hosted ledger. Example: make revoke-invite jti=... db=/path/hosted.db
revoke-invite:
	go run ./cmd/mcp-bridge revoke-invite -db $(db) -jti $(jti) -reason "$${reason:-}"

.PHONY: hash-secret # Print the SHA-256 hex of a worker secret. Example: make hash-secret secret=...
hash-secret:
	go run ./cmd/mcp-bridge hash-secret -secret $(secret)

.PHONY: shell
shell:
	@make --no-print-directory docker-compose-shell SERVICE=mcp-bridge

.PHONY: install-hook
install-hook:
	@echo

.PHONY: install-hook-pre
install-hook-pre:
	@echo
