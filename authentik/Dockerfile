# Blueprints are baked into the image. A bind mount of this directory
# is not present on a remote Docker host (the usual d.rymcg.tech
# layout is an SSH Docker context), so the worker would never see them.
ARG AUTHENTIK_IMAGE=ghcr.io/goauthentik/server:2026.8.7
FROM ${AUTHENTIK_IMAGE}

COPY blueprints/ /blueprints/custom/
