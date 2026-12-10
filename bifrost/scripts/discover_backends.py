#!/usr/bin/env python3
"""Find llama.cpp and vLLM instances configured for this Docker context.

`make config` registers every running instance as its own Bifrost
provider, named `<host>-llama` or `<host>-vllm` (plus the instance when
it is not default). Token values are copied and are not printed.
"""

from __future__ import annotations

import os
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

import backend_config as backends_cfg

ROOT = Path(__file__).resolve().parents[2]
DOTENV = ROOT / "_scripts" / "dotenv"
WIZARD = ROOT / "_scripts" / "script-wizard"
CONFIRM = ROOT / "_scripts" / "confirm"

PRIVATE_ROUTES = {"false", "0", "no"}


@dataclass
class Backend:
    kind: str
    instance: str
    env_file: Path
    public_route: bool
    network: str
    alias: str
    port: str
    host: str
    model: str
    token: str
    running: str = "unknown"

    @property
    def has_token(self) -> bool:
        return bool(self.token)

    @property
    def project(self) -> str:
        return "llama-cpp" if self.kind == "llama" else "vllm"

    def compose_project(self) -> str:
        if self.instance == "default":
            return self.project
        return f"{self.project}_{self.instance}"

    def summary(self) -> str:
        route = "public" if self.public_route else "private"
        token = "token=set" if self.has_token else "token=unset"
        net = self.network or "no-network"
        alias = self.alias or "no-alias"
        url = provider_url(self) or "no-url-yet"
        model = f" model={self.model}" if self.model else ""
        return (
            f"{self.kind} instance={self.instance} {route} {token} "
            f"network={net} alias={alias} url={url}{model} running={self.running}"
        )


def route_is_public(value: str) -> bool:
    return value.strip() not in PRIVATE_ROUTES


# Editor and dotenv backups. `.env_<context>_<instance>~` is an emacs backup
# and has no dot, so a suffix check has to catch it on its own.
_JUNK_SUFFIXES = (".bak", ".orig", ".swp", ".swo", ".tmp", ".old", "~")


def instance_from_filename(name: str, context: str) -> str | None:
    """`.env_<context>_<instance>` -> instance. Skip dist files and editor backups."""
    prefix = f".env_{context}_"
    if not name.startswith(prefix) or name.endswith(_JUNK_SUFFIXES):
        return None
    instance = name[len(prefix):]
    if not instance or "." in instance or "~" in instance:
        return None
    return instance


def dotenv_get(env_file: Path, key: str) -> str:
    proc = subprocess.run(
        [str(DOTENV), "-f", str(env_file), "get", key],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        return ""
    return proc.stdout.rstrip("\n")


def dotenv_set(env_file: Path, key: str, value: str) -> None:
    proc = subprocess.run(
        [str(DOTENV), "-f", str(env_file), "set", f"{key}={value}"],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        raise SystemExit(f"failed to set {key}")


def _read_backend(kind: str, instance: str, env_file: Path) -> Backend:
    if kind == "llama":
        prefix = "LLAMA"
        port = dotenv_get(env_file, "LLAMA_SERVER_PORT") or "8080"
        model = ""
    else:
        prefix = "VLLM"
        port = "8000"
        served = dotenv_get(env_file, "VLLM_SERVED_MODEL_NAME")
        model = served or dotenv_get(env_file, "VLLM_MODEL")
    return Backend(
        kind=kind,
        instance=instance,
        env_file=env_file,
        public_route=route_is_public(dotenv_get(env_file, f"{prefix}_PUBLIC_ROUTE")),
        network=dotenv_get(env_file, f"{prefix}_BACKEND_NETWORK").strip(),
        alias=dotenv_get(env_file, f"{prefix}_BACKEND_ALIAS").strip(),
        port=port.strip() or ("8080" if kind == "llama" else "8000"),
        host=dotenv_get(env_file, f"{prefix}_TRAEFIK_HOST").strip(),
        model=model.strip(),
        token=dotenv_get(env_file, f"{prefix}_API_TOKEN"),
    )


def discover(repo_root: Path, context: str, env_dir: Path | None = None) -> list[Backend]:
    """Env files for this context under llama-cpp/ and vllm/."""
    found: list[Backend] = []
    for kind, directory in (("llama", "llama-cpp"), ("vllm", "vllm")):
        base = (env_dir / directory) if env_dir else (repo_root / directory)
        if not base.is_dir():
            continue
        for path in sorted(base.glob(f".env_{context}_*")):
            if not path.is_file():
                continue
            instance = instance_from_filename(path.name, context)
            if not instance:
                continue
            found.append(_read_backend(kind, instance, path))
    return found


def provider_url(backend: Backend, https_port: str = "") -> str | None:
    """Internal alias URL when the backend joins a network, else its public origin."""
    if backend.network and backend.alias:
        return f"http://{backend.alias}:{backend.port}"
    if backend.public_route and backend.host:
        port = https_port.strip()
        if port and port != "443":
            return f"https://{backend.host}:{port}"
        return f"https://{backend.host}"
    return None


def suggested_alias(backend: Backend) -> str:
    if backend.alias:
        return backend.alias
    base = "llama" if backend.kind == "llama" else "vllm"
    if backend.instance == "default":
        return base
    return f"{base}-{backend.instance.replace('_', '-')}"


def suggested_network(bifrost_network: str, backend: Backend) -> str:
    if backend.network:
        return backend.network
    if bifrost_network.strip():
        return bifrost_network.strip()
    return "llm-backends"


def join_commands(backend: Backend, network: str, alias: str) -> list[str]:
    prefix = "LLAMA" if backend.kind == "llama" else "VLLM"
    instance = "" if backend.instance == "default" else f" instance={backend.instance}"
    return [
        f"make -C {backend.project} reconfigure var={prefix}_BACKEND_NETWORK={network}{instance}",
        f"make -C {backend.project} reconfigure var={prefix}_BACKEND_ALIAS={alias}{instance}",
        f"make -C {backend.project} install{instance}",
    ]


@dataclass(frozen=True)
class RunningContainer:
    """Labels from one running container. `docker ps` without `-a`."""

    project: str
    working_dir: str
    config_files: str
    environment_file: str


# Tab-separated so config_files can keep its commas. These are the labels
# compose writes: project is d.ry's --project-name, working_dir is the
# directory compose was run in, config_files is the compose file list,
# environment_file is the absolute --env-file path.
_PS_FORMAT = (
    '{{.Label "com.docker.compose.project"}}'
    '\t{{.Label "com.docker.compose.project.working_dir"}}'
    '\t{{.Label "com.docker.compose.project.config_files"}}'
    '\t{{.Label "com.docker.compose.project.environment_file"}}'
)


def parse_running_ps(lines: list[str]) -> list[RunningContainer]:
    found: list[RunningContainer] = []
    for line in lines:
        if not line.strip():
            continue
        parts = line.split("\t")
        parts += [""] * (4 - len(parts))
        project, working_dir, config_files, environment_file = (part.strip() for part in parts[:4])
        if not project and not environment_file:
            continue
        found.append(RunningContainer(project, working_dir, config_files, environment_file))
    return found


def _path_is_project_dir(path: str, project_dir: str) -> bool:
    text = path.strip().rstrip("/")
    return bool(text) and Path(text).name == project_dir


def _config_files_in_project(config_files: str, project_dir: str) -> bool:
    for part in config_files.split(","):
        text = part.strip().rstrip("/")
        if text and Path(text).parent.name == project_dir:
            return True
    return False


def _env_file_is_this_project(container: RunningContainer, backend: Backend, context: str) -> bool:
    """Full env path under this project directory, confirmed by working_dir or config_files.

    Basename alone is not enough: bifrost and vllm both have
    `.env_<context>_default`.
    """
    env_file = container.environment_file.strip()
    if not env_file:
        return False
    env_path = Path(env_file)
    expected_name = f".env_{context}_{backend.instance}"
    if env_path.name != expected_name or env_path.parent.name != backend.project:
        return False
    return _path_is_project_dir(container.working_dir, backend.project) or _config_files_in_project(
        container.config_files, backend.project
    )


def container_is_running(backend: Backend, running: list[RunningContainer], context: str) -> bool:
    expected_project = backend.compose_project()
    for container in running:
        if container.project == expected_project:
            return True
        if _env_file_is_this_project(container, backend, context):
            return True
    return False


def mark_running(backends: list[Backend], running: list[RunningContainer] | None, context: str) -> None:
    """running is None when Docker could not be asked."""
    for backend in backends:
        if running is None:
            backend.running = "unknown"
        elif container_is_running(backend, running, context):
            backend.running = "yes"
        else:
            backend.running = "no"


def running_containers() -> list[RunningContainer] | None:
    try:
        proc = subprocess.run(
            ["docker", "ps", "--format", _PS_FORMAT],
            capture_output=True,
            text=True,
            timeout=15,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    return parse_running_ps(proc.stdout.splitlines())


def _choose(prompt: str, options: list[str]) -> str | None:
    if not WIZARD.is_file():
        print("script-wizard is not installed; asking for this backend by hand.", file=sys.stderr)
        return None
    proc = subprocess.run(
        [str(WIZARD), "choose", prompt, *options],
        stdout=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        return None
    answer = proc.stdout.strip()
    return answer or None


def _confirm(default: str, prompt: str) -> bool:
    if not CONFIRM.is_file():
        return False
    proc = subprocess.run(
        [str(CONFIRM), default, prompt, "?"],
        stdout=subprocess.PIPE,
        text=True,
    )
    return proc.returncode == 0


def _ensure_reachable(backend: Backend, bifrost_network: str, https_port: str) -> bool:
    if provider_url(backend, https_port):
        return True
    network = suggested_network(bifrost_network, backend)
    alias = suggested_alias(backend)
    print(
        f"{backend.project} instance {backend.instance} has no shared-network alias "
        f"and no public route, so Bifrost cannot reach it yet.",
        file=sys.stderr,
    )
    if _confirm("yes", f"Set {backend.kind} network {network} and alias {alias} in its env file"):
        prefix = "LLAMA" if backend.kind == "llama" else "VLLM"
        dotenv_set(backend.env_file, f"{prefix}_BACKEND_NETWORK", network)
        dotenv_set(backend.env_file, f"{prefix}_BACKEND_ALIAS", alias)
        backend.network = network
        backend.alias = alias
        print(
            "Wrote the network and alias. Recreate that container so it joins the network:",
            file=sys.stderr,
        )
        for command in join_commands(backend, network, alias)[-1:]:
            print(f"  {command}", file=sys.stderr)
        return provider_url(backend, https_port) is not None
    print("Leave the backend unchanged and run these commands yourself:", file=sys.stderr)
    for command in join_commands(backend, network, alias):
        print(f"  {command}", file=sys.stderr)
    return False


def _select(kind: str, backends: list[Backend]) -> Backend | None:
    label = "llama.cpp" if kind == "llama" else "vLLM"
    configured = [backend for backend in backends if backend.kind == kind]
    if not configured:
        return None
    running = [backend for backend in configured if backend.running == "yes"]
    skipped = len(configured) - len(running)
    if not running:
        if any(backend.running == "unknown" for backend in configured):
            print(
                f"Could not check which {label} containers are running, so none were offered.",
                file=sys.stderr,
            )
        elif skipped:
            print(
                f"No running {label} instances found. {skipped} configured but not running, skipped.",
                file=sys.stderr,
            )
        return None
    if skipped:
        print(f"{skipped} configured but not running, skipped.", file=sys.stderr)
    print(f"Running {label} instances:", file=sys.stderr)
    for backend in running:
        print(f"  {backend.summary()}", file=sys.stderr)
    options = ["enter by hand", *[backend.instance for backend in running]]
    answer = _choose(f"Register one {label} instance with Bifrost", options)
    if not answer or answer == "enter by hand":
        return None
    for backend in running:
        if backend.instance == answer:
            return backend
    return None


def _apply(env_file: Path, backend: Backend, https_port: str, host: str = "local") -> bool:
    if "\n" in backend.token:
        print("error: the backend API token contains a newline and was not copied", file=sys.stderr)
        return False
    url = provider_url(backend, https_port) or ""
    name = backends_cfg.provider_name(host, backend.kind, backend.instance)
    if not backend.has_token:
        prefix = "LLAMA" if backend.kind == "llama" else "VLLM"
        print(
            f"warning: {backend.kind} instance {backend.instance} has no {prefix}_API_TOKEN. "
            "The server always requires one, including on a public route. "
            f"Run make config in {backend.project}, then register it again so the token is copied.",
            file=sys.stderr,
        )
        print(
            f"skipped {name} ({url or 'no url'}; token unset).",
            file=sys.stderr,
        )
        return False
    # Import lazily so a missing admin helper cannot break discovery tests
    # that only need the name. The writer lives with the other env commands.
    from bifrost_admin import write_backend_record
    write_backend_record(str(env_file), {
        "name": name,
        "app": "llama" if backend.kind == "llama" else "vllm",
        "url": url,
        "model": backend.model,
        "private": "auto",
        "source": "local",
        "token": backend.token,
    })
    print(
        f"Registered {name} ({url or 'no url'}; token copied).",
        file=sys.stderr,
    )
    return True


def _align_network(env_file: Path, selected: list[Backend]) -> None:
    networks = [backend.network for backend in selected if backend.network]
    if not networks:
        return
    chosen = networks[0]
    others = [net for net in networks[1:] if net != chosen]
    if others:
        print(
            f"warning: selected backends use more than one Docker network ({', '.join(dict.fromkeys(networks))}). "
            f"Bifrost joins only {chosen}. Put the others on that network too, or their private URLs will not resolve.",
            file=sys.stderr,
        )
    current = dotenv_get(env_file, "BIFROST_BACKEND_NETWORK").strip()
    if current and current != chosen:
        print(
            f"warning: BIFROST_BACKEND_NETWORK is {current}, but a selected backend is on {chosen}. "
            "Private aliases on the other network will not resolve.",
            file=sys.stderr,
        )
        return
    if not current:
        dotenv_set(env_file, "BIFROST_BACKEND_NETWORK", chosen)
        print(f"Set BIFROST_BACKEND_NETWORK={chosen}", file=sys.stderr)


def configure() -> int:
    context = os.environ.get("DOCKER_CONTEXT", "").strip()
    env_file = os.environ.get("ENV_FILE", "").strip()
    if not context or not env_file:
        print("DOCKER_CONTEXT and ENV_FILE are required", file=sys.stderr)
        return 1
    raw_root = os.environ.get("ROOT_DIR", "").strip()
    repo = Path(raw_root) if raw_root else ROOT
    if not repo.is_absolute():
        repo = (Path.cwd() / repo).resolve()
    env_dir = os.environ.get("DRT_ENV_DIR", "").strip()
    root_env = (Path(env_dir) if env_dir else repo) / f".env_{context}"
    https_port = dotenv_get(root_env, "PUBLIC_HTTPS_PORT") if root_env.is_file() else ""
    selected: list[Backend] = []
    status = {"llama": "skip", "vllm": "skip"}
    try:
        backends = discover(repo, context, Path(env_dir) if env_dir else None)
        mark_running(backends, running_containers(), context)
        bifrost_network = dotenv_get(Path(env_file), "BIFROST_BACKEND_NETWORK")
        host = dotenv_get(Path(env_file), "BIFROST_PROVIDER_HOST").strip()
        if not host:
            root_env_domain = dotenv_get(root_env, "ROOT_DOMAIN") if root_env.is_file() else ""
            host = backends_cfg.default_provider_host(
                root_env_domain or os.environ.get("ROOT_DOMAIN", ""),
                context,
            )
        if backends and all(item.running != "unknown" for item in backends):
            from bifrost_admin import read_backend_store, remove_backend_record
            for spec in read_backend_store(env_file) or []:
                if spec.get("source") == "local":
                    remove_backend_record(env_file, spec["name"])
        for kind in ("llama", "vllm"):
            label = "llama.cpp" if kind == "llama" else "vLLM"
            running = [item for item in backends if item.kind == kind and item.running == "yes"]
            skipped = len([item for item in backends if item.kind == kind]) - len(running)
            if not running:
                if skipped:
                    print(
                        f"No running {label} instances found. {skipped} configured but not running, skipped.",
                        file=sys.stderr,
                    )
                continue
            if skipped:
                print(f"{skipped} configured but not running, skipped.", file=sys.stderr)
            for backend in running:
                if not _ensure_reachable(backend, bifrost_network, https_port):
                    continue
                if not _apply(Path(env_file), backend, https_port, host):
                    continue
                selected.append(backend)
                status[kind] = "configured"
        if selected:
            _align_network(Path(env_file), selected)
    finally:
        lines = f"llama={status['llama']}\nvllm={status['vllm']}\n"
        status_file = os.environ.get("STATUS_FILE", "").strip()
        if status_file:
            Path(status_file).write_text(lines)
        else:
            sys.stdout.write(lines)
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1] != "configure":
        print("usage: discover_backends.py configure", file=sys.stderr)
        raise SystemExit(2)
    raise SystemExit(configure())
