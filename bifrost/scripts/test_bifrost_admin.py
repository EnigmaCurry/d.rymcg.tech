#!/usr/bin/env python3
"""Unit tests for the bifrost admin helper and rendered compose templates."""

from __future__ import annotations

import importlib.util
import io
import os
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest import mock
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent


def _confirm_prompt(prompt: str, question: str | None = None) -> str:
    """Run the shared confirm helper on a tty and return the prompt it shows."""
    import pty
    import select
    import shlex

    extra = "" if question is None else " " + shlex.quote(question)
    command = "\n".join([
        f"source {shlex.quote(str(ROOT / '_scripts' / 'funcs.sh'))}",
        "BIN=/no/such/bin",
        f"confirm no {shlex.quote(prompt)}{extra} || true",
    ])
    master, slave = pty.openpty()
    proc = subprocess.Popen(
        ["bash", "-c", command],
        stdin=slave,
        stdout=slave,
        stderr=slave,
        close_fds=True,
    )
    os.close(slave)
    chunks: list[bytes] = []
    try:
        deadline = time.time() + 5
        while time.time() < deadline:
            ready, _, _ = select.select([master], [], [], 0.2)
            if master in ready:
                try:
                    data = os.read(master, 4096)
                except OSError:
                    break
                if not data:
                    break
                chunks.append(data)
                if b"(y/N)" in b"".join(chunks):
                    os.write(master, b"n\n")
            if proc.poll() is not None and not ready:
                break
        proc.wait(timeout=5)
    finally:
        os.close(master)
    return b"".join(chunks).decode(errors="replace")


def _env_check(env: Path) -> subprocess.CompletedProcess[str]:
    """The shared check that warns about keys missing from .env-dist."""
    env_vars = {key: value for key, value in os.environ.items() if key not in {"DRT_ENV_DIR", "YES"}}
    return subprocess.run(
        [str(ROOT / "_scripts" / "validate_env_file"), str(env)],
        capture_output=True,
        text=True,
        env=env_vars,
    )
SPEC = importlib.util.spec_from_file_location("bifrost_admin", HERE / "bifrost_admin.py")
admin = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(admin)


class FakeTransport(admin.Transport):
    def __init__(self, routes):
        self.routes = routes
        self.calls = []
        self.restarts = []

    def restart(self):
        self.restarts.append("bifrost")

    def request(self, method, path, body, auth):
        self.calls.append((method, path, body, auth))
        key = (method, path.split("?", 1)[0])
        handler = self.routes.get(key) or self.routes.get((method, path))
        if handler is None:
            raise admin.AdminError(f"{method} {path} failed (404): missing")
        status, payload = handler(body, auth)
        if status >= 400:
            message = payload.get("message") if isinstance(payload, dict) else payload
            raise admin.AdminError(f"{method} {path} failed ({status}): {message}")
        return status, payload


def settings(**kwargs):
    base = {
        "username": "admin",
        "llama_url": "http://llama:8080/v1",
        "llama_has_token": True,
        "vllm_url": "http://vllm:8000/",
        "vllm_model": "Qwen/Qwen3-0.6B",
        "vllm_has_token": False,
        "log_retention_days": 7,
        "traefik_host": "bifrost.example.com",
        "allowed_origins": ["https://bifrost.example.com"],
    }
    base.update(kwargs)
    return base


class PolicyTests(unittest.TestCase):
    def test_password_policy(self):
        self.assertEqual(admin.password_problems("short"), [
            "at least 12 characters",
            "one uppercase letter",
            "one number",
            "one special character",
        ])
        password = admin.generate_password()
        self.assertEqual(admin.password_problems(password), [])
        self.assertNotIn("$", password)
        self.assertNotIn("=", password)

    def test_ttl(self):
        self.assertEqual(admin.parse_ttl("7d"), timedelta(days=7))
        self.assertEqual(admin.parse_ttl("365d"), timedelta(days=365))
        self.assertEqual(admin.parse_ttl("12h"), timedelta(hours=12))
        self.assertIsNone(admin.parse_ttl("never"))
        self.assertIsNone(admin.parse_ttl("NEVER"))
        self.assertIsNone(admin.parse_ttl(" Never "))
        self.assertIsNone(admin.parse_ttl("forever"))
        self.assertIsNone(admin.parse_ttl("FOREVER"))
        self.assertIsNone(admin.parse_ttl(" Forever "))
        self.assertEqual(admin.parse_tokens("1000000"), 1000000)
        self.assertEqual(admin.parse_tokens("500k"), 500000)
        self.assertEqual(admin.parse_tokens("1M"), 1000000)
        self.assertIsNone(admin.parse_tokens("unlimited"))
        self.assertIsNone(admin.parse_tokens("UNLIMITED"))
        self.assertIsNone(admin.parse_tokens(" Unlimited "))
        self.assertEqual(admin.routable_model("llama", "qwen4.gguf"), "llama/qwen4.gguf")
        self.assertEqual(admin.routable_model("llama", "llama/qwen4.gguf"), "llama/qwen4.gguf")
        self.assertEqual(admin.routable_model("vllm", "Qwen/Qwen3"), "vllm/Qwen/Qwen3")
        self.assertEqual(
            admin.discovery_failure("llama", "http://llama:8080", 401),
            "llama: 401 from http://llama:8080/v1/models",
        )
        with self.assertRaises(admin.AdminError):
            admin.parse_tokens("lots")
        with self.assertRaises(admin.AdminError):
            admin.parse_tokens("0")
        with self.assertRaises(admin.AdminError):
            admin.parse_tokens("none")
        with self.assertRaises(admin.AdminError) as forever_err:
            admin.parse_ttl("always")
        self.assertIn("forever", str(forever_err.exception))
        with self.assertRaises(admin.AdminError):
            admin.parse_ttl("nevermore")
        with self.assertRaises(admin.AdminError):
            admin.parse_ttl("forevermore")
        self.assertEqual(admin.parse_log_retention_days(""), 7)
        self.assertEqual(admin.parse_log_retention_days("30"), 30)
        with self.assertRaises(admin.AdminError):
            admin.parse_log_retention_days("0")
        with self.assertRaises(admin.AdminError):
            admin.parse_log_retention_days("nope")
        with self.assertRaises(admin.AdminError):
            admin.parse_ttl("366d")
        with self.assertRaises(admin.AdminError):
            admin.parse_ttl("1Y")
        with self.assertRaises(admin.AdminError):
            admin.parse_ttl("1M")

    def test_origin(self):
        self.assertEqual(admin.normalize_origin("http://llama:8080/v1/"), "http://llama:8080")
        self.assertEqual(admin.normalize_origin("http://vllm:8000"), "http://vllm:8000")


class ProvisionTests(unittest.TestCase):
    def test_first_provision_keeps_client_config_and_posts_keys_separately(self):
        def config(_body, _auth):
            return 200, {"client_config": {
                "log_retention_days": 0,
                "allow_direct_keys": True,
                "initial_pool_size": 50,
                "allowed_origins": ["https://ops.example.com"],
                "enforce_vk_object_ownership": None,
            }}

        def missing(_body, _auth):
            return 404, {"message": "missing"}

        def ok(_body, _auth):
            return 200, {"keys": []}

        transport = FakeTransport({
            ("GET", "/health"): lambda *_: (200, {"status": "ok"}),
            ("GET", "/api/session/is-auth-enabled"): lambda *_: (200, {"is_auth_enabled": False}),
            ("GET", "/api/config"): config,
            ("PUT", "/api/config"): lambda *_: (200, {}),
            ("GET", "/api/providers/llama"): missing,
            ("GET", "/api/providers/vllm"): missing,
            ("GET", "/api/providers/local-llama"): missing,
            ("GET", "/api/providers/local-vllm"): missing,
            ("POST", "/api/providers"): lambda *_: (200, {}),
            ("GET", "/api/providers/local-llama/keys"): ok,
            ("GET", "/api/providers/local-vllm/keys"): ok,
            ("POST", "/api/providers/local-llama/keys"): lambda *_: (200, {}),
            ("POST", "/api/providers/local-vllm/keys"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings(vllm_has_token=True))
        buf = io.StringIO()
        with mock.patch.object(admin.time, "sleep"), redirect_stdout(buf):
            client.provision()
        self.assertNotIn("BIFROST_LLAMA_API_TOKEN is empty", buf.getvalue())
        self.assertNotIn("BIFROST_VLLM_API_TOKEN is empty", buf.getvalue())
        put = next(body for method, path, body, _auth in transport.calls if method == "PUT" and path == "/api/config")
        self.assertEqual(put["client_config"]["log_retention_days"], 7)
        self.assertEqual(put["client_config"]["initial_pool_size"], 50)
        self.assertEqual(put["client_config"]["allowed_origins"], ["https://bifrost.example.com"])
        self.assertNotIn("enforce_vk_object_ownership", put["client_config"])
        self.assertNotIn("framework_config", put)
        self.assertIs(put["client_config"]["enforce_auth_on_inference"], True)
        self.assertIs(put["client_config"]["allow_direct_keys"], False)
        self.assertEqual(put["auth_config"]["admin_password"], admin.PLACEHOLDER["admin"])
        self.assertEqual(put["auth_config"]["setup_token"], admin.PLACEHOLDER["setup"])
        self.assertIs(put["auth_config"]["disable_auth_on_inference"], True)
        self.assertEqual(put["auth_config"]["admin_username"], "admin")
        creates = [body for method, path, body, _auth in transport.calls if method == "POST" and path == "/api/providers"]
        self.assertEqual(len(creates), 2)
        for body in creates:
            self.assertNotIn("keys", body)
            self.assertIs(body["network_config"]["allow_private_network"], True)
        llama = next(body for body in creates if body["provider"] == "local-llama")
        self.assertEqual(llama["network_config"]["base_url"], "http://llama:8080")
        self.assertEqual(llama["custom_provider_config"]["base_provider_type"], "openai")
        self.assertIs(llama["custom_provider_config"]["is_key_less"], False)
        self.assertIs(llama["network_config"]["allow_private_network"], True)
        provider_posts = [auth for method, path, _body, auth in transport.calls if method == "POST" and path == "/api/providers"]
        self.assertEqual(provider_posts, ["basic", "basic"])
        vllm = next(body for body in creates if body["provider"] == "local-vllm")
        self.assertEqual(vllm["custom_provider_config"]["base_provider_type"], "openai")
        self.assertEqual(vllm["network_config"]["base_url"], "http://vllm:8000")
        llama_key = next(body for method, path, body, _auth in transport.calls if path == "/api/providers/local-llama/keys" and method == "POST")
        self.assertEqual(llama_key["models"], ["*"])
        self.assertEqual(llama_key["value"], admin.PLACEHOLDER["llama"])
        self.assertNotIn("keys", llama_key)
        vllm_key = next(body for method, path, body, _auth in transport.calls if path == "/api/providers/local-vllm/keys" and method == "POST")
        self.assertEqual(vllm_key["models"], ["*"])
        self.assertEqual(vllm_key["value"], admin.PLACEHOLDER["vllm"])
        self.assertNotIn("vllm_key_config", vllm_key)

    def test_keyless_llama_does_not_post_a_key(self):
        transport = FakeTransport({
            ("GET", "/health"): lambda *_: (200, {}),
            ("GET", "/api/session/is-auth-enabled"): lambda *_: (200, {
                "is_auth_enabled": True,
                "inference_auth_enforced": True,
            }),
            ("GET", "/api/config"): lambda *_: (200, {"client_config": {
                "allow_direct_keys": False,
                "log_retention_days": 7,
                "initial_pool_size": 50,
                "allowed_origins": ["https://bifrost.example.com"],
            }}),
            ("GET", "/api/providers/llama"): lambda *_: (200, {"name": "llama"}),
            ("PUT", "/api/providers/llama"): lambda *_: (200, {}),
            ("GET", "/api/providers/llama/keys"): lambda *_: (200, {"keys": [{"id": "k1", "name": "llama-backend"}]}),
            ("DELETE", "/api/providers/llama/keys/k1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings(llama_has_token=False, vllm_url=""))
        buf = io.StringIO()
        with mock.patch.object(admin.time, "sleep"), redirect_stdout(buf):
            client.provision()
        self.assertIn("local-llama has no API token", buf.getvalue())
        self.assertIn("not registered", buf.getvalue())
        posted = [path for method, path, _body, _auth in transport.calls if method == "POST"]
        self.assertNotIn("/api/providers/llama/keys", posted)
        self.assertNotIn("/api/providers", posted)
        self.assertNotIn("/api/config", [path for method, path, _b, _a in transport.calls if method == "PUT"])
        deleted = [path for method, path, _b, _a in transport.calls if method == "DELETE"]
        self.assertEqual(deleted, [])

    def test_existing_admin_repairs_zero_log_retention_without_clearing_fields(self):
        transport = FakeTransport({
            ("GET", "/health"): lambda *_: (200, {}),
            ("GET", "/api/session/is-auth-enabled"): lambda *_: (200, {
                "is_auth_enabled": True,
                "inference_auth_enforced": True,
            }),
            ("GET", "/api/config"): lambda *_: (200, {"client_config": {
                "allow_direct_keys": False,
                "enforce_auth_on_inference": True,
                "log_retention_days": 0,
                "initial_pool_size": 40,
                "max_request_body_size_mb": 100,
            }}),
            ("PUT", "/api/config"): lambda *_: (200, {}),
            ("GET", "/api/providers/llama"): lambda *_: (404, {}),
            ("GET", "/api/providers/local-llama"): lambda *_: (404, {}),
            ("POST", "/api/providers"): lambda *_: (200, {}),
            ("GET", "/api/providers/local-llama/keys"): lambda *_: (200, {"keys": []}),
            ("POST", "/api/providers/local-llama/keys"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings(vllm_url="", log_retention_days=30))
        with mock.patch.object(admin.time, "sleep"), redirect_stdout(io.StringIO()):
            client.provision()
        put = next(body for method, path, body, _auth in transport.calls if method == "PUT" and path == "/api/config")
        self.assertEqual(put["client_config"]["log_retention_days"], 30)
        self.assertEqual(put["client_config"]["initial_pool_size"], 40)
        self.assertEqual(put["client_config"]["max_request_body_size_mb"], 100)
        self.assertEqual(put["client_config"]["allowed_origins"], ["https://bifrost.example.com"])
        self.assertNotIn("framework_config", put)


class CorsTests(unittest.TestCase):
    def test_blank_list_uses_admin_and_inference_hosts(self):
        self.assertEqual(
            admin.cors_origins("", True, "bifrost-admin.example.com", "bifrost.example.com"),
            ["https://bifrost-admin.example.com", "https://bifrost.example.com"],
        )
        self.assertEqual(
            admin.cors_origins("", False, "bifrost-admin.example.com", "bifrost.example.com"),
            ["https://bifrost.example.com"],
        )
        self.assertNotIn("*", admin.cors_origins("", True, "admin.example.com", "api.example.com"))

    def test_explicit_list_is_used_as_written(self):
        self.assertEqual(
            admin.cors_origins(
                "https://extra.example.com, https://bifrost.example.com",
                True,
                "bifrost-admin.example.com",
                "bifrost.example.com",
            ),
            ["https://extra.example.com", "https://bifrost.example.com"],
        )
        self.assertEqual(
            admin.cors_origins("*,https://app.example.com", False, "", "bifrost.example.com"),
            ["*", "https://app.example.com"],
        )

    def test_star_default_is_replaced_and_other_client_fields_stay(self):
        transport = FakeTransport({
            ("GET", "/health"): lambda *_: (200, {}),
            ("GET", "/api/session/is-auth-enabled"): lambda *_: (200, {
                "is_auth_enabled": True,
                "inference_auth_enforced": True,
            }),
            ("GET", "/api/config"): lambda *_: (200, {"client_config": {
                "allow_direct_keys": False,
                "enforce_auth_on_inference": True,
                "log_retention_days": 7,
                "initial_pool_size": 40,
                "allowed_origins": ["*"],
                "max_request_body_size_mb": 100,
            }}),
            ("PUT", "/api/config"): lambda *_: (200, {}),
            ("GET", "/api/providers/llama"): lambda *_: (404, {}),
            ("GET", "/api/providers/local-llama"): lambda *_: (404, {}),
        })
        wanted = ["https://bifrost-admin.example.com", "https://extra.example.com"]
        client = admin.Client(transport, settings(
            llama_url="",
            vllm_url="",
            allowed_origins=wanted,
        ))
        with mock.patch.object(admin.time, "sleep"), redirect_stdout(io.StringIO()):
            client.provision()
        puts = [body for method, path, body, _auth in transport.calls if method == "PUT" and path == "/api/config"]
        self.assertEqual(len(puts), 1)
        self.assertEqual(puts[0]["client_config"]["allowed_origins"], wanted)
        self.assertEqual(puts[0]["client_config"]["initial_pool_size"], 40)
        self.assertEqual(puts[0]["client_config"]["max_request_body_size_mb"], 100)
        self.assertEqual(puts[0]["client_config"]["log_retention_days"], 7)
        self.assertNotIn("framework_config", puts[0])

    def test_same_origins_do_not_write_config_again(self):
        wanted = ["https://bifrost-admin.example.com", "https://bifrost.example.com"]
        transport = FakeTransport({
            ("GET", "/health"): lambda *_: (200, {}),
            ("GET", "/api/session/is-auth-enabled"): lambda *_: (200, {
                "is_auth_enabled": True,
                "inference_auth_enforced": True,
            }),
            ("GET", "/api/config"): lambda *_: (200, {"client_config": {
                "allow_direct_keys": False,
                "enforce_auth_on_inference": True,
                "log_retention_days": 7,
                "initial_pool_size": 40,
                "allowed_origins": wanted,
            }}),
            ("PUT", "/api/config"): lambda *_: (200, {}),
            ("GET", "/api/providers/llama"): lambda *_: (404, {}),
            ("GET", "/api/providers/local-llama"): lambda *_: (404, {}),
        })
        client = admin.Client(transport, settings(llama_url="", vllm_url="", allowed_origins=wanted))
        buf = io.StringIO()
        with mock.patch.object(admin.time, "sleep"), redirect_stdout(buf):
            client.provision()
        puts = [path for method, path, _body, _auth in transport.calls if method == "PUT"]
        self.assertEqual(puts, [])
        self.assertEqual(transport.restarts, [])
        self.assertNotIn("Restarted Bifrost", buf.getvalue())

    def test_restart_when_bifrost_reports_restart_required(self):
        wanted = ["https://bifrost-admin.example.com", "https://bifrost.example.com"]
        phase = {"value": "before"}

        def get_config(_body, _auth):
            if phase["value"] == "restarted":
                return 200, {"client_config": {
                    "allow_direct_keys": False,
                    "enforce_auth_on_inference": True,
                    "log_retention_days": 7,
                    "initial_pool_size": 40,
                    "allowed_origins": wanted,
                }}
            if phase["value"] == "saved":
                return 200, {
                    "client_config": {
                        "allow_direct_keys": False,
                        "enforce_auth_on_inference": True,
                        "log_retention_days": 7,
                        "initial_pool_size": 40,
                        "allowed_origins": wanted,
                    },
                    "restart_required": {
                        "required": True,
                        "reason": "Allowed origins settings have been updated. A restart is required for changes to take full effect.",
                    },
                }
            return 200, {"client_config": {
                "allow_direct_keys": False,
                "enforce_auth_on_inference": True,
                "log_retention_days": 7,
                "initial_pool_size": 40,
                "allowed_origins": ["*"],
            }}

        def put_config(_body, _auth):
            phase["value"] = "saved"
            return 200, {}

        transport = FakeTransport({
            ("GET", "/health"): lambda *_: (200, {}),
            ("GET", "/api/session/is-auth-enabled"): lambda *_: (200, {
                "is_auth_enabled": True,
                "inference_auth_enforced": True,
            }),
            ("GET", "/api/config"): get_config,
            ("PUT", "/api/config"): put_config,
            ("GET", "/api/providers/llama"): lambda *_: (404, {}),
            ("GET", "/api/providers/local-llama"): lambda *_: (404, {}),
        })

        def restart():
            transport.restarts.append("bifrost")
            phase["value"] = "restarted"

        transport.restart = restart
        client = admin.Client(transport, settings(llama_url="", vllm_url="", allowed_origins=wanted))
        buf = io.StringIO()
        with mock.patch.object(admin.time, "sleep"), redirect_stdout(buf):
            client.provision()
        self.assertEqual(transport.restarts, ["bifrost"])
        self.assertIn("Restarted Bifrost to apply CORS origins.", buf.getvalue())
        self.assertNotIn("warning:", buf.getvalue())
        puts = [body for method, path, body, _auth in transport.calls if method == "PUT" and path == "/api/config"]
        self.assertEqual(len(puts), 1)
        self.assertEqual(puts[0]["client_config"]["allowed_origins"], wanted)
        self.assertEqual(puts[0]["client_config"]["initial_pool_size"], 40)


class KeyTests(unittest.TestCase):
    def test_create_prints_secret_once_and_sets_lifetime_cap(self):
        transport = FakeTransport({
            ("GET", "/api/providers"): lambda *_: (200, {"providers": [{"name": "llama"}, {"name": "vllm"}]}),
            ("POST", "/api/governance/virtual-keys"): lambda *_: (200, {
                "virtual_key": {
                    "id": "vk1",
                    "name": "bob",
                    "value": {"value": "sk-bf-secret", "type": "plain_text"},
                    "expires_at": "2026-12-17T00:00:00Z",
                },
            }),
        })
        client = admin.Client(transport, settings(llama_url="http://llama:8080", vllm_url=""))
        client.backend_fetch = lambda provider, url: (200, '{"data":[{"id":"qwen4.gguf"}]}')
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.create_key("bob", "7d", "1000000", "")
        text = buf.getvalue()
        self.assertEqual(sum(1 for line in text.splitlines() if line == "key: sk-bf-secret"), 1)
        self.assertIn("Create virtual key", text)
        self.assertIn("https://bifrost.example.com/v1/chat/completions", text)
        self.assertIn("Authorization: Bearer sk-bf-secret", text)
        self.assertIn("local-llama/qwen4.gguf", text)
        self.assertNotIn("your-model", text)
        body = transport.calls[1][2]
        self.assertIs(body["calendar_aligned"], False)
        self.assertEqual(body["rate_limit"], {"token_max_limit": 1000000, "token_reset_duration": "1Y"})
        self.assertEqual(body["provider_configs"][0]["allowed_models"], ["*"])
        self.assertEqual(body["provider_configs"][0]["key_ids"], ["*"])
        expires = admin.parse_time(body["expires_at"])
        delta = expires - datetime.now(timezone.utc)
        self.assertGreater(delta, timedelta(days=6, hours=23))
        self.assertLess(delta, timedelta(days=7, hours=1))

    def test_list_hides_the_secret(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "is_active": True,
                "expires_at": "2099-12-17T00:00:00Z",
                "value": {"value": "sk-bf-secret"},
                "rate_limit": {"token_max_limit": 10, "token_current_usage": 2},
                "provider_configs": [{"provider": "llama"}],
            }]}),
        })
        client = admin.Client(transport, settings())
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.list_keys()
        text = buf.getvalue()
        self.assertNotIn("sk-bf-secret", text)
        self.assertIn("bob", text)
        self.assertIn("2/10", text)
        self.assertIn("name", text)
        self.assertIn("active", text)

    def test_restricted_key_curl_uses_the_allowed_model(self):
        transport = FakeTransport({
            ("GET", "/api/providers"): lambda *_: (200, {"providers": [{"name": "llama"}]}),
            ("POST", "/api/governance/virtual-keys"): lambda *_: (200, {
                "virtual_key": {"value": {"value": "sk-bf-secret"}},
            }),
        })
        client = admin.Client(transport, settings(llama_url="http://llama:8080", vllm_url="", vllm_model=""))
        client.backend_fetch = lambda provider, url: (200, '{"data":[{"id":"first.gguf"},{"id":"second.gguf"}]}')
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.create_key("bob", "7d", "1000000", "local-llama/second.gguf")
        text = buf.getvalue()
        self.assertIn('"model":"local-llama/second.gguf"', text)
        self.assertIn("models this key can use:", text)
        self.assertIn("  local-llama/second.gguf", text)
        self.assertNotIn("first.gguf", text.split("models this key can use:", 1)[1])

    def test_models_target_lists_prefixed_names_or_the_failure(self):
        client = admin.Client(FakeTransport({}), settings(
            llama_url="http://llama:8080",
            vllm_url="",
            vllm_model="",
        ))
        client.backend_fetch = lambda provider, url: (0, "")
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.print_models()
        text = buf.getvalue()
        self.assertIn("local-llama: could not reach http://llama:8080/v1/models", text)
        self.assertNotIn("vllm:", text)

    def test_backend_401_is_reported_and_vllm_names_are_prefixed(self):
        client = admin.Client(FakeTransport({}), settings(
            llama_url="http://llama:8080",
            vllm_url="http://vllm:8000",
            vllm_model="served-name",
        ))

        def fetch(provider, url):
            if provider == "local-llama":
                return 401, ""
            return 200, '{"data":[{"id":"Qwen/Qwen3"}]}'

        client.backend_fetch = fetch
        err = io.StringIO()
        with redirect_stderr(err):
            names = client.listed_models()
            for line in client._discover_errors:
                print(line, file=err)
        self.assertEqual(names, ["local-vllm/Qwen/Qwen3", "local-vllm/served-name"])
        self.assertIn("local-llama: 401 from http://llama:8080/v1/models", err.getvalue())
        self.assertNotIn("token", err.getvalue().lower())

    def test_key_table_marks_expired_and_exhausted(self):
        now = datetime(2026, 12, 10, tzinfo=timezone.utc)
        rows = [
            {
                "name": "old",
                "id": "vk-old",
                "is_active": True,
                "expires_at": "2026-12-01T00:00:00Z",
                "rate_limit": {"token_max_limit": 10, "token_current_usage": 1},
                "provider_configs": [{"allowed_models": ["*"]}],
            },
            {
                "name": "spent",
                "id": "vk-spent",
                "is_active": True,
                "expires_at": "2026-12-20T00:00:00Z",
                "rate_limit": {"token_max_limit": 10, "token_current_usage": 10},
                "provider_configs": [{"allowed_models": ["qwen3"]}],
            },
        ]
        text = admin.format_key_table(rows, now)
        self.assertIn("name", text.splitlines()[0])
        self.assertIn("expiry", text.splitlines()[0])
        self.assertIn("expired", text)
        self.assertIn("exhausted", text)
        self.assertIn("ago", text)
        self.assertIn("in ", text)
        self.assertIn("all", text)
        self.assertIn("qwen3", text)

    def test_key_create_without_a_tty_shows_one_example(self):
        env = {
            "ENV_FILE": "/tmp/bifrost-missing.env",
            "PROJECT_NAME": "bifrost",
            "DOCKER_COMPOSE_FILE_ARGS": "-f docker-compose.yaml",
            "NAME": "",
            "TTL": "",
            "TOKENS": "",
            "MODELS": "",
            "YES": "",
        }
        with mock.patch.dict(os.environ, env, clear=False):
            with self.assertRaises(admin.AdminError) as caught:
                admin.main(["key-create"])
        message = str(caught.exception)
        self.assertIn("NAME, TTL, and TOKENS are required.", message)
        self.assertEqual(message.count("required."), 1)
        self.assertIn(admin.CREATE_EXAMPLE, message)

    def test_key_create_prompts_on_a_tty(self):
        transport = FakeTransport({
            ("GET", "/v1/models"): lambda *_: (200, {"data": [{"id": "qwen3"}]}),
            ("GET", "/api/providers"): lambda *_: (200, {"providers": [{"name": "vllm"}]}),
            ("POST", "/api/governance/virtual-keys"): lambda *_: (200, {
                "virtual_key": {"id": "vk1", "name": "bob", "value": "sk-bf-secret", "expires_at": "2026-12-17T00:00:00Z"},
            }),
        })
        client = admin.Client(transport, settings(llama_url="http://llama:8080", vllm_url="", vllm_model=""))
        client.backend_fetch = lambda provider, url: (200, '{"data":[{"id":"qwen4.gguf"},{"id":"local-llama/already"}]}')
        prompts = []

        def choose(prompt, options, default=""):
            prompts.append(options)
            if "forever" in options:
                return "7d"
            if "unlimited" in options:
                return "1M"
            return options[0]

        def select(prompt, options):
            prompts.append(options)
            return ["all"]

        env = {"NAME": "", "TTL": "", "TOKENS": "", "MODELS": ""}
        with mock.patch.dict(os.environ, env, clear=False), \
                mock.patch.object(admin, "is_tty", return_value=True), \
                mock.patch.object(admin, "wizard_ask", side_effect=["bob"]), \
                mock.patch.object(admin, "wizard_choose", side_effect=choose), \
                mock.patch.object(admin, "wizard_select", side_effect=select), \
                redirect_stdout(io.StringIO()):
            admin._run_keys("key-create", client)
        self.assertEqual(prompts[0], ["1h", "12h", "1d", "7d", "30d", "forever", "custom"])
        self.assertEqual(prompts[1], ["1000000", "500k", "1M", "unlimited", "custom"])
        self.assertIn("all", prompts[2])
        self.assertIn("local-llama/qwen4.gguf", prompts[2])
        self.assertIn("local-llama/already", prompts[2])
        self.assertNotIn("qwen4.gguf", prompts[2])
        body = next(item[2] for item in transport.calls if item[0] == "POST")
        self.assertEqual(body["rate_limit"]["token_max_limit"], 1000000)
        self.assertEqual(body["provider_configs"][0]["allowed_models"], ["*"])

    def test_revoke_confirms_on_a_tty_and_refuses_without_one(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "is_active": True,
                "expires_at": "2026-12-20T00:00:00Z",
                "rate_limit": {"token_max_limit": 10, "token_current_usage": 1},
            }]}),
        })
        client = admin.Client(transport, settings())
        with mock.patch.dict(os.environ, {"NAME": "bob", "YES": ""}, clear=False):
            with self.assertRaises(admin.AdminError) as caught:
                admin._run_keys("key-revoke", client)
        self.assertIn("YES=true make key-revoke NAME=bob", str(caught.exception))
        confirmed = []

        def confirm(prompt, default="no"):
            confirmed.append(default)
            return False

        with mock.patch.dict(os.environ, {"NAME": "bob", "YES": ""}, clear=False), \
                mock.patch.object(admin, "is_tty", return_value=True), \
                mock.patch.object(admin, "wizard_confirm", side_effect=confirm), \
                redirect_stdout(io.StringIO()):
            admin._run_keys("key-revoke", client)
        self.assertEqual(confirmed, ["no"])
        self.assertNotIn("DELETE", [item[0] for item in transport.calls])

    def test_project_help_ignores_the_note_comment(self):
        proc = subprocess.run(
            [str(ROOT / "_scripts" / "project_help"), str(ROOT / "bifrost"), str(ROOT / "_scripts" / "Makefile.projects"), str(ROOT / "bifrost" / "Makefile")],
            capture_output=True,
            text=True,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("Note:", proc.stderr)
        self.assertNotIn("No such file", proc.stderr)
        self.assertIn("make keys", proc.stdout)
        self.assertIn("make key-create", proc.stdout)
        self.assertIn("make models", proc.stdout)
        self.assertIn("make backend-add", proc.stdout)
        self.assertIn("make backend-list", proc.stdout)
        self.assertIn("make backend-remove", proc.stdout)

    def test_extend_refuses_to_pass_the_year_window(self):
        anchor = datetime.now(timezone.utc) - timedelta(days=300)
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "expires_at": admin.fmt_time(datetime.now(timezone.utc) + timedelta(days=60)),
                "rate_limit": {"token_last_reset": admin.fmt_time(anchor), "token_max_limit": 10},
            }]}),
        })
        client = admin.Client(transport, settings())
        with self.assertRaises(admin.AdminError):
            client.extend_key("bob", "70d")

    def test_topup_adds_to_the_cap(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "rate_limit": {"token_max_limit": 1000, "token_reset_duration": "1Y"},
            }]}),
            ("PUT", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings())
        with redirect_stdout(io.StringIO()):
            client.topup_key("bob", "250")
        body = next(body for method, path, body, _auth in transport.calls if method == "PUT")
        self.assertEqual(body["rate_limit"]["token_max_limit"], 1250)
        self.assertEqual(body["rate_limit"]["token_reset_duration"], "1Y")

    def test_revoke_deletes_by_id(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1", "name": "bob",
            }]}),
            ("DELETE", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings())
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.revoke_key("bob")
        self.assertIn("revoked bob (vk1)", buf.getvalue())
        self.assertIn("DELETE", transport.calls[-1][0])

    def test_create_never_omits_expires_at(self):
        transport = FakeTransport({
            ("GET", "/api/providers"): lambda *_: (200, {"providers": [{"name": "llama"}]}),
            ("POST", "/api/governance/virtual-keys"): lambda *_: (200, {
                "virtual_key": {
                    "id": "vk1",
                    "name": "bob",
                    "value": {"value": "sk-bf-secret"},
                },
            }),
        })
        client = admin.Client(transport, settings(llama_url="http://llama:8080", vllm_url=""))
        client.backend_fetch = lambda provider, url: (200, '{"data":[{"id":"qwen4.gguf"}]}')
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.create_key("bob", "NEVER", "1000000", "")
        text = buf.getvalue()
        body = next(item[2] for item in transport.calls if item[0] == "POST")
        self.assertNotIn("expires_at", body)
        self.assertEqual(body["rate_limit"]["token_max_limit"], 1000000)
        self.assertIn("ttl: forever", text)
        self.assertIn("expires_at: never", text)
        self.assertNotIn("expires_at: None", text)
        self.assertNotIn("- (-)", text)

    def test_create_unlimited_omits_rate_limit(self):
        transport = FakeTransport({
            ("GET", "/api/providers"): lambda *_: (200, {"providers": [{"name": "llama"}]}),
            ("POST", "/api/governance/virtual-keys"): lambda *_: (200, {
                "virtual_key": {
                    "id": "vk1",
                    "name": "bob",
                    "value": {"value": "sk-bf-secret"},
                    "expires_at": "2026-12-27T00:00:00Z",
                },
            }),
        })
        client = admin.Client(transport, settings(llama_url="http://llama:8080", vllm_url=""))
        client.backend_fetch = lambda provider, url: (200, '{"data":[{"id":"qwen4.gguf"}]}')
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.create_key("bob", "7d", "Unlimited", "")
        text = buf.getvalue()
        body = next(item[2] for item in transport.calls if item[0] == "POST")
        self.assertNotIn("rate_limit", body)
        self.assertIn("expires_at", body)
        self.assertIn("tokens: unlimited", text)
        self.assertIn("token_max_limit: unlimited", text)
        self.assertNotIn("token_reset_duration:", text)
        self.assertNotIn("?/", text)

    def test_create_never_and_unlimited_together(self):
        transport = FakeTransport({
            ("GET", "/api/providers"): lambda *_: (200, {"providers": [{"name": "llama"}]}),
            ("POST", "/api/governance/virtual-keys"): lambda *_: (200, {
                "virtual_key": {"id": "vk1", "name": "bob", "value": "sk-bf-secret"},
            }),
        })
        client = admin.Client(transport, settings(llama_url="http://llama:8080", vllm_url=""))
        client.backend_fetch = lambda provider, url: (200, '{"data":[{"id":"qwen4.gguf"}]}')
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.create_key("bob", "never", "unlimited", "")
        body = next(item[2] for item in transport.calls if item[0] == "POST")
        self.assertNotIn("expires_at", body)
        self.assertNotIn("rate_limit", body)
        text = buf.getvalue()
        self.assertIn("ttl: forever", text)
        self.assertIn("expires_at: never", text)
        self.assertIn("token_max_limit: unlimited", text)

    def test_create_forever_omits_expires_at(self):
        transport = FakeTransport({
            ("GET", "/api/providers"): lambda *_: (200, {"providers": [{"name": "llama"}]}),
            ("POST", "/api/governance/virtual-keys"): lambda *_: (200, {
                "virtual_key": {
                    "id": "vk1",
                    "name": "bob",
                    "value": {"value": "sk-bf-secret"},
                },
            }),
        })
        client = admin.Client(transport, settings(llama_url="http://llama:8080", vllm_url=""))
        client.backend_fetch = lambda provider, url: (200, '{"data":[{"id":"qwen4.gguf"}]}')
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.create_key("bob", "FOREVER", "1000000", "")
        text = buf.getvalue()
        body = next(item[2] for item in transport.calls if item[0] == "POST")
        self.assertNotIn("expires_at", body)
        self.assertEqual(body["rate_limit"]["token_max_limit"], 1000000)
        self.assertIn("ttl: forever", text)
        self.assertIn("expires_at: never", text)
        self.assertNotIn("expires_at: None", text)

    def test_create_rejects_invalid_ttl_and_tokens(self):
        client = admin.Client(FakeTransport({}), settings())
        with self.assertRaises(admin.AdminError) as ttl_err:
            client.create_key("bob", "always", "1000", "")
        self.assertIn("forever", str(ttl_err.exception))
        with self.assertRaises(admin.AdminError) as token_err:
            client.create_key("bob", "7d", "none", "")
        self.assertIn("unlimited", str(token_err.exception))

    def test_list_and_info_show_never_and_unlimited(self):
        rows = [{
            "id": "vk1",
            "name": "bob",
            "is_active": True,
            "provider_configs": [{"allowed_models": ["*"]}],
        }]
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": rows}),
        })
        client = admin.Client(transport, settings())
        listed = io.StringIO()
        with redirect_stdout(listed):
            client.list_keys()
        info = io.StringIO()
        with redirect_stdout(info):
            client.info_key("bob")
        for text in (listed.getvalue(), info.getvalue()):
            self.assertIn("never", text)
            self.assertIn("unlimited", text)
            self.assertIn("active", text)
            self.assertNotIn("- (-)", text)
            self.assertNotIn("?/", text)
            self.assertNotIn("/?", text)

    def test_permanent_and_unlimited_status_is_active(self):
        now = datetime(2026, 12, 10, tzinfo=timezone.utc)
        permanent = {
            "name": "perm",
            "id": "vk-perm",
            "is_active": True,
            "rate_limit": {"token_max_limit": 10, "token_current_usage": 1},
            "provider_configs": [{"allowed_models": ["*"]}],
        }
        unlimited = {
            "name": "open",
            "id": "vk-open",
            "is_active": True,
            "expires_at": "2026-12-20T00:00:00Z",
            "rate_limit": {"token_current_usage": 99},
            "provider_configs": [{"allowed_models": ["*"]}],
        }
        bare = {
            "name": "bare",
            "id": "vk-bare",
            "is_active": True,
            "provider_configs": [{"allowed_models": ["*"]}],
        }
        self.assertEqual(admin.key_status(permanent, now), "active")
        self.assertEqual(admin.key_status(unlimited, now), "active")
        self.assertEqual(admin.key_status(bare, now), "active")
        text = admin.format_key_table([permanent, unlimited, bare], now)
        self.assertIn("never", text)
        self.assertIn("unlimited", text)
        self.assertNotIn("- (-)", text)
        self.assertNotIn("?/", text)

    def test_extend_to_never_clears_expiry(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "expires_at": "2026-12-27T00:00:00Z",
                "rate_limit": {"token_max_limit": 10},
            }]}),
            ("PUT", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings())
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.extend_key("bob", "never")
        put = next(item for item in transport.calls if item[0] == "PUT")
        self.assertEqual(put[1], "/api/governance/virtual-keys/vk1")
        self.assertEqual(put[2], {"expires_at": ""})
        self.assertIn("expires_at: never", buf.getvalue())

    def test_extend_to_forever_clears_expiry(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "expires_at": "2026-12-27T00:00:00Z",
                "rate_limit": {"token_max_limit": 10},
            }]}),
            ("PUT", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings())
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.extend_key("bob", "forever")
        put = next(item for item in transport.calls if item[0] == "PUT")
        self.assertEqual(put[1], "/api/governance/virtual-keys/vk1")
        self.assertEqual(put[2], {"expires_at": ""})
        self.assertIn("expires_at: never", buf.getvalue())

    def test_extend_from_never_sets_expiry_from_now(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "created_at": admin.fmt_time(datetime.now(timezone.utc) - timedelta(days=2)),
                "rate_limit": {"token_max_limit": 10},
            }]}),
            ("PUT", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings())
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.extend_key("bob", "7d")
        body = next(item[2] for item in transport.calls if item[0] == "PUT")
        expires = admin.parse_time(body["expires_at"])
        delta = expires - datetime.now(timezone.utc)
        self.assertGreater(delta, timedelta(days=6, hours=23))
        self.assertLess(delta, timedelta(days=7, hours=1))
        self.assertIn("expires_at:", buf.getvalue())
        self.assertNotIn("never", buf.getvalue())

    def test_extend_rejects_invalid_ttl(self):
        client = admin.Client(FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1", "name": "bob",
            }]}),
        }), settings())
        with self.assertRaises(admin.AdminError):
            client.extend_key("bob", "always")

    def test_topup_unlimited_key_explains_and_does_not_put(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
            }]}),
            ("PUT", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings())
        with self.assertRaises(admin.AdminError) as caught:
            client.topup_key("bob", "250")
        self.assertIn("unlimited", str(caught.exception).lower())
        self.assertNotIn("PUT", [item[0] for item in transport.calls])

    def test_topup_unlimited_clears_an_existing_cap(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "rate_limit": {"token_max_limit": 1000, "token_reset_duration": "1Y"},
            }]}),
            ("PUT", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings())
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.topup_key("bob", "UNLIMITED")
        body = next(item[2] for item in transport.calls if item[0] == "PUT")
        self.assertEqual(body, {"rate_limit": {}})
        self.assertIn("token_max_limit: unlimited", buf.getvalue())

    def test_topup_unlimited_on_already_unlimited_is_a_noop(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "rate_limit": None,
            }]}),
            ("PUT", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings())
        buf = io.StringIO()
        with redirect_stdout(buf):
            client.topup_key("bob", "unlimited")
        self.assertNotIn("PUT", [item[0] for item in transport.calls])
        self.assertIn("already has no token cap", buf.getvalue())
        self.assertIn("unlimited", buf.getvalue())

    def test_topup_rejects_invalid_tokens(self):
        client = admin.Client(FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "rate_limit": {"token_max_limit": 10},
            }]}),
        }), settings())
        with self.assertRaises(admin.AdminError):
            client.topup_key("bob", "lots")

    def test_wizard_offers_forever_and_unlimited(self):
        transport = FakeTransport({
            ("GET", "/api/providers"): lambda *_: (200, {"providers": [{"name": "llama"}]}),
            ("POST", "/api/governance/virtual-keys"): lambda *_: (200, {
                "virtual_key": {"id": "vk1", "name": "bob", "value": "sk-bf-secret"},
            }),
        })
        client = admin.Client(transport, settings(llama_url="http://llama:8080", vllm_url="", vllm_model=""))
        client.backend_fetch = lambda provider, url: (200, '{"data":[{"id":"qwen4.gguf"}]}')
        prompts = []

        def choose(prompt, options, default=""):
            prompts.append((prompt, options, default))
            if "forever" in options:
                return "forever"
            if "unlimited" in options:
                return "unlimited"
            return options[0]

        env = {"NAME": "bob", "TTL": "", "TOKENS": "", "MODELS": "all"}
        buf = io.StringIO()
        with mock.patch.dict(os.environ, env, clear=False), \
                mock.patch.object(admin, "is_tty", return_value=True), \
                mock.patch.object(admin, "wizard_choose", side_effect=choose), \
                redirect_stdout(buf):
            admin._run_keys("key-create", client)
        self.assertIn("forever", prompts[0][1])
        self.assertNotIn("never", prompts[0][1])
        self.assertIn("unlimited", prompts[1][1])
        body = next(item[2] for item in transport.calls if item[0] == "POST")
        self.assertNotIn("expires_at", body)
        self.assertNotIn("rate_limit", body)
        self.assertIn("ttl: forever", buf.getvalue())
        self.assertIn("expires_at: never", buf.getvalue())
        self.assertIn("token_max_limit: unlimited", buf.getvalue())

    def test_extend_wizard_offers_forever(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "expires_at": "2026-12-27T00:00:00Z",
            }]}),
            ("PUT", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings())
        seen = []

        def choose(prompt, options, default=""):
            seen.append(options)
            return "forever"

        env = {"NAME": "bob", "TTL": ""}
        with mock.patch.dict(os.environ, env, clear=False), \
                mock.patch.object(admin, "is_tty", return_value=True), \
                mock.patch.object(admin, "wizard_choose", side_effect=choose), \
                redirect_stdout(io.StringIO()):
            admin._run_keys("key-extend", client)
        self.assertIn("forever", seen[0])
        self.assertNotIn("never", seen[0])
        body = next(item[2] for item in transport.calls if item[0] == "PUT")
        self.assertEqual(body, {"expires_at": ""})

    def test_cli_create_accepts_forever_and_never(self):
        for ttl in ("forever", "FOREVER", "never", "NEVER"):
            with self.subTest(ttl=ttl):
                transport = FakeTransport({
                    ("GET", "/api/providers"): lambda *_: (200, {"providers": [{"name": "llama"}]}),
                    ("POST", "/api/governance/virtual-keys"): lambda *_: (200, {
                        "virtual_key": {"id": "vk1", "name": "bob", "value": "sk-bf-secret"},
                    }),
                })
                client = admin.Client(transport, settings(llama_url="http://llama:8080", vllm_url=""))
                client.backend_fetch = lambda provider, url: (200, '{"data":[{"id":"qwen4.gguf"}]}')
                env = {"NAME": "bob", "TTL": ttl, "TOKENS": "1000000", "MODELS": "all"}
                buf = io.StringIO()
                with mock.patch.dict(os.environ, env, clear=False), \
                        mock.patch.object(admin, "is_tty", return_value=False), \
                        redirect_stdout(buf):
                    admin._run_keys("key-create", client)
                body = next(item[2] for item in transport.calls if item[0] == "POST")
                self.assertNotIn("expires_at", body)
                text = buf.getvalue()
                self.assertIn("ttl: forever", text)
                self.assertIn("expires_at: never", text)

    def test_cli_extend_accepts_forever_and_never(self):
        for ttl in ("forever", "FOREVER", "never", "NEVER"):
            with self.subTest(ttl=ttl):
                transport = FakeTransport({
                    ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                        "id": "vk1",
                        "name": "bob",
                        "expires_at": "2026-12-27T00:00:00Z",
                    }]}),
                    ("PUT", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
                })
                client = admin.Client(transport, settings())
                env = {"NAME": "bob", "TTL": ttl}
                buf = io.StringIO()
                with mock.patch.dict(os.environ, env, clear=False), \
                        mock.patch.object(admin, "is_tty", return_value=False), \
                        redirect_stdout(buf):
                    admin._run_keys("key-extend", client)
                body = next(item[2] for item in transport.calls if item[0] == "PUT")
                self.assertEqual(body, {"expires_at": ""})
                self.assertIn("expires_at: never", buf.getvalue())

    def test_custom_ttl_prompt_accepts_forever_and_never(self):
        for typed in ("forever", "never"):
            with self.subTest(typed=typed):
                transport = FakeTransport({
                    ("GET", "/api/providers"): lambda *_: (200, {"providers": [{"name": "llama"}]}),
                    ("POST", "/api/governance/virtual-keys"): lambda *_: (200, {
                        "virtual_key": {"id": "vk1", "name": "bob", "value": "sk-bf-secret"},
                    }),
                })
                client = admin.Client(transport, settings(llama_url="http://llama:8080", vllm_url=""))
                client.backend_fetch = lambda provider, url: (200, '{"data":[{"id":"qwen4.gguf"}]}')
                asked = []

                def choose(prompt, options, default=""):
                    if "forever" in options:
                        return "custom"
                    if "unlimited" in options:
                        return "1000000"
                    return options[0]

                def ask(prompt, default=""):
                    asked.append(prompt)
                    return typed

                env = {"NAME": "bob", "TTL": "", "TOKENS": "", "MODELS": "all"}
                buf = io.StringIO()
                with mock.patch.dict(os.environ, env, clear=False), \
                        mock.patch.object(admin, "is_tty", return_value=True), \
                        mock.patch.object(admin, "wizard_choose", side_effect=choose), \
                        mock.patch.object(admin, "wizard_ask", side_effect=ask), \
                        redirect_stdout(buf):
                    admin._run_keys("key-create", client)
                self.assertTrue(any("forever" in prompt for prompt in asked))
                body = next(item[2] for item in transport.calls if item[0] == "POST")
                self.assertNotIn("expires_at", body)
                self.assertIn("ttl: forever", buf.getvalue())
                self.assertIn("expires_at: never", buf.getvalue())

    def test_topup_wizard_offers_unlimited(self):
        transport = FakeTransport({
            ("GET", "/api/governance/virtual-keys"): lambda *_: (200, {"virtual_keys": [{
                "id": "vk1",
                "name": "bob",
                "rate_limit": {"token_max_limit": 1000, "token_reset_duration": "1Y"},
            }]}),
            ("PUT", "/api/governance/virtual-keys/vk1"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings())
        seen = []

        def choose(prompt, options, default=""):
            seen.append((options, default))
            return "unlimited"

        env = {"NAME": "bob", "TOKENS": ""}
        with mock.patch.dict(os.environ, env, clear=False), \
                mock.patch.object(admin, "is_tty", return_value=True), \
                mock.patch.object(admin, "wizard_choose", side_effect=choose), \
                redirect_stdout(io.StringIO()):
            admin._run_keys("key-topup", client)
        self.assertIn("unlimited", seen[0][0])
        self.assertEqual(seen[0][1], "100000")
        body = next(item[2] for item in transport.calls if item[0] == "PUT")
        self.assertEqual(body, {"rate_limit": {}})


class SecretFileTests(unittest.TestCase):
    def test_backend_add_stores_a_remote_without_printing_the_token(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = Path(tmp) / ".env"
            env.write_text("BIFROST_BACKENDS=\n")
            secret = "remote-token-value"
            buf = io.StringIO()
            with mock.patch.dict(os.environ, {
                "URL": "https://vllm.otherserver.example.com",
                "APP": "vllm",
                "NAME": "",
                "TOKEN": secret,
                "PRIVATE": "auto",
            }, clear=False), mock.patch.object(admin, "is_tty", return_value=False), redirect_stdout(buf):
                admin.backend_add(str(env))
            text = buf.getvalue()
            self.assertNotIn(secret, text)
            self.assertIn("added otherserver-vllm", text)
            self.assertIn("token: set", text)
            record = admin.dotenv_get(str(env), "BIFROST_BACKENDS")
            self.assertEqual(
                record,
                "otherserver-vllm|vllm|https://vllm.otherserver.example.com||auto|remote",
            )
            self.assertNotIn(secret, record)
            self.assertEqual(admin.dotenv_get(str(env), "BIFROST_BACKEND_OTHERSERVER_VLLM_URL"), "")
            self.assertEqual(admin.dotenv_get(str(env), "BIFROST_BACKEND_OTHERSERVER_VLLM_TOKEN"), "")
            blob = admin.dotenv_get(str(env), "BIFROST_BACKEND_TOKENS")
            self.assertNotIn(secret, blob)
            self.assertNotIn(secret, env.read_text())
            self.assertIn("OTHERSERVER_VLLM:", blob)

    def test_backend_add_is_known_to_the_env_check(self):
        dist = ROOT / "bifrost" / ".env-dist"
        secret = "remote-token-value"
        with tempfile.TemporaryDirectory() as tmp:
            env = Path(tmp) / ".env_mrfusion-docker-nvidia_default"
            env.write_text(dist.read_text())
            (Path(tmp) / ".env-dist").write_text(dist.read_text())
            with mock.patch.dict(os.environ, {
                "URL": "https://vllm.otherserver.example.com",
                "APP": "vllm",
                "NAME": "otherserver-vllm",
                "TOKEN": secret,
                "PRIVATE": "auto",
            }, clear=False), mock.patch.object(admin, "is_tty", return_value=False), redirect_stdout(io.StringIO()):
                admin.backend_add(str(env))
            self.assertNotIn(secret, env.read_text())
            self.assertNotIn("BIFROST_BACKEND_OTHERSERVER_VLLM_", env.read_text())
            proc = _env_check(env)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertNotIn("Warning", proc.stderr)
            self.assertNotIn("not found in .env-dist", proc.stderr)
            self.assertEqual(proc.stdout.strip(), "")

    def test_fold_drops_slug_keys_so_the_env_check_is_quiet(self):
        dist = ROOT / "bifrost" / ".env-dist"
        secret = "qwen4-token-value"
        with tempfile.TemporaryDirectory() as tmp:
            env = Path(tmp) / ".env_mrfusion-docker-nvidia_default"
            text = dist.read_text().replace(
                "\nBIFROST_BACKENDS=\n",
                "\nBIFROST_BACKENDS=mrfusion-llama-qwen4\n",
                1,
            )
            env.write_text(text + "\n".join([
                "BIFROST_BACKEND_MRFUSION_LLAMA_QWEN4_APP=llama",
                "BIFROST_BACKEND_MRFUSION_LLAMA_QWEN4_MODEL=qwen4",
                "BIFROST_BACKEND_MRFUSION_LLAMA_QWEN4_PRIVATE=auto",
                "BIFROST_BACKEND_MRFUSION_LLAMA_QWEN4_SOURCE=local",
                f"BIFROST_BACKEND_MRFUSION_LLAMA_QWEN4_TOKEN={secret}",
                "BIFROST_BACKEND_MRFUSION_LLAMA_QWEN4_URL=http://llama:8080",
                "",
            ]))
            (Path(tmp) / ".env-dist").write_text(dist.read_text())
            buf = io.StringIO()
            with redirect_stdout(buf):
                self.assertEqual(admin.fold_slug_keys(str(env)), 1)
            self.assertNotIn(secret, buf.getvalue())
            record = admin.dotenv_get(str(env), "BIFROST_BACKENDS")
            self.assertEqual(
                record,
                "mrfusion-llama-qwen4|llama|http://llama:8080|qwen4|auto|local",
            )
            self.assertNotIn(secret, record)
            self.assertNotIn(secret, env.read_text())
            self.assertNotIn("BIFROST_BACKEND_MRFUSION_LLAMA_QWEN4_", env.read_text())
            self.assertIn("MRFUSION_LLAMA_QWEN4:", admin.dotenv_get(str(env), "BIFROST_BACKEND_TOKENS"))
            proc = _env_check(env)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertNotIn("Warning", proc.stderr)
            self.assertEqual(proc.stdout.strip(), "")
            again = io.StringIO()
            with redirect_stdout(again):
                self.assertEqual(admin.fold_slug_keys(str(env)), 0)
            self.assertEqual(again.getvalue(), "")

    def test_record_roundtrip_escapes_separators(self):
        raw = admin.backends.encode_backends([{
            "name": "a-b",
            "app": "vllm",
            "url": "http://host/a|b",
            "model": "Qwen,3",
            "private": "auto",
            "source": "remote",
        }])
        spec = admin.backends.decode_backends(raw)[0]
        self.assertEqual(spec["url"], "http://host/a|b")
        self.assertEqual(spec["model"], "Qwen,3")
        self.assertNotIn(",", raw.split("|")[3])

    def test_shared_confirm_does_not_add_a_second_question_mark(self):
        removal = (
            "Would you like to automatically remove these variables from "
            "FILE? (Note: this only removes the variables, it may still "
            "leave old/invalid comments in your .env file)"
        )
        text = _confirm_prompt(removal)
        self.assertIn("file) (y/N)", text)
        self.assertNotIn("file)?", text)
        self.assertNotIn(". Proceed?", text)
        archive = _confirm_prompt("Download Docker image archive? (requires d.rymcg.tech image-archive)")
        self.assertNotIn("archive)?. Proceed?", archive)
        self.assertNotIn(". Proceed?", archive)
        self.assertIn("archive? (requires d.rymcg.tech image-archive) (y/N)", archive)
        single = _confirm_prompt("Do you want to import the default values from .env-dist", "?")
        self.assertIn("from .env-dist? (y/N)", single)
        self.assertNotIn("??", single)

    def test_ensure_secrets_hides_values(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = Path(tmp) / ".env"
            env.write_text(Path(ROOT / "bifrost" / ".env-dist").read_text())
            # Blank the generated fields the dist file leaves for the wizard.
            text = env.read_text()
            text = text.replace("BIFROST_ADMIN_USERNAME=admin", "BIFROST_ADMIN_USERNAME=")
            env.write_text(text)
            buf = io.StringIO()
            with redirect_stdout(buf):
                admin.ensure_secrets(str(env))
            password = admin.dotenv_get(str(env), "BIFROST_ADMIN_PASSWORD")
            token = admin.dotenv_get(str(env), "BIFROST_SETUP_TOKEN")
            self.assertEqual(admin.password_problems(password), [])
            self.assertEqual(len(token), 64)
            self.assertNotIn(password, buf.getvalue())
            self.assertNotIn(token, buf.getvalue())
            self.assertIn("value hidden", buf.getvalue())
            again = io.StringIO()
            with redirect_stdout(again):
                admin.ensure_secrets(str(env))
            self.assertEqual(admin.dotenv_get(str(env), "BIFROST_ADMIN_PASSWORD"), password)


class ShellTests(unittest.TestCase):
    def test_container_script_substitutes_secrets_and_does_not_echo_placeholders(self):
        env = os.environ.copy()
        env.update({
            "BIFROST_HTTP_DUMP": "1",
            "BIFROST_ADMIN_USERNAME": "admin",
            "BIFROST_ADMIN_PASSWORD": 'P@ss"word!1234',
            "BIFROST_SETUP_TOKEN": "setup-token",
            "BIFROST_LLAMA_API_TOKEN": "llama-secret",
            "BIFROST_VLLM_API_TOKEN": "",
        })
        payload = "\n".join([
            "POST",
            "/api/config",
            "basic",
            "",
            '{"admin_password":"__BIFROST_ADMIN_PASSWORD__","llama":"__BIFROST_LLAMA_API_TOKEN__"}',
        ]) + "\n"
        proc = subprocess.run(
            ["/bin/sh", str(HERE / "container_http.sh")],
            input=payload.encode(),
            capture_output=True,
            env=env,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr.decode())
        text = proc.stdout.decode()
        self.assertIn("POST /api/config HTTP/1.1", text)
        self.assertIn("Authorization: Basic ", text)
        self.assertIn('P@ss\\"word!1234', text)
        self.assertIn("llama-secret", text)
        self.assertNotIn("__BIFROST_ADMIN_PASSWORD__", text)
        self.assertNotIn("setup-token", text)


def ytt_bin():
    for candidate in (os.environ.get("YTT"), "/tmp/ytt", shutil.which("ytt")):
        if candidate and Path(candidate).is_file():
            return candidate
    return None


def ytt(template: Path, values: dict) -> subprocess.CompletedProcess:
    binary = ytt_bin()
    if not binary:
        raise unittest.SkipTest("ytt is not installed")
    cmd = [binary, "-f", str(template)]
    for key, value in values.items():
        cmd.extend(["--data-value", f"{key}={value}"])
    return subprocess.run(cmd, capture_output=True, text=True)


def render(template: Path, values: dict) -> str:
    proc = ytt(template, values)
    if proc.returncode != 0:
        raise AssertionError(proc.stderr)
    return proc.stdout


LLAMA_VALUES = {
    "project": "llama",
    "instance": "default",
    "context": "test",
    "traefik_host": "${LLAMA_TRAEFIK_HOST}",
    "traefik_entrypoint": "websecure",
    "ip_sourcerange": "0.0.0.0/0",
    "http_auth": "",
    "oauth2": "false",
    "authorized_group": "",
    "enable_mtls_auth": "false",
    "mtls_authorized_certs": "",
    "models_host_path": "",
    "compose_profile": "cpu",
    "api_token": "token",
    "server_port": "8080",
    "initial_model": "",
    "n_gpu_layers": "",
    "context_length": "",
    "image_variant": "server",
    "models_max": "4",
    "models_preset_enabled": "true",
    "jinja": "true",
    "tools": "",
    "sleep_idle_seconds": "300",
    "parallel": "",
    "ubatch_size": "",
    "public_route": "true",
    "backend_network": "",
    "backend_alias": "llama",
}

VLLM_VALUES = {
    "project": "vllm",
    "instance": "default",
    "context": "test",
    "traefik_host": "${VLLM_TRAEFIK_HOST}",
    "traefik_entrypoint": "websecure",
    "ip_sourcerange": "0.0.0.0/0",
    "models_host_path": "",
    "compose_profile": "cuda",
    "api_token": "token",
    "model": "Qwen/Qwen3-0.6B",
    "served_model_name": "",
    "max_model_len": "",
    "hf_token": "",
    "trust_remote_code": "false",
    "enable_auto_tool_choice": "true",
    "tool_call_parser": "",
    "reasoning_parser": "",
    "enable_prefix_caching": "true",
    "tensor_parallel_size": "",
    "gpu_memory_utilization": "",
    "speculative_config": "",
    "max_num_seqs": "",
    "public_route": "true",
    "backend_network": "",
    "backend_alias": "vllm",
}

BIFROST_VALUES = {
    "project": "bifrost",
    "instance": "default",
    "traefik_host": "${BIFROST_TRAEFIK_HOST}",
    "traefik_entrypoint": "websecure",
    "ip_sourcerange": "10.1.0.0/16",
    "admin_ip_sourcerange": "192.168.50.0/24",
    "oauth2": "false",
    "authorized_group": "",
    "enable_mtls_auth": "false",
    "mtls_authorized_certs": "",
    "admin_enabled": "false",
    "admin_host": "${BIFROST_ADMIN_TRAEFIK_HOST}",
    "backend_network": "",
    "backend_alias": "bifrost",
}


class RenderTests(unittest.TestCase):
    def test_remote_provider_is_public_and_namespaced(self):
        spec = {
            "name": "otherserver-vllm",
            "app": "vllm",
            "url": "https://vllm.otherserver.example.com/v1",
            "model": "Qwen/Qwen3",
            "private": "auto",
            "has_token": True,
            "placeholder": "__BIFROST_BT_OTHERSERVER_VLLM__",
        }
        transport = FakeTransport({
            ("GET", "/health"): lambda *_: (200, {}),
            ("GET", "/api/session/is-auth-enabled"): lambda *_: (200, {
                "is_auth_enabled": True,
                "inference_auth_enforced": True,
            }),
            ("GET", "/api/config"): lambda *_: (200, {"client_config": {
                "allow_direct_keys": False,
                "log_retention_days": 7,
                "allowed_origins": ["https://bifrost.example.com"],
            }}),
            ("GET", "/api/providers/llama"): lambda *_: (200, {"name": "llama"}),
            ("DELETE", "/api/providers/llama"): lambda *_: (200, {}),
            ("GET", "/api/providers/vllm"): lambda *_: (404, {}),
            ("GET", "/api/providers/otherserver-vllm"): lambda *_: (404, {}),
            ("POST", "/api/providers"): lambda *_: (200, {}),
            ("GET", "/api/providers/otherserver-vllm/keys"): lambda *_: (200, {"keys": []}),
            ("POST", "/api/providers/otherserver-vllm/keys"): lambda *_: (200, {}),
        })
        client = admin.Client(transport, settings(
            llama_url="",
            vllm_url="",
            backends=[spec],
        ))
        with mock.patch.object(admin.time, "sleep"), redirect_stdout(io.StringIO()):
            client.provision()
        created = next(body for method, path, body, auth in transport.calls if method == "POST" and path == "/api/providers")
        posted_auth = next(auth for method, path, _body, auth in transport.calls if method == "POST" and path == "/api/providers")
        self.assertEqual(posted_auth, "basic")
        self.assertEqual(created["provider"], "otherserver-vllm")
        self.assertEqual(created["network_config"]["base_url"], "https://vllm.otherserver.example.com")
        self.assertIs(created["network_config"]["allow_private_network"], False)
        self.assertEqual(created["custom_provider_config"]["base_provider_type"], "openai")
        deleted = [path for method, path, _b, _a in transport.calls if method == "DELETE"]
        self.assertIn("/api/providers/llama", deleted)
        self.assertEqual(admin.backends.provider_name("mrfusion", "llama", "qwen4"), "mrfusion-llama-qwen4")
        self.assertEqual(
            admin.backends.default_provider_host("mrfusion-docker-nvidia"),
            "mrfusion-docker-nvidia",
        )
        self.assertEqual(
            admin.backends.default_provider_host("MrFusion_Docker NVIDIA"),
            "mrfusion-docker-nvidia",
        )
        self.assertEqual(admin.backends.default_provider_host(""), "local")
        self.assertEqual(
            admin.backends.provider_name("mrfusion-docker-nvidia", "llama"),
            "mrfusion-docker-nvidia-llama",
        )
        self.assertEqual(
            admin.backends.provider_name("mrfusion-docker-nvidia", "llama", "qwen4"),
            "mrfusion-docker-nvidia-llama-qwen4",
        )
        self.assertEqual(admin.backends.provider_name("mrfusion", "vllm"), "mrfusion-vllm")
        hook = (ROOT / "bifrost" / "scripts" / "config_hook.sh").read_text()
        self.assertIn('default_provider_host(os.environ.get("DOCKER_CONTEXT",""))', hook)
        self.assertNotIn("ROOT_DOMAIN%%.*", hook)
        self.assertIn("default is this Docker context", hook)
        self.assertNotIn("BIFROST_VLLM_URL", hook)
        self.assertNotIn("BIFROST_LLAMA_URL", hook)
        self.assertEqual(admin.backends.name_from_url("https://vllm.otherserver.example.com", "vllm"), "otherserver-vllm")
        self.assertTrue(admin.backends.is_private_url("http://llama:8080"))
        self.assertTrue(admin.backends.is_private_url("http://192.168.1.9:8000"))
        self.assertFalse(admin.backends.is_private_url("https://vllm.otherserver.example.com"))
        self.assertEqual(
            admin.backends.alias_from_filename("/models/qwen4/Qwen4-35B-A3B-Abliterated-Q8_0.gguf"),
            "qwen4-35b-a3b-abliterated-q8_0",
        )

    def test_config_always_generates_an_api_token(self):
        for path, var in (
            (ROOT / "vllm" / "Makefile", "VLLM_API_TOKEN"),
            (ROOT / "llama-cpp" / "Makefile", "LLAMA_API_TOKEN"),
        ):
            text = path.read_text()
            self.assertIn(f"reconfigure_password ${{ENV_FILE}} {var} 45", text)
            self.assertNotIn("Do you want to require an API token", text)
            self.assertNotIn(f'{var}="', text)
            self.assertIn(f"{var} is empty. Run make config", text)
        vllm_make = (ROOT / "vllm" / "Makefile").read_text()
        self.assertNotIn("reconfigure_auth", vllm_make)
        self.assertNotIn("VLLM_HTTP_AUTH", vllm_make)
        self.assertNotIn("VLLM_OAUTH2", vllm_make)
        self.assertNotIn("VLLM_MTLS", vllm_make)

    def test_llama_public_route_and_network(self):
        rendered = render(ROOT / "llama-cpp" / "docker-compose.instance.yaml", LLAMA_VALUES)
        self.assertIn("traefik.http.routers.", rendered)
        self.assertIn("LLAMA_API_KEY=${LLAMA_API_TOKEN}", rendered)
        self.assertIn("LLAMA_MODEL_ALIAS=${LLAMA_MODEL_ALIAS}", rendered)
        self.assertIn("--alias", rendered)
        blank = dict(LLAMA_VALUES, public_route="")
        self.assertIn("traefik.http.routers.", render(ROOT / "llama-cpp" / "docker-compose.instance.yaml", blank))
        self.assertIn("backup-volume.stop-during-backup=true", rendered)
        blank = dict(LLAMA_VALUES, api_token="")
        failed = ytt(ROOT / "llama-cpp" / "docker-compose.instance.yaml", blank)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("LLAMA_API_TOKEN is empty", failed.stderr)
        self.assertIn("make config", failed.stderr)
        self.assertIn("make reconfigure var=LLAMA_API_TOKEN=", failed.stderr)
        hidden = dict(LLAMA_VALUES, public_route="false", backend_network="llm-backends", api_token="")
        failed = ytt(ROOT / "llama-cpp" / "docker-compose.instance.yaml", hidden)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("LLAMA_API_TOKEN is empty", failed.stderr)
        private = dict(hidden, api_token="present")
        rendered = render(ROOT / "llama-cpp" / "docker-compose.instance.yaml", private)
        self.assertNotIn("traefik.http.routers.", rendered)
        self.assertNotIn("present", rendered)
        self.assertIn("backup-volume.stop-during-backup=true", rendered)
        self.assertIn("external: true", rendered)
        self.assertIn("name: llm-backends", rendered)
        self.assertIn("- llama", rendered)
        self.assertNotIn("default: null", rendered)
        self.assertIn("default:", rendered)
        oauth = dict(LLAMA_VALUES, oauth2="true", authorized_group="llm")
        rendered = render(ROOT / "llama-cpp" / "docker-compose.instance.yaml", oauth)
        self.assertIn("-browser", rendered)
        self.assertIn("forward-auth@docker", rendered)

    def test_vllm_api_key_and_private_route(self):
        public = dict(VLLM_VALUES, api_token="set")
        rendered = render(ROOT / "vllm" / "docker-compose.instance.yaml", public)
        self.assertIn("--api-key", rendered)
        self.assertIn("${VLLM_API_TOKEN}", rendered)
        self.assertNotIn("set", rendered.split("--api-key", 1)[1][:40])
        self.assertIn("Header(`Authorization`, `Bearer ${VLLM_API_TOKEN}`)", rendered)
        self.assertIn("ipallowlist", rendered)
        self.assertNotIn("basicauth", rendered)
        self.assertNotIn("forward-auth", rendered)
        self.assertNotIn("oauth2-proxy", rendered)
        self.assertNotIn("mtls", rendered.lower())
        private = dict(public, public_route="false", backend_network="llm-backends")
        rendered = render(ROOT / "vllm" / "docker-compose.instance.yaml", private)
        self.assertIn("--api-key", rendered)
        self.assertNotIn("traefik.http.routers.", rendered)
        self.assertIn("- vllm", rendered)
        open_route = dict(VLLM_VALUES, api_token="")
        failed = ytt(ROOT / "vllm" / "docker-compose.instance.yaml", open_route)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("VLLM_API_TOKEN is empty", failed.stderr)
        self.assertIn("make config", failed.stderr)
        self.assertIn("make reconfigure var=VLLM_API_TOKEN=", failed.stderr)
        locked = dict(VLLM_VALUES, public_route="false", api_token="")
        failed = ytt(ROOT / "vllm" / "docker-compose.instance.yaml", locked)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("VLLM_API_TOKEN is empty", failed.stderr)

    def test_bifrost_routes_only_v1_unless_admin_is_enabled(self):
        rendered = render(ROOT / "bifrost" / "docker-compose.instance.yaml", BIFROST_VALUES)
        self.assertIn("PathPrefix(`/v1`)", rendered)
        self.assertNotIn("bifrost-admin", rendered)
        self.assertNotIn("basicauth", rendered)
        self.assertNotIn("192.168.50.0/24", rendered)
        self.assertIn("bifrost-default-bifrost-ipallowlist.ipallowlist.sourcerange=10.1.0.0/16", rendered)
        self.assertNotIn("PathPrefix(`/api`)", rendered)
        self.assertNotIn("forward-auth@docker", rendered)
        self.assertNotIn("mtls", rendered.lower())
        ignored = dict(BIFROST_VALUES, admin_enabled="false", oauth2="true", authorized_group="ops", enable_mtls_auth="true", mtls_authorized_certs="*.clients.example.com")
        rendered = render(ROOT / "bifrost" / "docker-compose.instance.yaml", ignored)
        self.assertIn("PathPrefix(`/v1`)", rendered)
        self.assertNotIn("bifrost-admin", rendered)
        self.assertNotIn("forward-auth", rendered)
        self.assertNotIn("mtls", rendered.lower())
        self.assertNotIn("oauth2-proxy", rendered)
        admin_on = dict(BIFROST_VALUES, admin_enabled="true", oauth2="true", authorized_group="ops", backend_network="llm-backends")
        rendered = render(ROOT / "bifrost" / "docker-compose.instance.yaml", admin_on)
        self.assertIn("PathPrefix(`/v1`)", rendered)
        self.assertIn("bifrost-admin", rendered)
        self.assertIn("${BIFROST_ADMIN_TRAEFIK_HOST}", rendered)
        self.assertIn("forward-auth@docker", rendered)
        self.assertNotIn("basicauth", rendered)
        public_allow = "bifrost-default-bifrost-ipallowlist.ipallowlist.sourcerange=10.1.0.0/16"
        admin_allow = "bifrost-default-bifrost-admin-ipallowlist.ipallowlist.sourcerange=192.168.50.0/24"
        self.assertIn(public_allow, rendered)
        self.assertIn(admin_allow, rendered)
        public_mw = next(line for line in rendered.splitlines() if "routers.bifrost-default-bifrost.middlewares=" in line)
        admin_mw = next(line for line in rendered.splitlines() if "routers.bifrost-default-bifrost-admin.middlewares=" in line)
        self.assertIn("bifrost-default-bifrost-ipallowlist", public_mw)
        self.assertNotIn("bifrost-admin", public_mw)
        self.assertNotIn("forward-auth", public_mw)
        self.assertNotIn("oauth2-proxy", public_mw)
        self.assertIn("strip-oauth2-cookie@file", public_mw)
        self.assertNotIn("192.168.50.0/24", public_mw)
        self.assertIn("bifrost-default-bifrost-admin-ipallowlist", admin_mw)
        self.assertIn("forward-auth@docker", admin_mw)
        self.assertNotIn("bifrost-default-bifrost-ipallowlist", admin_mw)
        self.assertNotIn("10.1.0.0/16", admin_mw)
        api_rule = next(line for line in rendered.splitlines() if "PathPrefix(`/v1`)" in line)
        self.assertNotIn("forward-auth", api_rule)
        self.assertIn("external: true", rendered)
        self.assertIn("name: llm-backends", rendered)
        self.assertNotIn("default: null", rendered)

    def test_config_asks_to_publish_the_admin_ui_before_sentry_auth(self):
        hook = (ROOT / "bifrost" / "scripts" / "config_hook.sh").read_text()
        publish = hook.index("Expose the Bifrost admin UI on its own hostname")
        host = hook.index("BIFROST_ADMIN_TRAEFIK_HOST")
        allow = hook.index("BIFROST_ADMIN_IP_SOURCERANGE")
        auth = hook.index("reconfigure_auth")
        turn_on = hook.index("BIFROST_ADMIN_ENABLED=true")
        turn_off = hook.index("BIFROST_ADMIN_ENABLED=false")
        self.assertLess(publish, turn_on)
        self.assertLess(turn_on, host)
        self.assertLess(host, allow)
        self.assertLess(allow, auth)
        self.assertLess(auth, turn_off)
        self.assertEqual(hook.count("reconfigure_auth"), 1)


if __name__ == "__main__":
    unittest.main()
