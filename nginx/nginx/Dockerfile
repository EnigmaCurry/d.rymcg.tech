ARG VERSION
ARG TEMPLATE=default.template.conf

FROM nginx:${VERSION} AS base
ARG TEMPLATE
COPY ${TEMPLATE} /tmp/default.template

# Single-site templates keep master's layout: /app/public, no extra
# entrypoint script, and envsubst of HOST only.
FROM base AS single-site
ARG HOST
RUN envsubst '$HOST' < /tmp/default.template > \
    /etc/nginx/conf.d/default.conf && \
    rm /tmp/default.template
ARG OWNER_UID=1000
ARG OWNER_GID=1000
RUN mkdir -p /app/public && \
    chown -R $OWNER_UID:$OWNER_GID /app
EXPOSE 80
WORKDIR /app
VOLUME /app

FROM single-site AS default.template.conf
FROM single-site AS php-fpm.template.conf

# Multi-site only: create /app/sites and /app/auth, and install the
# volume helper.
FROM base AS multi-site.template.conf
ARG HOST
COPY 40-ensure-sites-dir.sh /docker-entrypoint.d/40-ensure-sites-dir.sh
RUN chmod +x /docker-entrypoint.d/40-ensure-sites-dir.sh && \
    HOST_RE=$(printf '%s\n' "$HOST" | sed 's/[][\\.^$*+?{}|()]/\\&/g') && \
    export HOST HOST_RE && \
    envsubst '$HOST $HOST_RE' < /tmp/default.template > \
    /etc/nginx/conf.d/default.conf && \
    rm /tmp/default.template
ARG OWNER_UID=1000
ARG OWNER_GID=1000
RUN mkdir -p /app/sites /app/auth && \
    chown -R $OWNER_UID:$OWNER_GID /app
EXPOSE 80
WORKDIR /app
VOLUME /app

FROM ${TEMPLATE}
