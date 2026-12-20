"""stoa_ask — one short question to an AI model, streamed. Shared by the Kitty
kitten (stoa_explain), stoa-footprint and stoa-sift.

Nothing here runs by itself: the callers ask only when you press the button,
and show what is about to be sent. The model gets text and no tools, so it
cannot read files or run anything.

Backend, from STOA_AI_BACKEND (environment or ~/.config/stoa/stoa.conf):
    claude   the Claude Code CLI, with the account it is logged in to
    llama    stoa-models-llama on 127.0.0.1:9931 — nothing leaves the machine
    ollama   Ollama on 127.0.0.1:11434 — same
    off      never ask
Unset means claude when the CLI is installed, else whichever local one answers.
STOA_AI_MODEL picks the model (default: sonnet for claude, the first one
listed for the local servers).
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile
import urllib.request
from collections.abc import Iterator
from pathlib import Path

LOCAL = {"llama": "http://127.0.0.1:9931", "ollama": "http://127.0.0.1:11434"}


class AskError(Exception):
    """Something to show the user, already worded for them."""


# Shapes of secrets that end up in terminal output. A net, not a guarantee —
# which is why the callers also show what they send.
_SECRETS = [
    re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\Z)", re.S),
    re.compile(r"\b(?:gh[pousr]_|github_pat_|glpat-|sk-|xox[abprs]-|AKIA|ASIA|AIza|hf_)[A-Za-z0-9_\-]{12,}"),
    re.compile(r"\beyJ[\w\-]{8,}\.[\w\-]{8,}\.[\w\-]*"),
    re.compile(r"(?<=://)[^\s/:@]+:[^\s/@]+(?=@)"),
]
_ASSIGNED = re.compile(
    r"(?i)\b([\w\-]*(?:password|passwd|secret|token|api[_\-]?key|senha)[\w\-]*[\"']?\s*[=:]\s*)"
    r"(\"[^\"\n]+\"|'[^'\n]+'|[^\s\"',;]+)")
_BEARER = re.compile(r"(?i)\b(authorization:\s*\w+\s+|bearer\s+)[^\s\"']+")


_EMAIL = re.compile(r"\b[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)*\.[A-Za-z]{2,}\b")


def redact(text: str) -> str:
    for rx in _SECRETS:
        text = rx.sub("[removed]", text)
    text = _BEARER.sub(r"\1[removed]", text)
    text = _ASSIGNED.sub(r"\1[removed]", text)
    text = _EMAIL.sub("[email]", text)
    # Paths give away the user name; the prompt line often does too.
    home, user = str(Path.home()), os.environ.get("USER") or Path.home().name
    text = re.sub(rf"{re.escape(home)}(?=/|\b)", "~", text)
    if len(user) >= 3:
        text = re.sub(rf"\b{re.escape(user)}\b", "[user]", text)
    return text


def _setting(name: str) -> str:
    if os.environ.get(name):
        return os.environ[name]
    conf = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "stoa" / "stoa.conf"
    try:
        found = re.findall(rf"^{name}=[\"']?([^\"'#\s]*)", conf.read_text(), re.M)
    except OSError:
        return ""
    return found[-1] if found else ""


def _claude_bin() -> str | None:
    # Apps started from the launcher do not have ~/.local/bin in PATH.
    return shutil.which("claude") or shutil.which("claude", path=str(Path.home() / ".local/bin"))


def _models(url: str) -> list[str]:
    try:
        with urllib.request.urlopen(f"{url}/v1/models", timeout=1.5) as r:
            return [m["id"] for m in json.load(r).get("data", [])]
    except (OSError, ValueError, KeyError):
        return []


def backend() -> str:
    """claude | llama | ollama | off | "" (nothing available)."""
    chosen = _setting("STOA_AI_BACKEND").lower()
    if chosen:
        return chosen if chosen in ("claude", "off", *LOCAL) else ""
    if _claude_bin():
        return "claude"
    return next((name for name, url in LOCAL.items() if _models(url)), "")


def destination(name: str) -> str:
    """How the callers say where the text goes."""
    return {"claude": "Claude (Anthropic)", "llama": "llama.cpp, on this machine",
            "ollama": "Ollama, on this machine"}.get(name, "nowhere")


def ask(system: str, prompt: str, name: str | None = None) -> Iterator[str]:
    """Yield the answer in pieces. Raises AskError."""
    name = name or backend()
    if name == "off":
        raise AskError("AI is turned off (STOA_AI_BACKEND=off in ~/.config/stoa/stoa.conf)")
    if name == "claude":
        yield from _claude(system, redact(prompt))
    elif name in LOCAL:
        yield from _local(LOCAL[name], system, redact(prompt))
    else:
        raise AskError("No AI available: install Claude Code, or start stoa-models")


def _claude(system: str, prompt: str) -> Iterator[str]:
    binary = _claude_bin()
    if not binary:
        raise AskError("The claude command is not installed")
    cmd = [binary, "-p", "--model", _setting("STOA_AI_MODEL") or "sonnet",
           "--system-prompt", system, "--tools", "", "--strict-mcp-config",
           "--setting-sources", "", "--disable-slash-commands",
           "--no-session-persistence", "--output-format", "stream-json",
           "--include-partial-messages", "--verbose"]
    # An empty folder: no CLAUDE.md or project settings join the question.
    with tempfile.TemporaryDirectory(prefix="stoa-ask-") as cwd, \
            tempfile.TemporaryFile("w+") as err:
        proc = subprocess.Popen(cmd, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=err, text=True)
        try:
            try:
                proc.stdin.write(prompt)
                proc.stdin.close()
            except BrokenPipeError:
                pass
            got, failure = False, ""
            for line in proc.stdout:
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if msg.get("type") == "stream_event":
                    text = (msg.get("event", {}).get("delta") or {}).get("text")
                    if text:
                        got = True
                        yield text
                elif msg.get("type") == "result":
                    if msg.get("is_error"):
                        failure = str(msg.get("result") or "unknown error")
                    elif not got and msg.get("result"):
                        got = True
                        yield msg["result"]
            if proc.wait() != 0 or failure or not got:
                err.seek(0)
                raise AskError("Claude did not answer: "
                               + (failure or err.read().strip() or "no output")[:300])
        finally:
            if proc.poll() is None:
                proc.terminate()
                proc.wait()


def _local(url: str, system: str, prompt: str) -> Iterator[str]:
    model = _setting("STOA_AI_MODEL") or next(iter(_models(url)), "")
    if not model:
        raise AskError(f"No model is being served at {url}")
    body = json.dumps({"model": model, "stream": True, "messages": [
        {"role": "system", "content": system}, {"role": "user", "content": prompt}]}).encode()
    req = urllib.request.Request(f"{url}/v1/chat/completions", body,
                                 {"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=180) as r:
            for raw in r:
                data = raw.decode(errors="replace").strip().removeprefix("data:").strip()
                if not data or data == "[DONE]":
                    continue
                choices = json.loads(data).get("choices") or [{}]
                text = (choices[0].get("delta") or {}).get("content")
                if text:
                    yield text
    except (OSError, ValueError) as e:
        raise AskError(f"The local model failed: {e}") from e
