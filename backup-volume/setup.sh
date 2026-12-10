#!/bin/bash

url_decode() {
    ## Percent-decode a URL component. Only valid %XX escapes are decoded;
    ## any other character (including '+', '%' and '\') is left untouched, so
    ## the input is never interpreted as a printf escape.
    local s="$1" out="" hex char
    while [[ "$s" == *%* ]]; do
        out+="${s%%\%*}"
        s="${s#*%}"
        hex="${s:0:2}"
        if [[ "$hex" =~ ^[0-9A-Fa-f]{2}$ ]]; then
            printf -v char "\\x${hex}"
            out+="${char}"
            s="${s:2}"
        else
            out+="%"
        fi
    done
    printf '%s' "${out}${s}"
}

url_param() {
    ## Print the value of query parameter $1 from the comma-separated URL list $2.
    ## Matches case-insensitively and stops at '&' or '#'. Prints nothing if absent.
    local name="$1" urls="$2" match
    match=$(printf '%s' "$urls" | grep -oiE "(^|[?&])${name}=[^&#]*" | head -n 1)
    match="${match#*=}"
    url_decode "${match}"
}

url_authority() {
    ## Print the authority (userinfo, host and port) of the first URL in $1.
    local urls="$1"
    [[ "$urls" =~ ^[a-zA-Z][a-zA-Z0-9+.-]*://([^/?#]*) ]] || return 0
    printf '%s' "${BASH_REMATCH[1]##*@}"
}

url_userinfo() {
    ## Print the raw userinfo (user:password) of the first URL in $1, if any.
    ## It is kept percent-encoded so credentials survive a round trip.
    local urls="$1" authority
    [[ "$urls" =~ ^[a-zA-Z][a-zA-Z0-9+.-]*://([^/?#]*) ]] || return 0
    authority="${BASH_REMATCH[1]}"
    [[ "$authority" == *@* ]] || return 0
    printf '%s' "${authority%@*}"
}

url_other_params() {
    ## Print the query parameters of the first URL in $1 except the ones this
    ## script writes (fromAddress, toAddresses, useStartTLS), verbatim, so
    ## settings such as `subject` or `fromname` are not lost on re-run.
    local urls="$1" query pair key out=""
    local -a pairs
    [[ "$urls" =~ ^[^?#]*\?([^#]*) ]] || return 0
    query="${BASH_REMATCH[1]}"
    IFS='&' read -ra pairs <<< "$query"
    for pair in "${pairs[@]}"; do
        [[ -n "$pair" ]] || continue
        key="${pair%%=*}"
        case "${key,,}" in
            fromaddress|toaddresses|usestarttls) continue ;;
        esac
        out+="${out:+&}${pair}"
    done
    printf '%s' "$out"
}

url_host() {
    ## Print the hostname of the first URL in $1, without userinfo or port.
    local authority
    authority=$(url_authority "$1")
    [[ -n "$authority" ]] || return 0
    if [[ "$authority" == \[* ]]; then
        ## IPv6 literal: [addr] or [addr]:port
        authority="${authority%%]*}"
        printf '%s' "${authority#[}"
    else
        printf '%s' "${authority%%:*}"
    fi
}

url_port() {
    ## Print the port of the first URL in $1, if it has one.
    local authority
    authority=$(url_authority "$1")
    [[ -n "$authority" ]] || return 0
    if [[ "$authority" == \[*\]:* ]]; then
        printf '%s' "${authority##*]:}"
    elif [[ "$authority" == *:* ]]; then
        printf '%s' "${authority##*:}"
    fi
}

url_encode_reserved() {
    ## Percent-encode characters that would break the comma-separated URL list
    ## or the query string when a value is interpolated into a notification URL.
    ## A raw ';' makes Go's net/url drop the whole query parameter (since Go
    ## 1.17), and shoutrrr only splits recipients on ',', so treat ';' as a
    ## recipient separator.
    local s="$1"
    s="${s//%/%25}"
    s="${s//&/%26}"
    s="${s//#/%23}"
    s="${s//;/,}"
    s="${s//,/%2C}"
    s="${s//+/%2B}"
    printf '%s' "$s"
}

configure_backups() {
    IFS=',' read -ra BACKUP_VOLUMES <<< "$(${BIN}/dotenv -f ${ENV_FILE} get BACKUP_VOLUMES)"    
    BACKUP_VOLUMES=$(array_to_json "${BACKUP_VOLUMES[@]}")
    readarray -t SELECTED_BACKUPS < <(wizard select --default "$BACKUP_VOLUMES" "Select all the volumes to backup" $(docker volume ls -q | grep "_"))
    ${BIN}/reconfigure ${ENV_FILE} BACKUP_VOLUMES="$(array_join "," "${SELECTED_BACKUPS[@]}")"
}

configure_cron() {
   	echo
	echo "# A cron expression represents a set of times, using 5 or 6 space-separated fields."
	echo "#"
	echo "# Field name   | Mandatory? | Allowed values  | Allowed special characters"
	echo "# ----------   | ---------- | --------------  | --------------------------"
	echo "# Seconds      | No         | 0-59            | * / , -"
	echo "# Minutes      | Yes        | 0-59            | * / , -"
	echo "# Hours        | Yes        | 0-23            | * / , -"
	echo "# Day of month | Yes        | 1-31            | * / , - ?"
	echo "# Month        | Yes        | 1-12 or JAN-DEC | * / , -"
	echo "# Day of week  | Yes        | 0-6 or SUN-SAT  | * / , - ?"
	echo "#"
	echo "# Month and Day-of-week field values are case insensitive."
	echo "# \"SUN\", \"Sun\", and \"sun\" are equally accepted."
	echo "# If no value is set, \`@daily\` will be used."
	echo "# If you do not want the cron to ever run, use \`0 0 5 31 2 ?\`."
	echo
	${BIN}/reconfigure_ask ${ENV_FILE} BACKUP_CRON_EXPRESSION "Enter the cron expression"
	echo
	${BIN}/reconfigure_ask ${ENV_FILE} BACKUP_RETENTION_DAYS "Rotate backups older than how many days?"
}

configure_staging() {
    echo
    echo "# The backup is written as a compressed tar file to /tmp inside the container"
    echo "# before it is uploaded. By default that is the container's writable layer,"
    echo "# which lives on the Docker data root disk. You may instead bind-mount a"
    echo "# directory from the Docker host at /tmp, on a disk with room for the whole"
    echo "# archive (twice the archive size if you use GPG encryption)."
    echo "#"
    echo "# The directory must already exist on the Docker host, and must be on the"
    echo "# mounted disk: 'make install' refuses to start the container otherwise, so"
    echo "# the archive cannot silently land on the Docker root disk. A directory that"
    echo "# exists but whose disk is not mounted is NOT detected, so verify it with"
    echo "# 'df' on the Docker host. Create it root-owned and private (the archive is"
    echo "# plaintext until it is encrypted), and use one directory per instance:"
    echo "#   install -d -m 0700 -o root -g root /path/to/staging"
    echo
    ## Blank, or an absolute path. No '~' (it would expand on the workstation,
    ## not the Docker host), no ':' (the mount separator), no '$' (compose
    ## would interpolate it), and no '"' or '\' (YAML string escapes):
    ALLOW_BLANK=1 ${BIN}/reconfigure_ask_validate_regex ${ENV_FILE} BACKUP_TMP_HOST_PATH "Enter an absolute host directory to use for staging (blank to use the container's own /tmp)" - '^(/[^:$"\\]+)?$'
}

configure_remote() {
    DEFAULT=$(${BIN}/dotenv -f ${ENV_FILE} get BACKUP_STORAGE_TYPE)
    CHOSEN=$(wizard choose --default "${DEFAULT}" "Which remote storage do you want to use?" "s3" "ssh" "webdav" "azure" "dropbox" "local")
    ${BIN}/reconfigure ${ENV_FILE} BACKUP_STORAGE_TYPE="${CHOSEN}"
    case "$CHOSEN" in
        "s3")
            unconfigure_ssh
            unconfigure_azure
            unconfigure_dropbox
            unconfigure_webdav
            configure_s3
            configure_local_archive
            ;;
        "ssh")
            unconfigure_s3
            unconfigure_azure
            unconfigure_dropbox
            unconfigure_webdav
            configure_ssh
            configure_local_archive
            ;;
        "webdav")
            unconfigure_s3
            unconfigure_azure
            unconfigure_dropbox
            unconfigure_ssh
            configure_webdav
            configure_local_archive
            ;;
        "azure")
            unconfigure_s3
            unconfigure_ssh
            unconfigure_dropbox
            unconfigure_webdav
            configure_azure
            configure_local_archive
            ;;
        "dropbox")
            unconfigure_s3
            unconfigure_ssh
            unconfigure_azure
            unconfigure_webdav
            configure_dropbox
            configure_local_archive
            ;;
        "local")
            unconfigure_s3
            unconfigure_ssh
            unconfigure_azure
            unconfigure_webdav
            unconfigure_dropbox
            ${BIN}/reconfigure ${ENV_FILE} BACKUP_ARCHIVE=/archive
            ;;
        *)
            fault "Invalid choice."
            ;;
    esac
}

configure_local_archive() {
    echo
    BACKUP_ARCHIVE=$(${BIN}/dotenv -f ${ENV_FILE} get BACKUP_ARCHIVE)
    ${BIN}/confirm $(test -z "${BACKUP_ARCHIVE}" && echo no || echo yes) "Do you want to keep a local backup in addition to the remote one" "?" && ${BIN}/reconfigure ${ENV_FILE} BACKUP_ARCHIVE=/archive || ${BIN}/reconfigure ${ENV_FILE} BACKUP_ARCHIVE=""
}

unconfigure_s3() {
    echo "Unconfiguring S3 ..."
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_AWS_ENDPOINT
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_AWS_S3_BUCKET_NAME
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_AWS_ACCESS_KEY_ID
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_AWS_SECRET_ACCESS_KEY
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_AWS_S3_PATH
}

unconfigure_ssh() {
    echo "Unconfiguring SSH ..."
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_SSH_HOST_NAME
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_SSH_PORT
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_SSH_USER
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_SSH_REMOTE_PATH
}

unconfigure_azure() {
    echo "Unconfiguring Azure ..."
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_AZURE_STORAGE_CONTAINER_NAME
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_AZURE_STORAGE_ACCOUNT_NAME
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_AZURE_STORAGE_PRIMARY_ACCOUNT_KEY
}

unconfigure_dropbox() {
    echo "Unconfiguring Dropbox ..."
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_DROPBOX_REFRESH_TOKEN
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_DROPBOX_APP_KEY
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_DROPBOX_APP_SECRET
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_DROPBOX_REMOTE_PATH
}

unconfigure_webdav() {
    echo "Unconfiguring WebDAV ..."
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_WEBDAV_URL
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_WEBDAV_PATH
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_WEBDAV_USERNAME
    ${BIN}/reconfigure_dist ${ENV_FILE} BACKUP_WEBDAV_PASSWORD
}


configure_s3() {
    echo
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_AWS_ENDPOINT "Enter the S3 endpoint (e.g., s3.example.com)" 
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_AWS_S3_BUCKET_NAME "Enter the S3 bucket name (e.g., my-bucket)"
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_AWS_ACCESS_KEY_ID "Enter the S3 access key id (e.g., my-access-key)"
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_AWS_SECRET_ACCESS_KEY "Enter the S3 secret access key"
	ALLOW_BLANK=1 ${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_AWS_S3_PATH "Choose a directory inside the bucket (blank for root)"
}

configure_ssh() {
    echo
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_SSH_HOST_NAME "Enter the SSH hostname (e.g., ssh.example.com)" 
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_SSH_PORT "Enter the SSH port" 22
    ${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_SSH_USER "Enter the SSH user"
    ${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_SSH_REMOTE_PATH "Enter the SSH remote path"
}

configure_webdav() {
    echo
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_WEBDAV_URL "Enter the WebDAV URL (e.g., dav.example.com)" 
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_WEBDAV_PATH "Enter the WebDAV path" 
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_WEBDAV_USERNAME "Enter the WebDAV username" 
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_WEBDAV_PASSWORD "Enter the WebDAV password" 
}


configure_dropbox() {
    echo
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_DROPBOX_REFRESH_TOKEN "Enter the Dropbox refresh token" 
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_DROPBOX_APP_KEY "Enter the Dropbox app key" 
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_DROPBOX_APP_SECRET "Enter the Dropbox app secret" 
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_DROPBOX_REMOTE_PATH "Enter the Dropbox remote path" 
}

configure_azure() {
    echo
	${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_AZURE_STORAGE_CONTAINER_NAME "Enter the Azure storage container name"
    ${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_AZURE_STORAGE_ACCOUNT_NAME "Enter the Azure storage account name"
    ${BIN}/reconfigure_ask ${ENV_FILE} \
          BACKUP_AZURE_STORAGE_PRIMARY_ACCOUNT_KEY "Enter the Azure storage primary account key"
}

configure_notifications() {
    echo
    DEFAULT=$(${BIN}/dotenv -f ${ENV_FILE} get BACKUP_NOTIFICATION_TYPE)
    CHOSEN=$(wizard choose --default "${DEFAULT}" "Do you want to receive notifications for backup failure?" "No." "Yes, via email." "Yes, via webhook.")
    ${BIN}/reconfigure ${ENV_FILE} "BACKUP_NOTIFICATION_TYPE=${CHOSEN}"
    case "$CHOSEN" in
        "No.")
            ${BIN}/reconfigure ${ENV_FILE} "BACKUP_NOTIFICATION_URLS="
            ;;
        "Yes, via email.")
            ROOT_DOMAIN=$(${BIN}/dotenv -f ${ROOT_DIR}/${ROOT_ENV} get ROOT_DOMAIN)
            NOTIFICATION_URLS=$(${BIN}/dotenv -f ${ENV_FILE} get BACKUP_NOTIFICATION_URLS)
            SENDER_DEFAULT=$(url_param fromAddress "${NOTIFICATION_URLS}")
            RECIPIENT_DEFAULT=$(url_param toAddresses "${NOTIFICATION_URLS}")
            ## If the current config has no email URL, fall back to this
            ## instance's address on ROOT_DOMAIN for the sender, and to a plain
            ## example for the recipient:
            SENDER_DEFAULT=${SENDER_DEFAULT:-${PROJECT_INSTANCE//_/\-}@${ROOT_DOMAIN}}
            RECIPIENT_DEFAULT=${RECIPIENT_DEFAULT:-recipient@example.com}

            ## Carry over the credentials and any other query parameters from
            ## an existing SMTP URL. The backup runner maps the URL userinfo to
            ## the SMTP username and password, and settings such as `subject`
            ## or `fromname` must not be lost on re-run:
            SMTP_USERINFO=""
            SMTP_EXTRA_PARAMS=""
            if [[ "${NOTIFICATION_URLS}" == smtp://* ]]; then
                SMTP_USERINFO=$(url_userinfo "${NOTIFICATION_URLS}")
                SMTP_EXTRA_PARAMS=$(url_other_params "${NOTIFICATION_URLS}")
            fi

            USE_POSTFIX_RELAY=$(${BIN}/dotenv -f ${ENV_FILE} get BACKUP_NOTIFICATION_USE_POSTFIX_RELAY)
            if [[ "${USE_POSTFIX_RELAY,,}" == "true" ]]; then
                ## The backup container joins the relay's external Docker
                ## network, so the relay is always reached by container name.
                ## STARTTLS is disabled because the relay only has a
                ## self-signed certificate, which certificate verification
                ## would reject. The relay needs no credentials.
                SMTP_HOST=postfix-relay-postfix-relay-1
                SMTP_PORT=587
                SMTP_USERINFO=""
                USE_STARTTLS=false
                echo "Sending notifications through the postfix-relay service on ${SMTP_HOST}:${SMTP_PORT}"
            else
                SMTP_HOST_DEFAULT=""
                SMTP_PORT_DEFAULT=""
                USE_STARTTLS_DEFAULT=""
                ## Reuse the host, port and STARTTLS setting from an existing
                ## SMTP URL, if any:
                if [[ "${NOTIFICATION_URLS}" == smtp://* ]]; then
                    SMTP_HOST_DEFAULT=$(url_host "${NOTIFICATION_URLS}")
                    SMTP_PORT_DEFAULT=$(url_port "${NOTIFICATION_URLS}")
                    USE_STARTTLS_DEFAULT=$(url_param useStartTLS "${NOTIFICATION_URLS}")
                fi
                ## The relay's container name does not resolve unless the
                ## relay network is enabled, so don't offer it as a default.
                if [[ "${SMTP_HOST_DEFAULT}" == "postfix-relay-postfix-relay-1" ]]; then
                    SMTP_HOST_DEFAULT=""
                fi
                SMTP_PORT_DEFAULT=${SMTP_PORT_DEFAULT:-587}
                ask_no_blank "Enter the SMTP server hostname or IP address" SMTP_HOST "${SMTP_HOST_DEFAULT}"
                while true; do
                    ask_no_blank "Enter the SMTP server port" SMTP_PORT "${SMTP_PORT_DEFAULT}"
                    if [[ "${SMTP_PORT}" =~ ^[0-9]+$ ]]; then
                        break
                    fi
                    echo "The port must be a number."
                done
                if ${BIN}/confirm "${USE_STARTTLS_DEFAULT:-true}" "Use STARTTLS when connecting to the SMTP server" "?"; then
                    USE_STARTTLS=true
                else
                    USE_STARTTLS=false
                fi
            fi
            ## Bracket an IPv6 literal so it is a valid URL authority:
            SMTP_HOST_URL="${SMTP_HOST}"
            if [[ "${SMTP_HOST_URL}" == *:* && "${SMTP_HOST_URL}" != \[* ]]; then
                SMTP_HOST_URL="[${SMTP_HOST_URL}]"
            fi
            SMTP_AUTHORITY=""
            if [[ -n "${SMTP_USERINFO}" ]]; then
                SMTP_AUTHORITY="${SMTP_USERINFO}@"
            fi
            ask_no_blank "Enter the sender email address" SENDER_ADDRESS "${SENDER_DEFAULT}"
            ask_no_blank "Enter the recipient email address (comma-separated for multiple)" RECIPIENT_ADDRESS "${RECIPIENT_DEFAULT}"
            SMTP_URL="smtp://${SMTP_AUTHORITY}${SMTP_HOST_URL}:${SMTP_PORT}/?fromAddress=$(url_encode_reserved "${SENDER_ADDRESS}")&toAddresses=$(url_encode_reserved "${RECIPIENT_ADDRESS}")&useStartTLS=${USE_STARTTLS}"
            if [[ -n "${SMTP_EXTRA_PARAMS}" ]]; then
                SMTP_URL+="&${SMTP_EXTRA_PARAMS}"
            fi
            ${BIN}/reconfigure ${ENV_FILE} "BACKUP_NOTIFICATION_URLS=${SMTP_URL}"
            ;;
        "Yes, via webhook.")
            ask_no_blank "Enter the webhook URL" WEBHOOK_URL
            if [[ "$WEBHOOK_URL" != */ ]]; then
                WEBHOOK_URL="$WEBHOOK_URL/"
            fi
            WEBHOOK_URL="generic://${WEBHOOK_URL#https://}?template=json"
            ${BIN}/reconfigure ${ENV_FILE} "BACKUP_NOTIFICATION_URLS=${WEBHOOK_URL}"
            ;;
        *)
            fault "Invalid choice."
            ;;
    esac
}

setup() {
    source ../_scripts/funcs.sh
    set -e
    check_var ROOT_DIR ENV_FILE PROJECT_INSTANCE ROOT_ENV
    configure_backups
    configure_cron
    configure_staging
    configure_remote
    configure_notifications
}

setup
