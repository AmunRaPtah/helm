"""Per-harness command building and NDJSON event parsing.

Verified against real CLI output on this box (2026-10-18):
- claude (-p --input-format stream-json --output-format stream-json
  --verbose --include-partial-messages --permission-mode <mode>): flat
  {"type": "system"/"assistant"/"user"/"stream_event"/"result", ...}.
  ds/cc are wrapper scripts around the same `claude` binary -> identical
  shapes, just different env vars baked in by the wrapper.
- codex exec --json: {"type":"thread.started","thread_id":...},
  {"type":"turn.started"}, {"type":"item.completed","item":{...}},
  {"type":"turn.completed","usage":{...}}. No partial deltas.
- agy (--input-format stream-json --output-format stream-json, NO -p/--print:
  passing -p alongside --input-format stream-json errors out, print mode is
  implied by --input-format): {"event":"<name>", "<name>": {...}} envelope,
  but note conversation_id is TOP-LEVEL on the init record, not nested:
  {"event":"init","conversation_id":"...","init":{"cwd":...,"tools":[...],
  "permission_mode":"always-proceed"}}. Input lines must be
  {"event":"user","message":{"role":"user","content":[{"type":"text","text":...}]}}
  (claude-shaped "message", NOT nested under a "user" key). Steps, checked with
  real turns on 2026-12-31 (agy 1.6.6), are {"event":"step_update","step_update":
  {"step_index":N,"state":"ACTIVE"|"DONE","step_type":...}}: "agent_response"
  streams "text_delta" (the DONE record carries the last piece and the step's
  "usage"), "tool" has "tool_info" {"name","parameters","output"}. The final
  "result" repeats the reply; its usage adds up the whole conversation. SIGINT
  ends the process, so a stopped chat resumes with --conversation.
"""
import base64
import json
import mimetypes
import os
import re
import shutil
from pathlib import Path

from . import config

# Most of a tool's output kept per call. History replies trim it further
# (sessionio.compact_event); the app asks for the rest when it is opened.
TOOL_OUTPUT_MAX = 40_000

CODEX_BIN = shutil.which("codex") or os.path.expanduser(
    "~/.nvm/versions/node/v24.18.0/bin/codex")

PERMISSION_MAP_CLAUDE = {
    "bypass": "bypassPermissions",
    "acceptEdits": "acceptEdits",
    "default": "default",
    "plan": "plan",
}


def _image_block(path):
    mt, _ = mimetypes.guess_type(path)
    mt = mt or "application/octet-stream"
    with open(path, "rb") as f:
        data = base64.b64encode(f.read()).decode()
    return {"type": "image", "source": {"type": "base64", "media_type": mt, "data": data}}


def _is_image(path):
    mt, _ = mimetypes.guess_type(path)
    return bool(mt and mt.startswith("image/"))


# ---------------------------------------------------------------- claude/ds/cc

# Inside tmux the nvm claude binary precedes /usr/local/bin on PATH, which skips
# the wrapper that injects the pinned OAuth token, and auth then fails.
CLAUDE_WRAPPER = "/usr/local/bin/claude"

# Stream-json flags every claude-family harness needs. The burst (glm/dsv) and
# sukuna launchers all end in `exec claude ... "$@"` (claude-burst via
# session.py), so appending these flags to the launcher makes it emit the same
# NDJSON the plain claude harness does, so one parser (`claude_parse`) covers all.
_STREAM_FLAGS = ["-p", "--input-format", "stream-json", "--output-format",
                 "stream-json", "--verbose", "--include-partial-messages"]

# Harnesses that are a launcher wrapping claude on a GPU-burst / alt backend.
# Value: (launcher path, extra prefix args the launcher consumes before the
# stream flags). The burst launchers already bake in model + permissions
# (claude-burst runs bypass-free but we add the mode; sukuna adds
# --dangerously-skip-permissions itself).
BURST_LAUNCHERS = {
    "glm": ("/root/.local/bin/glm", ["--max-hours", "6"]),
    "dsv": ("/root/.local/bin/dsv", ["--max-hours", "6"]),
    "khermes": ("/root/.local/bin/khermes", []),
}
SUKUNA_LAUNCHER = "/root/.local/bin/sukuna"

# Model-selectable launchers. Both end in `exec /usr/local/bin/claude ... "$@"`
# and take the model from an env var rather than --model (they also map
# ANTHROPIC_DEFAULT_*_MODEL onto it, so --model would be overridden anyway).
# venice: `v` (Venice via LiteLLM :8789, CLAUDE_CONFIG_DIR=~/.claude-venice),
#   model in V_MODEL.
# api: claude-burst against LiteLLM :4000, model in BURST_MODEL; only the
#   non-burst ids (deepseek-*, free-*, worker-*, kbench-*) are offered here.
VENICE_LAUNCHER = "/usr/local/bin/v"
VENICE_DEFAULT_MODEL = "abliteration-abliterated-model-large-v2"
API_LAUNCHER = "/root/.local/bin/claude-burst"
API_DEFAULT_MODEL = "deepseek-v4-flash"


def _sandbox_env():
    return {"IS_SANDBOX": "1"} if os.geteuid() == 0 else {}


def claude_cmd(meta):
    h = meta["harness"]

    if h == "pc":
        # Claude Code on the owner's Windows PC over the reverse tunnel; the
        # PC's own login and config apply, so no box env is passed.
        from . import pc
        return pc.claude_cmd(meta, _STREAM_FLAGS,
                             PERMISSION_MAP_CLAUDE.get(meta["permission"], "bypassPermissions")), {}

    if h in BURST_LAUNCHERS:
        launcher, prefix = BURST_LAUNCHERS[h]
        cmd = [launcher] + prefix + _STREAM_FLAGS
        cmd += ["--permission-mode",
                PERMISSION_MAP_CLAUDE.get(meta["permission"], "bypassPermissions")]
        if meta.get("native_session_id"):
            cmd += ["--resume", meta["native_session_id"]]
        # Burst models are fixed by the launcher; ignore any meta["model"].
        return cmd, _sandbox_env()

    if h == "sukuna":
        # sukuna already exec's claude with --dangerously-skip-permissions and
        # --append-system-prompt; just hand it the stream flags.
        cmd = [SUKUNA_LAUNCHER] + _STREAM_FLAGS
        if meta.get("native_session_id"):
            cmd += ["--resume", meta["native_session_id"]]
        return cmd, _sandbox_env()

    if h in ("venice", "api"):
        if h == "venice":
            launcher = VENICE_LAUNCHER
            env = {"V_MODEL": meta.get("model") or VENICE_DEFAULT_MODEL}
        else:
            launcher = API_LAUNCHER
            model = meta.get("model") or API_DEFAULT_MODEL
            env = {"BURST_MODEL": model}
            if model.startswith("kbench-"):
                # The Kaggle model proxy rejects Claude Code's attribution
                # header (same as alfred-brain's proxy route).
                env["CLAUDE_CODE_ATTRIBUTION_HEADER"] = "0"
        cmd = [launcher] + _STREAM_FLAGS + [
            "--permission-mode",
            PERMISSION_MAP_CLAUDE.get(meta["permission"], "bypassPermissions")]
        if meta.get("native_session_id"):
            cmd += ["--resume", meta["native_session_id"]]
        env.update(_sandbox_env())
        return cmd, env

    exe = meta["harness"]
    if exe == "claude" and os.access(CLAUDE_WRAPPER, os.X_OK):
        exe = CLAUDE_WRAPPER
    cmd = [exe] + _STREAM_FLAGS + [
        "--permission-mode",
        PERMISSION_MAP_CLAUDE.get(meta["permission"], "bypassPermissions")]
    if meta.get("model"):
        cmd += ["--model", meta["model"]]
    if meta.get("native_session_id"):
        cmd += ["--resume", meta["native_session_id"]]
    # claude refuses bypassPermissions as root unless IS_SANDBOX is set; don't
    # rely on the tmux server happening to inherit it.
    return cmd, _sandbox_env()


def claude_input_line(text, attachments):
    content = [{"type": "text", "text": text}]
    for a in attachments or []:
        if _is_image(a) and os.path.isfile(a):
            content.append(_image_block(a))
        elif _is_image(a):
            content[0]["text"] += f"\n[attached image not found on box: {a}]"
        else:
            content[0]["text"] += f"\n[attached file: {a}]"
    return json.dumps({"type": "user", "message": {"role": "user", "content": content}}) + "\n"


def plain_error(text):
    """The provider's reason, without the proxy's routing dump around it."""
    if "Insufficient Balance" in text:
        return "DeepSeek balance is empty. Top it up at platform.deepseek.com to use DS."
    return text[:2000]


def claude_parse(obj):
    """Return list of normalized event dicts (no seq/ts) and an optional
    native_session_id update, from one raw NDJSON line of claude/ds/cc."""
    events = []
    native_id = None
    t = obj.get("type")
    if t == "system" and obj.get("subtype") == "init":
        native_id = obj.get("session_id")
        if obj.get("model"):
            events.append({"type": "_model", "model": obj["model"]})
        if obj.get("slash_commands"):
            events.append({"type": "_meta", "fields": {"commands": obj["slash_commands"]}})
    elif t == "conversation_reset" or (t == "system" and obj.get("subtype") == "conversation_reset"):
        events.append({"type": "system", "kind": "cleared", "text": "Context cleared"})
    elif t == "system" and obj.get("subtype") == "compact_boundary":
        events.append({"type": "system", "kind": "compacted", "text": "Conversation compacted"})
    elif t == "system" and obj.get("subtype") == "commands_changed":
        events.append({"type": "_commands", "commands": obj.get("commands") or []})
    elif t == "system":
        pass  # hooks, status ticks: local noise, not protocol
    elif t == "control_response":
        events.append({"type": "_control", "response": obj.get("response") or {}})
    elif t == "rate_limit_event":
        events.append({"type": "_limits", "info": obj.get("rate_limit_info") or {}})
    elif t == "stream_event":
        ev = obj.get("event", {})
        if ev.get("type") == "content_block_delta":
            delta = ev.get("delta", {})
            if delta.get("type") == "text_delta" and delta.get("text"):
                # Claude tags partial events with api_message_id, which equals
                # the final assistant message.id, so clients can replace the
                # streaming bubble with the final one instead of growing a
                # single "stream" bubble for the whole session.
                msg_id = (obj.get("api_message_id") or obj.get("message_id")
                          or obj.get("parent_tool_use_id") or "stream")
                events.append({"type": "assistant_delta", "msg_id": msg_id, "text": delta["text"]})
    elif t == "assistant":
        msg = obj.get("message", {})
        msg_id = msg.get("id", "?")
        # A subagent may run on another model; only the main thread's counts.
        if msg.get("model") and msg["model"] != "<synthetic>" and not obj.get("parent_tool_use_id"):
            events.append({"type": "_model", "model": msg["model"]})
        text_parts = []
        for block in msg.get("content", []) or []:
            if block.get("type") == "text":
                text_parts.append(block.get("text", ""))
            elif block.get("type") == "tool_use":
                events.append({"type": "tool_call", "call_id": block.get("id", "?"),
                                "name": block.get("name", "?"),
                                "input": json.dumps(block.get("input", {}), indent=1)})
        if obj.get("error"):
            events.append({"type": "error", "text": plain_error("".join(text_parts) or obj["error"])})
        elif text_parts and not (msg.get("model") == "<synthetic>" and obj.get("isReplay")):
            events.append({"type": "assistant", "msg_id": msg_id, "text": "".join(text_parts),
                           "_local": msg.get("model") == "<synthetic>"})
    elif t == "user":
        content = obj.get("message", {}).get("content")
        # Plain text here is the CLI talking to itself: command output that is
        # also in the result, or the summary after a compaction.
        for block in content if isinstance(content, list) else []:
            if block.get("type") == "tool_result":
                out = block.get("content")
                if isinstance(out, list):
                    out = "".join(b.get("text", "") for b in out if isinstance(b, dict))
                out = str(out or "")[:TOOL_OUTPUT_MAX]
                events.append({"type": "tool_result", "call_id": block.get("tool_use_id", "?"),
                                "output": out, "is_error": bool(block.get("is_error"))})
    elif t == "result":
        usage = obj.get("usage", {}) or {}
        if obj.get("is_error"):
            events.append({"type": "error", "text": plain_error(obj.get("result") or "The turn failed")})
        events.append({"type": "usage",
                        "input_tokens": usage.get("input_tokens", 0),
                        "output_tokens": usage.get("output_tokens", 0),
                        "cost_usd": obj.get("total_cost_usd")})
        if obj.get("is_error"):
            pass
        elif isinstance(obj.get("result"), str):
            events.append({"type": "_result_text", "text": obj["result"]})
    return events, native_id


# ------------------------------------------------------------ slash commands

# Before a claude session's first turn there is no init record yet, so fall
# back to the list the last session of the same harness reported.
CLAUDE_BUILTINS = ["compact", "context", "cost", "init", "review", "security-review"]


def _commands_cache(harness):
    return config.HELM_HOME / f"commands-{harness}.json"


def save_commands(harness, commands):
    try:
        _commands_cache(harness).write_text(json.dumps(commands))
    except OSError:
        pass


def known_commands(meta):
    if meta["harness"] not in LONG_LIVED or meta["harness"] == "agy":
        return []
    if meta.get("commands"):
        return meta["commands"]
    try:
        return json.loads(_commands_cache(meta["harness"]).read_text())
    except (OSError, ValueError):
        pass
    skills = Path.home() / ".claude" / "skills"
    names = sorted(p.name for p in skills.iterdir() if (p / "SKILL.md").exists()) if skills.is_dir() else []
    return CLAUDE_BUILTINS + names


# --------------------------------------------------------------------- agy

AGY_BIN = "/root/.local/bin/agy"
AGY_MODES = {"acceptEdits": "accept-edits", "plan": "plan"}


def agy_cmd(meta):
    # NOTE: -p/--print must NOT be passed at all when --input-format
    # stream-json is set: agy errors with "a prompt given on the command
    # line would be ignored" / "flag needs an argument: -p" either way.
    # Print mode is implied by --input-format stream-json alone.
    cmd = [AGY_BIN, "--input-format", "stream-json", "--output-format", "stream-json"]
    if meta["permission"] == "bypass":
        cmd.append("--dangerously-skip-permissions")
    elif meta["permission"] in AGY_MODES:
        cmd += ["--mode", AGY_MODES[meta["permission"]]]
    if meta.get("model"):
        cmd += ["--model", meta["model"]]
    if meta.get("native_session_id"):
        cmd += ["--conversation", meta["native_session_id"]]
    return cmd, {}


def agy_input_line(text, attachments):
    for a in attachments or []:
        text += f"\n[attached file: {a}]"
    # Confirmed shape (2026-10-18): claude-style "message" object at the
    # top level, NOT nested under a "user" key. {"event":"user","user":...}
    # fails with 'missing the "message" field'.
    return json.dumps({"event": "user",
                        "message": {"role": "user", "content": [{"type": "text", "text": text}]}}) + "\n"


class AgyParser:
    """Turns one agy process's records into events. Keeps the text streamed so
    far and the current turn's token counts."""

    def __init__(self):
        self.conv = ""
        self.text = {}        # msg_id -> text so far
        self.called = set()   # tool steps already announced
        self.new_turn()

    def new_turn(self):
        self.tokens = [0, 0]
        self.replied = False

    def __call__(self, obj):
        ev = obj.get("event")
        if ev == "init":
            self.conv = obj.get("conversation_id") or ""
            return [], self.conv or None
        if ev == "step_update":
            return self.step(obj.get("step_update") or {}), None
        if ev == "result":
            return self.result(obj.get("result") or {}), None
        return [], None

    def step(self, su):
        # Step numbers carry on when a conversation resumes, so with its id
        # they never repeat within a chat.
        sid = f"{self.conv[:8]}-{su.get('step_index', '?')}"
        kind, done = su.get("step_type"), su.get("state") != "ACTIVE"
        usage = su.get("usage") or {}
        self.tokens[0] += usage.get("input_tokens", 0)
        self.tokens[1] += usage.get("output_tokens", 0)
        events = []
        if kind == "agent_response":
            delta = su.get("text_delta") or ""
            full = self.text[sid] = self.text.get(sid, "") + delta
            if done:
                del self.text[sid]
                if full.strip():
                    self.replied = True
                    events.append({"type": "assistant", "msg_id": sid, "text": full.rstrip()})
            elif delta:
                events.append({"type": "assistant_delta", "msg_id": sid, "text": delta})
        elif kind == "tool":
            info = su.get("tool_info") or {}
            if sid not in self.called:
                self.called.add(sid)
                params = info.get("parameters") or {}
                events.append({"type": "tool_call", "call_id": sid,
                               "name": info.get("name") or su.get("tool_name") or "tool",
                               "input": params if isinstance(params, str)
                               else json.dumps(params, indent=2, ensure_ascii=False)})
            if done:
                out = info.get("output") or info.get("error") or su.get("error") or ""
                out = out if isinstance(out, str) else json.dumps(out, ensure_ascii=False)
                failed = su.get("state") != "DONE" or re.match(r"Command exited with code (?!0\b)", out)
                events.append({"type": "tool_result", "call_id": sid, "output": out[:TOOL_OUTPUT_MAX],
                               "is_error": bool(failed)})
        return events

    def result(self, res):
        events = []
        if res.get("status") == "ERROR":
            events.append({"type": "error", "text": (res.get("error") or "Antigravity could not finish")[:2000]})
        elif not self.replied and (res.get("response") or "").strip():
            events.append({"type": "assistant", "msg_id": f"{self.conv[:8]}-result-{res.get('num_turns', 0)}",
                           "text": res["response"].rstrip()})
        # Last, because it ends the turn.
        events.append({"type": "usage", "input_tokens": self.tokens[0],
                       "output_tokens": self.tokens[1], "cost_usd": None})
        self.new_turn()
        return events


# ------------------------------------------------------------------- codex

def codex_cmd(meta, text, attachments):
    env = {}
    if meta.get("profile"):
        env["CODEX_HOME"] = f"/root/.codex-profiles/{meta['profile']}"
    cmd = [CODEX_BIN, "exec"]
    if meta.get("native_session_id"):
        cmd += ["resume", meta["native_session_id"]]
    cmd += ["--json", "--skip-git-repo-check", "--dangerously-bypass-approvals-and-sandbox"]
    if not meta.get("native_session_id"):
        cmd += ["-C", meta["cwd"]]
    if meta.get("model"):
        cmd += ["-m", meta["model"]]
    images = [a for a in (attachments or []) if _is_image(a)]
    for img in images:
        cmd += ["-i", img]
    non_images = [a for a in (attachments or []) if not _is_image(a)]
    for a in non_images:
        text += f"\n[attached file: {a}]"
    # "--" so a message starting with "-" is the prompt, not an unknown flag.
    cmd += ["--", text]
    return cmd, env


def codex_parse(obj):
    events = []
    native_id = None
    t = obj.get("type")
    if t == "thread.started":
        native_id = obj.get("thread_id")
        events.append({"type": "system", "text": "session started"})
    elif t == "turn.started":
        events.append({"type": "status", "state": "running", "detail": None})
    elif t == "item.completed":
        item = obj.get("item", {})
        it = item.get("type")
        if it == "agent_message":
            events.append({"type": "assistant", "msg_id": item.get("id", "?"), "text": item.get("text", "")})
        elif it == "reasoning":
            events.append({"type": "thinking", "msg_id": item.get("id", "?"), "text": item.get("text", "")})
        else:
            # command_execution / tool-like items: codex emits one
            # completed record per tool, so synthesize a call+result pair.
            call_id = item.get("id", "?")
            cmdtext = item.get("command") or item.get("text") or json.dumps(item)[:500]
            events.append({"type": "tool_call", "call_id": call_id, "name": it or "tool", "input": str(cmdtext)})
            out = item.get("aggregated_output") or item.get("output") or ""
            events.append({"type": "tool_result", "call_id": call_id, "output": str(out)[:TOOL_OUTPUT_MAX],
                            "is_error": bool(item.get("exit_code"))})
    elif t == "turn.completed":
        usage = obj.get("usage", {}) or {}
        events.append({"type": "usage", "input_tokens": usage.get("input_tokens", 0),
                        "output_tokens": usage.get("output_tokens", 0), "cost_usd": None})
    elif t == "turn.failed":
        events.append({"type": "error", "text": json.dumps(obj.get("error", obj))[:2000]})
    else:
        events.append({"type": "system", "text": f"[codex:{t}] " + json.dumps(obj)[:500]})
    return events, native_id


LONG_LIVED = {"pc", "claude", "ds", "khermes", "cc", "agy", "glm", "dsv", "sukuna", "venice", "api"}
# Everything long-lived except agy is Claude Code underneath and takes its
# in-band control requests (initialize, set_model, interrupt).
CLAUDE_FAMILY = LONG_LIVED - {"agy"}
