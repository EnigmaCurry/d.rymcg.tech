## Trust extra CAs (Let's Encrypt staging, Step-CA) for Forgejo's outbound
## OIDC discovery and token requests. The runtime image stays the rootless
## Forgejo image; only the CA bundle changes.
ARG FORGEJO_IMAGE=code.forgejo.org/forgejo/forgejo:17.0.1-rootless

FROM alpine:3 AS cas
RUN apk add --no-cache curl ca-certificates
ARG EXTRA_CA_CERT_URLS
RUN set -eu; mkdir -p /extra; : >/extra/extra.pem; \
    for url in $(printf '%s' "${EXTRA_CA_CERT_URLS}" | tr ',' ' '); do \
      [ -n "${url}" ] || continue; \
      curl -fsSL "${url}" >> /extra/extra.pem; \
      printf '\n' >> /extra/extra.pem; \
    done

FROM ${FORGEJO_IMAGE}
USER root
COPY --from=cas /extra/extra.pem /tmp/extra-cas.pem
RUN if [ -s /tmp/extra-cas.pem ]; then \
      mkdir -p /etc/ssl/certs; \
      touch /etc/ssl/certs/ca-certificates.crt; \
      cat /tmp/extra-cas.pem >> /etc/ssl/certs/ca-certificates.crt; \
    fi; \
    rm -f /tmp/extra-cas.pem
USER git
