import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/session_search.py"
spec = importlib.util.spec_from_file_location("session_search", SCRIPT)
ss = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ss)

IDS = {name: f"{n}0000000-0000-4000-8000-000000000000" for n, name in
       enumerate(("claude", "codex", "antigravity", "cursor", "aster", "sub", "helper", "direct"), 1)}


def claude(text, sid, role="user", **extra):
    return {"type": role, "sessionId": sid, "cwd": "C:\\work", "timestamp": "2026-12-20T01:00:00Z",
            "message": {"role": role, "content": text}, **extra}


def codex(text, role="user"):
    return {"type": "response_item", "timestamp": "2026-12-20T02:00:00Z",
            "payload": {"type": "message", "role": role, "content": [{"type": "input_text", "text": text}]}}


@unittest.skipUnless(shutil.which("rg"), "需要 rg")
class SearchTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        for patch in (mock.patch.object(ss, "HOME", self.home),
                      mock.patch.object(ss, "board_cards", lambda: {IDS["claude"]: {"DEMO-1": True}}),
                      mock.patch.object(ss, "card_from_rounds", lambda s: {}),
                      mock.patch.dict(os.environ, dict.fromkeys(ss.SELF_VARS, ""))):
            patch.start()
            self.addCleanup(patch.stop)
        self.put(f".claude/projects/p/{IDS['claude']}.jsonl", [
            claude("聊聊「蓝鲸计划」 \"带引号\"", IDS["claude"]),
            claude([{"type": "tool_result", "content": "只在工具输出里的词"}], IDS["claude"])])
        self.put(f".claude/projects/p/{IDS['claude']}/subagents/agent-{IDS['sub']}.jsonl",
                 [claude("蓝鲸计划 子代理", IDS["sub"])])
        self.put(f".claude/projects/p/{IDS['helper']}.jsonl",
                 [claude("你是看板的只读讲解员。蓝鲸计划", IDS["helper"], timestamp="2026-12-23T01:00:00Z")])
        self.put(f".codex/sessions/2026/12/20/rollout-2026-12-20T02-00-00-{IDS['codex']}.jsonl", [
            {"type": "session_meta", "payload": {"id": IDS["codex"], "cwd": "D:\\x", "source": "exec"}},
            codex("# AGENTS.md instructions 注入规则词"), codex("蓝鲸计划怎么做"), codex("先查 Alpha", "assistant")])
        brain = f".gemini/antigravity-cli/brain/{IDS['antigravity']}/.system_generated/logs/"
        ask = {"source": "USER_EXPLICIT", "type": "USER_INPUT", "created_at": "2026-12-20T03:00:00Z",
               "content": "<USER_REQUEST>\n蓝鲸计划的反面\n</USER_REQUEST>\n<ADDITIONAL_METADATA>元数据词"}
        self.put(brain + "transcript.jsonl", [ask])
        self.put(brain + "transcript_full.jsonl", [ask, {"source": "MODEL", "type": "PLANNER_RESPONSE",
                 "created_at": "2026-12-20T03:01:00Z", "content": "截断版没有的词"}])
        self.put(f".cursor/projects/p/agent-transcripts/{IDS['cursor']}/{IDS['cursor']}.jsonl", [
            {"role": "user", "message": {"content": [{"type": "text", "text":
             "<timestamp>Thursday, Dec 24, 2026, 4:48 AM (UTC-5)</timestamp>\n<user_query>\n蓝鲸计划收尾\n</user_query>"}]}}])

    def put(self, name, rows):
        path = self.home / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("".join(json.dumps(r, ensure_ascii=False, separators=(",", ":")) + "\n" for r in rows),
                        encoding="utf-8")

    def run_cli(self, *argv):
        out = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
        with mock.patch.object(sys, "argv", ["x", *argv]), contextlib.redirect_stdout(out):
            code = ss.main()
        out.flush()
        return code, out.buffer.getvalue().decode("utf-8")

    def aster(self, result):
        self.put(".taskboard/data/remote-claude.json", [{"sshAlias": "m", "expectedHostname": "Box"}])
        self.put(f".claude/projects/taskboard-remote-Box/{IDS['aster']}.jsonl", [claude("蓝鲸计划 镜像", IDS["aster"])])
        patch = mock.patch.object(ss, "remote_fetch", **result)
        patch.start()
        self.addCleanup(patch.stop)

    def test_four_clients_with_resume(self):
        code, out = self.run_cli("find", "蓝鲸计划")
        self.assertEqual(code, 0)
        for expected in (f"claude --resume {IDS['claude']}", f"codex resume {IDS['codex']}",
                         f"agy --conversation {IDS['antigravity']}", f"会话号：{IDS['cursor']}", "看板卡：DEMO-1"):
            self.assertIn(expected, out)
        self.assertNotIn(IDS["sub"], out)
        self.assertLess(out.index(IDS["claude"]), out.index(IDS["helper"]))

    def test_only_spoken_text_counts(self):
        for term in ("只在工具输出里的词", "注入规则词", "元数据词"):
            self.assertEqual(self.run_cli("find", term)[0], 1, term)
        for term in ("截断版没有的词", '"带引号"', "alpha"):
            self.assertEqual(self.run_cli("find", term)[0], 0, term)

    def test_terms_filters_and_own_session(self):
        out = self.run_cli("find", "蓝鲸计划", "怎么做")[1]
        self.assertIn(IDS["codex"], out)
        self.assertNotIn(IDS["antigravity"], out)
        self.assertIn("没有一场同时出现", self.run_cli("find", "蓝鲸计划", "不存在的词")[1])
        self.assertNotIn(IDS["codex"], self.run_cli("find", "蓝鲸计划", "--who", "cursor")[1])
        self.assertNotIn(IDS["codex"], self.run_cli("find", "蓝鲸计划", "--since", "2026-12-22")[1])
        with mock.patch.dict(os.environ, {"CODEX_THREAD_ID": IDS["codex"]}):
            self.assertNotIn(IDS["codex"], self.run_cli("find", "蓝鲸计划")[1])

    def test_remote_machine(self):
        def fetch(config, folder, terms=(), want=""):
            path = Path(folder) / f"{IDS['direct']}.jsonl"
            path.write_text(json.dumps(claude("蓝鲸计划 直接聊", IDS["direct"]), ensure_ascii=False), encoding="utf-8")
            return [ss.Session("claude", IDS["direct"], path, "Box", "C:/box/x.jsonl")], {IDS["direct"]}
        self.aster({"side_effect": fetch})
        out = self.run_cli("find", "蓝鲸计划")[1]
        self.assertIn(f"先 ssh 到 Box，在 C:\\work 里运行 `claude --resume {IDS['direct']}`", out)
        self.assertIn("原件已不在 Box", out)

    def test_remote_down_is_reported(self):
        self.aster({"side_effect": RuntimeError("timeout")})
        out = self.run_cli("find", "镜像")[1]
        self.assertIn("没连上 Box", out)
        self.assertIn(IDS["aster"], out)

    def test_read(self):
        code, out = self.run_cli("read", IDS["codex"][:8], "alpha")
        self.assertEqual(code, 0)
        self.assertIn("它说", out)
        self.assertIn("蓝鲸计划怎么做", out)
        self.assertEqual(self.run_cli("read", "ffffffff")[0], 1)


if __name__ == "__main__":
    unittest.main()
