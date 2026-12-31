"""Turn bookkeeping in helm-runner, driven with a fake agent.

    python3 -m unittest server.tests.test_runner_turns   (or run this file)

RUNNER=<path> tests another copy of the runner.
"""
import importlib.machinery
import importlib.util
import json
import os
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

SERVER = Path(__file__).resolve().parents[1]
os.environ["HELM_HOME"] = tempfile.mkdtemp(prefix="helm-test-")
sys.path.insert(0, str(SERVER))
from helmd import adapters, config, sessionio  # noqa: E402

assert str(config.HELM_HOME) == os.environ["HELM_HOME"], "would touch real chats"

path = os.environ.get("RUNNER", str(SERVER / "helm-runner"))
loader = importlib.machinery.SourceFileLoader("helm_runner", path)
runner_mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("helm_runner", loader))
loader.exec_module(runner_mod)
runner_mod.transcript_print = lambda ev: None

# Answers each message at once. A "slow" one says nothing, like a khermes
# launcher waiting for its GPU, and takes a second to die.
AGENT = r'''
import json, signal, sys, time
if sys.argv[1] == "slow":
    signal.signal(signal.SIGTERM, lambda *a: (time.sleep(1), sys.exit(0)))
    print("queued, 5s", flush=True)
    while True: time.sleep(0.1)
if sys.argv[1] == "fail":
    print("queued, 1s", flush=True); time.sleep(1)
    print("not up after 1 min", flush=True); sys.exit(1)
if sys.argv[1] == "deaf":
    print("{}", flush=True); time.sleep(60)
for line in sys.stdin:
    if json.loads(line).get("type") == "user":
        print(json.dumps({"type": "result", "subtype": "success", "result": "ok",
                          "usage": {"input_tokens": 1, "output_tokens": 1}}), flush=True)
'''


class Turns(unittest.TestCase):
    def chat(self, sid, harness, modes):
        d = config.session_dir(sid)
        d.mkdir(parents=True)
        os.mkfifo(config.inbox_path(sid))
        (d / "meta.json").write_text(json.dumps(
            {"id": sid, "harness": harness, "cwd": "/tmp", "state": "idle", "queue": []}))
        modes = list(modes)
        adapters.claude_cmd = lambda meta: (
            [sys.executable, "-c", AGENT, modes.pop(0) if len(modes) > 1 else modes[0]], {})
        r = runner_mod.Runner(sid)
        threading.Thread(target=r.run, daemon=True).start()
        self.addCleanup(self.close, r)
        return r

    def close(self, r):
        r.should_exit.set()
        if r.child:
            r.child.kill()

    def events(self, sid):
        log = config.session_dir(sid) / "events.jsonl"
        return [json.loads(x) for x in log.read_text().splitlines()] if log.exists() else []

    def done(self, r):
        with r.cv:
            return not r.busy and not r.pending

    def until(self, check, timeout=20):
        end = time.time() + timeout
        while time.time() < end:
            if check():
                return True
            time.sleep(0.02)
        return False

    def test_queued_turns_alternate_running_and_idle(self):
        r = self.chat("quick", "claude", ["fast"])
        for i in range(60):
            r.enqueue({"text": f"m{i}"})
        self.assertTrue(self.until(lambda: self.done(r), 240), "queue stalled")
        states = [e["state"] for e in self.events("quick")
                  if e["type"] == "status" and e.get("detail") is None]
        self.assertEqual(states, ["idle"] + ["running", "idle"] * 60)
        self.assertEqual(sessionio.read_meta("quick")["state"], "idle")

    def test_stop_during_launch_keeps_the_next_message(self):
        r = self.chat("gpu", "khermes", ["slow", "fast"])
        launch = r.start_long_lived

        def slow_launch():
            launch()
            r.start_long_lived = launch
            if not r.interrupted:   # hold the launch open while Stop arrives
                self.until(lambda: r.interrupted)
                time.sleep(0.3)

        r.start_long_lived = slow_launch
        r.enqueue({"text": "first"})
        self.assertTrue(self.until(lambda: any(
            e.get("detail") == "Starting the free GPU, 5s" for e in self.events("gpu"))))
        r.enqueue({"text": "second"})
        r.interrupt()
        self.assertTrue(self.until(lambda: self.done(r), 15), "queue stalled")
        self.assertEqual(sum(e["type"] == "usage" for e in self.events("gpu")), 1)

    def test_stop_reaches_a_shell_command(self):
        r = self.chat("shell", "claude", ["fast"])
        r.enqueue({"text": "hello"})
        self.assertTrue(self.until(lambda: r.child and self.done(r)))
        agent = r.child
        r.enqueue({"text": "!sleep 30"})
        self.assertTrue(self.until(lambda: r.child is not agent))
        r.interrupt()
        self.assertTrue(self.until(lambda: self.done(r), 5), "command kept running")
        self.assertIs(r.child, agent)
        self.assertIsNone(agent.poll())

    def test_stop_before_launch_starts_nothing(self):
        r = self.chat("early", "khermes", ["fail", "fast"])
        r.enqueue({"text": "first"})
        self.until(lambda: r.busy)
        r.interrupt()
        self.assertTrue(self.until(lambda: self.done(r), 5))
        self.assertFalse(r.child_alive(), "a stopped message still uses the GPU")
        self.assertNotIn("running", [e.get("state") for e in self.events("early")[-1:]])

    def test_failed_launch_ends_the_turn_waiting_on_it(self):
        r = self.chat("late", "khermes", ["fail", "fast"])
        r.enqueue({"text": "first"})
        self.assertTrue(self.until(lambda: r.sent))
        r.turn_done()   # the first turn ended, its launch goes on
        r.enqueue({"text": "second"})
        self.assertTrue(self.until(lambda: r.turn_id == 2 and self.done(r), 5), "stuck")
        r.enqueue({"text": "third"})
        self.assertTrue(self.until(lambda: any(
            e["type"] == "usage" for e in self.events("late")), 5))

    def test_stop_right_after_sending_a_shell_command(self):
        for parked in (False, True):
            sid = f"sh-{parked}"
            r = self.chat(sid, "claude", ["fast"])
            if parked:
                r.enqueue({"text": "hello"})
                self.assertTrue(self.until(lambda: r.child and self.done(r)))
            r.enqueue({"text": "!sleep 3; echo RAN"})
            self.until(lambda: r.busy)
            r.interrupt()
            self.assertTrue(self.until(lambda: self.done(r), 2.5), "command kept running")
            self.assertFalse(any("RAN" in e.get("output", "") for e in self.events(sid)))

    def test_stop_while_attachments_are_read_cancels_the_message(self):
        r = self.chat("img", "claude", ["fast"])
        r.enqueue({"text": "hello"})
        self.assertTrue(self.until(lambda: r.child and self.done(r)))
        build = adapters.claude_input_line
        self.addCleanup(setattr, adapters, "claude_input_line", build)
        adapters.claude_input_line = lambda *a: (self.until(lambda: r.interrupted, 3), build(*a))[1]
        r.enqueue({"text": "picture"})
        self.until(lambda: r.busy)
        r.interrupt()
        self.assertTrue(self.until(lambda: self.done(r), 5))
        self.assertEqual(sum(e["type"] == "usage" for e in self.events("img")), 1)

    def test_a_malformed_inbox_line_is_ignored(self):
        r = self.chat("inbox", "claude", ["fast"])
        with open(config.inbox_path("inbox"), "w") as f:
            f.write('["x"]\n' + "[" * 200000 + "\n" + "9" * 5000 + "\n"
                    + '{"op": "message", "text": null}\n' + json.dumps({"op": "message", "text": "hi"}) + "\n")
        self.assertTrue(self.until(lambda: any(
            e["type"] == "usage" for e in self.events("inbox")), 5), "inbox died")

    def test_stop_frees_a_turn_the_agent_does_not_read(self):
        r = self.chat("deaf", "claude", ["deaf", "fast"])
        r.enqueue({"text": "x" * 500_000})
        self.assertTrue(self.until(lambda: r.sent))
        t = threading.Thread(target=r.interrupt, daemon=True)
        t.start()
        self.assertTrue(self.until(lambda: self.done(r), 8), "stuck")
        r.enqueue({"text": "next"})
        self.assertTrue(self.until(lambda: any(
            e["type"] == "usage" for e in self.events("deaf")), 5))

    def test_stop_ends_a_background_shell_job(self):
        r = self.chat("bg", "claude", ["fast"])
        r.enqueue({"text": "!sleep 60 & wait"})
        self.assertTrue(self.until(lambda: r.child))
        time.sleep(0.3)
        r.interrupt()
        self.assertTrue(self.until(lambda: self.done(r), 8), "still running")


if __name__ == "__main__":
    unittest.main()
