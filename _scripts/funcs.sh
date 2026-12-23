#!/bin/bash

BIN=$(dirname ${BASH_SOURCE})
ROOT_DIR=${ROOT_DIR:-$(dirname ${BIN})}

## Activate the Python venv if it exists and isn't already on PATH
if [[ -d "${ROOT_DIR}/.venv/bin" && ":${PATH}:" != *":${ROOT_DIR}/.venv/bin:"* ]]; then
    export PATH="${ROOT_DIR}/.venv/bin:${PATH}"
fi

## When DRT_ENV_DIR is set, ensure the env file directory exists
if [[ -n "${DRT_ENV_DIR:-}" && -n "${ENV_FILE:-}" ]]; then
    mkdir -p "$(dirname "${ENV_FILE}")" 2>/dev/null || true
fi

stderr(){ echo "$@" >/dev/stderr 2>/dev/null || echo "$@"; }
error(){ stderr "Error: $@"; }
fault(){ test -n "$1" && error $1; stderr "Exiting."; exit 1; }
cancel(){ stderr "Canceled."; exit 2; }
exe() { (set -x; "$@"); }
## Interactive prompts (ask, choose, script-wizard) need a terminal on stdin.
require_tty() {
    if [[ ! -t 0 ]]; then
        error "Interactive prompt requires a terminal, but stdin is not a TTY."
        error "Re-run in a terminal, or use a non-interactive flag such as --yes where the command supports it."
        fault
    fi
}
print_array(){ printf '%s\n' "$@"; }
trim_trailing_whitespace() { sed -e 's/[[:space:]]*$//'; }
trim_leading_whitespace() { sed -e 's/^[[:space:]]*//'; }
trim_whitespace() { trim_leading_whitespace | trim_trailing_whitespace; }
wizard() {
    require_tty
    if [[ -x "${BIN}/script-wizard" ]]; then ${BIN}/script-wizard "$@"; else script-wizard "$@"; fi
}
check_var(){
    local __missing=false
    local __vars="$@"
    for __var in ${__vars}; do
        if [[ -z "${!__var}" ]]; then
            error "${__var} variable is missing."
            __missing=true
        fi
    done
    if [[ ${__missing} == true ]]; then
        fault
    fi
}

check_num(){
    local var=$1
    check_var var
    if ! [[ ${!var} =~ ^[0-9]+$ ]] ; then
        fault "${var} is not a number: '${!var}'"
    fi
}

debug_var() {
    local var=$1
    check_var var
    stderr "## DEBUG: ${var}=${!var}"
}

debug_array() {
    local -n ary=$1
    echo "## DEBUG: Array '$1' contains:"
    for i in "${!ary[@]}"; do
        echo "## ${i} = ${ary[$i]}"
    done
}

pop_array() {
    # Pop off the first element of an array and save it to a variable:
    local -n __arr=$1       # Bind to array
    local out_var=$2      # Variable name to store output
    local first_element="${__arr[0]}"
    __arr=("${__arr[@]:1}")   # Remove the first element

    if [[ -n "$first_element" ]]; then
        eval "$out_var=\"$first_element\""
    else
        eval "unset $out_var"
        return 1
    fi
}

ask() {
    ## Ask the user a question and set the given variable name with their answer
    require_tty
    local __prompt="${1}"; local __var="${2}"; local __default="${3}"
    read -e -p "${__prompt}"$'\x0a: ' -i "${__default}" ${__var}
    export ${__var}
}

ask_no_blank() {
    ## Ask the user a question and set the given variable name with their answer
    ## If the answer is blank, repeat the question.
    require_tty
    local __prompt="${1}"; local __var="${2}"; local __default="${3}"
    while true; do
        read -e -p "${__prompt}"$'\x0a: ' -i "${__default}" ${__var}
        export ${__var}
        [[ -z "${!__var}" ]] || break
    done
}

ask_echo() {
    ## Ask the user a question then print the non-blank answer to stdout
    (
        prompt=$1; shift
        ask_no_blank "$prompt" ASK_ECHO_VARNAME $@ >/dev/stderr
        echo "${ASK_ECHO_VARNAME}"
    )
}

ask_echo_blank() {
    ## Ask the user a question, allowing blank responses, then print the answer to stdout
    (
        prompt=$1; shift
        ask "$prompt" ASK_ECHO_VARNAME $@ >/dev/stderr
        echo "${ASK_ECHO_VARNAME}"
    )
}


require_input() {
    ## require_input {PROMPT} {VAR} {DEFAULT}
    ## Read variable, set default if blank, error if still blank
    require_tty
    test -z ${3} && dflt="" || dflt=" (${3})"
    read -e -p "$1$dflt: " $2
    eval $2=${!2:-${3}}
    test -v ${!2} && fault "$2 must not be blank."
}

make_var_name() {
    # Make an environment variable out of any string
    # Replaces all invalid characters with a single _
    echo "$@" | sed -e 's/  */_/g' -e 's/--*/_/g' -e 's/[^a-zA-Z0-9_]/_/g' -e 's/__*/_/g' -e 's/.*/\U&/' -e 's/__*$//' -e 's/^__*//'
}

docker_run_with_env() {
    ## Runs docker container with the listed environment variables set.
    ## Pass VARS as the name of an array containing the env var names.
    ## Pass the rest of the docker run args after that.
    ## docker_run_with_env VARS {rest of docker run command args}..
    docker_env() {
        ## construct the env var args string
        ## First arg is the string to return
        declare -n returned_string=$1; shift;
        ## The rest of the args are the names of the environment vars:
        ## Return a string full of all the docker environment vars and values
        local __args=""; for var in "$@"; do
                       test -z ${!var} && fault "$var is not set!"
                       __args="${__args} -e $var=${!var}"
                   done
        returned_string="${__args}"
    }
    ## Get the array of vars passed by name:
    local name=$1[@]; local ___vars=("${!name}"); ___vars=${___vars[@]}; shift;
    ## Construct the env var args string and put into DOCKER_ENV:
    docker_env DOCKER_ENV $___vars
    ## Run Docker with the environment set and the rest of the args sent:
    set -x
    docker run ${DOCKER_ENV} $*
}

get_root_domain() {
    local _ctx
    _ctx=$(${BIN}/docker_context)
    local ENV_FILE
    if [[ -n "${DRT_ENV_DIR:-}" ]]; then
        ENV_FILE="${DRT_ENV_DIR}/.env_${_ctx}"
    else
        ENV_FILE="${BIN}/../.env_${_ctx}"
    fi
    if [[ -f "${ENV_FILE}" ]]; then
        ${BIN}/dotenv -f "${ENV_FILE}" get ROOT_DOMAIN
    else
        echo "Could not find ${ENV_FILE}"
        fault "Run \`make config\` in the root project directory first."
    fi
}

dotenv_get() {
    VAR=$1; shift
    check_var ENV_FILE VAR
    if [[ ! -f ${ENV_FILE} ]]; then
        fault "Missing ENV_FILE :: ${ENV_FILE}"
    else
        VAL="$(${BIN}/dotenv -f ${ENV_FILE} get ${VAR})"
        # Check if the first and last characters are double quotes
        if [[ ${VAL:0:1} == "\"" && ${VAL: -1} == "\"" ]]; then
            # Remove the first and last character (the double quotes)
            VAL="${VAL:1:${#VAL}-2}"
        fi
        check_var VAL
        echo "${VAL}"
        #stderr "## dotenv_get ${VAR}=${VAL}"
    fi    
}

docker_compose() {
    local ENV_FILE=${ENV_FILE:-.env_$(${BIN}/docker_context)}
    local PROJECT_NAME="$(basename "$PWD")"
    if [[ -n "${instance:-${INSTANCE}}" ]] && [[ "${ENV_FILE}" != ".env_${DOCKER_CONTEXT}_${instance:-${INSTANCE}}" ]]; then
        ENV_FILE="${ENV_FILE}_${instance:-${INSTANCE}}"
        PROJECT_NAME="$(basename "$PWD")_${instance:-${INSTANCE}}"
    fi
    set -ex
    docker compose ${DOCKER_COMPOSE_FILE_ARGS:--f docker-compose.yaml} --env-file="${ENV_FILE}" --project-name="${PROJECT_NAME}" "$@"
}

docker_run() {
    local ENV_FILE=${ENV_FILE:-.env_$(${BIN}/docker_context)}
    local PROJECT_NAME="$(basename \"$PWD\")"
    if [[ -n "${instance:-${INSTANCE}}" ]] && [[ "${ENV_FILE}" != ".env_${DOCKER_CONTEXT}_${instance:-${INSTANCE}}" ]]; then
        ENV_FILE="${ENV_FILE}_${instance:-${INSTANCE}}"
        PROJECT_NAME="$(basename \"$PWD\")_${instance:-${INSTANCE}}"
    fi
    set -ex
    docker run --rm --env-file=${ENV_FILE} "$@"
}

docker_exec() {
    local ENV_FILE=${ENV_FILE:-.env_$(${BIN}/docker_context)}
    local PROJECT_NAME="$(basename \"$PWD\")"
    if [[ -n "${instance:-${INSTANCE}}" ]] && [[ "${ENV_FILE}" != ".env_${DOCKER_CONTEXT}_${instance:-${INSTANCE}}" ]]; then
        ENV_FILE="${ENV_FILE}_${instance:-${INSTANCE}}"
        PROJECT_NAME="$(basename \"$PWD\")_${instance:-${INSTANCE}}"
    fi
    set -ex
    docker exec --env-file=${ENV_FILE} "$@"
}

docker_ssh() {
    SSH_HOST=$(docker context inspect --format '{{.Endpoints.docker.Host}}' | sed 's|ssh://||')
    check_var SSH_HOST
    (set -x; ssh ${SSH_HOST} $@)
}

ytt() {
    set -e
    if type -P ytt &>/dev/null; then
        # Prefer local ytt binary (type -P only matches external commands, not this function)
        local non_template_commands_pattern="(help|completion|fmt|version)"
        if [[ "$@" == "" ]]; then
            command ytt help
        elif [[ "$1" =~ $non_template_commands_pattern ]]; then
            command ytt "$@"
        else
            command ytt -f- "$@"
        fi
        return
    fi
    local IMAGE=localhost/ytt
    if ! docker image inspect ${IMAGE} >/dev/null 2>&1; then
        local _BUILD=${BUILD_RAW:-$(${BIN}/dotenv -f "${DRT_ENV_DIR:-${ROOT_DIR}}/.env_$(${BIN}/docker_context)" get BUILD 2>/dev/null || true)}
        if [[ "${_BUILD}" == "false" || "${_BUILD}" == "0" ]]; then
            fault "ytt image (${IMAGE}) not found and BUILD=${_BUILD} prevents building it. Build it first or set BUILD=true."
        fi
        local YTT_VERSION
        YTT_VERSION=$(jq -r '.dependencies["ytt"].version' "${ROOT_DIR}/.tools.lock.json")
        docker build -t ${IMAGE} -f- . >/dev/null <<EOF
FROM debian:stable-slim AS ytt
RUN apt-get update && apt-get install -y wget && wget "https://github.com/vmware-tanzu/carvel-ytt/releases/download/v${YTT_VERSION}/ytt-linux-\$(dpkg --print-architecture)" -O ytt && install ytt /usr/local/bin/ytt
EOF
    fi
    non_template_commands_pattern="(help|completion|fmt|version)"
    if [[ "$@" == "" ]]; then
        docker run --rm -i ${IMAGE} ytt help
    elif [[ "$1" =~ $non_template_commands_pattern ]]; then
        docker run --rm -i ${IMAGE} ytt "$@"
    else
        docker run --rm -i ${IMAGE} ytt -f- "$@"
    fi
}

yq() {
    uvx yq "$@"
}

read_stdin_or_args() {
    # Read from stdin or args but not both:
    if [ -t 0 ]; then
        # Reading from command line arguments:
        if [[ $# -lt 1 ]]; then
            fault "No input given"
        fi        
        echo "$@"
    else
        if [[ $# -gt 0 ]]; then
            fault "Cannot process stdin and command arguments at the same time"
        fi        
        cat
    fi
}

yaml_to_json() {
    read_stdin_or_args "$@" | yq -j -c
}

json_to_yaml() {
    read_stdin_or_args "$@" | yq -y
}

array_to_json() {
    # array_to_json "${THINGS[@]}"
    printf '%s\n' "$@" | jq -R . | jq -c -s .
}

array_join() {
    # array_join "," "${THINGS[@]}"
    local join=$1; shift
    array_to_json "$@" | jq -r "join(\"${join}\")"
}

volume_rsync() {
    if [[ $# -lt 2 ]]; then
        fault "Usage: volume_rsync VOLUME ARGS..."
    else
        local VOLUME="${1}"; shift
        check_var VOLUME
    fi
    # Check that the localhost/rsync image exists, if not build it:
    if ! docker image inspect localhost/rsync >/dev/null 2>&1; then
        local _BUILD=${BUILD_RAW:-$(${BIN}/dotenv -f "${DRT_ENV_DIR:-${ROOT_DIR}}/.env_$(${BIN}/docker_context)" get BUILD 2>/dev/null || true)}
        if [[ "${_BUILD}" == "false" || "${_BUILD}" == "0" ]]; then
            fault "rsync image (localhost/rsync) not found and BUILD=${_BUILD} prevents building it. Build it first or set BUILD=true."
        fi
        docker build -t localhost/rsync ${ROOT_DIR}/_terminal/rsync
    fi
    if [[ "${DISABLE_VOLUME_RSYNC_CHECKS}" != "true" ]]; then
        echo "Doing initial rsync checks for volume: ${VOLUME} ..."
        # Check that the volume we will sync to already exists:
        if ! docker volume inspect "${VOLUME}" >/dev/null; then
            fault "You must create the '${VOLUME}' volume before running this."
        fi
    fi
    echo "Syncing ..."
    TIMEFORMAT='total time: %2Rs'
    time rsync --rsh="docker run -i --rm -v ${VOLUME}:/data -w /data localhost/rsync" "$@"
}

volume_ls() {
    if [[ $# -gt 0 ]]; then
        local VOLUME="${1}"; shift
        docker run --rm -i -v "${VOLUME}:/data" -w /data alpine find
    else
        fault "Usage: volume_ls VOLUME_NAME"
    fi
}

volume_mkdir() {
    if [[ $# -gt 0 ]]; then
        local VOLUME="${1}"; shift
        exe docker volume create "${VOLUME}"
        if [[ $# -gt 0 ]]; then
            exe docker run --rm -i -v "${VOLUME}:/data" -w /data alpine mkdir -p "$@"
        fi
    else
        fault "Usage: volume_mkdir [PATH ...]"
    fi
}

random_port() {
    local LOW_PORT="${1:-49152}"; HIGH_PORT="${2:-65535}"
    comm -23 <(seq "${LOW_PORT}" "${HIGH_PORT}") <(ss -tan | awk '{print $4}' | cut -d':' -f2 | \
                                                       grep "[0-9]\{1,5\}" | sort | uniq) 2>/dev/null | \
        shuf 2>/dev/null | head -n 1; true
}

color() {
    ## Print text in ANSI color
    set -e
    if [[ $# -lt 2 ]]; then
        fault "Not enough args: expected COLOR and TEXT arguments"
    fi
    local COLOR_CODE_PREFIX='\033['
    local COLOR_CODE_SUFFIX='m'
    local COLOR=$1; shift
    local TEXT="$*"
    local LIGHT=1
    check_var COLOR TEXT
    case "${COLOR}" in
        "black") COLOR=30; LIGHT=0;;
        "red") COLOR=31; LIGHT=0;;
        "green") COLOR=32; LIGHT=0;;
        "brown") COLOR=33; LIGHT=0;;
        "orange") COLOR=33; LIGHT=0;;
        "blue") COLOR=34; LIGHT=0;;
        "purple") COLOR=35; LIGHT=0;;
        "cyan") COLOR=36; LIGHT=0;;
        "light gray") COLOR=37; LIGHT=0;;
        "dark gray") COLOR=30; LIGHT=1;;
        "light red") COLOR=31; LIGHT=1;;
        "light green") COLOR=32; LIGHT=1;;
        "yellow") COLOR=33; LIGHT=1;;
        "light blue") COLOR=34; LIGHT=1;;
        "light purple") COLOR=35; LIGHT=1;;
        "light cyan") COLOR=36; LIGHT=1;;
        "white") COLOR=37; LIGHT=1;;
        *) fault "Unknown color"
    esac
    echo -en "${COLOR_CODE_PREFIX}${LIGHT};${COLOR}${COLOR_CODE_SUFFIX}${TEXT}${COLOR_CODE_PREFIX}0;0${COLOR_CODE_SUFFIX}"
}

colorize() {
    ## Highlight text patterns in stdin with ANSI color
    set -e
    if [[ $# -lt 2 ]]; then
        fault "Not enough args: expected COLOR and PATTERN arguments"
    fi
    local COLOR=$1; shift
    local PATTERN=$1; shift
    check_var COLOR PATTERN
    case "${COLOR}" in
        "black") COLOR=30;;
        "red") COLOR=31;;
        "green") COLOR=32;;
        "brown") COLOR=33;;
        "orange") COLOR=33;;
        "blue") COLOR=34;;
        "purple") COLOR=35;;
        "cyan") COLOR=36;;
        "white") COLOR=37;;
        *) fault "Unknown color"
    esac
    PATTERN='^.*'"${PATTERN}"'.*$|'
    readarray stdin
    echo "${stdin[@]}" | \
        GREP_COLORS="mt=01;${COLOR}" grep --color -E "${PATTERN}"
}

element_in_array () {
  local e match="$1"; shift;
  for e; do [[ "$e" == "$match" ]] && return 0; done
  return 1
}

gen_password() {
    set -eo pipefail
    LENGTH=${1:-30}
    openssl rand -base64 ${LENGTH} | tr '=' '0' | tr '+' '0' | tr '/' '0' | tr '\n' '0' | head -c ${LENGTH}
}

version_spec() {
    ## Check the lock file to see if the apps INSTALLED_VERSION is ok
    # version_spec APP_NAME INSTALLED_VERSION
    set -eo pipefail
    # The name of the app:
    local APP=$1;
    check_var APP
    # The installed version to check against the lock file version, could be blank:
    local CHECK_VERSION=$2;
    local VERSION_LOCK="${ROOT_DIR}/.tools.lock.json"
    if [[ ! -f "$VERSION_LOCK" ]]; then
        fault "The version lock spec file is missing: ${VERSION_LOCK}"
    fi
    # Grab the locked version of APP from the lock file:
    # Supports both bare string ("0.1.34") and object ({"version": "0.1.34", ...}) formats
    local RAW_VALUE=$(jq -r ".dependencies.\"${APP}\"" ${ROOT_DIR}/.tools.lock.json)
    (test -z "${RAW_VALUE}" || test "${RAW_VALUE}" == "null") && fault "The app '${APP}' is not listed in ${VERSION_LOCK}"
    local LOCKED_VERSION
    if jq -e ".dependencies.\"${APP}\" | type == \"object\"" ${ROOT_DIR}/.tools.lock.json >/dev/null 2>&1; then
        LOCKED_VERSION=$(jq -r ".dependencies.\"${APP}\".version" ${ROOT_DIR}/.tools.lock.json)
    else
        LOCKED_VERSION="${RAW_VALUE}"
    fi

    # Return the locked version string:
    echo ${LOCKED_VERSION}

    # But error if the installed version is different than the locked version:
    if [[ -n "${CHECK_VERSION}" ]] && [[ "${VERSION}" != "${CHECK_VERSION}" ]]; then
        fault "Installed ${APP} version ${CHECK_VERSION} does not match the locked version: ${LOCKED_VERSION}"
    fi
}

text_centered() {
    local columns="$1"
    check_var columns
    shift
    local text="$@"
    check_var text
    printf "%*s\n" $(( (${#text} + columns) / 2)) "$text"
}

text_centered_full() {
    local columns="$(tput cols)"
    text_centered ${columns} "$@"
}

text_centered_wrap() {
    local wrap="$1"
    check_var wrap
    shift;
    local wrap_rev="${wrap}"
    wrap_rev=$(text_reverse "${wrap}")
    local columns="$1"
    check_var columns
    shift;
    local wrap_length=${#wrap}
    local text="$@"
    check_var text
    centered_text=$(text_centered "${columns}" "${text}")
    trailing_whitespace=$(text_repeat $((${#centered_text}-${#text})) " ")
    whitespace_offset=${wrap_length}
    new_text="${wrap}${centered_text:${#wrap}}${trailing_whitespace:${whitespace_offset}}${wrap}"
    if [[ $((wrap_length%2)) -eq 0 ]] && [[ $((${#new_text}%2)) -eq 1 ]]; then
        whitespace_offset=$((whitespace_offset-1))
    elif [[ $((wrap_length%2)) -eq 1 ]] && [[ $((${#new_text}%2)) -eq 1 ]]; then
        whitespace_offset=$((whitespace_offset-1))
    fi
    new_text="${wrap}${centered_text:${#wrap}}${trailing_whitespace:${whitespace_offset}}${wrap_rev}"
    echo "${new_text}"
}

text_repeat() {
    local repeat="$1"
    check_var repeat
    shift
    local text="$*"
    check_var text
    readarray -t repeated < <(yes "${text}" 2>/dev/null | head -n ${repeat})
    printf "%s" "${repeated[@]}"
    echo
}

text_reverse() {
    local text="$@"
    check_var text
    for((i=${#text}-1;i>=0;i--)); do rev="$rev${text:$i:1}"; done
    echo "${rev}"
}

text_mirror() {
    local text="$@"
    check_var text
    rev=$(text_reverse "${text}")
    echo "${text}${rev}"
}

text_line() {
    # Fill a line of the target width with a repeating pattern
    # If width is 0, fill the entire line.
    local width="$1";
    local pattern="$2";
    check_var width
    shift 2
    if [[ "${width}" == "0" ]]; then
        width="$(tput cols)"
    fi
    local pattern_length="${#pattern}"
    text_repeat $((width/pattern_length)) "${pattern}"
    if [[ "$#" -gt 0 ]]; then
        echo "$(text_centered "$*")"
        text_repeat $((width/pattern_length)) "${pattern}"
    fi
}

separator() {
    local pattern="$1"
    check_var pattern
    shift
    local width="$1"
    check_var width
    shift
    if [[ "${width}" == "0" ]]; then
        width="$(tput cols)"
    fi
    local text="$@"
    echo
    local sep=$(text_line ${width} "${pattern}")
    local index_half=$((${#sep}/2))
    sep="${sep:0:${index_half}}"
    sep=$(text_mirror "${sep}")
    local columns="${#sep}"
    echo "${sep}"
    if [[ -n "${text}" ]]; then
        text_centered_wrap "${pattern}" "${columns}" "${text}"
        echo "${sep}"
    fi
    echo
}

parse_vars_from_env_file() {
    local f=$1
    check_var f
    grep -oP "^[a-zA-Z_0-9]+=" ${f} | sed 's/=//'
}

get_all_projects() {
    ROOT_DIR=$(realpath ${BIN}/..)
    find "${ROOT_DIR}" -maxdepth 1 -type d -printf "%P\n" | grep -v "^_" | grep -v "^\." | sort -u | xargs -iXX /bin/bash -c "test -f ${ROOT_DIR}/XX/Makefile && echo XX"
}

wait_until_healthy() {
    echo "Waiting until all services are started and become healthy ..."
    local PROJECT_NAME=$1
    shift
    local all_ids=()
    local arg
    for arg in "$@"; do
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            all_ids+=("$line")
        done <<< "$arg"
    done
    local containers=()
    local cid
    for cid in "${all_ids[@]}"; do
        # must exist
        if ! docker inspect "$cid" >/dev/null 2>&1; then
            echo "Error: container '$cid' does not exist (yet)."
            return 1
        fi
        local name
        name=$(docker inspect "$cid" | jq -r '.[0].Name' | sed 's|^/||')
        if [[ "$name" == *"-config-1" ]] || [[ "$name" == *"_config-1" ]]; then
            continue
        fi
        containers+=("$name")
    done
    if [[ ${#containers[@]} -eq 0 ]]; then
        echo "No services to wait for."
        return 0
    fi
    local timeout_seconds=${TIMEOUT:-300}
    local sleep_interval=2
    local max_attempts=$(( timeout_seconds / sleep_interval ))
    [[ $max_attempts -lt 1 ]] && max_attempts=1
    local attempts=0
    ## Containers without a healthcheck count as healthy once they have stayed
    ## running (same RestartCount) for this long; otherwise a crash-looping
    ## container passes whenever it is caught between restarts:
    local stable_seconds=${STABLE_SECONDS:-10}
    local -A first_seen=() first_restarts=()
    ## Fail fast on a crash loop rather than waiting out the timeout: give up
    ## once a container restarts this many times while we wait:
    local restart_limit=${RESTART_LIMIT:-3}
    local -A base_restarts=()
    for cid in "${containers[@]}"; do
        base_restarts[$cid]=$(docker inspect -f '{{.RestartCount}}' "$cid" 2>/dev/null || echo 0)
    done
    while true; do
        attempts=$((attempts + 1))
        [[ ${#containers[@]} -eq 0 ]] && break
        local random_container
        random_container=$(random_element "${containers[@]}")
        [[ -z "$random_container" ]] && continue
        if ! docker inspect "$random_container" >/dev/null 2>&1; then
            echo "Error: container '$random_container' disappeared while waiting."
            return 1
        fi
        local inspect_json
        inspect_json=$(docker inspect "$random_container")
        local name status health restarts stable=false
        name=$(echo "$inspect_json" | jq -r '.[0].Name' | sed 's|^/||')
        status=$(echo "$inspect_json" | jq -r '.[0].State.Status')
        health=$(echo "$inspect_json" | jq -r '.[0].State.Health.Status')
        restarts=$(echo "$inspect_json" | jq -r '.[0].RestartCount')
        if (( restarts - ${base_restarts[$name]:-0} >= restart_limit )); then
            echo "Error: container '$name' is crash-looping ($(( restarts - ${base_restarts[$name]:-0} )) restarts while waiting). Last log lines:"
            docker logs --tail 30 "$name" 2>&1 | sed 's/^/    /'
            return 1
        fi
        ## A stopped container that docker won't restart will never come up:
        local policy
        policy=$(echo "$inspect_json" | jq -r '.[0].HostConfig.RestartPolicy.Name')
        if [[ "$status" == "exited" || "$status" == "dead" ]] && [[ "$policy" == "no" || -z "$policy" ]]; then
            echo "Error: container '$name' $status (exit code $(echo "$inspect_json" | jq -r '.[0].State.ExitCode')) and has no restart policy. Last log lines:"
            docker logs --tail 30 "$name" 2>&1 | sed 's/^/    /'
            return 1
        fi
        if [[ "$status" == "running" ]] && [[ "$health" == "null" ]]; then
            if [[ -z "${first_seen[$name]:-}" ]] || [[ "${first_restarts[$name]}" != "$restarts" ]]; then
                first_seen[$name]=$SECONDS
                first_restarts[$name]=$restarts
            elif (( SECONDS - first_seen[$name] >= stable_seconds )); then
                stable=true
            fi
        fi
        if [[ "$status" == "running" ]] && { [[ "$health" == "healthy" ]] || [[ "$stable" == "true" ]]; }; then
            # remove from list safely
            local new=()
            local c
            for c in "${containers[@]}"; do
                [[ "$c" == "$name" ]] && continue
                new+=("$c")
            done
            containers=("${new[@]}")
            if [[ ${#containers[@]} -eq 0 ]]; then
                break
            fi
            if [[ $attempts -gt 15 ]]; then
                echo "Still waiting for services to finish starting: ${containers[*]}"
            fi
        fi
        if [[ $attempts -ge $max_attempts ]]; then
            echo "Gave up waiting after ${timeout_seconds}s. Still pending: ${containers[*]}"
            return 1
        fi
        if (( attempts % 5 == 0 )); then
            echo "Still waiting for services to finish starting: ${containers[*]}"
        fi
        sleep $sleep_interval
    done
    echo "All services healthy."
}

random_element() {
    local arr=("$@")
    if [[ "${#@}" -lt 1 ]]; then
        fault "Need more args"
    fi
    echo "${arr[ $RANDOM % ${#arr[@]} ]}"
}

confirm() {
    ## Confirm with the user.
    ## Check env for the var YES, if it equals "yes" then bypass this confirm.
    ## This version depends on `script-wizard` being installed.
    test ${YES:-no} == "yes" && return 0

    ## If not running in a terminal, skip confirmation (non-interactive/agent mode):
    if [[ ! -t 0 ]]; then
        return 0
    fi

    local default=$1; local prompt=$2; local question=${3:-". Proceed?"}
    ## The prompt already asks a question. Do not append a second "?".
    if [[ "$prompt" == *"?"* && ( "$question" == "?" || "$question" == ". Proceed?" ) ]]; then
        question=""
    fi

    check_var default prompt

    if [[ -f ${BIN}/script-wizard ]]; then
        ## Check if script-wizard is installed, and prefer to use that:
        local exit_code=0
        if [[ $default == "y" || $default == "true" ]]; then
            default="yes"
        elif [[ $default == "n" || $default == "false" ]]; then
            default="no"
        fi
        wizard confirm --cancel-code=2 "$prompt$question" "$default" && exit_code=$? || exit_code=$?
        if [[ "${exit_code}" == "2" ]]; then
            cancel
        fi
        return ${exit_code}
    else
        ## Otherwise use a pure bash version:
        if [[ $default == "y" || $default == "yes" || $default == "true" ]]; then
            dflt="Y/n"
        else
            dflt="y/N"
        fi

        read -e -p "${prompt}${question} (${dflt}): " answer
        answer=${answer:-${default}}

        if [[ ${answer,,} == "y" || ${answer,,} == "yes" || ${answer,,} == "true" ]]; then
            return 0
        else
            return 1
        fi
    fi
}

choose() {
    local exit_code=0
    wizard choose --cancel-code=2 "$@" && exit_code=$? || exit_code=$?
    if [[ "${exit_code}" == "2" ]]; then
        cancel
    fi
    return ${exit_code}
}

select_wizard() {
    local exit_code=0
    wizard select --cancel-code=2 "$@" && exit_code=$? || exit_code=$?
    if [[ "${exit_code}" == "2" ]]; then
        cancel
    fi
    return ${exit_code}
}

netmask_to_prefix() {
    #thanks agc https://stackoverflow.com/a/50419919
    c=0 x=0$( printf '%o' ${1//./ } )
    while [ $x -gt 0 ]; do
        let c+=$((x%2)) 'x>>=1'
    done
    echo $c ;
}

prefix_to_netmask () {
    #thanks https://forum.archive.openwrt.org/viewtopic.php?id=47986&p=1#p220781
    set -- $(( 5 - ($1 / 8) )) 255 255 255 255 $(( (255 << (8 - ($1 % 8))) & 255 )) 0 0 0
    [ $1 -gt 1 ] && shift $1 || shift
    echo ${1-0}.${2-0}.${3-0}.${4-0}
}

validate_ip_address() {
    local addr=$1 cmd
    if command -v ipcalc-ng >/dev/null 2>&1; then
        cmd=(ipcalc-ng -c)
    elif command -v ipv6calc >/dev/null 2>&1; then
        cmd=(ipv6calc --showinfo -m)
    elif command -v ipcalc >/dev/null 2>&1; then
        cmd=(ipcalc -c)
    else
        fail "No ipcalc/ipcalc-ng/ipv6calc command found."
    fi
    "${cmd[@]}" "$addr" >/dev/null 2>&1
}

validate_ip_network() {
    local net=$1 prefix max cmd
    [[ $net == */* ]] || return 1
    prefix=${net##*/}
    case $prefix in
        ''|*[!0-9]*) return 1 ;;
    esac
    if [[ ${net%%/*} == *:* ]]; then
        max=128
    else
        max=32
    fi
    (( prefix >= 0 && prefix <= max )) || return 1
    if command -v ipcalc-ng >/dev/null 2>&1; then
        cmd=(ipcalc-ng -c)
    elif command -v ipv6calc >/dev/null 2>&1; then
        cmd=(ipv6calc --showinfo -m)
    elif command -v ipcalc >/dev/null 2>&1; then
        cmd=(ipcalc -c)
    else
        fail "No ipcalc/ipcalc-ng/ipv6calc command found."
    fi
    "${cmd[@]}" "$net" >/dev/null 2>&1
}

ip_from_minaddr() {
  local cidr="$1"
  local n="${2:-1}"
  if [[ -z $cidr ]]; then
    echo "Usage: ip_from_minaddr <CIDR> [n<=254]" >&2
    return 2
  fi
  if ! [[ $n =~ ^[0-9]+$ ]] || (( n < 1 || n > 254 )); then
    echo "Error: n must be an integer between 1 and 254" >&2
    return 2
  fi
  local offset=$(( n - 1 ))
  local out
  out=$("${BIN}/ipcalc" "$cidr" -j | jq -r --argjson off "$offset" '
    def ip2int: split(".") | map(tonumber) | reduce .[] as $o (0; . * 256 + $o);
    def int2ip:
      [ ((. / 16777216)|floor)%256
      , ((. / 65536)|floor)%256
      , ((. / 256)|floor)%256
      , (. % 256)
      ] | map(tostring) | join(".");

    (.MINADDR // .minhost) as $min
    | (.MAXADDR // .maxhost) as $max
    | if ($min == null or $max == null) then empty
      else
        ($min | ip2int) as $mi
        | ($max | ip2int) as $ma
        | ($mi + $off) as $cand
        | if $cand <= $ma then $cand | int2ip else empty end
      end
  ')
  if [[ -z $out ]]; then
    echo "Error: requested host exceeds usable range (or missing min/max host in JSON)" >&2
    return 1
  fi
  printf '%s\n' "$out"
}

ip_from_minaddr_6() {
    local cidr="${1:-}" n="${2:-1}"
    if [[ -z $cidr ]]; then echo "Usage: ip_from_minaddr_6 <CIDR> [n<=2^64‑1]" >&2; return 2; fi
    if ! [[ $n =~ ^[0-9]+$ ]] || (( n < 1 )); then echo "Error: n must be a positive integer (>= 1)" >&2; return 2; fi
    local out
    out=$(python3 - <<'PY' "$cidr" "$n"
import sys, ipaddress
cidr = sys.argv[1]
n = int(sys.argv[2])
try:
    net = ipaddress.ip_network(cidr, strict=False)
except ValueError as e:
    sys.stderr.write(f"Error: invalid IPv6 CIDR '{cidr}': {e}\n")
    sys.exit(1)
if net.num_addresses == 1:
    if n != 1:
        sys.stderr.write(f"Error: requested host (n={n}) exceeds usable range of {cidr}\n")
        sys.exit(1)
    addr = net.network_address
else:
    usable = net.num_addresses - 1
    if n > usable:
        sys.stderr.write(f"Error: requested host (n={n}) exceeds usable range of {cidr}\n")
        sys.exit(1)
    addr = net.network_address + n
print(str(addr))
PY
    )
    local py_status=$?
    if (( py_status != 0 )) || [[ -z $out ]]; then echo "Error: requested host exceeds usable range (or bad CIDR)" >&2; return 1; fi
    printf '%s\n' "$out"
}

select_docker_network_cidr() {
    PROMPT=${1:-Select multiple Docker networks}
    docker_networks=($(docker network ls --format '{{.Name}}' | grep -vE '^(host|none|bridge)$'))
    readarray -t selected_networks < <(wizard select "${PROMPT}" "${docker_networks[@]}")
    docker_network_cidrs=()
    for network in "${selected_networks[@]}"; do
        cidr=$(docker network inspect "$network" --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}')
        docker_network_cidrs+=("$cidr")
    done
    array_join "," "${docker_network_cidrs[@]}"
}

encode_newlines() {
    # Replace all newlines with literal \n
    local result=""
    while IFS= read -r line || [ -n "$line" ]; do
        result+="${line}\\n"
    done
    result="${result%\\n}"
    echo -n "$result"
}

decode_newlines() {
    # Replace all occurrences of \n with actual newlines
    local input="$1"
    echo -e "${input//\\n/$'\n'}"
}


launch_editor_for_response() {
    local tempfile=$(mktemp -p '' input_response.XXXXXXXX)
    local editor="${VISUAL:-${EDITOR:-nano}}"
    local PROMPT=$1
    local DEFAULT=$2
    cleanup_editor_temp_response() {
        rm -f "${tempfile}"
    }
    trap cleanup_editor_temp_response EXIT
    (
        echo -e -n "$(decode_newlines "${DEFAULT}")"
        echo
        echo
        if [[ -n "$1" ]]; then
            echo "# $(capitalize_sentence $1)"
        fi
        echo "# Enter your input above. When you are done, save this file and exit."
        if [[ -z "${VISUAL:-${EDITOR}}" ]]; then
            echo "# Warning: Your preferred EDITOR (or VISUAL) variable was not set."
            echo "# The \"nano\" editor was launched by default."
        fi
        echo "# To cancel this process, exit the editor or save a blank response."
        echo "# The leading and trailing whitespace will be trimmed."
        echo "# Lines beginning with '#' will be ignored."
    )  > "${tempfile}"
    echo "## Opening your preferred editor: ${editor}" >/dev/stderr
    $editor ${tempfile}
    local input=""
    while IFS= read -r line; do
        [[ $line =~ ^#.*$ ]] && continue  # Skip lines that start with '#'
        input+="${line}"$'\n'
    done < "${tempfile}"
    input="${input#"${input%%[![:space:]]*}"}"  # Remove leading whitespace
    input="${input%"${input##*[![:space:]]}"}"  # Remove trailing whitespace
    if [[ -z "${input}" ]]; then
        fault "No input provided."
    else
        echo "${input}"
    fi
    cleanup_editor_temp_response || return 0
}

capitalize_sentence() {
    local sentence="$*"
    # Capitalize the first character
    sentence="$(echo "${sentence:0:1}" | tr '[:lower:]' '[:upper:]')${sentence:1}"
    # Ensure the sentence ends with punctuation (., !, or ?)
    if [[ ! "$sentence" =~ [.!?]$ ]]; then
        sentence="${sentence}."
    fi
    echo "$sentence"
}
