#!/usr/bin/env python3
"""Keep secret files out of every Claude and Codex session.

This package holds no secrets of its own. The guard covers what could land
in a checkout by accident: .env files (any .env.<name>, but not the committed
.env.example / .template / .templete / .sample), TLS/private keys (*.pem,
*.private) and Android/iOS signing material (*.p12, *.jks, *.keystore,
key.properties). Tests and code never need their contents in a session.

  (no args)  PreToolUse hook (Claude and Codex share the payload shape).
             Exit 2 blocks the call. Checks Bash commands, Read/Grep/Glob
             paths, Write/Edit content, and Codex's apply_patch.
  --key-dirs [DIR]  Print every secret file path for DIR's checkout and the
             main one (paths only), for codex.sh's sandbox denies.
  --post     PostToolUse hook. Exit 2 when a tool's output holds a secret
             value or a private key. It cannot un-show the output; it tells
             the session to stop and report.

The guard stops accidents, not a determined session.
"""

import glob
import json
import os
import re
import subprocess
import sys

MIN_SECRET_LEN = 8
# Config names whose VALUE is a secret.
SECRET_NAME = re.compile(r"KEY|TOKEN|SECRET|PASS|PWD|CREDENTIAL|PRIVATE|AUTH|URI|DSN", re.I)
SECRET_FILES = (".env",)
# Every secret file in a checkout, for --key-dirs (the globs are added in deny_paths).
DENY_FILES = SECRET_FILES + ("key.properties",)
DENY_GLOBS = ("*.pem", "*.private", "*.p12", "*.jks", "*.keystore")
# A path or command word that reaches a secret file. Templates and examples
# are committed and fine.
SECRET_PATH = re.compile(
    r"(?:^|[/\s'\"=])(?:key\.properties"
    r"|\.env(?!\.(?:example|template|templete|sample)(?=$|[\s'\"`);|&>]))(?:\.[\w.-]+)?"
    r"|[^/\s'\"]*\.(?:pem|private|p12|jks|keystore))(?=$|[\s'\"`);|&>])"
)
ENV_DUMP = re.compile(r"(?:^|[;&|(`]\s*)(?:printenv|env|set|export\s+-p|declare\s+-x)\s*(?=$|[;&|)`])")
PRIVATE_KEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")
SELF = re.compile(r"/\.claude/hooks/guard_secrets(?:_test)?\.py$")


def block(reason):
    print(f"BLOCKED by .claude/hooks/guard_secrets.py: {reason}", file=sys.stderr)
    sys.exit(2)


def repo_roots(project=None):
    """This checkout and the main one (worktrees symlink their config from it)."""
    project = project or os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    roots = {project}
    try:
        common = subprocess.run(
            ["git", "-C", project, "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
        roots.add(os.path.dirname(common))
    except (OSError, subprocess.CalledProcessError):
        pass
    return roots


def env_values(path):
    try:
        lines = open(path).read().splitlines()
    except OSError:
        return
    for line in lines:
        name, sep, value = line.partition("=")
        if sep and SECRET_NAME.search(name):
            yield value.strip().strip("'\"")


def secrets():
    found = set()
    for root in repo_roots():
        for rel in SECRET_FILES:
            path = os.path.join(root, rel)
            values = env_values(path) if rel == ".env" else ()
            found.update(v for v in values if len(v) >= MIN_SECRET_LEN)
    return sorted(found, key=len, reverse=True)


def check_text_for_secrets(text, what):
    if PRIVATE_KEY.search(text):
        block(f"{what} holds a private key.")
    if any(s in text for s in secrets()):
        block(f"{what} holds a secret config value. Never put a secret in a file or repeat one.")


def check_path(path):
    if SECRET_PATH.search(" " + str(path)):
        block("that reaches the repo's secret files (.env, *.pem, *.private, key.properties...). Read the committed .env.example instead.")


def check_command(command):
    if SECRET_PATH.search(command):
        block("the command reaches the repo's secret files. Use the committed .env.example.")
    if ENV_DUMP.search(command):
        block("dumping the environment prints secrets loaded from .env. Read one named, non-secret variable instead.")


PATCH_FILE = re.compile(r"^\*\*\* (?:Add|Update|Delete) File: (.+)$|^\*\*\* Move to: (.+)$")


def patch_files(patch):
    """(path, added text) per file of a Codex apply_patch envelope."""
    files, path = {}, None
    for line in patch.splitlines():
        match = PATCH_FILE.match(line)
        if match:
            path = (match.group(1) or match.group(2)).strip()
            files.setdefault(path, [])
        elif path is not None and line.startswith("+"):
            files[path].append(line[1:])
    return [(p, "\n".join(lines)) for p, lines in files.items()]


def pre(event):
    tool, args = event.get("tool_name"), event.get("tool_input") or {}
    if tool in ("Bash", "apply_patch") and not (isinstance(args, dict) and isinstance(args.get("command"), str)):
        block(f"unexpected {tool} payload shape (Claude and Codex both send tool_input.command as a string); refusing to pass it unchecked.")
    if tool == "Bash":
        check_command(str(args.get("command", "")))
    elif tool == "Read":
        check_path(args.get("file_path", ""))
    elif tool in ("Grep", "Glob"):
        for key in ("path", "glob", "pattern" if tool == "Glob" else "path"):
            check_path(args.get(key, "") or "")
    elif tool in ("Write", "Edit", "MultiEdit", "NotebookEdit"):
        path = str(args.get("file_path") or args.get("notebook_path") or "")
        content = "".join(str(args.get(k, "")) for k in ("content", "new_string", "new_source"))
        content += "".join(str(e.get("new_string", "")) for e in args.get("edits") or [] if isinstance(e, dict))
        check_path(path)
        if not SELF.search(path):
            check_text_for_secrets(content, "that content")
    elif tool == "apply_patch":  # Codex's file edits, paths relative to its cwd
        cwd = event.get("cwd") or os.getcwd()
        for path, content in patch_files(str(args.get("command", ""))):
            path = os.path.join(cwd, path)
            check_path(path)
            if not SELF.search(path):
                check_text_for_secrets(content, "that patch")


def strings(node):
    if isinstance(node, str):
        yield node
    elif isinstance(node, dict):
        for v in node.values():
            yield from strings(v)
    elif isinstance(node, list):
        for v in node:
            yield from strings(v)


def post(event):
    text = "\n".join(strings(event.get("tool_response")))
    if PRIVATE_KEY.search(text) or any(s in text for s in secrets()):
        block("that output contained a secret value or private key. Do not repeat, save or send it. Stop and tell the user which tool printed it so it can be rotated.")


def deny_paths(project):
    """Every secret file in the checkout and the main one: paths, never contents."""
    for root in sorted(repo_roots(project)):
        yield from (os.path.join(root, rel) for rel in DENY_FILES)
        for pattern in DENY_GLOBS:
            yield from glob.glob(os.path.join(root, pattern))
        for path in glob.glob(os.path.join(root, ".env.*")):
            if SECRET_PATH.search(" " + os.path.basename(path)):
                yield path


def main():
    if sys.argv[1:2] == ["--key-dirs"]:  # for .claude/scripts/codex.sh's sandbox denies
        print("\n".join(deny_paths(sys.argv[2] if len(sys.argv) > 2 else None)))
        return
    raw = sys.stdin.read()
    try:
        event = json.loads(raw)
        post(event) if sys.argv[1:2] == ["--post"] else pre(event)
    except SystemExit:
        raise
    except Exception as error:  # a guard bug fails closed: it must never wave a call through
        block(f"the guard hit an internal error ({type(error).__name__}), so it cannot judge this call. Fix the guard.")


if __name__ == "__main__":
    main()
