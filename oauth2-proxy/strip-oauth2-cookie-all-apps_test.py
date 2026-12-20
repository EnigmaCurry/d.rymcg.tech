#!/usr/bin/env python3
"""Render every app template and require cookie stripping on HTTP routers.

Each HTTP router must attach forward-auth@docker or
strip-oauth2-cookie@file. The oauth2-proxy public router is the only
allowed exception. TCP routers are ignored: Traefik never sees cookies
there.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ROUTER_MW = re.compile(
    r"traefik\.http\.routers\.([^=\s]+)\.middlewares=(\S+)"
)
COMPOSE_ROUTER = re.compile(
    r"traefik\.http\.routers\.([^:=\s]+)\.(rule|middlewares)[=:](.*)"
)


def fail(message: str) -> None:
    print(f"FAIL: {message}", file=sys.stderr)
    raise SystemExit(1)


def dotenv_map(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for raw in path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        values[key.strip()] = value.strip().strip('"').strip("'")
    return values


def override_args(makefile: Path) -> list[str]:
    if not makefile.is_file():
        return []
    text = makefile.read_text()
    match = re.search(
        r"docker_compose_override\s+\$\{ENV_FILE\}\s+(.*)",
        text,
    )
    if not match:
        return []
    return match.group(1).replace("\\\n", " ").split()


def ytt_values(project: Path, oauth2: str | None) -> list[str]:
    env = dotenv_map(project / ".env-dist")
    args = ["--data-value", "context=test"]
    seen = {"context"}
    for token in override_args(project / "Makefile"):
        if "=" not in token:
            continue
        name, _, spec = token.partition("=")
        if spec.startswith(":"):
            value = spec[1:]
        elif spec.startswith("@"):
            value = env.get(spec[1:], f"${{{spec[1:]}}}")
        else:
            value = env.get(spec, "")
        if name == "oauth2" and oauth2 is not None:
            value = oauth2
        if name == "instance" and (not value or value.startswith("${")):
            value = "default"
        if name in {"api_token", "http_auth"} and value == "":
            # Some templates refuse an empty API token.
            if name == "api_token":
                value = "test-token"
        args.extend(["--data-value", f"{name}={value}"])
        seen.add(name)
    if "project" not in seen:
        args.extend(["--data-value", f"project={project.name}"])
    if "instance" not in seen:
        args.extend(["--data-value", "instance=default"])
    return args


def render(template: Path, args: list[str]) -> str:
    result = subprocess.run(
        ["ytt", "-f", str(template), *args],
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        fail(f"{template.relative_to(ROOT)} failed to render:\n{result.stderr}")
    return result.stdout


def check_rendered(label: str, rendered: str) -> int:
    count = 0
    for match in ROUTER_MW.finditer(rendered):
        router, middlewares = match.group(1), match.group(2)
        count += 1
        if "forward-auth@docker" in middlewares or "strip-oauth2-cookie@file" in middlewares:
            continue
        fail(f"{label} router {router} has neither forward-auth@docker nor strip-oauth2-cookie@file: {middlewares}")
    # Routers declared without a middlewares label still receive cookies.
    routers = set(re.findall(r"traefik\.http\.routers\.([^=\s]+)\.rule=", rendered))
    with_mw = set(re.findall(r"traefik\.http\.routers\.([^=\s]+)\.middlewares=", rendered))
    missing = sorted(routers - with_mw)
    if missing:
        fail(f"{label} HTTP routers have no middlewares: {', '.join(missing)}")
    return count


def check_compose(path: Path) -> int:
    text = path.read_text()
    routers: dict[str, str | None] = {}
    for match in COMPOSE_ROUTER.finditer(text):
        name, kind, value = match.group(1), match.group(2), match.group(3).strip().strip('"')
        routers.setdefault(name, None)
        if kind == "middlewares":
            routers[name] = value
    count = 0
    for name, middlewares in routers.items():
        if path.parent.name == "oauth2-proxy" and name == "oauth2-proxy":
            if middlewares:
                fail("oauth2-proxy public router must not attach middlewares")
            continue
        if path.parent.name == "traefik" and name == "error-pages-router":
            continue
        count += 1
        if not middlewares:
            fail(f"{path.relative_to(ROOT)} router {name} has no middlewares")
        if "forward-auth@docker" not in middlewares and "strip-oauth2-cookie@file" not in middlewares:
            fail(
                f"{path.relative_to(ROOT)} router {name} has neither "
                f"forward-auth@docker nor strip-oauth2-cookie@file: {middlewares}"
            )
    return count


def main() -> None:
    checked = 0
    for template in sorted(ROOT.glob("*/docker-compose.instance.yaml")):
        project = template.parent
        if project.name == "oauth2-proxy":
            continue
        text = template.read_text()
        if "traefik.http.routers" not in text:
            continue
        modes = [None]
        if "data.values.oauth2" in text:
            modes = ["false", "true"]
        for oauth2 in modes:
            rendered = render(template, ytt_values(project, oauth2))
            suffix = "" if oauth2 is None else f" oauth2={oauth2}"
            checked += check_rendered(f"{project.name}{suffix}", rendered)

    for compose in sorted(ROOT.glob("*/docker-compose.yaml")):
        if "traefik.http.routers" not in compose.read_text():
            continue
        checked += check_compose(compose)

    if checked < 1:
        fail("no HTTP routers were checked")
    print(f"checked {checked} HTTP routers")


if __name__ == "__main__":
    main()
