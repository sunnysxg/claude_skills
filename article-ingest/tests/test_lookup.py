"""Exercise the CLI against a temporary URL index and an isolated gate."""
from contextlib import redirect_stdout
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, call, patch

spec = importlib.util.spec_from_file_location("lookup_ingest", Path(__file__).parents[1] / "scripts/article_ingest.py")
a = importlib.util.module_from_spec(spec)
spec.loader.exec_module(a)

URL = "https://mp.weixin.qq.com/s/abcdefgh"
CANONICAL = "https://mp.weixin.qq.com/s?sn=abcdef"
RAW = [f"_raw/{i:03}.md" for i in range(1, 260)]
CLIP = "Clippings/keep.md"
FAILURE = {"ok": False, "status": "obsidian_timeout", "detail": "timeout reading vault"}


def listing(paths):
    return {"ok": True, "total": len(paths)}, paths


class LookupTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.work = self.root / "draft"
        self.cache = self.root / "vault_url_index.json"
        notes = {p: [] for p in RAW if p != RAW[200]}
        notes.update({CLIP: ["url:example.org/keep"], "_raw/deleted.md": ["url:example.org/deleted"]})
        self.before = json.dumps({"version": 2, "notes": notes}).encode()
        self.cache.write_bytes(self.before)
        self.gate = Mock(spec=["list_notes", "read", "create"])
        self.gate.create.return_value = {"ok": True, "status": "created"}
        self.gate.read.return_value = ({"ok": True}, f"---\nsource: {URL}\n---")
        self.article = {"kind": "article", "via": "ssh:test", "body": "Text", "chars": 4,
                        "meta": {"title": "Title", "account": "Author", "byline": "",
                                 "published": 1792071968, "link": CANONICAL}}
        self.fetch = Mock(return_value=self.article)

    def cli(self, command="lookup", *extra):
        argv = ["article_ingest.py", command, URL, "--gate", "local", *extra]
        if command != "lookup":
            argv.extend(["--work", str(self.work), "--fetch", "ssh:test"])
        output = io.StringIO()
        with patch.object(a.sys, "argv", argv), patch.object(a, "CACHE", self.root), \
                patch.object(a, "_gate_module", return_value=self.gate), patch.object(a, "attempt", self.fetch), \
                patch.object(a.subprocess, "run", side_effect=AssertionError("no external process")), redirect_stdout(output):
            code = a.main()
        return code, json.loads(output.getvalue())

    def test_incomplete_listing_in_either_folder_keeps_cache(self):
        for folder in ("_raw", "Clippings"):
            with self.subTest(folder=folder):
                partial = ({"ok": True, "total": 259}, [f"{folder}/{i:03}.md" for i in range(1, 201)])
                self.gate.list_notes.side_effect = [partial, listing([CLIP])] if folder == "_raw" else [listing(RAW), partial]
                code, out = self.cli()
                self.assertEqual(self.cache.read_bytes(), self.before)
                self.assertEqual(code, 2)
                self.assertFalse(out["ok"])
                self.assertEqual(out["status"], "gate_error")
                self.assertIn(folder, out["detail"])
                self.assertIn("200/259", out["detail"])
                self.gate.read.assert_not_called()

    def test_invalid_totals_duplicate_and_misplaced_names_cannot_confirm_deletions(self):
        for res, paths in [({"ok": True}, []), ({"ok": True, "total": False}, []),
                           ({"ok": True, "total": 0}, RAW[:1]), ({"ok": True, "total": 0}, None),
                           ({"ok": True, "total": 0, "truncated": True}, []),
                           listing([RAW[0], RAW[0]]), listing([CLIP]), listing([None]), listing(["_raw/"])]:
            with self.subTest(res=res, paths=paths):
                self.gate.list_notes.side_effect = [(res, paths), listing([])]
                code, out = self.cli()
                self.assertEqual(code, 2)
                self.assertFalse(out["ok"])
                self.assertEqual(out["status"], "gate_error")
                self.assertEqual(self.cache.read_bytes(), self.before)
                self.gate.read.assert_not_called()

    def test_second_folder_or_late_read_failure_preserves_original_index_and_reason(self):
        self.gate.list_notes.side_effect = [listing(RAW), (FAILURE, [])]
        self.assertEqual(self.cli(), (2, FAILURE))
        self.gate.read.assert_not_called()
        self.assertEqual(self.cache.read_bytes(), self.before)
        self.gate.list_notes.side_effect = [listing(RAW), listing(["Clippings/new.md"])]
        self.gate.read.side_effect = [self.gate.read.return_value, (FAILURE, None)]
        self.assertEqual(self.cli(), (2, FAILURE))
        self.assertEqual(self.gate.read.call_args_list, [call(RAW[200]), call("Clippings/new.md")])
        self.assertEqual(self.cache.read_bytes(), self.before)

    def test_read_and_cache_io_errors_keep_last_good_index(self):
        self.gate.list_notes.side_effect = [listing(RAW), listing([CLIP])] * 3
        self.gate.read.side_effect = [({"ok": True}, None), ValueError("bad encoding"), self.gate.read.return_value]
        for reason in ("invalid read response", "bad encoding", "replace failed"):
            with self.subTest(reason=reason), patch.object(Path, "replace", side_effect=OSError("replace failed")):
                code, out = self.cli("ingest")
                self.assertEqual(code, 2)
                self.assertIn(reason, out["detail"])
                self.assertEqual(self.cache.read_bytes(), self.before)
                self.assertEqual(list(self.root.iterdir()), [self.cache])
                self.fetch.assert_not_called()
                self.gate.create.assert_not_called()

    def test_complete_refresh_reads_only_201_once_and_prunes_only_deleted_note(self):
        self.gate.list_notes.side_effect = [listing(RAW), listing([CLIP])] * 2
        for _ in range(2):
            self.assertEqual(self.cli(), (0, {"ok": True, "status": "exists", "vault_paths": [RAW[200]]}))
        self.gate.read.assert_called_once_with(RAW[200])
        notes = json.loads(self.cache.read_bytes())["notes"]
        self.assertEqual(set(notes), set(RAW) | {CLIP})
        self.assertEqual(notes[CLIP], ["url:example.org/keep"])

    def test_confirmed_empty_folders_can_clear_index_and_report_not_found(self):
        self.gate.list_notes.side_effect = [listing([]), listing([])]
        self.assertEqual(self.cli(), (0, {"ok": True, "status": "not_found", "vault_paths": []}))
        self.assertEqual(json.loads(self.cache.read_bytes())["notes"], {})
        self.gate.read.assert_not_called()

    def test_legacy_proxy_truncation_is_an_error_even_with_a_hit(self):
        with patch.object(a, "gate_call", return_value={"ok": True, "hits": [RAW[0]], "truncated": ["_raw: 200/259"]}):
            code, out = self.cli()
        self.assertEqual(code, 2)
        self.assertFalse(out["ok"])
        self.assertIn("200/259", out["detail"])

    def test_lookup_failure_before_or_after_fetch_never_drafts_or_creates(self):
        for command in ("ingest", "fetch"):
            for after in (False, True):
                with self.subTest(command=command, after=after):
                    self.fetch.reset_mock()
                    first = [listing([]), listing([])] if after else []
                    self.gate.list_notes.side_effect = [*first, (FAILURE, [])]
                    self.assertEqual(self.cli(command), (2, FAILURE))
                    self.assertEqual(self.fetch.call_count, int(after))
                    self.gate.create.assert_not_called()
                    self.assertFalse(self.work.exists())

    def test_explicit_fetch_without_lookup_only_drafts(self):
        code, out = self.cli("fetch", "--no-lookup")
        self.assertEqual((code, out["status"]), (0, "drafted"))
        self.assertTrue((self.work / "raw.md").is_file())
        self.gate.list_notes.assert_not_called()
        self.gate.create.assert_not_called()

    def test_verify_retry_then_canonical_duplicate_stops_before_create(self):
        self.gate.list_notes.side_effect = [listing(["_raw/original.md"]), listing([])] * 2
        self.gate.read.return_value = ({"ok": True}, f"source: {CANONICAL}")
        self.fetch.side_effect = [{"kind": "verify"}, self.article]
        code, out = self.cli("ingest", "--verify-wait", "0")
        self.assertEqual((code, out["status"], out["vault_paths"]), (0, "exists", ["_raw/original.md"]))
        self.assertEqual(self.fetch.call_count, 2)
        self.gate.create.assert_not_called()
        self.assertFalse(self.work.exists())
