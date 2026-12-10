"""Provider names, private-URL checks, and the Bifrost backend env store.

One custom OpenAI provider per backend. Clients send `<name>/<model-id>`.
The name is `<host>-llama` or `<host>-vllm`, plus `-<instance>` when the
instance is not `default`. Tokens live in the env file and are not printed.
"""

from __future__ import annotations

import base64
import ipaddress
import re
from urllib.parse import urlparse

STANDARD_PROVIDERS = {
    "openai",
    "anthropic",
    "azure",
    "bedrock",
    "cohere",
    "gemini",
    "groq",
    "mistral",
    "ollama",
    "openrouter",
    "vertex",
    "vllm",
    "sgl",
}

_LABEL = re.compile(r"[^a-z0-9]+")


def sanitize_label(value: str) -> str:
    text = _LABEL.sub("-", (value or "").strip().lower()).strip("-")
    return text


def default_provider_host(root_domain: str = "", context: str = "") -> str:
    """Short host label for local backends.

    Prefer the first label of ROOT_DOMAIN (`mrfusion.example.com` ->
    `mrfusion`). Otherwise the first segment of the Docker context.
    `example` is the placeholder in `.env-dist` and is not used.
    """
    domain = (root_domain or "").strip().split(".")[0]
    if domain and sanitize_label(domain) not in {"", "example", "localhost"}:
        return sanitize_label(domain)
    context_label = (context or "").strip().split("-")[0]
    return sanitize_label(context_label) or "local"


def provider_name(host: str, app: str, instance: str = "default") -> str:
    """Name Bifrost registers, and the prefix clients send before the model id."""
    kind = (app or "").strip().lower()
    if kind.startswith("llama"):
        kind = "llama"
    elif kind.startswith("vllm"):
        kind = "vllm"
    else:
        kind = sanitize_label(kind) or "llm"
    label = sanitize_label(host) or "local"
    suffix = ""
    inst = (instance or "").strip()
    if inst and inst != "default":
        suffix = "-" + sanitize_label(inst)
    name = f"{label}-{kind}{suffix}"
    if name in STANDARD_PROVIDERS:
        name = name + "-backend"
    return name


def slug(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9]", "_", name).strip("_").upper()


def env_key(name: str, field: str) -> str:
    return f"BIFROST_BACKEND_{slug(name)}_{field}"


def token_placeholder(name: str) -> str:
    return f"__BIFROST_BT_{slug(name)}__"


def alias_from_filename(path: str) -> str:
    """GGUF filename, lowercased, without a trailing .gguf."""
    base = (path or "").rstrip("/").split("/")[-1]
    if base.lower().endswith(".gguf"):
        base = base[: -len(".gguf")]
    return base.lower()


def name_from_url(url: str, app: str) -> str:
    """Default remote provider name from the URL host and the app."""
    host = (urlparse(url).hostname or "remote").lower().strip("[]")
    labels = [part for part in host.split(".") if part]
    while labels and labels[0] in {"llama", "vllm", "www"}:
        labels.pop(0)
    short = labels[0] if labels else "remote"
    return provider_name(short, app)


def is_private_url(url: str) -> bool:
    """True for RFC1918, loopback, link-local, and single-label Docker names.

    A public hostname such as `vllm.example.com` is false, so Bifrost does
    not opt that provider into private-network dialing.
    """
    host = (urlparse(url).hostname or "").lower().strip("[]")
    if not host:
        return True
    if host in {"localhost"} or host.endswith(".local") or "." not in host:
        return True
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        return False
    return bool(
        address.is_private
        or address.is_loopback
        or address.is_link_local
        or address.is_reserved
    )


def allow_private_network(url: str, flag: str = "auto") -> bool:
    choice = (flag or "auto").strip().lower()
    if choice in {"1", "true", "yes"}:
        return True
    if choice in {"0", "false", "no"}:
        return False
    return is_private_url(url)


def encode_token_blob(pairs: list[tuple[str, str]]) -> str:
    """`SLUG:base64` records. Empty tokens are omitted. Safe inside one env line."""
    parts: list[str] = []
    for name, token in pairs:
        if not token:
            continue
        coded = base64.b64encode(token.encode()).decode()
        parts.append(f"{slug(name)}:{coded}")
    return ",".join(parts)


def legacy_backends(settings: dict) -> list[dict]:
    """Old single llama/vLLM slots, under the host-scoped provider name."""
    host = settings.get("provider_host") or "local"
    found: list[dict] = []
    llama_url = (settings.get("llama_url") or "").strip()
    if llama_url:
        name = provider_name(host, "llama")
        found.append({
            "name": name,
            "app": "llama",
            "url": llama_url,
            "model": "",
            "private": "auto",
            "source": "local",
            "has_token": bool(settings.get("llama_has_token")),
            "placeholder": "__BIFROST_LLAMA_API_TOKEN__",
        })
    vllm_url = (settings.get("vllm_url") or "").strip()
    if vllm_url:
        name = provider_name(host, "vllm")
        found.append({
            "name": name,
            "app": "vllm",
            "url": vllm_url,
            "model": (settings.get("vllm_model") or "").strip(),
            "private": "auto",
            "source": "local",
            "has_token": bool(settings.get("vllm_has_token")),
            "placeholder": "__BIFROST_VLLM_API_TOKEN__",
        })
    return found


def configured_backends(settings: dict) -> list[dict]:
    if settings.get("backends") is not None:
        return list(settings["backends"])
    return legacy_backends(settings)
