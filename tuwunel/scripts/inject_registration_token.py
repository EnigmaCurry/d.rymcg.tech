#!/usr/bin/env python3
"""Add TUWUNEL_REGISTRATION__TOKEN to the compose override when registration is on.

The token is read from the instance env file and is never printed.
"""

from __future__ import annotations

import os
import sys
from pathlib import Path


def dotenv_get(path: Path, key: str) -> str:
    prefix = f"{key}="
    for line in path.read_text().splitlines():
        if line.startswith(prefix):
            return line[len(prefix) :]
    return ""


def override_path() -> Path:
    context = os.environ.get("DOCKER_CONTEXT") or ""
    if not context:
        print("DOCKER_CONTEXT is unset", file=sys.stderr)
        raise SystemExit(1)
    instance = os.environ.get("INSTANCE") or "default"
    env_dir = os.environ.get("DRT_ENV_DIR") or ""
    name = f"docker-compose.override_{context}_{instance}.yaml"
    if env_dir:
        return Path(env_dir) / "tuwunel" / name
    return Path(name)


def main() -> int:
    env_file = Path(os.environ["ENV_FILE"])
    enable = dotenv_get(env_file, "TUWUNEL_REGISTRATION_ENABLE") == "true"
    token = dotenv_get(env_file, "TUWUNEL_REGISTRATION_TOKEN")
    path = override_path()
    if not path.is_file():
        print(f"Override file not found: {path}", file=sys.stderr)
        return 1
    if not enable or not token:
        return 0

    text = path.read_text()
    needle = "TUWUNEL_REGISTRATION__TOKEN="
    if needle in text:
        return 0

    lines = text.splitlines(keepends=True)
    insert_at = None
    in_tuwunel = False
    in_environment = False
    list_prefix = "    - "
    for i, line in enumerate(lines):
        stripped = line.strip()
        if stripped == "tuwunel:":
            in_tuwunel = True
            continue
        if in_tuwunel and stripped.endswith(":") and not line.startswith(" ") and not line.startswith("\t"):
            break
        if in_tuwunel and stripped == "environment:":
            in_environment = True
            insert_at = i + 1
            continue
        if in_environment:
            if stripped.startswith("- "):
                list_prefix = line[: line.index("-")] + "- "
                insert_at = i + 1
                continue
            break

    entry = f"{list_prefix}{needle}{token}\n"
    if insert_at is None:
        # No environment block yet: add one under the tuwunel service.
        for i, line in enumerate(lines):
            if line.strip() == "tuwunel:":
                lines.insert(i + 1, "    environment:\n")
                lines.insert(i + 2, entry)
                break
        else:
            print("tuwunel service not found in override", file=sys.stderr)
            return 1
    else:
        lines.insert(insert_at, entry)

    path.write_text("".join(lines))
    return 0


if __name__ == "__main__":
    sys.exit(main())
