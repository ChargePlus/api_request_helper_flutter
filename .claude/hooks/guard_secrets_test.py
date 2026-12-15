"""Tests for guard_secrets.py. Run: python3 .claude/hooks/guard_secrets_test.py

Every test runs against a throwaway git repo holding a FAKE .env.
"""

import json
import os
import subprocess
import sys
import tempfile
import unittest

GUARD = os.path.join(os.path.dirname(os.path.abspath(__file__)), "guard_secrets.py")
ENV_TOKEN = "fake-env-token-9876543210"


class GuardTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.repo = cls.tmp.name
        subprocess.run(["git", "init", "-q", cls.repo], check=True)
        with open(os.path.join(cls.repo, ".env"), "w") as f:
            f.write(f"API_TOKEN={ENV_TOKEN}\nREGION=ap-southeast-1\n")

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def run_guard(self, event, *args, raw=None):
        return subprocess.run(
            [sys.executable, GUARD, *args], input=raw if raw is not None else json.dumps(event),
            capture_output=True, text=True, cwd=self.repo, env=dict(os.environ, CLAUDE_PROJECT_DIR=self.repo),
        )

    def tool(self, name, **args):
        return self.run_guard({"tool_name": name, "tool_input": args}).returncode

    def codex_event(self, tool, command):
        return {"cwd": self.repo, "hook_event_name": "PreToolUse", "tool_name": tool,
                "tool_input": {"command": command}}

    def test_env_files_blocked_but_templates_allowed(self):
        for path in [".env", "a/.env", ".env.production", ".env.production.local", ".env.local",
                     "keys/server.pem", "x.private", "android/key.properties", "release.keystore"]:
            self.assertEqual(self.tool("Read", file_path=path), 2, path)
            self.assertEqual(self.tool("Bash", command=f"cat {path}"), 2, path)
        for path in [".env.example", ".env.template", ".env.templete", ".env.sample", "lib/a.dart"]:
            self.assertEqual(self.tool("Read", file_path=path), 0, path)
            self.assertEqual(self.tool("Bash", command=f"cat {path}"), 0, path)

    def test_env_dump_blocked(self):
        for command in ["env", "printenv", "ls; export -p"]:
            self.assertEqual(self.tool("Bash", command=command), 2, command)
        self.assertEqual(self.tool("Bash", command="dart format lib test"), 0)

    def test_writes_with_secret_values_blocked(self):
        self.assertEqual(self.tool("Write", file_path="lib/a.dart", content=f"const t = '{ENV_TOKEN}';"), 2)
        self.assertEqual(self.tool("Write", file_path="lib/a.dart", content="-----BEGIN RSA PRIVATE KEY-----"), 2)
        self.assertEqual(self.tool("Write", file_path="lib/a.dart", content="const a = 1;"), 0)
        self.assertEqual(self.tool("Write", file_path=".env.local", content="a=1"), 2)

    def test_codex_apply_patch(self):
        patch = f"*** Begin Patch\n*** Add File: lib/a.dart\n+const t = '{ENV_TOKEN}';\n*** End Patch"
        self.assertEqual(self.run_guard(self.codex_event("apply_patch", patch)).returncode, 2)
        ok = "*** Begin Patch\n*** Update File: CLAUDE.md\n@@\n-a\n+b\n*** End Patch"
        self.assertEqual(self.run_guard(self.codex_event("apply_patch", ok)).returncode, 0)
        env = "*** Begin Patch\n*** Add File: .env.production.local\n+a=1\n*** End Patch"
        self.assertEqual(self.run_guard(self.codex_event("apply_patch", env)).returncode, 2)

    def test_unexpected_shapes_and_internal_errors_fail_closed(self):
        for odd in [{"tool_name": "Bash", "tool_input": {"command": ["ls"]}},
                    {"tool_name": "Bash", "tool_input": "ls"}]:
            self.assertEqual(self.run_guard(odd).returncode, 2, odd)
        self.assertEqual(self.run_guard(None, raw="not json").returncode, 2)
        self.assertEqual(self.run_guard(None, "--post", raw="not json").returncode, 2)
        self.assertEqual(self.run_guard(None, raw="[]").returncode, 2)

    def test_post_output_check(self):
        leak = {"tool_name": "Bash", "tool_response": {"stdout": f"x {ENV_TOKEN}"}}
        self.assertEqual(self.run_guard(leak, "--post").returncode, 2)
        ok = {"tool_name": "Bash", "tool_response": {"stdout": "all good"}}
        self.assertEqual(self.run_guard(ok, "--post").returncode, 0)

    def test_key_dirs_lists_paths_only(self):
        out = subprocess.run([sys.executable, GUARD, "--key-dirs", self.repo], capture_output=True, text=True).stdout
        self.assertIn(os.path.join(self.repo, ".env"), out.splitlines())
        self.assertNotIn(ENV_TOKEN, out)
        for name in (".env.local", ".env.example"):
            open(os.path.join(self.repo, name), "w").close()
        out = subprocess.run([sys.executable, GUARD, "--key-dirs", self.repo], capture_output=True, text=True).stdout
        self.assertIn(os.path.join(self.repo, ".env.local"), out.splitlines())
        self.assertNotIn(os.path.join(self.repo, ".env.example"), out.splitlines())


if __name__ == "__main__":
    unittest.main()
