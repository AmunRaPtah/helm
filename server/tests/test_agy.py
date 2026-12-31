"""Antigravity (agy): parsing its records, its models and allowance, and a chat
that survives Stop and a failed turn. Records are from real turns (agy 1.6.6).

    python3 -m unittest server.tests.test_agy   (or run this file)
"""
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_runner_turns as base  # noqa: E402 (as a module, or its tests run again here)
from test_runner_turns import adapters, config, runner_mod  # noqa: E402
from helmd import catalog  # noqa: E402

CONV = "cae065d8-36d0-42ab-bdd9-b18ce94a7740"


def step(i, state, kind, **more):
    return {"event": "step_update", "step_update": {
        "conversation_id": CONV, "step_index": i, "state": state, "step_type": kind, **more}}


def parse(*records):
    p, out = adapters.AgyParser(), []
    for r in [{"event": "init", "conversation_id": CONV, "init": {}}, *records]:
        out += p(r)[0]
    return out


class Parsing(unittest.TestCase):
    def test_tool_and_streamed_reply(self):
        info = {"name": "run_command", "parameters": {"CommandLine": "ls /nope"}}
        ev = parse(
            step(0, "DONE", "user_input"),
            step(1, "DONE", "agent_response", usage={"input_tokens": 10, "output_tokens": 3}),
            step(2, "ACTIVE", "tool", tool_info=info),
            step(2, "DONE", "tool", tool_info={**info, "output": "Command exited with code 2.\n\nno"}),
            step(3, "ACTIVE", "agent_response", text_delta="It "),
            step(3, "DONE", "agent_response", text_delta="failed\n", usage={"input_tokens": 5, "output_tokens": 2}),
            {"event": "result", "result": {"status": "SUCCESS", "response": "It failed\n",
                                           "usage": {"input_tokens": 900, "output_tokens": 90}}})
        self.assertEqual([e["type"] for e in ev],
                         ["tool_call", "tool_result", "assistant_delta", "assistant", "usage"])
        self.assertEqual(ev[0]["call_id"], ev[1]["call_id"])
        self.assertTrue(ev[1]["is_error"])
        self.assertEqual((ev[2]["msg_id"], ev[3]["text"]), (ev[3]["msg_id"], "It failed"))
        # This turn's tokens, not the conversation's running total.
        self.assertEqual((ev[4]["input_tokens"], ev[4]["output_tokens"]), (15, 5))

    def test_reply_only_in_result(self):
        ev = parse({"event": "result", "result": {"status": "SUCCESS", "response": "hi"}})
        self.assertEqual([e["type"] for e in ev], ["assistant", "usage"])


class Catalog(unittest.TestCase):
    def run_with(self, stdout, fn):
        with mock.patch.object(catalog.subprocess, "run", return_value=mock.Mock(stdout=stdout)):
            fn()

    def test_models(self):
        catalog._path("agy").unlink(missing_ok=True)
        self.run_with("Fetching available models...\ngemini-a-low\tGemini A (Low)\ngemini-a-high\tGemini A (High)\n",
                      catalog._probe_agy)
        with mock.patch.object(catalog, "_read", side_effect=lambda p, r=catalog._read: (
                {"model": "Gemini A (High)"} if p == catalog.AGY_SETTINGS else r(p))):
            self.assertEqual(catalog.default_model("agy"), "gemini-a-high")
        self.assertEqual(catalog.resolve("agy", "gemini-a-low"), "gemini-a-low")
        self.assertIsNone(catalog.resolve("agy", "opus"))
        self.assertEqual(catalog.label("gemini-a-low"), "Gemini A (Low)")
        self.run_with("not signed in\n", catalog._probe_agy)
        self.assertEqual(len(catalog.model_info("agy")), 2)

    def test_usage(self):
        self.run_with("Gemini Models\tWeekly Limit Remaining\t70%\t2027-01-04T16:37:06Z\n"
                      "Gemini Models\tFive Hour Limit Remaining\t57%\t2026-12-31T13:01:44Z\n"
                      "Claude and GPT models\tWeekly Limit Remaining\t99%\t2027-01-07T12:21:21Z\n",
                      catalog._agy_usage)
        u = json.loads(catalog._usage_path("agy").read_text())
        self.assertEqual([(w["id"], w["used"]) for w in u["windows"]], [("week", 0.3), ("session", 0.43)])
        self.assertEqual(u["note"], "Claude and GPT models: 99% weekly left")


AGENT = r'''
import json, sys, time
def out(event, **kw): print(json.dumps({"event": event, **kw}), flush=True)
out("init", conversation_id="conv-1", init={})
try:
    for line in sys.stdin:
        text = json.loads(line)["message"]["content"][0]["text"]
        if text == "slow": time.sleep(60)
        if text == "bad":
            out("result", result={"status": "ERROR", "error": "quota"}); time.sleep(0.3); sys.exit(1)
        out("result", result={"status": "SUCCESS", "response": "re: " + text})
except KeyboardInterrupt:
    print("error: interrupted", flush=True)
    out("result", result={"status": "ERROR", "error": "interrupted"}); sys.exit(1)
'''


class Chat(unittest.TestCase):
    close, events, done, until = base.Turns.close, base.Turns.events, base.Turns.done, base.Turns.until

    def chat(self, sid):
        d = config.session_dir(sid)
        d.mkdir(parents=True)
        os.mkfifo(config.inbox_path(sid))
        (d / "meta.json").write_text(json.dumps(
            {"id": sid, "harness": "agy", "cwd": "/tmp", "state": "idle", "queue": [], "permission": "bypass"}))
        p = mock.patch.object(adapters, "agy_cmd", lambda meta: ([sys.executable, "-c", AGENT], {}))
        p.start()
        self.addCleanup(p.stop)
        r = runner_mod.Runner(sid)
        runner_mod.threading.Thread(target=r.run, daemon=True).start()
        self.addCleanup(self.close, r)
        return r

    def check(self, sid, r, errors):
        self.assertTrue(self.until(lambda: self.done(r)), "queue stalled")
        self.assertFalse(r.should_exit.is_set(), "the chat ended")
        ev = self.events(sid)
        self.assertEqual([e["text"] for e in ev if e["type"] == "assistant"], ["re: one", "re: two"])
        self.assertEqual([e["text"] for e in ev if e["type"] == "error"], errors)
        states = [e["state"] for e in ev if e["type"] == "status"]
        self.assertEqual(states, ["idle"] + ["running", "idle"] * 3)
        self.assertEqual(r.meta["native_session_id"], "conv-1")

    def test_stop_keeps_the_chat(self):
        r = self.chat("agy-stop")
        r.enqueue({"text": "one"})
        r.enqueue({"text": "slow"})
        self.assertTrue(self.until(lambda: r.busy and r.sent and r.turn_id == 2))
        runner_mod.time.sleep(0.3)
        r.enqueue({"text": "two"})
        r.interrupt()
        self.check("agy-stop", r, [])
        self.assertEqual([e["text"] for e in self.events("agy-stop") if e["type"] == "system"], ["Stopped"])

    def test_failed_turn_keeps_the_chat(self):
        r = self.chat("agy-bad")
        for t in ("one", "bad", "two"):
            r.enqueue({"text": t})
        self.check("agy-bad", r, ["quota"])


if __name__ == "__main__":
    unittest.main()
