ARG VERSION
FROM nginx:${VERSION}
ARG TEMPLATE
COPY ${TEMPLATE} /tmp/default.template
COPY 40-ensure-sites-dir.sh /docker-entrypoint.d/40-ensure-sites-dir.sh
# Create the default nginx config from the template:
# envsubst only replaces the explicit vars specified here as a comma separated list:
ARG HOST
RUN chmod +x /docker-entrypoint.d/40-ensure-sites-dir.sh && \
    HOST_RE=$(printf '%s\n' "$HOST" | sed 's/[][\\.^$*+?{}|()]/\\&/g') && \
    export HOST HOST_RE && \
    envsubst '$HOST $HOST_RE' < /tmp/default.template > \
    /etc/nginx/conf.d/default.conf && \
    rm /tmp/default.template
ARG OWNER_UID=1000
ARG OWNER_GID=1000
RUN mkdir -p /app/public /app/sites && \
    chown -R $OWNER_UID:$OWNER_GID /app
EXPOSE 80
WORKDIR /app
VOLUME /app
