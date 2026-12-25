import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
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


BOARD = {name: getattr(ss, name) for name in ("board_cards", "card_from_rounds")}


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

    def board(self, refs=None, thread=None, rounds=(), drop=(), get_error=""):
        """换上真的读卡函数，只在进程边界假扮 taskctl：不带 --full 就只回精简字段。"""
        task = {"identifier": "DEMO-2", "threadId": thread, "conversationRefs": refs or []}
        detail = {"identifier": "DEMO-3", "rounds": [{"sessionId": sid} for sid in rounds]}

        def run(argv, **_):
            full, listing = "--full" in argv, argv[1:3] == ["issue", "list"]
            if get_error and not listing:
                return subprocess.CompletedProcess(argv, 4, b"", get_error.encode("utf-8"))
            row = {k: v for k, v in (task if listing else detail).items()
                   if k not in drop and (full or k == "identifier")}
            body = {"tasks": [row]} if listing else {"task": row}
            return subprocess.CompletedProcess(argv, 0, json.dumps(body).encode("utf-8"), b"")
        which = shutil.which
        for patch in (mock.patch.multiple(ss, **BOARD), mock.patch.object(ss.subprocess, "run", run),
                      mock.patch.object(ss.shutil, "which", lambda n: "taskctl" if n == "taskctl" else which(n))):
            patch.start()
            self.addCleanup(patch.stop)

    def titled(self):
        self.put(f".claude/projects/p/{IDS['direct']}.jsonl", [claude("DEMO-3: 白鹭计划", IDS["direct"])])

    def test_cards_from_board(self):
        self.titled()
        self.board([{"threadId": IDS["claude"], "worker": True}, {"threadId": IDS["cursor"], "worker": False}],
                   thread=IDS["codex"], rounds=[None, IDS["direct"]])
        for who, expected in (("claude", "看板卡：DEMO-2"), ("codex", "看板卡：DEMO-2"), ("cursor", "相关的卡：DEMO-2")):
            self.assertIn(expected, self.run_cli("find", "蓝鲸计划", "--who", who)[1], who)
        self.assertIn("看板卡：DEMO-3", self.run_cli("find", "白鹭计划")[1])

    def test_missing_board_field_is_an_error(self):
        self.titled()
        for key in ("conversationRefs", "threadId", "identifier", "rounds"):
            err = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
            with self.subTest(key), contextlib.redirect_stderr(err):
                self.board(drop=(key,))
                code, out = self.run_cli("find", "白鹭计划")
                self.assertEqual((code, out), (2, ""))
                err.flush()
                self.assertIn(f"缺 {key}", err.buffer.getvalue().decode("utf-8"))

    def test_unknown_card_is_not_board_failure(self):
        self.titled()
        self.board(get_error='{"error":{"code":"TASK_NOT_FOUND"}}')
        self.assertNotIn("看板没连上", self.run_cli("find", "白鹭计划")[1])
        self.board(get_error="connect refused")
        code, out = self.run_cli("find", "白鹭计划")
        self.assertEqual(code, 0)
        self.assertIn("看板没连上，结果里的卡号不全：connect refused", out)

    def test_read(self):
        code, out = self.run_cli("read", IDS["codex"][:8], "alpha")
        self.assertEqual(code, 0)
        self.assertIn("它说", out)
        self.assertIn("蓝鲸计划怎么做", out)
        self.assertEqual(self.run_cli("read", "ffffffff")[0], 1)


if __name__ == "__main__":
    unittest.main()
