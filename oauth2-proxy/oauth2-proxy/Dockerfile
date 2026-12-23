## Official prebuilt multi-arch image. quay.io/oauth2-proxy/oauth2-proxy:v7.15.6
## is distroless static nonroot: /bin/oauth2-proxy ( /bin -> usr/bin ),
## ENTRYPOINT ["/bin/oauth2-proxy"], USER 65532, and
## SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt.
## Compose defaults this from OAUTH2_PROXY_IMAGE, or from
## OAUTH2_PROXY_VERSION when an older env file has no IMAGE line.
ARG OAUTH2_PROXY_IMAGE=quay.io/oauth2-proxy/oauth2-proxy:v7.15.6

# Add root TLS trust store for Step-CA (optional)
## Build Step-CA certificate store:
FROM alpine:3 AS step_ca
ARG STEP_CA_ENABLED STEP_CA_ENDPOINT STEP_CA_FINGERPRINT STEP_CA_ZERO_CERTS
RUN apk add -U step-cli ca-certificates curl
RUN ([[ "$STEP_CA_ENABLED" == "true" ]] && \
    step ca bootstrap --ca-url "${STEP_CA_ENDPOINT}" --fingerprint "${STEP_CA_FINGERPRINT}")  || true
RUN ([[ "$STEP_CA_ENABLED" == "true" ]] && [[ "$STEP_CA_ZERO_CERTS" == "true" ]] && \
    cat /root/.step/certs/root_ca.crt > /etc/ssl/certs/ca-certificates.crt) || true
RUN ([[ "$STEP_CA_ENABLED" == "true" ]] && [[ "$STEP_CA_ZERO_CERTS" != "true" ]] && \
    cat /root/.step/certs/root_ca.crt >> /etc/ssl/certs/ca-certificates.crt) || true
## Extra trusted root CAs (optional): a comma-separated list of PEM URLs,
## e.g. the Let's Encrypt staging roots, so Authentik or Forgejo with a staging
## certificate can be used as the OIDC provider:
ARG EXTRA_CA_CERT_URLS
RUN set -e; for url in $(echo "${EXTRA_CA_CERT_URLS}" | tr "," " "); do \
      echo "Adding extra CA: ${url}"; \
      curl -fsSL "${url}" >> /etc/ssl/certs/ca-certificates.crt; \
      echo >> /etc/ssl/certs/ca-certificates.crt; \
    done

FROM ${OAUTH2_PROXY_IMAGE}
## Overlay the CA bundle built above. COPY writes as root even though the
## official image runs as USER 65532. docker cp of this path still works
## for inspecting trusted CAs; the image has no shell.
COPY --from=step_ca /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
