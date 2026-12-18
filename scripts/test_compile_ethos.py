#!/usr/bin/env python3
"""Unit tests for scripts/compile_ethos.py."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import compile_ethos  # noqa: E402


class TestCompileEthos(unittest.TestCase):
    def test_shorten_wikilink_rules(self) -> None:
        cases = [
            ("1-5-2 切换工作流短期让效率倒退|1-5-2 切换要 all in", "1-5-2"),
            ("32 做接下来最重要的事情", "32"),
            ("2201-3 结论先行", "2201-3"),
            ("1001-99 在做你自己这件事上 没有人能超过你|1001-99 做自己无人能替", "1001-99"),
            ("REF-AI管理学-给小兵具体指令，给合伙人公司愿景-数字生命卡兹克|给合伙人愿景", "REF-AI管理学"),
            ("REF-雪球产品爆仓出圈，但四类杠杆仍是人生秘诀 --虚实之间|四类杠杆", "REF-雪球产品爆仓出圈"),
            ("REF-脚本优先-卡兹克", "REF-脚本优先"),
            ("REF-毁书训练AI-建本文库#^6e5c98|逛书架效应", "REF-毁书训练AI"),
            ("todohub 待办看板", "todohub"),
        ]
        for raw, expected in cases:
            with self.subTest(raw=raw):
                self.assertEqual(compile_ethos.shorten_wikilink_target(raw), expected)

    def test_preserves_inline_code_and_fenced_code_blocks(self) -> None:
        body = (
            "正文引用（[[1-5-2 切换|别名]]）与反引号 `[[卡片名]]` 和 ``[[2201-3 结论先行]]`` 保留。\n"
            "```markdown\n"
            "示例 [[REF-测试-不应被改写]]\n"
            "```\n"
            "结尾引用（[[todohub 待办看板]]）。"
        )
        expected = (
            "正文引用（[[1-5-2]]）与反引号 `[[卡片名]]` 和 ``[[2201-3 结论先行]]`` 保留。\n"
            "```markdown\n"
            "示例 [[REF-测试-不应被改写]]\n"
            "```\n"
            "结尾引用（[[todohub]]）。"
        )
        self.assertEqual(compile_ethos.transform_wikilinks(body), expected)

    def test_extract_vault_body_handles_windows_double_cr_and_missing_headings(self) -> None:
        vault = "---\nid: test\n---\r\r\n# 内容\r\r\n第一行（[[32 做接下来]]）\r\r\n# 感想\r\r\n尾注\r\r\n"
        self.assertEqual(compile_ethos.extract_vault_body(vault), "第一行（[[32 做接下来]]）")

        with self.assertRaises(ValueError):
            compile_ethos.extract_vault_body("# 感想\n")
        with self.assertRaises(ValueError):
            compile_ethos.extract_vault_body("# 内容\n缺少感想标题\n")

    def test_cli_compile_check_and_byte_gate(self) -> None:
        sample_vault = (
            "---\n"
            "id: sample\n"
            "---\n\n"
            "# 内容\n\n"
            "写给合伙人（[[REF-AI管理学-详述|别名]]、[[1-5-2 切换|短]]、[[todohub 待办看板]]），示例 `[[卡片名]]`。\n\n"
            "# 感想\n\n"
            "不进编译产物。\n"
        )
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            src = tmp_dir / "master.md"
            out = tmp_dir / "ETHOS.md"
            src.write_text(sample_vault, encoding="utf-8")

            # Write output
            rc = compile_ethos.main(["--input", str(src), "--output", str(out)])
            self.assertEqual(rc, 0)
            written = out.read_text(encoding="utf-8")
            self.assertIn("[[REF-AI管理学]]", written)
            self.assertIn("[[1-5-2]]", written)
            self.assertIn("[[todohub]]", written)
            self.assertIn("`[[卡片名]]`", written)
            self.assertIn("## 机械约定", written)
            self.assertNotIn("不进编译产物", written)

            # Check passes on LF and CRLF
            self.assertEqual(compile_ethos.main(["--input", str(src), "--output", str(out), "--check"]), 0)
            out.write_bytes(written.replace("\n", "\r\n").encode("utf-8"))
            self.assertEqual(compile_ethos.main(["--input", str(src), "--output", str(out), "--check"]), 0)

            # Check fails on UTF-8 BOM
            out.write_bytes(b"\xef\xbb\xbf" + written.encode("utf-8"))
            self.assertEqual(compile_ethos.main(["--input", str(src), "--output", str(out), "--check"]), 1)

            # Check fails on drift
            out.write_text(written + "\nextra\n", encoding="utf-8")
            self.assertEqual(compile_ethos.main(["--input", str(src), "--output", str(out), "--check"]), 1)

            # Byte gate fails when single-section limit or total limit is exceeded
            self.assertEqual(
                compile_ethos.main(["--input", str(src), "--output", str(out), "--max-antigravity-bytes", "100"]),
                1,
            )
            self.assertEqual(
                compile_ethos.main(["--input", str(src), "--output", str(out), "--max-total-bytes", "100"]),
                1,
            )

    def test_shard_antigravity_sections_allows_growth_beyond_single_24kb_file(self) -> None:
        sec_text = "这是一段用于测试多文件按二级标题自动切分的规则正文内容。\n" * 60  # ~4.7 KB UTF-8 per section
        multi_sec_vault = (
            "# 内容\n\n"
            + "\n".join(f"## 章节 {idx}\n\n{sec_text}" for idx in range(1, 7))
            + "\n# 感想\n\n略。\n"
        )
        compiled = compile_ethos.compile_ethos_markdown(multi_sec_vault)
        # Total compiled exceeds 24,000 bytes (~29 KB), yet shards cleanly under 18,000 / 24,000 bytes each
        self.assertGreater(len(compiled.encode("utf-8")), 26_000)
        shards = compile_ethos.shard_antigravity_sections(compiled, max_shard_bytes=18_000, hard_limit_bytes=24_000)
        self.assertGreaterEqual(len(shards), 2)
        for shard in shards:
            self.assertLess(compile_ethos.measure_antigravity_block_bytes(shard), 18_000)
        # Verify fenced `## ` inside code block is never treated as a split boundary
        fenced_md = "# Title\n\n```markdown\n## Not A Heading\n```\n\n## Real Heading\n\nBody\n"
        secs = compile_ethos.split_markdown_h2_sections(fenced_md)
        self.assertEqual(len(secs), 2)
        self.assertIn("## Not A Heading", secs[0])
        self.assertTrue(secs[1].startswith("## Real Heading"))

        # Verify pathological single section >= 24,000 bytes fails closed
        huge_single_sec = "# Title\n\n## Oversized Section\n\n" + ("超长单节无二级标题切分点。" * 900)
        with self.assertRaises(ValueError):
            compile_ethos.shard_antigravity_sections(huge_single_sec, max_shard_bytes=18_000, hard_limit_bytes=24_000)


if __name__ == "__main__":
    unittest.main()
