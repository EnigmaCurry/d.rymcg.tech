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

YEAR = timedelta(days=365)
TOKEN_WINDOW = "1Y"
LLAMA_PROVIDER = "llama"
VLLM_PROVIDER = "vllm"
KEY_NAME = {"llama": "llama-backend", "vllm": "vllm-backend"}
PLACEHOLDER = {
    "admin": "__BIFROST_ADMIN_PASSWORD__",
    "setup": "__BIFROST_SETUP_TOKEN__",
    "llama": "__BIFROST_LLAMA_API_TOKEN__",
    "vllm": "__BIFROST_VLLM_API_TOKEN__",
}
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


def parse_ttl(value: str) -> timedelta:
    """A single duration, not a calendar period. At most 365 days."""
    match = re.fullmatch(r"(\d+)([smhdw])", (value or "").strip())
    if not match:
        raise AdminError(
            "TTL must look like 30m, 12h, 7d, or 4w (one unit, no calendar months)"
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


def client_config_for_put(current: object, retention_days: int) -> dict:
    """Full client_config for PUT /api/config.

    v2.9.0 copies many client fields from the request, and it rejects
    log_retention_days below 1 even when the field is omitted (that reads
    as 0). Start from the GET body so fields such as allowed_origins and
    initial_pool_size are not cleared, then set the flags this app owns
    and a retention of at least 1.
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
    return raw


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


class Transport:
    def request(self, method: str, path: str, body: dict | None, auth: str):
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
        _, session = self.call("GET", "/api/session/is-auth-enabled", None, "none")
        enabled = bool(isinstance(session, dict) and session.get("is_auth_enabled"))
        if not enabled:
            _, current = self.call("GET", "/api/config", None, "setup")
            self.call(
                "PUT",
                "/api/config",
                {
                    "client_config": client_config_for_put(current, retention),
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
        if enforced and client_config.get("log_retention_days") == retention:
            return
        self.call("PUT", "/api/config", {"client_config": client_config_for_put(current, retention)}, "basic")
        print("Updated client config (auth on inference, no direct keys, log retention)")

    def provision(self) -> None:
        self.wait_healthy()
        self.ensure_admin()
        if self.settings["llama_url"]:
            self._upsert_llama()
        else:
            print("llama.cpp provider skipped (BIFROST_LLAMA_URL is blank)")
        if self.settings["vllm_url"]:
            if not self.settings["vllm_model"]:
                raise AdminError("BIFROST_VLLM_MODEL is required when BIFROST_VLLM_URL is set")
            self._upsert_vllm()
        else:
            print("vLLM provider skipped (BIFROST_VLLM_URL is blank)")
        print("provision finished")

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
        wanted = KEY_NAME[provider]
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

    def _upsert_llama(self) -> None:
        has_token = self.settings["llama_has_token"]
        custom = {"base_provider_type": "openai", "is_key_less": not has_token}
        network = {
            "base_url": normalize_origin(self.settings["llama_url"]),
            "allow_private_network": True,
            "default_request_timeout_in_seconds": 600,
            "max_retries": 0,
        }
        self._save_provider(LLAMA_PROVIDER, network, custom)
        if has_token:
            self._sync_key(LLAMA_PROVIDER, {"value": PLACEHOLDER["llama"]})
        else:
            self._sync_key(LLAMA_PROVIDER, None)
            print(
                "warning: BIFROST_LLAMA_API_TOKEN is blank. "
                "If llama.cpp has LLAMA_PUBLIC_ROUTE=false, copy LLAMA_API_TOKEN here "
                "or that server will reject these calls."
            )
        print(f"llama.cpp -> {network['base_url']}")

    def _upsert_vllm(self) -> None:
        network = {
            "allow_private_network": True,
            "default_request_timeout_in_seconds": 600,
            "max_retries": 0,
        }
        self._save_provider(VLLM_PROVIDER, network, None)
        value = PLACEHOLDER["vllm"] if self.settings["vllm_has_token"] else ""
        if not self.settings["vllm_has_token"]:
            print(
                "warning: BIFROST_VLLM_API_TOKEN is blank. "
                "If vLLM has VLLM_PUBLIC_ROUTE=false, copy VLLM_API_TOKEN here "
                "or that server will reject these calls."
            )
        self._sync_key(
            VLLM_PROVIDER,
            {
                "value": value,
                "vllm_key_config": {
                    "url": normalize_origin(self.settings["vllm_url"]),
                    "model_name": self.settings["vllm_model"],
                },
            },
        )
        print(f"vLLM -> {normalize_origin(self.settings['vllm_url'])} ({self.settings['vllm_model']})")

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
        try:
            limit = int(tokens)
        except (TypeError, ValueError) as exc:
            raise AdminError("TOKENS must be a positive integer") from exc
        if limit <= 0:
            raise AdminError("TOKENS must be a positive integer")
        allowed = [part.strip() for part in (models or "").split(",") if part.strip()] or ["*"]
        providers = self.provider_names()
        if not providers:
            raise AdminError("no providers are configured; run make provision")
        expires = fmt_time(datetime.now(timezone.utc) + duration)
        _, payload = self.call(
            "POST",
            "/api/governance/virtual-keys",
            {
                "name": name,
                "is_active": True,
                "calendar_aligned": False,
                "allow_all_providers": False,
                "expires_at": expires,
                "provider_configs": [
                    {
                        "provider": provider,
                        "weight": 1,
                        "allowed_models": allowed,
                        "key_ids": ["*"],
                    }
                    for provider in providers
                ],
                "rate_limit": {
                    "token_max_limit": limit,
                    "token_reset_duration": TOKEN_WINDOW,
                },
            },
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
        print(f"expires_at: {vk.get('expires_at', expires)}")
        print(f"token_max_limit: {limit}")
        print(f"token_reset_duration: {TOKEN_WINDOW}")
        print(f"key: {value}")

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
        for row in rows:
            _print_key(row)

    def info_key(self, name_or_id: str) -> None:
        _print_key(self.find_key(name_or_id))

    def extend_key(self, name_or_id: str, ttl: str) -> None:
        duration = parse_ttl(ttl)
        row = self.find_key(name_or_id)
        now = datetime.now(timezone.utc)
        current = parse_time(row.get("expires_at")) or now
        base = current if current > now else now
        new_expiry = base + duration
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
        try:
            extra = int(tokens)
        except (TypeError, ValueError) as exc:
            raise AdminError("TOKENS must be a positive integer") from exc
        if extra <= 0:
            raise AdminError("TOKENS must be a positive integer")
        row = self.find_key(name_or_id)
        limit = _token_limit(row)
        if limit is None:
            raise AdminError("this key has no token_max_limit to add to")
        new_limit = limit + extra
        self.call(
            "PUT",
            f"/api/governance/virtual-keys/{row['id']}",
            {"rate_limit": {"token_max_limit": new_limit, "token_reset_duration": TOKEN_WINDOW}},
            "basic",
        )
        print(f"name: {row.get('name')}")
        print(f"id: {row['id']}")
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
    return int(value)


def _print_key(row: dict) -> None:
    rate = row.get("rate_limit") if isinstance(row.get("rate_limit"), dict) else {}
    providers = []
    for cfg in row.get("provider_configs") or []:
        if isinstance(cfg, dict) and cfg.get("provider"):
            providers.append(str(cfg["provider"]))
    used = rate.get("token_current_usage")
    limit = rate.get("token_max_limit")
    print(
        "\t".join(
            [
                str(row.get("name") or ""),
                str(row.get("id") or ""),
                "active" if row.get("is_active") else "inactive",
                str(row.get("expires_at") or "-"),
                f"{used if used is not None else '?'}/{limit if limit is not None else '?'}",
                ",".join(providers),
            ]
        )
    )


def load_settings(env_file: str) -> dict:
    username = dotenv_get(env_file, "BIFROST_ADMIN_USERNAME").strip() or "admin"
    return {
        "username": username,
        "llama_url": dotenv_get(env_file, "BIFROST_LLAMA_URL").strip(),
        "llama_has_token": bool(dotenv_get(env_file, "BIFROST_LLAMA_API_TOKEN")),
        "vllm_url": dotenv_get(env_file, "BIFROST_VLLM_URL").strip(),
        "vllm_model": dotenv_get(env_file, "BIFROST_VLLM_MODEL").strip(),
        "vllm_has_token": bool(dotenv_get(env_file, "BIFROST_VLLM_API_TOKEN")),
        "log_retention_days": parse_log_retention_days(dotenv_get(env_file, "BIFROST_LOG_RETENTION_DAYS")),
    }


def _need(name: str) -> str:
    value = os.environ.get(name, "").strip()
    if not value:
        raise AdminError(f"{name} is required")
    return value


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
    client = Client(DockerTransport(), load_settings(env_file))
    if command == "provision":
        client.provision()
    elif command == "key-create":
        client.create_key(_need("NAME"), _need("TTL"), _need("TOKENS"), os.environ.get("MODELS", ""))
    elif command == "key-list":
        client.list_keys()
    elif command == "key-info":
        client.info_key(_need("NAME"))
    elif command == "key-extend":
        client.extend_key(_need("NAME"), _need("TTL"))
    elif command == "key-topup":
        client.topup_key(_need("NAME"), _need("TOKENS"))
    elif command == "key-revoke":
        client.revoke_key(_need("NAME"))
    else:
        raise AdminError(f"unknown command {command}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv[1:]))
    except AdminError as exc:
        print(f"error: {exc}", file=sys.stderr)
        raise SystemExit(1)
