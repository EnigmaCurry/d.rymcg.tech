#!/usr/bin/env python3
"""Admin API helper for the bifrost app.

Calls Bifrost on 127.0.0.1 inside the container. The admin password,
setup token, and backend API tokens are substituted there from the
container environment. This process does not print them.
"""

from __future__ import annotations

import json
import os
import re
import secrets
import shlex
import string
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

import backend_config as backends

YEAR = timedelta(days=365)
TOKEN_WINDOW = "1Y"
PLACEHOLDER = {
    "admin": "__BIFROST_ADMIN_PASSWORD__",
    "setup": "__BIFROST_SETUP_TOKEN__",
    "llama": "__BIFROST_LLAMA_API_TOKEN__",
    "vllm": "__BIFROST_VLLM_API_TOKEN__",
}
LEGACY_PROVIDERS = ("llama", "vllm")
_SLUG_KEY = re.compile(
    r"^BIFROST_BACKEND_([A-Z0-9]+(?:_[A-Z0-9]+)*)_(URL|APP|MODEL|PRIVATE|SOURCE|TOKEN)=(.*)$"
)
_SLUG_FIELDS = ("URL", "APP", "MODEL", "PRIVATE", "SOURCE", "TOKEN")
ROOT = Path(__file__).resolve().parents[2]
DOTENV = ROOT / "_scripts" / "dotenv"
HTTP_SH = Path(__file__).resolve().parent / "container_http.sh"
CONCURRENCY = {"concurrency": 20, "buffer_size": 100}


class AdminError(Exception):
    pass


def password_problems(password: str) -> list[str]:
    """Bifrost's admin password policy, from getPasswordPolicyFailures."""
    problems = []
    if len(password) < 12:
        problems.append("at least 12 characters")
    if not any(c.isupper() for c in password):
        problems.append("one uppercase letter")
    if not any(c.islower() for c in password):
        problems.append("one lowercase letter")
    if not any(c.isdigit() for c in password):
        problems.append("one number")
    if not any(not c.isalnum() for c in password):
        problems.append("one special character")
    return problems


def generate_password(length: int = 24) -> str:
    if length < 12:
        raise ValueError("length")
    alphabet = string.ascii_letters + string.digits
    chars = [
        secrets.choice(string.ascii_uppercase),
        secrets.choice(string.ascii_lowercase),
        secrets.choice(string.digits),
        "!",
    ]
    chars.extend(secrets.choice(alphabet) for _ in range(length - len(chars)))
    secrets.SystemRandom().shuffle(chars)
    password = "".join(chars)
    if password_problems(password):
        raise RuntimeError("generated password failed policy")
    return password


def generate_token() -> str:
    return secrets.token_hex(32)


def routable_model(provider: str, model_id: str) -> str:
    """Name a client sends to Bifrost. v2.9.0 splits only a known provider prefix.

    `vllm` is a built-in provider. The custom provider is registered as `llama`,
    so both are addressed as `provider/<id>`. A model id that already starts
    with that prefix is left alone. An id that itself contains slashes stays
    after the provider, as in `llama/meta-llama/Llama`.
    """
    model_id = model_id.strip()
    prefix = provider + "/"
    if model_id.startswith(prefix):
        return model_id
    return prefix + model_id


def openai_model_ids(body: str) -> list[str]:
    try:
        payload = json.loads(body)
    except json.JSONDecodeError:
        return []
    data = payload.get("data") if isinstance(payload, dict) else None
    found: list[str] = []
    for row in data or []:
        if isinstance(row, dict) and row.get("id"):
            found.append(str(row["id"]))
    return found


def models_url(url: str) -> str:
    origin = url.rstrip("/")
    if origin.endswith("/v1"):
        origin = origin[:-3]
    return origin + "/v1/models"


def discovery_failure(provider: str, url: str, status: int) -> str:
    target = models_url(url)
    if status <= 0:
        return f"{provider}: could not reach {target}"
    return f"{provider}: {status} from {target}"


def parse_tokens(value: str) -> int | None:
    """A positive token count, or None for unlimited. 500k is 500000 and 1M is 1000000."""
    text = (value or "").strip()
    if text.lower() == "unlimited":
        return None
    text = text.replace(",", "").replace("_", "")
    match = re.fullmatch(r"(\d+)([kKmM])?", text)
    if not match:
        raise AdminError(
            "TOKENS must be a positive integer, or use a suffix like 500k or 1M, or unlimited"
        )
    count = int(match.group(1))
    suffix = (match.group(2) or "").lower()
    if suffix == "k":
        count *= 1_000
    elif suffix == "m":
        count *= 1_000_000
    if count <= 0:
        raise AdminError(
            "TOKENS must be a positive integer, or use a suffix like 500k or 1M, or unlimited"
        )
    return count


def parse_ttl(value: str) -> timedelta | None:
    """A single duration, not a calendar period. At most 365 days. None means forever."""
    text = (value or "").strip()
    if text.lower() in {"forever", "never"}:
        return None
    match = re.fullmatch(r"(\d+)([smhdw])", text)
    if not match:
        raise AdminError(
            "TTL must look like 30m, 12h, 7d, or 4w (one unit, no calendar months), or forever"
        )
    count = int(match.group(1))
    unit = match.group(2).lower()
    seconds = count * {"s": 1, "m": 60, "h": 3600, "d": 86400, "w": 604800}[unit]
    duration = timedelta(seconds=seconds)
    if duration <= timedelta(0) or duration > YEAR:
        raise AdminError(
            "TTL must be greater than 0 and at most 365 days. "
            "The token cap uses a 1Y window that is not calendar-aligned, "
            "so a longer key would still be valid after that cap resets."
        )
    return duration


def parse_time(value: str | None) -> datetime | None:
    if not value:
        return None
    text = value.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError as exc:
        raise AdminError(f"could not parse timestamp {value}") from exc
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc)


def fmt_time(value: datetime) -> str:
    return value.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


DEFAULT_LOG_RETENTION_DAYS = 7

# v2.9.0 rejects a JSON null for these and tells the caller to omit them.
# A GET can include null; sending it back fails the PUT.
_NULL_MEANS_OMIT = (
    "enforce_vk_object_ownership",
    "skip_access_profile_user_virtual_key_creation",
    "skip_access_profile_user_virtual_key_deletion",
    "mcp_openapi_max_spec_mb",
)


def parse_log_retention_days(value: str) -> int:
    """Days to keep request logs. Blank uses the default. v2.9.0 rejects below 1."""
    text = (value or "").strip()
    if not text:
        return DEFAULT_LOG_RETENTION_DAYS
    if not text.isdigit() or int(text) < 1:
        raise AdminError("BIFROST_LOG_RETENTION_DAYS must be a whole number of days, at least 1")
    return int(text)


def _truthy(value: str) -> bool:
    return (value or "").strip().lower() in {"1", "true", "yes"}


def _browser_origin(value: str) -> str:
    """One CORS entry. `*` is kept. A host with no scheme becomes https://."""
    text = (value or "").strip().rstrip("/")
    if not text:
        return ""
    if text == "*":
        return text
    if "://" in text:
        return text
    return "https://" + text


def cors_origins(explicit: str, admin_enabled: bool, admin_host: str, inference_host: str) -> list[str]:
    """Origins for client_config.allowed_origins.

    A non-blank BIFROST_CORS_ALLOWED_ORIGINS is used as written, including
    `*` when that is what was typed. A blank value is the admin UI origin
    when that UI is on, plus the inference origin. `*` is not invented.
    """
    found: list[str] = []
    text = (explicit or "").strip()
    if text:
        sources = [part.strip() for part in text.split(",")]
    else:
        sources = []
        if admin_enabled:
            sources.append(admin_host)
        sources.append(inference_host)
    for source in sources:
        origin = _browser_origin(source)
        if origin and origin not in found:
            found.append(origin)
    return found


def cors_origins_for_env(env_file: str) -> list[str]:
    return cors_origins(
        dotenv_get(env_file, "BIFROST_CORS_ALLOWED_ORIGINS"),
        _truthy(dotenv_get(env_file, "BIFROST_ADMIN_ENABLED")),
        dotenv_get(env_file, "BIFROST_ADMIN_TRAEFIK_HOST"),
        dotenv_get(env_file, "BIFROST_TRAEFIK_HOST"),
    )


def client_config_for_put(current: object, retention_days: int, allowed_origins: list[str] | None = None) -> dict:
    """Full client_config for PUT /api/config.

    v2.9.0 copies many client fields from the request, and it rejects
    log_retention_days below 1 even when the field is omitted (that reads
    as 0). Start from the GET body so fields such as initial_pool_size
    are not cleared, then set the flags this app owns, a retention of at
    least 1, and allowed_origins when this app has a list.
    """
    if retention_days < 1:
        raise AdminError("BIFROST_LOG_RETENTION_DAYS must be a whole number of days, at least 1")
    raw: dict = {}
    if isinstance(current, dict) and isinstance(current.get("client_config"), dict):
        raw = dict(current["client_config"])
    for key in _NULL_MEANS_OMIT:
        if key in raw and raw[key] is None:
            del raw[key]
    raw["enforce_auth_on_inference"] = True
    raw["allow_direct_keys"] = False
    raw["log_retention_days"] = retention_days
    if allowed_origins:
        raw["allowed_origins"] = list(allowed_origins)
    return raw


def _origins_differ(current: object, wanted: list[str]) -> bool:
    if not wanted or not isinstance(current, dict):
        return False
    got = current.get("allowed_origins")
    if not isinstance(got, list):
        return True
    return [str(item) for item in got] != wanted


def normalize_origin(url: str) -> str:
    """Origin only. Bifrost appends /v1/... itself for the OpenAI base."""
    text = url.strip().rstrip("/")
    if text.endswith("/v1"):
        text = text[:-3]
    return text


def dotenv_get(env_file: str, key: str) -> str:
    proc = subprocess.run(
        [str(DOTENV), "-f", env_file, "get", key],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        return ""
    return proc.stdout.rstrip("\n")


def dotenv_set(env_file: str, key: str, value: str) -> None:
    proc = subprocess.run(
        [str(DOTENV), "-f", env_file, "set", f"{key}={value}"],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr)
        raise AdminError(f"failed to store {key}")
    print(f"Set {key} (value hidden)")


def ensure_secrets(env_file: str) -> None:
    if not os.path.isfile(env_file):
        raise AdminError(f"environment file not found: {env_file}")
    username = dotenv_get(env_file, "BIFROST_ADMIN_USERNAME").strip()
    if not username:
        dotenv_set(env_file, "BIFROST_ADMIN_USERNAME", "admin")
    password = dotenv_get(env_file, "BIFROST_ADMIN_PASSWORD")
    if not password:
        dotenv_set(env_file, "BIFROST_ADMIN_PASSWORD", generate_password())
    elif password_problems(password):
        raise AdminError(
            "BIFROST_ADMIN_PASSWORD does not meet Bifrost's policy "
            "(12+ characters with upper, lower, a digit, and a special character). "
            "The current value was not printed."
        )
    if not dotenv_get(env_file, "BIFROST_SETUP_TOKEN"):
        dotenv_set(env_file, "BIFROST_SETUP_TOKEN", generate_token())


def restart_required(payload: object) -> tuple[bool, str]:
    """Bifrost v2.9.0 puts this on GET /api/config when a saved field needs a process start.

    The row is RestartRequiredConfig {required, reason}. Startup clears it.
    """
    if not isinstance(payload, dict):
        return False, ""
    flag = payload.get("restart_required")
    if not isinstance(flag, dict) or not flag.get("required"):
        return False, ""
    return True, str(flag.get("reason") or "")


class Transport:
    def request(self, method: str, path: str, body: dict | None, auth: str):
        raise NotImplementedError

    def restart(self) -> None:
        raise NotImplementedError


class DockerTransport(Transport):
    def __init__(self) -> None:
        self.env_file = os.environ["ENV_FILE"]
        self.project = os.environ["PROJECT_NAME"]
        self.file_args = shlex.split(os.environ.get("DOCKER_COMPOSE_FILE_ARGS") or "-f docker-compose.yaml")

    def request(self, method: str, path: str, body: dict | None, auth: str):
        payload = method + "\n" + path + "\n" + auth + "\n\n"
        if body is not None:
            payload += json.dumps(body, separators=(",", ":"), ensure_ascii=True)
        script = HTTP_SH.read_text()
        cmd = [
            "docker",
            "compose",
            *self.file_args,
            "--env-file",
            self.env_file,
            "--project-name",
            self.project,
            "exec",
            "-T",
            "bifrost",
            "/bin/sh",
            "-c",
            script,
        ]
        proc = subprocess.run(cmd, input=payload.encode(), capture_output=True)
        text = proc.stdout.decode(errors="replace")
        err = proc.stderr.decode(errors="replace")
        if proc.returncode != 0 or not text.startswith("STATUS "):
            raise AdminError(self._redact(err.strip() or text.strip() or "admin call failed"))
        line, _, rest = text.partition("\n")
        try:
            status = int(line.split()[1])
        except (IndexError, ValueError) as exc:
            raise AdminError(self._redact("admin call returned no status")) from exc
        parsed: object
        rest = rest.strip()
        if rest:
            try:
                parsed = json.loads(rest)
            except json.JSONDecodeError:
                parsed = {"raw": rest}
        else:
            parsed = {}
        if status >= 400:
            message = ""
            if isinstance(parsed, dict):
                message = str(parsed.get("message") or parsed.get("error") or parsed)
            raise AdminError(self._redact(f"{method} {path} failed ({status}): {message}"))
        return status, parsed

    def fetch_backend(self, provider: str, url: str) -> tuple[int, str]:
        """GET provider/v1/models from inside the container. The token stays in the container."""
        script = r"""
set -eu
IFS= read -r provider
IFS= read -r url
slug=$(printf '%s' "$provider" | tr '[:lower:]-' '[:upper:]_')
token=""
case "$slug" in
  LOCAL_LLAMA|LLAMA) token=${BIFROST_LLAMA_API_TOKEN:-} ;;
  LOCAL_VLLM|VLLM) token=${BIFROST_VLLM_API_TOKEN:-} ;;
esac
if [ -z "$token" ] && [ -n "${BIFROST_BACKEND_TOKENS:-}" ]; then
  rest=$BIFROST_BACKEND_TOKENS
  while [ -n "$rest" ]; do
    item=${rest%%,*}
    case "$rest" in
      *,*) rest=${rest#*,} ;;
      *) rest="" ;;
    esac
    key=${item%%:*}
    val=${item#*:}
    if [ "$key" = "$slug" ]; then
      token=$(printf '%s' "$val" | base64 -d)
      break
    fi
  done
fi
url=${url%/}
case "$url" in
  */v1) url=${url%/v1} ;;
esac
target="$url/v1/models"
body=$(mktemp)
err=$(mktemp)
trap 'rm -f "$body" "$err"' EXIT
if [ -n "$token" ]; then
  wget -q -S -T 20 -O "$body" --header="Authorization: Bearer $token" "$target" >"$err" 2>&1 || true
else
  wget -q -S -T 20 -O "$body" "$target" >"$err" 2>&1 || true
fi
status=$(awk '/HTTP\//{code=$2} END{print code+0}' "$err")
printf 'STATUS %s\n' "$status"
cat "$body"
"""
        cmd = [
            "docker",
            "compose",
            *self.file_args,
            "--env-file",
            self.env_file,
            "--project-name",
            self.project,
            "exec",
            "-T",
            "bifrost",
            "/bin/sh",
            "-c",
            script,
        ]
        proc = subprocess.run(cmd, input=f"{provider}\n{url}\n".encode(), capture_output=True)
        text = proc.stdout.decode(errors="replace")
        if not text.startswith("STATUS "):
            return 0, ""
        line, _, rest = text.partition("\n")
        try:
            status = int(line.split()[1])
        except (IndexError, ValueError):
            return 0, ""
        return status, rest

    def _redact(self, text: str) -> str:
        secrets_values = [
            dotenv_get(self.env_file, "BIFROST_ADMIN_PASSWORD"),
            dotenv_get(self.env_file, "BIFROST_SETUP_TOKEN"),
            dotenv_get(self.env_file, "BIFROST_LLAMA_API_TOKEN"),
            dotenv_get(self.env_file, "BIFROST_VLLM_API_TOKEN"),
        ]
        for secret in secrets_values:
            if secret:
                text = text.replace(secret, "***")
        return text

    def restart(self) -> None:
        """Restart this instance's bifrost service. Process start clears restart_required."""
        cmd = [
            "docker",
            "compose",
            *self.file_args,
            "--env-file",
            self.env_file,
            "--project-name",
            self.project,
            "restart",
            "bifrost",
        ]
        proc = subprocess.run(cmd, capture_output=True)
        if proc.returncode != 0:
            err = proc.stderr.decode(errors="replace").strip() or proc.stdout.decode(errors="replace").strip()
            raise AdminError(self._redact(err or "docker compose restart bifrost failed"))


class Client:
    def __init__(self, transport: Transport, settings: dict) -> None:
        self.transport = transport
        self.settings = settings

    def call(self, method: str, path: str, body: dict | None = None, auth: str = "basic"):
        return self.transport.request(method, path, body, auth)

    def wait_healthy(self, attempts: int = 60) -> None:
        last = "bifrost did not become healthy"
        for _ in range(attempts):
            try:
                status, _ = self.call("GET", "/health", None, "none")
                if status == 200:
                    return
            except AdminError as exc:
                last = str(exc)
            time.sleep(1)
        raise AdminError(last)

    def ensure_admin(self) -> None:
        retention = self.settings["log_retention_days"]
        origins = self.settings.get("allowed_origins") or []
        _, session = self.call("GET", "/api/session/is-auth-enabled", None, "none")
        enabled = bool(isinstance(session, dict) and session.get("is_auth_enabled"))
        if not enabled:
            _, current = self.call("GET", "/api/config", None, "setup")
            self.call(
                "PUT",
                "/api/config",
                {
                    "client_config": client_config_for_put(current, retention, origins),
                    "auth_config": {
                        "is_enabled": True,
                        "admin_username": self.settings["username"],
                        "admin_password": PLACEHOLDER["admin"],
                        "disable_auth_on_inference": True,
                        "setup_token": PLACEHOLDER["setup"],
                    },
                },
                "setup",
            )
            print("Created the Bifrost admin account")
            return
        _, current = self.call("GET", "/api/config", None, "basic")
        client_config = current.get("client_config") if isinstance(current, dict) else None
        if not isinstance(client_config, dict):
            raise AdminError("GET /api/config did not include client_config")
        allow_direct = client_config.get("allow_direct_keys", False)
        enforced = bool(session.get("inference_auth_enforced")) and allow_direct is False
        if (
            enforced
            and client_config.get("log_retention_days") == retention
            and not _origins_differ(client_config, origins)
        ):
            return
        self.call("PUT", "/api/config", {"client_config": client_config_for_put(current, retention, origins)}, "basic")
        print("Updated client config (auth on inference, no direct keys, log retention, allowed origins)")

    def provision(self) -> None:
        self.wait_healthy()
        self.ensure_admin()
        specs = backends.configured_backends(self.settings)
        if not specs:
            print("no backends configured")
        registered: set[str] = set()
        for spec in specs:
            self._upsert_backend(spec)
            if spec.get("has_token"):
                registered.add(spec["name"])
        if registered:
            self._drop_legacy_providers(registered)
        self.apply_restart_if_needed()
        print("provision finished")

    def apply_restart_if_needed(self) -> None:
        """Restart when GET /api/config says a saved field needs a process start.

        v2.9.0 sets restart_required for allowed origins, allowed headers,
        the initial pool size, request logging, the max body size, and
        Prometheus labels. Log retention and inference auth do not. Startup
        clears the flag, so a second provision with the same settings does
        not restart.
        """
        _, current = self.call("GET", "/api/config", None, "basic")
        required, reason = restart_required(current)
        if not required:
            return
        try:
            self.transport.restart()
        except AdminError as exc:
            print(f"warning: could not restart Bifrost ({reason or 'restart required'}): {exc}")
            print("warning: the admin UI will keep the restart banner. Run: make restart")
            return
        self.wait_healthy()
        _, after = self.call("GET", "/api/config", None, "basic")
        still, still_reason = restart_required(after)
        if still:
            print(f"warning: Bifrost still requires a restart ({still_reason or reason}). Run: make restart")
            return
        wanted = self.settings.get("allowed_origins") or []
        client_config = after.get("client_config") if isinstance(after, dict) else None
        got = client_config.get("allowed_origins") if isinstance(client_config, dict) else None
        if wanted and got != wanted:
            print("warning: allowed origins did not persist after restart. Run: make provision")
            return
        if "origin" in reason.lower():
            print("Restarted Bifrost to apply CORS origins.")
        else:
            print("Restarted Bifrost so the saved settings take effect.")

    def _provider_exists(self, name: str) -> bool:
        try:
            self.call("GET", f"/api/providers/{name}", None, "basic")
            return True
        except AdminError as exc:
            if "(404)" in str(exc):
                return False
            raise

    def _provider_body(self, network: dict, custom: dict | None) -> dict:
        body = {
            "network_config": network,
            "concurrency_and_buffer_size": CONCURRENCY,
        }
        if custom is not None:
            body["custom_provider_config"] = custom
        return body

    def _save_provider(self, name: str, network: dict, custom: dict | None) -> None:
        body = self._provider_body(network, custom)
        if self._provider_exists(name):
            self.call("PUT", f"/api/providers/{name}", body, "basic")
            print(f"updated provider {name}")
        else:
            created = {"provider": name, **body}
            self.call("POST", "/api/providers", created, "basic")
            print(f"added provider {name}")

    def _keys(self, provider: str) -> list[dict]:
        _, payload = self.call("GET", f"/api/providers/{provider}/keys", None, "basic")
        keys = payload.get("keys") if isinstance(payload, dict) else payload
        return [key for key in keys or [] if isinstance(key, dict)]

    def _sync_key(self, provider: str, key_body: dict | None) -> None:
        wanted = provider + "-key"
        existing = [key for key in self._keys(provider) if key.get("name") == wanted]
        if key_body is None:
            for key in existing:
                self.call("DELETE", f"/api/providers/{provider}/keys/{key['id']}", None, "basic")
            return
        key_body = {"name": wanted, "models": ["*"], "weight": 1, **key_body}
        if existing:
            self.call("PUT", f"/api/providers/{provider}/keys/{existing[0]['id']}", key_body, "basic")
        else:
            self.call("POST", f"/api/providers/{provider}/keys", key_body, "basic")

    def _upsert_backend(self, spec: dict) -> None:
        """Register one custom OpenAI provider.

        base_url and allow_private_network are sent with admin Basic auth.
        Bifrost v2.9.0 returns 403 for those fields when dashboard auth is
        bypassed, so this runs only after the admin account exists.
        allow_private_network is set only for private URLs unless the
        backend record says otherwise.
        """
        name = spec["name"]
        if not spec.get("has_token"):
            print(
                f"warning: {name} has no API token. "
                "The backend always requires one. It was not registered."
            )
            return
        url = normalize_origin(spec["url"])
        private = backends.allow_private_network(url, spec.get("private") or "auto")
        custom = {"base_provider_type": "openai", "is_key_less": False}
        network = {
            "base_url": url,
            "allow_private_network": private,
            "default_request_timeout_in_seconds": 600,
            "max_retries": 0,
        }
        self._save_provider(name, network, custom)
        placeholder = spec.get("placeholder") or backends.token_placeholder(name)
        self._sync_key(name, {"value": placeholder})
        scope = "private" if private else "public"
        print(f"{name} -> {url} ({scope})")

    def _drop_legacy_providers(self, keep: set[str]) -> None:
        for name in LEGACY_PROVIDERS:
            if name in keep or not self._provider_exists(name):
                continue
            self.call("DELETE", f"/api/providers/{name}", None, "basic")
            print(f"removed legacy provider {name}")

    def provider_names(self) -> list[str]:
        _, payload = self.call("GET", "/api/providers", None, "basic")
        rows = payload.get("providers") if isinstance(payload, dict) else payload
        names = []
        for row in rows or []:
            if isinstance(row, dict) and row.get("name"):
                names.append(str(row["name"]))
            elif isinstance(row, str):
                names.append(row)
        return names

    def create_key(self, name: str, ttl: str, tokens: str, models: str) -> None:
        if not name or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,63}", name):
            raise AdminError("NAME must start with a letter or digit and use only letters, digits, ._ -")
        duration = parse_ttl(ttl)
        limit = parse_tokens(str(tokens))
        allowed = [part.strip() for part in (models or "").split(",") if part.strip()] or ["*"]
        if any(part == "*" or part.lower() == "all" for part in allowed):
            allowed = ["*"]
        print("Create virtual key")
        print(f"  name: {name}")
        print(f"  ttl: {'forever' if duration is None else ttl}")
        print(f"  tokens: {'unlimited' if limit is None else limit}")
        print(f"  models: {'all' if allowed == ['*'] else ', '.join(allowed)}")
        providers = self.provider_names()
        if not providers:
            raise AdminError("no providers are configured; run make provision")
        body = {
            "name": name,
            "is_active": True,
            "calendar_aligned": False,
            "allow_all_providers": False,
            "provider_configs": [
                {
                    "provider": provider,
                    "weight": 1,
                    "allowed_models": allowed,
                    "key_ids": ["*"],
                }
                for provider in providers
            ],
        }
        expires = None
        if duration is not None:
            expires = fmt_time(datetime.now(timezone.utc) + duration)
            body["expires_at"] = expires
        if limit is not None:
            body["rate_limit"] = {
                "token_max_limit": limit,
                "token_reset_duration": TOKEN_WINDOW,
            }
        _, payload = self.call(
            "POST",
            "/api/governance/virtual-keys",
            body,
            "basic",
        )
        vk = payload.get("virtual_key") if isinstance(payload, dict) else None
        if not isinstance(vk, dict):
            vk = payload if isinstance(payload, dict) else {}
        value = _secret_text(vk.get("value"))
        if not value:
            raise AdminError("virtual key was created but the response did not include the key value")
        print(f"name: {vk.get('name', name)}")
        print(f"id: {vk.get('id', '')}")
        shown_expiry = vk.get("expires_at") or expires
        print(f"expires_at: {shown_expiry if shown_expiry else 'never'}")
        print(f"token_max_limit: {limit if limit is not None else 'unlimited'}")
        if limit is not None:
            print(f"token_reset_duration: {TOKEN_WINDOW}")
        print(f"key: {value}")
        host = (self.settings.get("traefik_host") or "").strip() or "BIFROST_TRAEFIK_HOST"
        discovered, errors = self.discover_models()
        for line in errors:
            print(line, file=sys.stderr)
        if allowed == ["*"]:
            example_model = discovered[0] if discovered else ""
            usable = discovered
        else:
            example_model = allowed[0]
            usable = allowed
        print()
        if example_model:
            body = json.dumps(
                {"model": example_model, "messages": [{"role": "user", "content": "Hello"}]},
                separators=(",", ":"),
            )
            print(f"curl -sS {shlex.quote('https://' + host + '/v1/chat/completions')} \\")
            print(f"  -H {shlex.quote('Authorization: Bearer ' + value)} \\")
            print(f"  -H {shlex.quote('Content-Type: application/json')} \\")
            print(f"  -d {shlex.quote(body)}")
        else:
            print("No routable model name was discovered, so no curl example was printed.")
        print("models this key can use:")
        if usable:
            for name in usable:
                print(f"  {name}")
        elif allowed == ["*"]:
            print("  all")
        else:
            for name in allowed:
                print(f"  {name}")

    def _load_keys(self) -> list[dict]:
        _, payload = self.call(
            "GET",
            "/api/governance/virtual-keys?from_memory=true&redact_values=true",
            None,
            "basic",
        )
        rows = payload.get("virtual_keys") if isinstance(payload, dict) else payload
        return [row for row in rows or [] if isinstance(row, dict)]

    def find_key(self, name_or_id: str) -> dict:
        rows = self._load_keys()
        for row in rows:
            if row.get("id") == name_or_id:
                return row
        matches = [row for row in rows if row.get("name") == name_or_id]
        if len(matches) == 1:
            return matches[0]
        if not matches:
            raise AdminError(f"no virtual key named {name_or_id}")
        raise AdminError(f"more than one virtual key is named {name_or_id}; pass the id")

    def list_keys(self) -> None:
        rows = self._load_keys()
        if not rows:
            print("(no virtual keys)")
            return
        print(format_key_table(rows))

    def _query_backend(self, provider: str, url: str) -> tuple[int, str]:
        fetcher = getattr(self, "backend_fetch", None)
        if fetcher is not None:
            return fetcher(provider, url)
        fetch = getattr(self.transport, "fetch_backend", None)
        if fetch is None:
            return 0, ""
        return fetch(provider, url)

    def discover_models(self) -> tuple[list[str], list[str]]:
        """Prefixed model names clients send, and one error line per failed backend.

        Bifrost's own GET /v1/models needs a virtual key once inference auth is
        on, and a custom provider's list is often empty. Ask each configured
        backend directly. v2.9.0 routes `vllm/<id>` to the built-in provider
        and `llama/<id>` to the custom provider of that name.
        """
        names: list[str] = []
        errors: list[str] = []
        for spec in backends.configured_backends(self.settings):
            provider = spec["name"]
            url = (spec.get("url") or "").strip()
            configured = (spec.get("model") or "").strip()
            if not url and not configured:
                continue
            if url:
                if getattr(self, "backend_fetch", None) is None and not spec.get("has_token", True):
                    errors.append(f"{provider}: API token is empty. Copy the backend token and run make provision.")
                else:
                    status, body = self._query_backend(provider, url)
                    if status == 200:
                        ids = openai_model_ids(body)
                        if not ids:
                            errors.append(f"{provider}: no model ids from {models_url(url)}")
                        for model_id in ids:
                            routed = routable_model(provider, model_id)
                            if routed not in names:
                                names.append(routed)
                    else:
                        errors.append(discovery_failure(provider, url, status))
            if configured:
                routed = routable_model(provider, configured)
                if routed not in names:
                    names.append(routed)
        return names, errors

    def print_models(self) -> None:
        specs = backends.configured_backends(self.settings)
        names, errors = self.discover_models()
        grouped: dict[str, list[str]] = {}
        for name in names:
            provider = name.split("/", 1)[0]
            grouped.setdefault(provider, []).append(name)
        if not specs:
            print("no backends configured")
            return
        for spec in specs:
            provider = spec["name"]
            print(f"{provider}:")
            rows = grouped.get(provider) or []
            if rows:
                for name in rows:
                    print(f"  {name}")
                continue
            reason = next((line for line in errors if line.startswith(provider + ":")), "")
            print(f"  {reason or '(none)'}")

    def listed_models(self) -> list[str]:
        names, errors = self.discover_models()
        self._discover_errors = errors
        return names

    def info_key(self, name_or_id: str) -> None:
        print(format_key_table([self.find_key(name_or_id)]))

    def extend_key(self, name_or_id: str, ttl: str) -> None:
        duration = parse_ttl(ttl)
        row = self.find_key(name_or_id)
        if duration is None:
            # Bifrost v2.9.0 PUT treats "" as "clear expiry". Omitting the
            # field would leave the current expiry unchanged.
            self.call(
                "PUT",
                f"/api/governance/virtual-keys/{row['id']}",
                {"expires_at": ""},
                "basic",
            )
            print(f"name: {row.get('name')}")
            print(f"id: {row['id']}")
            print("expires_at: never")
            return
        now = datetime.now(timezone.utc)
        current = parse_time(row.get("expires_at"))
        # A permanent key has no expiry, so a finite TTL starts from now.
        base = current if current is not None and current > now else now
        new_expiry = base + duration
        if _token_limit(row) is not None:
            anchor = _window_anchor(row) or now
            if new_expiry > anchor + YEAR:
                raise AdminError(
                    "refusing to extend past 365 days from the token window start "
                    f"({fmt_time(anchor)}). The 1Y cap would reset while the key was still valid."
                )
        self.call(
            "PUT",
            f"/api/governance/virtual-keys/{row['id']}",
            {"expires_at": fmt_time(new_expiry)},
            "basic",
        )
        print(f"name: {row.get('name')}")
        print(f"id: {row['id']}")
        print(f"expires_at: {fmt_time(new_expiry)}")

    def topup_key(self, name_or_id: str, tokens: str) -> None:
        extra = parse_tokens(str(tokens))
        row = self.find_key(name_or_id)
        limit = _token_limit(row)
        if extra is not None and limit is None:
            raise AdminError(
                "this key has no token cap (unlimited). "
                "TOKENS=unlimited leaves it that way. "
                "Create a new key to set a finite TOKENS budget."
            )
        print(f"name: {row.get('name')}")
        print(f"id: {row['id']}")
        if extra is None:
            if limit is None:
                print("token_max_limit: unlimited")
                print("this key already has no token cap")
                return
            # An empty rate_limit object is Bifrost's removal request: every
            # maximum and window is omitted, so the stored cap is deleted.
            self.call(
                "PUT",
                f"/api/governance/virtual-keys/{row['id']}",
                {"rate_limit": {}},
                "basic",
            )
            print("token_max_limit: unlimited")
            return
        new_limit = limit + extra
        self.call(
            "PUT",
            f"/api/governance/virtual-keys/{row['id']}",
            {"rate_limit": {"token_max_limit": new_limit, "token_reset_duration": TOKEN_WINDOW}},
            "basic",
        )
        print(f"token_max_limit: {new_limit}")

    def revoke_key(self, name_or_id: str) -> None:
        row = self.find_key(name_or_id)
        self.call("DELETE", f"/api/governance/virtual-keys/{row['id']}", None, "basic")
        print(f"revoked {row.get('name')} ({row['id']})")


def _secret_text(value) -> str:
    if isinstance(value, dict):
        inner = value.get("value")
        return inner if isinstance(inner, str) else ""
    if isinstance(value, str):
        return value
    return ""


def _window_anchor(row: dict) -> datetime | None:
    rate = row.get("rate_limit") if isinstance(row.get("rate_limit"), dict) else {}
    return parse_time(rate.get("token_last_reset")) or parse_time(row.get("created_at"))


def _token_limit(row: dict) -> int | None:
    rate = row.get("rate_limit") if isinstance(row.get("rate_limit"), dict) else {}
    value = rate.get("token_max_limit")
    if value is None:
        return None
    try:
        return int(value)
    except (TypeError, ValueError):
        return None


def key_status(row: dict, now: datetime | None = None) -> str:
    moment = now or datetime.now(timezone.utc)
    expires = parse_time(row.get("expires_at"))
    if expires is not None and expires <= moment:
        return "expired"
    rate = row.get("rate_limit") if isinstance(row.get("rate_limit"), dict) else {}
    used = rate.get("token_current_usage")
    limit = rate.get("token_max_limit")
    if used is not None and limit is not None:
        try:
            if int(used) >= int(limit):
                return "exhausted"
        except (TypeError, ValueError):
            pass
    if row.get("is_active") is False:
        return "inactive"
    return "active"


def _relative_expiry(expires: datetime | None, now: datetime) -> str:
    if expires is None:
        return "-"
    seconds = int((expires - now).total_seconds())
    past = seconds < 0
    seconds = abs(seconds)
    if seconds < 3600:
        text = f"{max(seconds // 60, 0)}m"
    elif seconds < 86400:
        text = f"{seconds // 3600}h"
    else:
        text = f"{seconds // 86400}d"
    return f"{text} ago" if past else f"in {text}"


def key_models(row: dict) -> str:
    names: list[str] = []
    for cfg in row.get("provider_configs") or []:
        if not isinstance(cfg, dict):
            continue
        allowed = cfg.get("allowed_models")
        if not isinstance(allowed, list):
            continue
        for name in allowed:
            text = str(name)
            if text == "*":
                text = "all"
            if text not in names:
                names.append(text)
    return ",".join(names) if names else "-"


def key_columns(row: dict, now: datetime | None = None) -> list[str]:
    moment = now or datetime.now(timezone.utc)
    rate = row.get("rate_limit") if isinstance(row.get("rate_limit"), dict) else {}
    used = rate.get("token_current_usage")
    limit = _token_limit(row)
    expires = parse_time(row.get("expires_at"))
    if expires is None:
        expiry = "never"
    else:
        expiry = f"{_relative_expiry(expires, moment)} ({fmt_time(expires)})"
    if limit is None:
        tokens = "unlimited"
    else:
        tokens = f"{used if used is not None else '?'}/{limit}"
    return [
        str(row.get("name") or ""),
        str(row.get("id") or ""),
        expiry,
        tokens,
        key_models(row),
        key_status(row, moment),
    ]


def format_key_table(rows: list[dict], now: datetime | None = None) -> str:
    header = ["name", "id", "expiry", "tokens", "models", "status"]
    body = [key_columns(row, now) for row in rows]
    widths = [len(cell) for cell in header]
    for line in body:
        for index, cell in enumerate(line):
            widths[index] = max(widths[index], len(cell))
    def render(cells: list[str]) -> str:
        return "  ".join(cell.ljust(widths[index]) for index, cell in enumerate(cells)).rstrip()
    return "\n".join([render(header), *[render(line) for line in body]])


def key_choice_label(row: dict, now: datetime | None = None) -> str:
    cells = key_columns(row, now)
    return f"{cells[0]}  {cells[5]}  {cells[3]}  {cells[2]}"


def load_settings(env_file: str) -> dict:
    username = dotenv_get(env_file, "BIFROST_ADMIN_USERNAME").strip() or "admin"
    host = dotenv_get(env_file, "BIFROST_PROVIDER_HOST").strip()
    settings = {
        "username": username,
        "provider_host": host or backends.default_provider_host(
            os.environ.get("DOCKER_CONTEXT", ""),
        ),
        "llama_url": dotenv_get(env_file, "BIFROST_LLAMA_URL").strip(),
        "llama_has_token": bool(dotenv_get(env_file, "BIFROST_LLAMA_API_TOKEN")),
        "vllm_url": dotenv_get(env_file, "BIFROST_VLLM_URL").strip(),
        "vllm_model": dotenv_get(env_file, "BIFROST_VLLM_MODEL").strip(),
        "vllm_has_token": bool(dotenv_get(env_file, "BIFROST_VLLM_API_TOKEN")),
        "log_retention_days": parse_log_retention_days(dotenv_get(env_file, "BIFROST_LOG_RETENTION_DAYS")),
        "traefik_host": dotenv_get(env_file, "BIFROST_TRAEFIK_HOST").strip(),
        "allowed_origins": cors_origins_for_env(env_file),
    }
    listed = read_backend_store(env_file)
    if listed is not None:
        settings["backends"] = listed
    return settings


def _records_with_tokens(env_file: str) -> list[dict]:
    specs = backends.decode_backends(dotenv_get(env_file, "BIFROST_BACKENDS"))
    tokens = backends.decode_token_blob(dotenv_get(env_file, "BIFROST_BACKEND_TOKENS"))
    for spec in specs:
        spec["token"] = tokens.get(backends.slug(spec["name"]), "")
    return specs


def _save_records(env_file: str, specs: list[dict]) -> None:
    """Write the two fixed keys. The token is not part of BIFROST_BACKENDS and is not printed."""
    dotenv_set(env_file, "BIFROST_BACKENDS", backends.encode_backends(specs))
    dotenv_set(
        env_file,
        "BIFROST_BACKEND_TOKENS",
        backends.encode_token_blob([(spec["name"], spec.get("token") or "") for spec in specs]),
    )


def _drop_slug_keys(env_file: str, name: str) -> None:
    for field in _SLUG_FIELDS:
        dotenv_unset(env_file, backends.env_key(name, field))


def fold_slug_keys(env_file: str) -> int:
    """Move BIFROST_BACKEND_<SLUG>_* into BIFROST_BACKENDS and delete those keys.

    The shared env check deletes any key that is not in .env-dist. Per-backend
    keys can never all be listed there, so they are folded before that check.
    """
    if not os.path.isfile(env_file):
        return 0
    grouped: dict[str, dict[str, str]] = {}
    for line in Path(env_file).read_text().splitlines():
        match = _SLUG_KEY.match(line)
        if not match:
            continue
        grouped.setdefault(match.group(1), {})[match.group(2)] = match.group(3)
    if not grouped:
        return 0
    specs = _records_with_tokens(env_file)
    by_slug = {backends.slug(spec["name"]): spec for spec in specs}
    for slug_name, fields in grouped.items():
        spec = by_slug.get(slug_name)
        if spec is None:
            spec = {
                "name": slug_name.lower().replace("_", "-"),
                "app": "llama",
                "url": "",
                "model": "",
                "private": "auto",
                "source": "remote",
                "token": "",
            }
            specs.append(spec)
            by_slug[slug_name] = spec
        if fields.get("APP", "").strip():
            spec["app"] = fields["APP"].strip()
        if "URL" in fields:
            spec["url"] = fields["URL"].strip()
        if "MODEL" in fields:
            spec["model"] = fields["MODEL"].strip()
        if fields.get("PRIVATE", "").strip():
            spec["private"] = fields["PRIVATE"].strip()
        if fields.get("SOURCE", "").strip():
            spec["source"] = fields["SOURCE"].strip()
        if "TOKEN" in fields:
            spec["token"] = fields["TOKEN"]
    _save_records(env_file, specs)
    for slug_name, fields in grouped.items():
        for field in fields:
            dotenv_unset(env_file, f"BIFROST_BACKEND_{slug_name}_{field}")
    print(f"Folded {len(grouped)} backend records into BIFROST_BACKENDS.")
    return len(grouped)


def read_backend_store(env_file: str) -> list[dict] | None:
    fold_slug_keys(env_file)
    specs = _records_with_tokens(env_file)
    if not specs:
        return None
    for spec in specs:
        token = spec.pop("token", "")
        spec["has_token"] = bool(token)
        spec["placeholder"] = backends.token_placeholder(spec["name"])
    return specs


def _names(env_file: str) -> list[str]:
    return [spec["name"] for spec in backends.decode_backends(dotenv_get(env_file, "BIFROST_BACKENDS"))]


def write_backend_record(env_file: str, spec: dict) -> None:
    """Store one backend. The token is written into the token blob and not printed."""
    fold_slug_keys(env_file)
    name = spec["name"]
    specs = [item for item in _records_with_tokens(env_file) if item["name"] != name]
    previous = next((item for item in _records_with_tokens(env_file) if item["name"] == name), None)
    token = spec["token"] if "token" in spec else (previous or {}).get("token", "")
    specs.append({
        "name": name,
        "app": spec.get("app") or "llama",
        "url": spec.get("url") or "",
        "model": spec.get("model") or "",
        "private": spec.get("private") or "auto",
        "source": spec.get("source") or "remote",
        "token": token or "",
    })
    _save_records(env_file, specs)
    _drop_slug_keys(env_file, name)


def remove_backend_record(env_file: str, name: str) -> None:
    fold_slug_keys(env_file)
    specs = [item for item in _records_with_tokens(env_file) if item["name"] != name]
    _save_records(env_file, specs)
    _drop_slug_keys(env_file, name)


def dotenv_unset(env_file: str, key: str) -> None:
    subprocess.run([str(DOTENV), "-f", env_file, "set", key], capture_output=True, text=True)


CREATE_EXAMPLE = "make key-create NAME=bob TTL=7d TOKENS=1000000"
EXTEND_EXAMPLE = "make key-extend NAME=bob TTL=7d"
TOPUP_EXAMPLE = "make key-topup NAME=bob TOKENS=100000"
REVOKE_EXAMPLE = "YES=true make key-revoke NAME=bob"
INFO_EXAMPLE = "make key-info NAME=bob"
TTL_CHOICES = ["1h", "12h", "1d", "7d", "30d", "forever", "custom"]
TOKEN_CHOICES = ["1000000", "500k", "1M", "unlimited", "custom"]
WIZARD = ROOT / "_scripts" / "script-wizard"


def is_tty() -> bool:
    return sys.stdin.isatty()


def _wizard() -> str:
    if WIZARD.is_file() and os.access(WIZARD, os.X_OK):
        return str(WIZARD)
    return "script-wizard"


def wizard_ask(prompt: str, default: str = "") -> str:
    command = [_wizard(), "ask", prompt]
    if default:
        command.append(default)
    proc = subprocess.run(command, stdout=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        raise AdminError("cancelled")
    return proc.stdout.strip()


def wizard_choose(prompt: str, options: list[str], default: str = "") -> str:
    command = [_wizard(), "choose", prompt, *options]
    if default:
        command += ["--default", default]
    proc = subprocess.run(command, stdout=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        raise AdminError("cancelled")
    return proc.stdout.strip()


def wizard_select(prompt: str, options: list[str]) -> list[str]:
    command = [_wizard(), "select", "--json", prompt, *options, "--default", '["all"]']
    proc = subprocess.run(command, stdout=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        raise AdminError("cancelled")
    text = proc.stdout.strip()
    if not text:
        return []
    try:
        parsed = json.loads(text)
    except json.JSONDecodeError:
        return [line.strip() for line in text.splitlines() if line.strip()]
    if isinstance(parsed, list):
        return [str(item) for item in parsed]
    return [str(parsed)]


def wizard_confirm(prompt: str, default: str = "no") -> bool:
    proc = subprocess.run([_wizard(), "confirm", prompt, default])
    return proc.returncode == 0


def _yes_env() -> bool:
    return os.environ.get("YES", "").strip().lower() in {"true", "yes", "1"}


def _missing(fields: list[tuple[str, str]], example: str) -> list[str]:
    absent = [name for name, value in fields if not str(value).strip()]
    if absent and not is_tty():
        if len(absent) == 1:
            names = absent[0]
            verb = "is"
        else:
            names = ", ".join(absent[:-1]) + ", and " + absent[-1]
            verb = "are"
        raise AdminError(f"{names} {verb} required.\nExample: {example}")
    return absent


def _prompt_ttl(current: str = "") -> str:
    if current.strip():
        return current.strip()
    choice = wizard_choose("How long should this key last?", TTL_CHOICES, "7d")
    if choice != "custom":
        return choice
    return wizard_ask("Enter a TTL (for example 30m, 12h, 7d, 4w, or forever)", "7d")


def _prompt_tokens(current: str = "", default: str = "1000000") -> str:
    if current.strip():
        return current.strip()
    options = list(TOKEN_CHOICES)
    if default and default not in options:
        options.insert(0, default)
    choice = wizard_choose("What token budget should this key have?", options, default)
    if choice != "custom":
        return choice
    return wizard_ask(
        "Enter the token budget (for example 1000000, 500k, 1M, or unlimited)",
        default,
    )


def _prompt_models(client: Client, current: str = "") -> str:
    if current.strip():
        return current.strip()
    known = client.listed_models()
    for line in getattr(client, "_discover_errors", []):
        print(line, file=sys.stderr)
    options = ["all", *known]
    if not known and not getattr(client, "_discover_errors", []):
        print("No model names were listed by the providers. The default allows every model.")
    selected = wizard_select("Which models can this key use?", options)
    chosen = [item for item in selected if item and item != "all"]
    if not selected or "all" in selected or not chosen:
        return ""
    return ",".join(chosen)


def _prompt_key(client: Client, name: str) -> str:
    if name.strip():
        return name.strip()
    rows = client._load_keys()
    if not rows:
        raise AdminError("no virtual keys")
    labels = [key_choice_label(row) for row in rows]
    answer = wizard_choose("Choose a virtual key", labels)
    try:
        row = rows[labels.index(answer)]
    except ValueError as exc:
        raise AdminError("cancelled") from exc
    return str(row.get("id") or row.get("name") or "")


def _run_keys(command: str, client: Client) -> None:
    if command == "keys":
        if not is_tty():
            print(
                "\n".join([
                    "Virtual keys:",
                    "  make models",
                    f"  {CREATE_EXAMPLE}",
                    "  make key-list",
                    f"  {INFO_EXAMPLE}",
                    f"  {EXTEND_EXAMPLE}",
                    f"  {TOPUP_EXAMPLE}",
                    f"  {REVOKE_EXAMPLE}",
                    "  make keys",
                ])
            )
            return
        choice = wizard_choose(
            "Virtual keys",
            ["create", "list", "info", "extend", "topup", "revoke"],
            "list",
        )
        command = {
            "create": "key-create",
            "list": "key-list",
            "info": "key-info",
            "extend": "key-extend",
            "topup": "key-topup",
            "revoke": "key-revoke",
        }[choice]
    if command == "key-list":
        client.list_keys()
        return
    name = os.environ.get("NAME", "")
    ttl = os.environ.get("TTL", "")
    tokens = os.environ.get("TOKENS", "")
    models = os.environ.get("MODELS", "")
    if command == "key-create":
        absent = _missing([("NAME", name), ("TTL", ttl), ("TOKENS", tokens)], CREATE_EXAMPLE)
        if "NAME" in absent:
            name = wizard_ask("Enter a name for the virtual key")
        if "TTL" in absent:
            ttl = _prompt_ttl()
        if "TOKENS" in absent:
            tokens = _prompt_tokens()
        if not models.strip() and absent:
            models = _prompt_models(client)
        client.create_key(name, ttl, tokens, models)
        return
    if command == "key-info":
        if _missing([("NAME", name)], INFO_EXAMPLE):
            name = _prompt_key(client, "")
        client.info_key(name)
        return
    if command == "key-extend":
        absent = _missing([("NAME", name), ("TTL", ttl)], EXTEND_EXAMPLE)
        if "NAME" in absent:
            name = _prompt_key(client, "")
        if "TTL" in absent:
            ttl = _prompt_ttl()
        client.extend_key(name, ttl)
        return
    if command == "key-topup":
        absent = _missing([("NAME", name), ("TOKENS", tokens)], TOPUP_EXAMPLE)
        if "NAME" in absent:
            name = _prompt_key(client, "")
        if "TOKENS" in absent:
            tokens = _prompt_tokens(default="100000")
        client.topup_key(name, tokens)
        return
    if command == "key-revoke":
        if _missing([("NAME", name)], REVOKE_EXAMPLE):
            name = _prompt_key(client, "")
        if not _yes_env():
            if not is_tty():
                raise AdminError(f"refusing to revoke without confirmation.\nExample: {REVOKE_EXAMPLE}")
            row = client.find_key(name)
            if not wizard_confirm(f"Revoke virtual key {row.get('name')} ({row.get('id')})?", "no"):
                print("not revoked")
                return
        client.revoke_key(name)
        return
    raise AdminError(f"unknown command {command}")


ADD_EXAMPLE = (
    "make backend-add NAME=otherserver-vllm "
    "URL=https://vllm.otherserver.example.com TOKEN=... APP=vllm"
)


def _guess_app(url: str) -> str:
    host = ""
    try:
        from urllib.parse import urlparse
        host = (urlparse(url).hostname or "").lower()
    except ValueError:
        host = ""
    if host.startswith("vllm"):
        return "vllm"
    if host.startswith("llama"):
        return "llama"
    return ""


def migrate_legacy(env_file: str) -> None:
    """Copy old backend keys into the single BIFROST_BACKENDS line.

    Per-slug keys are folded and deleted first, so the shared env check
    does not offer to remove them. The old single llama/vLLM URL slots
    are copied only when the list is still empty.
    """
    fold_slug_keys(env_file)
    if _names(env_file):
        return
    host = dotenv_get(env_file, "BIFROST_PROVIDER_HOST").strip() or backends.default_provider_host(
        os.environ.get("DOCKER_CONTEXT", ""),
    )
    moved = False
    llama_url = dotenv_get(env_file, "BIFROST_LLAMA_URL").strip()
    if llama_url:
        write_backend_record(env_file, {
            "name": backends.provider_name(host, "llama"),
            "app": "llama",
            "url": llama_url,
            "model": "",
            "private": "auto",
            "source": "legacy",
            "token": dotenv_get(env_file, "BIFROST_LLAMA_API_TOKEN"),
        })
        moved = True
    vllm_url = dotenv_get(env_file, "BIFROST_VLLM_URL").strip()
    if vllm_url:
        write_backend_record(env_file, {
            "name": backends.provider_name(host, "vllm"),
            "app": "vllm",
            "url": vllm_url,
            "model": dotenv_get(env_file, "BIFROST_VLLM_MODEL").strip(),
            "private": "auto",
            "source": "legacy",
            "token": dotenv_get(env_file, "BIFROST_VLLM_API_TOKEN"),
        })
        moved = True
    if moved:
        print("Moved the previous llama.cpp and vLLM URLs into the backend list.")


def backend_add(env_file: str) -> None:
    url = os.environ.get("URL", "").strip()
    app = os.environ.get("APP", "").strip().lower()
    name = os.environ.get("NAME", "").strip()
    token = os.environ.get("TOKEN", "")
    private = os.environ.get("PRIVATE", "auto").strip() or "auto"
    if not url:
        if not is_tty():
            raise AdminError(f"URL and TOKEN are required.\nExample: {ADD_EXAMPLE}")
        url = wizard_ask("OpenAI-compatible base URL (no path)", "")
    if not app:
        app = _guess_app(url)
        if not app:
            if not is_tty():
                raise AdminError(f"APP=llama or APP=vllm is required.\nExample: {ADD_EXAMPLE}")
            app = wizard_choose("Is this llama.cpp or vLLM?", ["llama", "vllm"], "vllm")
    if app.startswith("llama"):
        app = "llama"
    elif app.startswith("vllm"):
        app = "vllm"
    else:
        raise AdminError("APP must be llama or vllm")
    if not name:
        name = backends.name_from_url(url, app)
        if is_tty():
            name = wizard_ask("Provider name", name)
    if not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)+", name):
        raise AdminError("NAME must be lowercase words separated by hyphens, for example mrfusion-docker-nvidia-llama")
    if name in {"llama", "vllm"}:
        raise AdminError("NAME cannot be the bare provider llama or vllm")
    if not token:
        if not is_tty():
            raise AdminError(f"TOKEN is required.\nExample: {ADD_EXAMPLE}")
        token = wizard_ask("API token for this backend", "")
    if not token:
        raise AdminError("TOKEN is empty. The backend always requires one.")
    write_backend_record(env_file, {
        "name": name,
        "app": app,
        "url": url,
        "model": os.environ.get("MODEL", "").strip(),
        "private": private,
        "source": "remote",
        "token": token,
    })
    scope = "private" if backends.allow_private_network(url, private) else "public"
    print(f"added {name}")
    print(f"  url: {url}")
    print(f"  app: {app}")
    print(f"  network: {scope}")
    print("  token: set")
    print("Run make install so Bifrost registers this provider.")


def backend_list(env_file: str) -> None:
    specs = read_backend_store(env_file) or []
    if not specs:
        print("(no backends)")
        return
    for spec in specs:
        scope = "private" if backends.allow_private_network(spec["url"], spec.get("private") or "auto") else "public"
        token = "set" if spec.get("has_token") else "unset"
        print(f"{spec['name']}  {spec.get('app')}  {scope}  token={token}  {spec.get('source') or 'remote'}")
        print(f"  {spec.get('url')}")


def backend_remove(env_file: str) -> None:
    name = os.environ.get("NAME", "").strip()
    if not name:
        if not is_tty():
            raise AdminError("NAME is required.\nExample: make backend-remove NAME=otherserver-vllm")
        specs = read_backend_store(env_file) or []
        if not specs:
            raise AdminError("no backends")
        name = wizard_choose("Remove which backend?", [spec["name"] for spec in specs])
    known = _names(env_file)
    if name not in known:
        raise AdminError(f"no backend named {name}")
    remove_backend_record(env_file, name)
    print(f"removed {name}")
    print("Run make install so Bifrost drops that provider.")


def main(argv: list[str]) -> int:
    if not argv:
        raise AdminError("missing command")
    command, *rest = argv
    env_file = os.environ.get("ENV_FILE", "")
    if command == "ensure-secrets":
        if not env_file:
            raise AdminError("ENV_FILE is required")
        ensure_secrets(env_file)
        return 0
    if not env_file:
        raise AdminError("ENV_FILE is required")
    # These only edit the env file. They must run before install, when
    # PROJECT_NAME is unset and no container exists.
    if command == "backend-add":
        backend_add(env_file)
        return 0
    if command == "backend-list":
        backend_list(env_file)
        return 0
    if command == "backend-remove":
        backend_remove(env_file)
        return 0
    if command == "migrate-legacy":
        migrate_legacy(env_file)
        return 0
    if command == "fold-backend-keys":
        fold_slug_keys(env_file)
        return 0
    client = Client(DockerTransport(), load_settings(env_file))
    if command == "provision":
        client.provision()
    elif command == "models":
        client.print_models()
    elif command in {"keys", "key-create", "key-list", "key-info", "key-extend", "key-topup", "key-revoke"}:
        _run_keys(command, client)
    else:
        raise AdminError(f"unknown command {command}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv[1:]))
    except AdminError as exc:
        print(f"error: {exc}", file=sys.stderr)
        raise SystemExit(1)
