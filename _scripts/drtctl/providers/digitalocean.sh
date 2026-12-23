#!/bin/bash
## DigitalOcean provider for drtctl. Sourced by lib/common.sh provider_load.
## DNS, the droplet, the firewall, and Spaces key/bucket teardown live here.
## The shared cloud-init template is lib/cloud-init.yaml.

# shellcheck disable=SC2034
PROVIDER_CONFIG_KEYS=(DO_DNS_ZONE DO_SUBDOMAIN DO_REGION DO_SIZE DO_IMAGE
                      DO_BACKUP_WEEKDAY DO_BACKUP_HOUR DO_BACKUPS)
PROVIDER_STATE_KEYS=(DO_TAG DO_DROPLET_ID DO_FIREWALL_ID DO_BOT_KEY_ID
                     DO_USER_KEY_ID DO_DNS_RECORD_IDS DO_SPACES_KEY_ID)

provider_init_args() {
    PROVIDER_ARG_SHIFT=0
    case "$1" in
        --domain|--dns-zone) DO_DNS_ZONE="${2,,}"; PROVIDER_ARG_SHIFT=2 ;;
        --subdomain) DO_SUBDOMAIN="${2,,}"; PROVIDER_ARG_SHIFT=2 ;;
        --region) DO_REGION="$2"; PROVIDER_ARG_SHIFT=2 ;;
        --size) DO_SIZE="$2"; PROVIDER_ARG_SHIFT=2 ;;
        --image) DO_IMAGE="$2"; PROVIDER_ARG_SHIFT=2 ;;
        --backup-weekday) DO_BACKUP_WEEKDAY="${2^^}"; PROVIDER_ARG_SHIFT=2 ;;
        --backup-hour) DO_BACKUP_HOUR="$2"; PROVIDER_ARG_SHIFT=2 ;;
        --backup-window)
            DO_BACKUP_WEEKDAY="${2%%:*}"; DO_BACKUP_WEEKDAY="${DO_BACKUP_WEEKDAY^^}"
            DO_BACKUP_HOUR="${2##*:}"; PROVIDER_ARG_SHIFT=2 ;;
        --backups)
            case "${2,,}" in
                true|yes|1|weekly) DO_BACKUPS=true ;;
                false|no|0|off) DO_BACKUPS=false ;;
                *) fault "Bad --backups (true or false): $2" ;;
            esac
            PROVIDER_ARG_SHIFT=2 ;;
        --spaces-bucket) S3_BUCKET="$2"; PROVIDER_ARG_SHIFT=2 ;;
        --spaces-region) S3_REGION="$2"; S3_ENDPOINT="https://${2}.digitaloceanspaces.com"; PROVIDER_ARG_SHIFT=2 ;;
        *) return 1 ;;
    esac
    return 0
}

provider_init_validate() {
    DO_REGION="${DO_REGION:-nyc3}"
    DO_SIZE="${DO_SIZE:-s-2vcpu-4gb}"
    DO_IMAGE="${DO_IMAGE:-debian-13-x64}"
    DO_BACKUP_WEEKDAY="${DO_BACKUP_WEEKDAY:-SUN}"
    DO_BACKUP_HOUR="${DO_BACKUP_HOUR:-4}"
    DO_BACKUPS="${DO_BACKUPS:-true}"
    DO_TAG="${DO_TAG:-drtctl:${NAME}}"
    [[ -z "${DO_DNS_ZONE:-}" || "${DO_DNS_ZONE}" =~ ^[a-z0-9.-]+\.[a-z]{2,}$ ]] \
        || fault "Bad --domain: ${DO_DNS_ZONE}"
    [[ -z "${DO_SUBDOMAIN:-}" || "${DO_SUBDOMAIN}" == "@" || "${DO_SUBDOMAIN}" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] \
        || fault "Bad --subdomain (one DNS label, or @): ${DO_SUBDOMAIN}"
    [[ "${DO_BACKUP_WEEKDAY}" =~ ^(SUN|MON|TUE|WED|THU|FRI|SAT)$ ]] || fault "Bad --backup-weekday"
    [[ "${DO_BACKUP_HOUR}" =~ ^(0|4|8|12|16|20)$ ]] || fault "--backup-hour must be one of 0 4 8 12 16 20 (UTC)"
    if [[ -n "${DO_DNS_ZONE:-}" ]]; then
        if [[ "${DO_SUBDOMAIN:-@}" == "@" || -z "${DO_SUBDOMAIN:-}" ]]; then
            ROOT_DOMAIN="${DO_DNS_ZONE}"
        else
            ROOT_DOMAIN="${DO_SUBDOMAIN}.${DO_DNS_ZONE}"
        fi
    fi
    if [[ -n "${S3_REGION:-}" && -z "${S3_ENDPOINT:-}" ]]; then
        S3_ENDPOINT="https://${S3_REGION}.digitaloceanspaces.com"
    fi
}

provider_acme_hostmaster() { echo "${DO_DNS_ZONE:-${ROOT_DOMAIN}}"; }
provider_dns_zone() { echo "${DO_DNS_ZONE:-}"; }

provider_print_missing() {
    local missing=()
    [[ -n "${DO_DNS_ZONE:-}" ]] || missing+=(--domain)
    [[ -n "${DO_SUBDOMAIN:-}" ]] || missing+=("--subdomain (or @)")
    if (( ${#missing[@]} )); then echo "Still needed before up-infra: ${missing[*]}"; fi
}

do_rel_name() {
    local label="$1"
    if [[ "${DO_SUBDOMAIN:-@}" == "@" || -z "${DO_SUBDOMAIN:-}" ]]; then echo "${label}"; else
        if [[ "${label}" == "@" ]]; then echo "${DO_SUBDOMAIN}"; else echo "${label}.${DO_SUBDOMAIN}"; fi
    fi
}
do_fw_name() { echo "drtctl-${NAME}-fw"; }

need_doctl() {
    is_dry && return 0
    command -v doctl >/dev/null || fault "doctl not found."
    doctl account get >/dev/null 2>&1 || fault "doctl is not authenticated (DIGITALOCEAN_ACCESS_TOKEN)."
}

do_record_dns_id() { list_add DO_DNS_RECORD_IDS "$1"; save_inventory; }

provider_dns_record() {
    local rtype="$1" rname="$2" rdata="$3" ttl="${4:-300}" line id existing
    [[ -n "${DO_DNS_ZONE:-}" ]] || fault "No DigitalOcean DNS zone (init --domain)."
    if is_dry; then
        echo "DRY-RUN DNS ensure ${rtype} ${rname}.${DO_DNS_ZONE} -> ${rdata} (ttl ${ttl})" >&2
        rw doctl compute domain records create "${DO_DNS_ZONE}" --record-type "${rtype}" \
           --record-name "${rname}" --record-data "${rdata}" --record-ttl "${ttl}" --format ID --no-header
        return 0
    fi
    line=$(doctl compute domain records list "${DO_DNS_ZONE}" --format ID,Type,Name,Data --no-header \
               | awk -v t="${rtype}" -v n="${rname}" '$2==t && $3==n && !done {print; done=1}')
    if [[ -n "${line}" ]]; then
        id=$(awk '{print $1}' <<< "${line}"); existing=$(awk '{print $4}' <<< "${line}")
        if [[ "${existing%.}" == "${rdata%.}" ]]; then
            echo "DNS ${rtype} ${rname} -> ${rdata} (exists, id ${id})"; do_record_dns_id "${id}"; return 0
        fi
        echo "DNS ${rtype} ${rname} -> ${rdata} (updating id ${id}, was ${existing})"
        rw doctl compute domain records update "${DO_DNS_ZONE}" --record-id "${id}" --record-type "${rtype}" \
           --record-name "${rname}" --record-data "${rdata}" --record-ttl "${ttl}" > /dev/null
        do_record_dns_id "${id}"; return 0
    fi
    echo "DNS ${rtype} ${rname} -> ${rdata} (creating)"
    id=$(rw doctl compute domain records create "${DO_DNS_ZONE}" --record-type "${rtype}" \
             --record-name "${rname}" --record-data "${rdata}" --record-ttl "${ttl}" --format ID --no-header)
    do_record_dns_id "${id}"
}

do_ensure_ssh_key() {
    local var="$1" label="$2" pubfile="$3" fpr id
    if is_dry; then
        printf -v "${var}" '%s' "${DRY_ID}"
        rw doctl compute ssh-key import "${label}" --public-key-file "${pubfile}" --format ID --no-header
        return 0
    fi
    fpr=$(md5_fpr "${pubfile}")
    id=$(doctl compute ssh-key list --format ID,FingerPrint --no-header | awk -v f="${fpr}" '$2==f {print $1; exit}')
    if [[ -n "${id}" ]]; then echo "SSH key ${label}: reusing id ${id} (fingerprint ${fpr})"
    else id=$(rw doctl compute ssh-key import "${label}" --public-key-file "${pubfile}" --format ID --no-header); fi
    printf -v "${var}" '%s' "${id}"
    save_inventory
}

do_render_cloud_init() {
    local out="$1" botpub line indent
    botpub=$(awk '{print $1, $2}' "$(bot_key).pub")
    while IFS= read -r line || [[ -n "${line}" ]]; do
        if [[ "${line}" == *__SSH_PUBKEYS__* ]]; then
            indent="${line%%__SSH_PUBKEYS__*}"
            printf '%s- %s\n' "${indent}" "${botpub}" "${indent}" "${USER_SSH_KEY}"
        else
            printf '%s\n' "${line//__ADMIN_USER__/${ADMIN_USER}}"
        fi
    done < "${LIB_DIR}/cloud-init.yaml" > "${out}"
}

provider_plan() {
    local root price="" mem="" cpu="" disk="" backup="" cost=""
    root=$(root_domain)
    if ! is_dry || [[ "${DRTCTL_DRY_RUN_READS:-0}" == "1" ]]; then
        read -r price mem cpu disk < <(doctl compute size list --format Slug,PriceMonthly,Memory,VCPUs,Disk --no-header 2>/dev/null \
            | awk -v s="${DO_SIZE}" '$1==s {print $2, $3, $4, $5}' || true) || true
    fi
    if [[ -n "${price}" && "${DO_BACKUPS}" == true ]]; then
        backup=$(awk -v p="${price}" 'BEGIN{printf "%.2f", p*0.20}')
        cost=$(awk -v p="${price}" -v b="${backup}" 'BEGIN{printf "%.2f", p+b}')
    elif [[ -n "${price}" ]]; then
        cost="${price}"
    fi
    cat <<EOPLAN
PLAN for '${NAME}' on DigitalOcean (nothing has been created by this command)

Droplet
  name ${NAME}, region ${DO_REGION}, size ${DO_SIZE}${mem:+ (${cpu} vCPU, ${mem} MB RAM, ${disk} GB disk)}, image ${DO_IMAGE}
  tag ${DO_TAG}; IPv4 only; monitoring off
  weekly backups: $( [[ "${DO_BACKUPS}" == true ]] && echo "${DO_BACKUP_WEEKDAY} ${DO_BACKUP_HOUR}:00 UTC" || echo "off" )
  cost: droplet \$${price:-?}/mo + weekly backups \$${backup:-0}/mo = \$${cost:-?}/mo
        plus snapshots taken with backup-now (billed per GiB-month), bandwidth overage if any

SSH keys (installed for root via DO and for '${ADMIN_USER}' via cloud-init)
  bot:  $( [[ -f "$(bot_key).pub" ]] && sha_fpr "$(bot_key).pub" || echo "MISSING (drtctl keygen ${NAME})" )  -> DO key 'drtctl-${NAME}-bot'
  user: $( [[ -n "${USER_SSH_KEY:-}" ]] && pubkey_sha_fpr "${USER_SSH_KEY}" || echo "MISSING (init --user-pubkey)" )  $( [[ -n "${USER_SSH_KEY:-}" && "${USER_SSH_FINGERPRINT:-}" == "$(pubkey_sha_fpr "${USER_SSH_KEY}")" ]] && echo "[confirmed]" || echo "[NOT CONFIRMED]" )  -> DO key 'drtctl-${NAME}-user'

Firewall '$(do_fw_name)' (applies to tag ${DO_TAG})
  inbound  tcp 22         0.0.0.0/0, ::/0   (SSH, key-only)
  inbound  tcp 80, 443    0.0.0.0/0, ::/0   (Traefik; each app limited by its ipallowlist: ${APP_SOURCERANGE})
  inbound  tcp+udp 53     0.0.0.0/0, ::/0   (acme-dns)
  inbound  icmp           0.0.0.0/0, ::/0
  (acme-dns API 2890 is NOT opened)
  outbound all tcp/udp/icmp

DNS records in zone ${DO_DNS_ZONE:-<domain?>} (ttl 300)
  A     $(do_rel_name @)             -> <droplet ip>
  A     $(do_rel_name '*')           -> <droplet ip>
  A     $(do_rel_name acme-dns)      -> <droplet ip>
  A     $(do_rel_name auth.acme-dns) -> <droplet ip>
  NS    $(do_rel_name acme-dns)      -> auth.acme-dns.${root}.
  CNAME _acme-challenge.$(do_rel_name @) -> <acme-dns registration>   (created by up-core)
EOPLAN
}

do_preflight() {
    [[ -n "${DO_DNS_ZONE:-}" && -n "${DO_SUBDOMAIN:-}" ]] || fault "Domain/subdomain not set (drtctl init ${NAME} --domain ... --subdomain ...)."
    [[ -f "$(bot_key).pub" ]] || fault "No bot key (drtctl keygen ${NAME})."
    [[ -n "${USER_SSH_KEY:-}" ]] || fault "No user public key (drtctl init ${NAME} --user-pubkey ...)."
    [[ "${USER_SSH_FINGERPRINT:-}" == "$(pubkey_sha_fpr "${USER_SSH_KEY}")" ]] \
        || fault "The user's public key is not confirmed (drtctl confirm-user-key ${NAME} --fingerprint ...)."
    is_dry && { info "(dry-run: skipping doctl/DNS preflight checks)"; return 0; }
    need_doctl
    doctl compute domain get "${DO_DNS_ZONE}" >/dev/null 2>&1 \
        || fault "Domain '${DO_DNS_ZONE}' is not a DigitalOcean-managed zone in this account."
    local ns; ns=$(dig +short NS "${DO_DNS_ZONE}" @1.1.1.1 2>/dev/null | tr '[:upper:]' '[:lower:]')
    if [[ -n "${ns}" ]] && ! grep -q digitalocean <<< "${ns}"; then
        fault "Domain '${DO_DNS_ZONE}' nameservers are not DigitalOcean's (${ns//$'\n'/ }). Fix the registrar first."
    fi
    local other
    other=$(doctl compute droplet list --format ID,Name,Tags --no-header | awk -v n="${NAME}" -v t="${DO_TAG}" '$2==n && index($0,t)==0 {print $1}')
    [[ -z "${other}" ]] || fault "A droplet named '${NAME}' exists (id ${other}) without tag ${DO_TAG}; refusing to touch it."
}

provider_up_infra() {
    do_preflight
    if is_dry || ! doctl compute tag get "${DO_TAG}" >/dev/null 2>&1; then rw doctl compute tag create "${DO_TAG}" >/dev/null; fi
    local userpub; userpub=$(mktemp); echo "${USER_SSH_KEY}" > "${userpub}"
    do_ensure_ssh_key DO_BOT_KEY_ID "drtctl-${NAME}-bot" "$(bot_key).pub"
    do_ensure_ssh_key DO_USER_KEY_ID "drtctl-${NAME}-user" "${userpub}"
    rm -f "${userpub}"
    local all="address:0.0.0.0/0,address:::/0"
    if [[ -z "${DO_FIREWALL_ID:-}" ]] && ! is_dry; then
        DO_FIREWALL_ID=$(doctl compute firewall list --format ID,Name --no-header | awk -v n="$(do_fw_name)" '$2==n {print $1; exit}')
    fi
    if [[ -z "${DO_FIREWALL_ID:-}" ]]; then
        DO_FIREWALL_ID=$(rw_capture "${DRY_ID}" doctl compute firewall create --name "$(do_fw_name)" --tag-names "${DO_TAG}" \
            --inbound-rules "protocol:tcp,ports:22,${all} protocol:tcp,ports:80,${all} protocol:tcp,ports:443,${all} protocol:tcp,ports:53,${all} protocol:udp,ports:53,${all} protocol:icmp,${all}" \
            --outbound-rules "protocol:tcp,ports:all,${all} protocol:udp,ports:all,${all} protocol:icmp,${all}" \
            --format ID --no-header)
        save_inventory
    else
        echo "Firewall $(do_fw_name): id ${DO_FIREWALL_ID}"
    fi
    if [[ -z "${DO_DROPLET_ID:-}" ]] && ! is_dry; then
        DO_DROPLET_ID=$(doctl compute droplet list --tag-name "${DO_TAG}" --format ID,Name --no-header | awk -v n="${NAME}" '$2==n {print $1; exit}')
    fi
    if [[ -z "${DO_DROPLET_ID:-}" ]]; then
        local ud backup_args=""
        ud=$(mktemp --suffix=.yaml)
        do_render_cloud_init "${ud}"
        is_dry && { echo "DRY-RUN rendered cloud-init:" >&2; sed 's/^/    /' "${ud}" >&2; }
        if [[ "${DO_BACKUPS}" == true ]]; then
            backup_args="--enable-backups --backup-policy-plan weekly --backup-policy-weekday ${DO_BACKUP_WEEKDAY} --backup-policy-hour ${DO_BACKUP_HOUR}"
        fi
        # shellcheck disable=SC2086
        DO_DROPLET_ID=$(rw_capture "${DRY_ID}" doctl compute droplet create "${NAME}" \
            --region "${DO_REGION}" --size "${DO_SIZE}" --image "${DO_IMAGE}" \
            --ssh-keys "${DO_BOT_KEY_ID},${DO_USER_KEY_ID}" --tag-names "${DO_TAG}" \
            --user-data-file "${ud}" \
            ${backup_args} \
            --wait --format ID --no-header)
        rm -f "${ud}"
        save_inventory
    else
        echo "Droplet ${NAME}: id ${DO_DROPLET_ID}"
    fi
    if is_dry; then HOST="${HOST:-${DRY_IP}}"; else
        local deadline=$((SECONDS + 120))
        until HOST=$(doctl compute droplet get "${DO_DROPLET_ID}" --format PublicIPv4 --no-header 2>/dev/null) && [[ -n "${HOST}" ]]; do
            (( SECONDS < deadline )) || fault "Timed out waiting for the droplet's IP."; sleep 5
        done
        save_inventory
    fi
    echo "Droplet IP: ${HOST}"
    local root; root=$(root_domain)
    provider_dns_record A "$(do_rel_name @)" "${HOST}"
    provider_dns_record A "$(do_rel_name '*')" "${HOST}"
    provider_dns_record A "$(do_rel_name acme-dns)" "${HOST}"
    provider_dns_record A "$(do_rel_name auth.acme-dns)" "${HOST}"
    provider_dns_record NS "$(do_rel_name acme-dns)" "auth.acme-dns.${root}."
    if ! is_dry; then
        info "Waiting for SSH on root@${HOST} ..."
        local deadline=$((SECONDS + 300))
        until remote_root true 2>/dev/null; do (( SECONDS < deadline )) || fault "Timed out waiting for SSH."; sleep 5; done
    fi
    local rc=0
    remote_root "cloud-init status --wait >/dev/null" || rc=$?
    if [[ "${rc}" != 0 && "${rc}" != 2 ]]; then remote_root "tail -n 50 /var/log/cloud-init-output.log" || true; fault "cloud-init failed (exit ${rc})."; fi
    remote_root "docker -H unix:///var/run/docker.sock info -f '{{.ServerVersion}}'"
    remote_root "ufw disable 2>/dev/null; systemctl mask ufw 2>/dev/null; true"
    remote_admin "id -nG | tr ' ' '\n' | grep -qx docker && echo \"admin ready: \$(id)\""
    mark_phase_done infra
    echo "up-infra done. Next: drtctl bootstrap ${NAME}"
}

provider_status() {
    if [[ -n "${DO_DROPLET_ID:-}" ]]; then
        ro doctl compute droplet get "${DO_DROPLET_ID}" --format Name,Status,Region,SizeSlug,PublicIPv4,Tags --no-header || warn "droplet lookup failed"
        echo "-- backups:"
        if is_dry; then
            ro doctl compute droplet backup-policies get "${DO_DROPLET_ID}" \
                --format BackupEnabled,BackupPolicyPlan,BackupPolicyWeekday,BackupPolicyHour,BackupPolicyRetentionPeriodDays,NextBackupWindowStart,NextBackupWindowEnd \
                --no-header
            ro doctl compute droplet backups "${DO_DROPLET_ID}" --format Name,Created --no-header
        else
            local line enabled plan weekday hour retention next_start next_end images
            line=$(doctl compute droplet backup-policies get "${DO_DROPLET_ID}" \
                --template '{{.BackupEnabled}}|{{.BackupPolicy.Plan}}|{{.BackupPolicy.Weekday}}|{{.BackupPolicy.Hour}}|{{.BackupPolicy.RetentionPeriodDays}}|{{.NextBackupWindow.Start}}|{{.NextBackupWindow.End}}' \
                2>/dev/null || true)
            if [[ -n "${line}" ]]; then
                IFS='|' read -r enabled plan weekday hour retention next_start next_end <<< "${line}"
                echo "   policy: enabled=${enabled:-?} plan=${plan:-?} weekday=${weekday:-n/a} hour=${hour:-?} UTC retention_days=${retention:-?} next_window=${next_start:-none}${next_end:+ -> ${next_end}}"
            else
                echo "   policy: (backup-policies get returned nothing)"
            fi
            images=$(doctl compute droplet backups "${DO_DROPLET_ID}" --format Name,Created --no-header 2>/dev/null | tail -n 3 || true)
            if [[ -n "${images}" ]]; then echo "   completed:"; printf '   %s\n' "${images}"; else echo "   completed: none yet"; fi
        fi
    fi
    [[ -n "${DO_FIREWALL_ID:-}" ]] && { echo "-- firewall:"; ro doctl compute firewall get "${DO_FIREWALL_ID}" --format Name,Status --no-header || true; }
}

provider_backup_now() {
    [[ -n "${DO_DROPLET_ID:-}" ]] || is_dry || fault "No droplet."
    rw doctl compute droplet-action snapshot "${DO_DROPLET_ID:-${DRY_ID}}" \
        --snapshot-name "drtctl-${NAME}-$(date +%Y%m%d-%H%M%S)" --wait
}

provider_has_backups() {
    if [[ -n "${DO_DROPLET_ID:-}" && "${DO_BACKUPS:-true}" != false ]]; then
        echo "Droplet ${DO_DROPLET_ID} was created with weekly DigitalOcean backups. Destroying it deletes those automatic backups. Snapshots from backup-now are kept. Spaces export objects are not deleted by destroy."
        return 0
    fi
    return 1
}

provider_destroy() {
    need_doctl
    if [[ -n "${DO_DROPLET_ID:-}" ]]; then
        if ! is_dry; then
            doctl compute droplet get "${DO_DROPLET_ID}" --format Tags --no-header | grep -qF "${DO_TAG}" \
                || fault "Droplet ${DO_DROPLET_ID} does not carry tag ${DO_TAG}; refusing."
        fi
        info "Deleting the droplet. Its automatic backups go with it. Snapshots from backup-now are kept."
        rw doctl compute droplet delete "${DO_DROPLET_ID}" --force
        DO_DROPLET_ID=""; HOST=""; save_inventory
    fi
    if [[ -n "${DO_FIREWALL_ID:-}" ]]; then rw doctl compute firewall delete "${DO_FIREWALL_ID}" --force; DO_FIREWALL_ID=""; save_inventory; fi
    if [[ "${KEEP_DNS:-false}" != true && -n "${DO_DNS_RECORD_IDS:-}" ]]; then
        local id
        for id in ${DO_DNS_RECORD_IDS//,/ }; do rw doctl compute domain records delete "${DO_DNS_ZONE}" "${id}" --force || true; done
        DO_DNS_RECORD_IDS=""; save_inventory
    fi
    if [[ -n "${DO_BOT_KEY_ID:-}" ]]; then rw doctl compute ssh-key delete "${DO_BOT_KEY_ID}" --force || true; DO_BOT_KEY_ID=""; fi
    if [[ "${DELETE_USER_KEY:-false}" == true ]]; then
        if [[ -n "${DO_USER_KEY_ID:-}" ]]; then
            info "Deleting the account SSH key drtctl-${NAME}-user."
            rw doctl compute ssh-key delete "${DO_USER_KEY_ID}" --force || true
        fi
        DO_USER_KEY_ID=""
    elif [[ -n "${DO_USER_KEY_ID:-}" ]]; then
        info "Keeping the account SSH key drtctl-${NAME}-user (pass --delete-user-key to remove it)."
    fi
    rw doctl compute tag delete "${DO_TAG}" --force || true
}

provider_rekey_account() {
    local k="$1"
    [[ -n "${DO_BOT_KEY_ID:-}" ]] && rw doctl compute ssh-key delete "${DO_BOT_KEY_ID}" --force
    DO_BOT_KEY_ID=$(rw_capture "${DRY_ID}" doctl compute ssh-key import "drtctl-${NAME}-bot-$(date +%s)" \
                    --public-key-file "${k}.pub" --format ID --no-header)
    save_inventory
}

## --- Spaces (optional storage hooks) ------------------------------------
SPACES_TMP_ACCESS=""
cleanup_spaces_tmp_key() {
    [[ -z "${SPACES_TMP_ACCESS}" ]] && return 0
    local id="${SPACES_TMP_ACCESS}"
    SPACES_TMP_ACCESS=""
    echo "+ doctl spaces keys delete <temporary fullaccess key> --force" >&2
    doctl --interactive=false spaces keys delete "${id}" --force >/dev/null 2>&1 \
        || doctl --interactive=false spaces keys delete "${id}" >/dev/null 2>&1 \
        || warn "Could not delete the temporary fullaccess Spaces key. Delete it in the control panel (name starts with drtctl-${NAME}-tmp-)."
}

do_spaces_s3() {
    local method="$1" url="$2"
    shift 2
    curl -sS -X "${method}" --aws-sigv4 "aws:amz:${S3_REGION}:s3" \
        --user "${SPACES_TMP_ACCESS}:${SPACES_TMP_SECRET}" "$@" "${url}"
}

do_spaces_empty_bucket() {
    local bucket="$1" token="" body keys key enc qs code
    while :; do
        qs="list-type=2"
        if [[ -n "${token}" ]]; then
            enc=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "${token}")
            qs+="&continuation-token=${enc}"
        fi
        body=$(do_spaces_s3 GET "https://${bucket}.${S3_REGION}.digitaloceanspaces.com/?${qs}") || fault "Could not list s3://${bucket}."
        keys=$(grep -oP '(?<=<Key>)[^<]+' <<<"${body}" || true)
        if [[ -n "${keys}" ]]; then
            while IFS= read -r key; do
                [[ -z "${key}" ]] && continue
                enc=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe="/"))' "${key}")
                code=$(do_spaces_s3 DELETE "https://${bucket}.${S3_REGION}.digitaloceanspaces.com/${enc}" -o /dev/null -w '%{http_code}') || code="000"
                [[ "${code}" == 204 || "${code}" == 200 || "${code}" == 404 ]] || fault "Could not delete s3://${bucket}/${key} (HTTP ${code})."
                echo "Deleted s3://${bucket}/${key}"
            done <<< "${keys}"
        fi
        if grep -q '<IsTruncated>true</IsTruncated>' <<<"${body}"; then
            token=$(grep -oP '(?<=<NextContinuationToken>)[^<]+' <<<"${body}" || true)
            [[ -n "${token}" ]] || fault "Bucket listing was truncated but had no continuation token."
        else
            break
        fi
    done
}

provider_storage_destroy() {
    [[ -n "${S3_BUCKET:-}" && -n "${S3_REGION:-}" ]] || fault "storage-destroy: S3_BUCKET and S3_REGION are not set."
    local tmp_name scoped="none in the environment" json access secret code
    tmp_name="drtctl-${NAME}-tmp-$(date +%s)"
    [[ -n "${S3_ACCESS_KEY_ID:-${SPACES_ACCESS_KEY_ID:-}}" ]] && scoped="the key in S3_ACCESS_KEY_ID or SPACES_ACCESS_KEY_ID"
    if is_dry; then
        echo "DRY-RUN doctl spaces keys create ${tmp_name} --grants 'bucket=;permission=fullaccess' -o json" >&2
        echo "DRY-RUN (secret not printed) empty s3://${S3_BUCKET} and DELETE the bucket via ${S3_REGION}" >&2
        echo "DRY-RUN delete scoped Spaces key (${scoped}) and any key named drtctl-${NAME} or drtctl-${NAME}-*" >&2
        echo "DRY-RUN delete the temporary fullaccess key immediately" >&2
        echo "DRY-RUN clear S3_BUCKET, S3_ENDPOINT, and S3_REGION in the inventory" >&2
        info "(dry-run: inventory not changed)"
        return 0
    fi
    need_doctl
    command -v jq >/dev/null || fault "jq is required for storage-destroy."
    command -v python3 >/dev/null || fault "python3 is required to encode object names."
    echo "+ doctl spaces keys create ${tmp_name} --grants bucket=;permission=fullaccess -o json  (secret not printed)" >&2
    json=$(doctl --interactive=false spaces keys create "${tmp_name}" \
        --grants 'bucket=;permission=fullaccess' -o json) \
        || fault "Could not create a temporary fullaccess Spaces key."
    access=$(jq -r 'def obj: if type=="array" then .[0] elif .key then .key else . end; obj.access_key // empty' <<<"${json}")
    secret=$(jq -r 'def obj: if type=="array" then .[0] elif .key then .key else . end; obj.secret_key // empty' <<<"${json}")
    unset json
    [[ -n "${access}" && -n "${secret}" ]] || fault "Temporary Spaces key response had no access key or secret. If a key named ${tmp_name} was created, delete it in the control panel."
    SPACES_TMP_ACCESS="${access}"
    SPACES_TMP_SECRET="${secret}"
    DO_SPACES_KEY_ID="${access}"
    unset secret access
    trap cleanup_spaces_tmp_key EXIT
    do_spaces_empty_bucket "${S3_BUCKET}"
    code=$(do_spaces_s3 DELETE "https://${S3_BUCKET}.${S3_REGION}.digitaloceanspaces.com/" -o /dev/null -w '%{http_code}') || code="000"
    [[ "${code}" == 204 || "${code}" == 200 || "${code}" == 404 ]] \
        || fault "Could not delete bucket ${S3_BUCKET} (HTTP ${code}). The temporary fullaccess key will be deleted."
    echo "Deleted bucket ${S3_BUCKET}."
    local scoped_id="${S3_ACCESS_KEY_ID:-${SPACES_ACCESS_KEY_ID:-}}"
    if [[ -n "${scoped_id}" && "${scoped_id}" != "${SPACES_TMP_ACCESS}" ]]; then
        echo "+ doctl spaces keys delete <scoped key> --force" >&2
        doctl --interactive=false spaces keys delete "${scoped_id}" --force >/dev/null 2>&1 \
            || doctl --interactive=false spaces keys delete "${scoped_id}" >/dev/null 2>&1 \
            || warn "Could not delete the scoped Spaces key."
    fi
    json=$(doctl --interactive=false spaces keys list -o json 2>/dev/null || true)
    if [[ -n "${json}" ]]; then
        while IFS=$'\t' read -r name access; do
            [[ -z "${access}" || "${access}" == "${SPACES_TMP_ACCESS}" ]] && continue
            echo "+ doctl spaces keys delete <${name}> --force" >&2
            doctl --interactive=false spaces keys delete "${access}" --force >/dev/null 2>&1 \
                || warn "Could not delete Spaces key ${name}."
        done < <(jq -r --arg p "drtctl-${NAME}" '
            (if type=="array" then . elif .keys then .keys else [] end)
            | .[] | select(.name == $p or (.name | startswith($p + "-")))
            | [.name, .access_key] | @tsv
        ' <<<"${json}" 2>/dev/null || true)
    fi
    cleanup_spaces_tmp_key
    trap - EXIT
    unset SPACES_TMP_SECRET
    S3_BUCKET=""; S3_ENDPOINT=""; S3_REGION=""; DO_SPACES_KEY_ID=""
    save_inventory
    echo "Spaces export for ${NAME} is removed. S3_BUCKET, S3_ENDPOINT, and S3_REGION were cleared."
}
