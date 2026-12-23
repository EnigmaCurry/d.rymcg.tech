#!/usr/bin/env python3
"""Drive bifrost config_hook.sh with fake prompts, including a TTY."""

from __future__ import annotations

import os
import pty
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HOOK = Path(__file__).resolve().parent / "config_hook.sh"
DIST = ROOT / "bifrost" / ".env-dist"


def write_exe(path: Path, text: str) -> None:
    path.write_text(text)
    path.chmod(0o755)


def fake_bin(directory: Path, answers: list[str], make_exit: int) -> None:
    (directory / "answers").write_text("\n".join(answers) + "\n")
    write_exe(directory / "dotenv", """#!/bin/bash
file=""; cmd=""; key=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -f) file=$2; shift 2 ;;
    get) cmd=get; key=$2; shift 2 ;;
    *) shift ;;
  esac
done
if [[ "$cmd" == get ]]; then
  value=$(sed -n "s/^${key}=//p" "$file" | head -1)
  printf '%s\\n' "$value"
fi
exit 0
""")
    write_exe(directory / "reconfigure", """#!/bin/bash
printf 'SET %s\\n' "$*" >> "$PROMPT_LOG"
file=$1
shift
printf '%s\\n' "$*" >> "$file"
""")
    write_exe(directory / "reconfigure_ask", """#!/bin/bash
printf 'ASK %s | %s | %s\\n' "$2" "$3" "$4" >> "$PROMPT_LOG"
printf '%s=%s\\n' "$2" "$4" >> "$1"
""")
    write_exe(directory / "reconfigure_ask_validate_regex", """#!/bin/bash
printf 'ASK %s | %s | %s\\n' "$2" "$3" "$4" >> "$PROMPT_LOG"
printf '%s=%s\\n' "$2" "$4" >> "$1"
""")
    write_exe(directory / "reconfigure_auth", """#!/bin/bash
printf 'AUTH %s\\n' "$*" >> "$PROMPT_LOG"
""")
    write_exe(directory / "confirm", f"""#!/bin/bash
printf 'CONFIRM %s | %s | %s\\n' "$1" "$2" "$3" >> "$PROMPT_LOG"
answer=$(head -1 "$ANSWERS")
tail -n +2 "$ANSWERS" > "$ANSWERS.next"
mv "$ANSWERS.next" "$ANSWERS"
case "$answer" in
  yes) exit 0 ;;
  cancel) exit 2 ;;
  *) exit 1 ;;
esac
""")
    write_exe(directory / "make-stub", f"""#!/bin/bash
printf 'MAKE %s\\n' "$*" >> "$PROMPT_LOG"
exit {make_exit}
""")


def run_hook(root: Path, bin_dir: Path, env_file: Path, log: Path) -> subprocess.CompletedProcess:
    master, slave = pty.openpty()
    env = os.environ.copy()
    env.pop("PROJECT_NAME", None)
    env.update({
        "BIN": str(bin_dir),
        "ENV_FILE": str(env_file),
        "ROOT_DIR": str(root),
        "DOCKER_CONTEXT": "mrfusion-docker-nvidia",
        "ROOT_DOMAIN": "mrfusion-nvidia.rymcg.tech",
        "INSTANCE_URL_SUFFIX": "",
        "DRT_ENV_DIR": "",
        "PROMPT_LOG": str(log),
        "ANSWERS": str(bin_dir / "answers"),
        "MAKE": str(bin_dir / "make-stub"),
        "PATH": f"{bin_dir}:{env.get('PATH', '')}",
    })
    proc = subprocess.Popen(
        ["bash", str(HOOK)],
        stdin=slave,
        stdout=slave,
        stderr=subprocess.PIPE,
        env=env,
        cwd=str(ROOT / "bifrost"),
    )
    os.close(slave)

    def drain() -> None:
        while True:
            try:
                chunk = os.read(master, 4096)
            except OSError:
                break
            if not chunk:
                break

    reader = threading.Thread(target=drain)
    reader.start()
    try:
        err = proc.stderr.read() if proc.stderr else b""
        if proc.stderr:
            proc.stderr.close()
        code = proc.wait(timeout=30)
    finally:
        os.close(master)
        reader.join(timeout=5)
    return subprocess.CompletedProcess(proc.args, code, "", err.decode())


class ConfigHookTests(unittest.TestCase):
    def test_skip_admin_and_remote_uses_the_docker_context(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bin_dir = root / "bin"
            bin_dir.mkdir()
            env_file = root / ".env"
            env_file.write_text(DIST.read_text())
            log = root / "prompts"
            fake_bin(bin_dir, ["no", "no"], 0)
            result = run_hook(root, bin_dir, env_file, log)
            self.assertEqual(result.returncode, 0, result.stderr)
            text = log.read_text()
            self.assertIn("Expose the Bifrost admin UI on its own hostname", text)
            self.assertNotIn("Publish the Bifrost admin UI", text)
            self.assertNotIn("??", text)
            self.assertNotIn("BIFROST_VLLM_URL", text)
            self.assertNotIn("BIFROST_LLAMA_URL", text)
            self.assertIn("mrfusion-docker-nvidia", text)
            self.assertLess(text.index("Expose the Bifrost admin UI"), text.index("BIFROST_CORS_ALLOWED_ORIGINS"))
            self.assertIn(
                "ASK BIFROST_CORS_ALLOWED_ORIGINS | Enter the browser origins allowed to call Bifrost (comma-separated). The default is the admin host when that UI is on, plus the inference host | https://bifrost.mrfusion-nvidia.rymcg.tech\n",
                text,
            )
            self.assertNotIn("https://bifrost-admin.example.com", text)
            self.assertLess(text.index("BIFROST_CORS_ALLOWED_ORIGINS"), text.index("BIFROST_PROVIDER_HOST"))
            self.assertLess(text.index("BIFROST_PROVIDER_HOST"), text.index("Add a remote backend"))
            self.assertEqual(text.count("Add a remote backend"), 1)
            self.assertIn("BIFROST_ADMIN_ENABLED=false", env_file.read_text())

    def test_remote_add_failure_stops(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bin_dir = root / "bin"
            bin_dir.mkdir()
            env_file = root / ".env"
            env_file.write_text(DIST.read_text())
            log = root / "prompts"
            fake_bin(bin_dir, ["no", "yes", "yes"], 1)
            result = run_hook(root, bin_dir, env_file, log)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("Could not add the remote backend", result.stderr)
            self.assertEqual(log.read_text().count("Add a remote backend"), 1)

    def test_backend_add_does_not_need_a_container(self):
        import bifrost_admin as admin
        with tempfile.TemporaryDirectory() as tmp:
            env = Path(tmp) / ".env"
            env.write_text("BIFROST_BACKENDS=\n")
            kept = os.environ.get("PROJECT_NAME")
            os.environ.pop("PROJECT_NAME", None)
            try:
                os.environ["ENV_FILE"] = str(env)
                os.environ["URL"] = "https://vllm.otherserver.example.com"
                os.environ["APP"] = "vllm"
                os.environ["TOKEN"] = "secret-token"
                os.environ["NAME"] = "otherserver-vllm"
                self.assertEqual(admin.main(["backend-add"]), 0)
            finally:
                if kept is not None:
                    os.environ["PROJECT_NAME"] = kept
            self.assertEqual(
                admin.dotenv_get(str(env), "BIFROST_BACKENDS"),
                "otherserver-vllm|vllm|https://vllm.otherserver.example.com||auto|remote",
            )
            self.assertNotIn("secret-token", env.read_text())
            self.assertEqual(admin.dotenv_get(str(env), "BIFROST_BACKEND_OTHERSERVER_VLLM_TOKEN"), "")


if __name__ == "__main__":
    unittest.main()
