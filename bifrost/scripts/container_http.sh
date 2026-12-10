#!/bin/sh
# Talk to Bifrost on 127.0.0.1:8080 from inside the container.
# Stdin:
#   METHOD
#   PATH
#   AUTH          none | basic | setup
#   <blank line>
#   JSON body     placeholders are replaced from the container environment:
#                 __BIFROST_ADMIN_PASSWORD__ __BIFROST_SETUP_TOKEN__
#                 __BIFROST_LLAMA_API_TOKEN__ __BIFROST_VLLM_API_TOKEN__
# Stdout:
#   STATUS <code>
#   <response body>
# The admin password and setup token are read here and are not printed.
set -eu

IFS= read -r method
IFS= read -r path
IFS= read -r auth
IFS= read -r _blank
body=$(cat)

# Extra backend tokens: SLUG:base64,SLUG:base64. Placeholders are __BIFROST_BT_SLUG__.
i=0
if [ -n "${BIFROST_BACKEND_TOKENS:-}" ]; then
  rest=$BIFROST_BACKEND_TOKENS
  while [ -n "$rest" ]; do
    item=${rest%%,*}
    case "$rest" in
      *,*) rest=${rest#*,} ;;
      *) rest="" ;;
    esac
    key=${item%%:*}
    val=${item#*:}
    i=$((i + 1))
    export "BIFROST_BT_KEY_$i=$key"
    export "BIFROST_BT_VAL_$i=$(printf '%s' "$val" | base64 -d)"
  done
fi
export BIFROST_BT_COUNT=$i

body=$(printf '%s' "$body" | awk '
function jesc(s,    i, c, o) {
  o = ""
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (c == "\\") o = o "\\\\"
    else if (c == "\"") o = o "\\\""
    else if (c == "\n") o = o "\\n"
    else if (c == "\r") o = o "\\r"
    else o = o c
  }
  return o
}
function swap(s, p, r,    i, o) {
  o = ""
  while ((i = index(s, p)) > 0) {
    o = o substr(s, 1, i - 1) r
    s = substr(s, i + length(p))
  }
  return o s
}
BEGIN {
  admin = jesc(ENVIRON["BIFROST_ADMIN_PASSWORD"])
  setup = jesc(ENVIRON["BIFROST_SETUP_TOKEN"])
  llama = jesc(ENVIRON["BIFROST_LLAMA_API_TOKEN"])
  vllm = jesc(ENVIRON["BIFROST_VLLM_API_TOKEN"])
  n = ENVIRON["BIFROST_BT_COUNT"] + 0
  for (i = 1; i <= n; i++) {
    bt_key[i] = ENVIRON["BIFROST_BT_KEY_" i]
    bt_val[i] = jesc(ENVIRON["BIFROST_BT_VAL_" i])
  }
}
{
  line = $0
  line = swap(line, "__BIFROST_ADMIN_PASSWORD__", admin)
  line = swap(line, "__BIFROST_SETUP_TOKEN__", setup)
  line = swap(line, "__BIFROST_LLAMA_API_TOKEN__", llama)
  line = swap(line, "__BIFROST_VLLM_API_TOKEN__", vllm)
  for (i = 1; i <= n; i++) {
    line = swap(line, "__BIFROST_BT_" bt_key[i] "__", bt_val[i])
  }
  print line
}
')

auth_header=""
case "$auth" in
  none) ;;
  basic)
    basic=$(printf '%s:%s' "${BIFROST_ADMIN_USERNAME:-}" "${BIFROST_ADMIN_PASSWORD:-}" | base64 | tr -d '\n')
    auth_header="Authorization: Basic ${basic}"
    ;;
  setup)
    auth_header="X-Bifrost-Setup-Token: ${BIFROST_SETUP_TOKEN:-}"
    ;;
  *)
    echo "container_http: unknown auth mode" >&2
    exit 1
    ;;
esac

clen=$(printf '%s' "$body" | wc -c | awk '{print $1}')

req=$(mktemp)
trap 'rm -f "$req"' EXIT
{
  printf '%s %s HTTP/1.1\r\n' "$method" "$path"
  printf 'Host: 127.0.0.1:8080\r\n'
  printf 'Connection: close\r\n'
  printf 'Accept: application/json\r\n'
  if [ -n "$auth_header" ]; then
    printf '%s\r\n' "$auth_header"
  fi
  if [ "$clen" -gt 0 ]; then
    printf 'Content-Type: application/json\r\n'
    printf 'Content-Length: %s\r\n' "$clen"
  fi
  printf '\r\n'
  printf '%s' "$body"
} > "$req"

# Test hook. Not set by the make targets.
if [ "${BIFROST_HTTP_DUMP:-}" = "1" ]; then
  cat "$req"
  exit 0
fi

if command -v nc >/dev/null 2>&1; then
  raw=$(nc -w 60 127.0.0.1 8080 < "$req")
elif busybox nc -h >/dev/null 2>&1; then
  raw=$(busybox nc -w 60 127.0.0.1 8080 < "$req")
else
  echo "container_http: nc is not available in the Bifrost image" >&2
  exit 1
fi

printf '%s' "$raw" | awk '
BEGIN { headers = 1; status = "" }
{
  sub(/\r$/, "")
  if (headers) {
    if (NR == 1) {
      split($0, a, " ")
      status = a[2]
    }
    if ($0 == "") {
      headers = 0
      print "STATUS " status
    }
    next
  }
  print
}
'
