#!/usr/bin/env python3
"""Fixture tests for llama.cpp and vLLM instance discovery."""

import io
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import discover_backends as discover  # noqa: E402

TOKEN = 'sekret=with=equals!"'


def write_env(path: Path, body: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(body)


class DiscoverTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        self._confirm = discover._confirm

    def tearDown(self):
        discover._confirm = self._confirm

    def _fixtures(self):
        write_env(
            self.root / "llama-cpp" / ".env_lab_default",
            "\n".join([
                "LLAMA_PUBLIC_ROUTE=false",
                "LLAMA_BACKEND_NETWORK=llm-backends",
                "LLAMA_BACKEND_ALIAS=llama",
                "LLAMA_SERVER_PORT=8080",
                "LLAMA_TRAEFIK_HOST=llama.example.com",
                f"LLAMA_API_TOKEN={TOKEN}",
                "",
            ]),
        )
        write_env(
            self.root / "llama-cpp" / ".env_lab_my_gpu",
            "\n".join([
                "LLAMA_PUBLIC_ROUTE=true",
                "LLAMA_TRAEFIK_HOST=llama-gpu.example.com",
                "LLAMA_API_TOKEN=",
                "",
            ]),
        )
        write_env(
            self.root / "llama-cpp" / ".env_other_default",
            f"LLAMA_API_TOKEN={TOKEN}\nLLAMA_TRAEFIK_HOST=other.example.com\n",
        )
        write_env(
            self.root / "llama-cpp" / ".env_lab_default.bak",
            f"LLAMA_API_TOKEN={TOKEN}\nLLAMA_BACKEND_ALIAS=stale\n",
        )
        write_env(
            self.root / "vllm" / ".env_lab_default",
            "\n".join([
                "VLLM_PUBLIC_ROUTE=false",
                "VLLM_MODEL=Qwen/Qwen3",
                "VLLM_SERVED_MODEL_NAME=qwen3",
                "VLLM_TRAEFIK_HOST=vllm.example.com",
                f"VLLM_API_TOKEN={TOKEN}",
                "",
            ]),
        )

    def test_discover_filters_context_and_hides_token(self):
        self._fixtures()
        found = discover.discover(self.root, "lab")
        kinds = [(item.kind, item.instance) for item in found]
        self.assertEqual(kinds, [("llama", "default"), ("llama", "my_gpu"), ("vllm", "default")])
        private = found[0]
        self.assertFalse(private.public_route)
        self.assertEqual(private.token, TOKEN)
        self.assertNotIn(TOKEN, private.summary())
        self.assertIn("token=set", private.summary())
        self.assertEqual(discover.provider_url(private), "http://llama:8080")
        public = found[1]
        self.assertTrue(public.public_route)
        self.assertFalse(public.has_token)
        self.assertEqual(discover.provider_url(public), "https://llama-gpu.example.com")
        self.assertEqual(discover.provider_url(public, "8443"), "https://llama-gpu.example.com:8443")
        self.assertEqual(discover.provider_url(public, "443"), "https://llama-gpu.example.com")
        vllm = found[2]
        self.assertEqual(vllm.model, "qwen3")
        self.assertIsNone(discover.provider_url(vllm))
        self.assertEqual(vllm.compose_project(), "vllm")
        self.assertEqual(public.compose_project(), "llama-cpp_my_gpu")

    def test_blank_route_is_public_and_port_defaults(self):
        write_env(self.root / "llama-cpp" / ".env_lab_default", "LLAMA_PUBLIC_ROUTE=\nLLAMA_TRAEFIK_HOST=llama.example.com\n")
        found = discover.discover(self.root, "lab")
        self.assertTrue(found[0].public_route)
        self.assertEqual(found[0].port, "8080")
        self.assertTrue(discover.route_is_public("yes"))
        self.assertFalse(discover.route_is_public("0"))
        self.assertFalse(discover.route_is_public("no"))

    def test_env_dir_and_filename_rules(self):
        env_dir = self.root / "state"
        write_env(env_dir / "llama-cpp" / ".env_lab_default", "LLAMA_TRAEFIK_HOST=from-env-dir.example.com\nLLAMA_PUBLIC_ROUTE=true\n")
        write_env(self.root / "llama-cpp" / ".env_lab_default", "LLAMA_TRAEFIK_HOST=from-tree.example.com\nLLAMA_PUBLIC_ROUTE=true\n")
        found = discover.discover(self.root, "lab", env_dir)
        self.assertEqual(len(found), 1)
        self.assertEqual(found[0].host, "from-env-dir.example.com")
        self.assertIsNone(discover.instance_from_filename(".env-dist", "lab"))
        self.assertIsNone(discover.instance_from_filename(".env_lab_default.bak", "lab"))
        self.assertEqual(discover.instance_from_filename(".env_my_server_my_gpu", "my_server"), "my_gpu")

    def test_running_marks(self):
        self._fixtures()
        found = discover.discover(self.root, "lab")
        discover.mark_running(found, {"llama-cpp"})
        by_instance = {item.instance: item.running for item in found if item.kind == "llama"}
        self.assertEqual(by_instance, {"default": "yes", "my_gpu": "no"})
        discover.mark_running(found, None)
        self.assertTrue(all(item.running == "unknown" for item in found))

    def test_apply_copies_token_without_printing_it(self):
        self._fixtures()
        backend = discover.discover(self.root, "lab")[0]
        env_file = self.root / "bifrost.env"
        env_file.write_text("")
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            discover._apply(env_file, backend, "")
        self.assertNotIn(TOKEN, out.getvalue())
        self.assertNotIn(TOKEN, err.getvalue())
        self.assertIn("token copied", err.getvalue())
        self.assertEqual(discover.dotenv_get(env_file, "BIFROST_LLAMA_URL"), "http://llama:8080")
        self.assertEqual(discover.dotenv_get(env_file, "BIFROST_LLAMA_API_TOKEN"), TOKEN)

    def test_private_backend_without_network_offers_join_or_commands(self):
        self._fixtures()
        backend = next(item for item in discover.discover(self.root, "lab") if item.kind == "vllm")
        err = io.StringIO()
        discover._confirm = lambda default, prompt: False
        with redirect_stderr(err):
            self.assertFalse(discover._ensure_reachable(backend, "", ""))
        text = err.getvalue()
        self.assertNotIn(TOKEN, text)
        self.assertIn("make -C vllm reconfigure var=VLLM_BACKEND_NETWORK=llm-backends", text)
        self.assertIn("make -C vllm reconfigure var=VLLM_BACKEND_ALIAS=vllm", text)
        self.assertNotIn("VLLM_BACKEND_NETWORK", backend.env_file.read_text())

        llama = next(item for item in discover.discover(self.root, "lab") if item.instance == "my_gpu" and item.kind == "llama")
        llama.public_route = False
        llama.host = "llama-gpu.example.com"
        discover._confirm = lambda default, prompt: True
        err = io.StringIO()
        with redirect_stderr(err):
            self.assertTrue(discover._ensure_reachable(llama, "shared-net", ""))
        self.assertNotIn(TOKEN, err.getvalue())
        self.assertEqual(discover.dotenv_get(llama.env_file, "LLAMA_BACKEND_NETWORK"), "shared-net")
        self.assertEqual(discover.dotenv_get(llama.env_file, "LLAMA_BACKEND_ALIAS"), "llama-my-gpu")
        self.assertEqual(discover.provider_url(llama), "http://llama-my-gpu:8080")
        self.assertIn("make -C llama-cpp install instance=my_gpu", err.getvalue())

    def test_align_network_warns_when_backends_differ(self):
        env_file = self.root / "bifrost.env"
        env_file.write_text("BIFROST_BACKEND_NETWORK=\n")
        llama = discover.Backend("llama", "default", env_file, False, "llm-backends", "llama", "8080", "", "", "")
        vllm = discover.Backend("vllm", "default", env_file, False, "other-net", "vllm", "8000", "", "qwen", "")
        err = io.StringIO()
        with redirect_stderr(err):
            discover._align_network(env_file, [llama, vllm])
        self.assertIn("more than one Docker network", err.getvalue())
        self.assertEqual(discover.dotenv_get(env_file, "BIFROST_BACKEND_NETWORK"), "llm-backends")
        env_file.write_text("BIFROST_BACKEND_NETWORK=already-set\n")
        err = io.StringIO()
        with redirect_stderr(err):
            discover._align_network(env_file, [llama])
        self.assertIn("already-set", err.getvalue())
        self.assertEqual(discover.dotenv_get(env_file, "BIFROST_BACKEND_NETWORK"), "already-set")

    def test_configure_skips_when_nothing_is_detected(self):
        env_file = self.root / "bifrost.env"
        env_file.write_text("")
        write_env(self.root / f".env_lab", "PUBLIC_HTTPS_PORT=8443\n")
        proc = subprocess.run(
            [sys.executable, str(Path(discover.__file__)), "configure"],
            cwd=self.root,
            env={
                **os.environ,
                "DOCKER_CONTEXT": "lab",
                "ENV_FILE": str(env_file),
                "ROOT_DIR": str(self.root),
                "DRT_ENV_DIR": "",
            },
            capture_output=True,
            text=True,
            timeout=20,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip().splitlines(), ["llama=skip", "vllm=skip"])
        self.assertNotIn(TOKEN, proc.stdout + proc.stderr)


if __name__ == "__main__":
    unittest.main()
