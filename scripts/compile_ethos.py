#!/usr/bin/env python3
"""Deterministic compiler from Obsidian vault master 2201-4 Ethos.md to global/ETHOS.md."""

from __future__ import annotations

import argparse
import difflib
import os
import re
import subprocess
import sys
from pathlib import Path

DEFAULT_VAULT_PATH = "1-Zettelkasten/2201-4 Ethos.md"
DEFAULT_OUTPUT_REL = Path("global") / "ETHOS.md"
ANTIGRAVITY_BYTE_LIMIT = 24_000
ANTIGRAVITY_DEFAULT_MAX_SHARD_BYTES = 18_000
DEFAULT_TOTAL_BYTE_LIMIT = 48_000
ANTIGRAVITY_RULE_NAME = "global-ethos"
ANTIGRAVITY_BEGIN_MARKER = f"<!-- BEGIN claude_skills:{ANTIGRAVITY_RULE_NAME} -->"
ANTIGRAVITY_END_MARKER = f"<!-- END claude_skills:{ANTIGRAVITY_RULE_NAME} -->"

COMPILED_HEADER = "# Ethos（全局合伙人宪章）"

MECHANICAL_CONVENTIONS = """## 机械约定

- **项目规则**：项目级规则统一写进项目根目录的 `AGENTS.md`；不原生加载 `AGENTS.md` 的客户端只留单行转发指针，不另写规则正文（跨客户端加载与指针模板查 `neat-freak/references/agent-paths.md`）。
- **数学公式**：纯终端用可读 Unicode 符号与纯文本结构（`α`、`∑`、`≤`、`x_i`），不输出未渲染的 LaTeX 分隔符；IDE 聊天窗口用 `\\(...\\)` 与 `\\[...\\]`；Markdown 文件与 Jupyter 用 `$...$` 与 `$$...$$`。
- **长任务进度**：分钟级以上的批处理循环必须带进度反馈（`tqdm` 或逐项带序号/用时的日志），结束时打各阶段用时汇总，以便区分“慢”和“卡死”。
- **图表**：图内所有文字（标题、标签、图例）一律用英文（`matplotlib` / `seaborn` 默认无中文字体）；x 轴为时间时先确认 `dtype` 并转为 `datetime` 再画，勿把整数或字符串原样当横坐标（如 `pd.to_datetime(df["di"].astype(str).str.zfill(12), format="%Y%m%d%H%M")`）。
- **安全底线**：禁止提交密钥、token、SSH 私钥或本机私有运行配置；禁止绕过 hooks 与门禁；禁止强推保护分支（`main`）。项目内有更具体的 `AGENTS.md` 时以项目规则为准，发现与本文件冲突时提醒修正。"""

_WIKILINK_RE = re.compile(r"\[\[([^\[\]\n]+)\]\]")
_LUHMANN_ID_RE = re.compile(r"^(\d+(?:-\d+)*)(?:\s|$)")
_REF_SPLIT_RE = re.compile(r"[-\s，,：:—]+")
_FENCE_RE = re.compile(r"^\s*(`{3,}|~{3,})")


def normalize_newlines(text: str) -> str:
    """Normalize CRLF/CR/double-CR (from Windows vault_ops stdout) into LF."""
    if text.startswith("\ufeff"):
        text = text[1:]
    text = text.replace("\r\r\n", "\n")
    text = text.replace("\r\n", "\n")
    text = text.replace("\r", "\n")
    return text


def extract_vault_body(vault_markdown: str) -> str:
    """Extract body between top-level `# 内容` and `# 感想` headings."""
    normalized = normalize_newlines(vault_markdown)
    lines = normalized.split("\n")

    start_idx = None
    end_idx = None
    in_fence = False
    fence_char = ""
    fence_len = 0

    for idx, line in enumerate(lines):
        fence_match = _FENCE_RE.match(line)
        if fence_match:
            marker = fence_match.group(1)
            if not in_fence:
                in_fence = True
                fence_char = marker[0]
                fence_len = len(marker)
            elif marker[0] == fence_char and len(marker) >= fence_len:
                in_fence = False
            continue
        if in_fence:
            continue
        stripped = line.strip()
        if start_idx is None and stripped == "# 内容":
            start_idx = idx + 1
        elif start_idx is not None and stripped == "# 感想":
            end_idx = idx
            break

    if start_idx is None:
        raise ValueError("Vault master is missing top-level `# 内容` heading")
    if end_idx is None:
        raise ValueError("Vault master is missing top-level `# 感想` heading after `# 内容`")

    body = "\n".join(lines[start_idx:end_idx]).strip("\n")
    if not body.strip():
        raise ValueError("Extracted body between `# 内容` and `# 感想` is empty")
    return body


def shorten_wikilink_target(inner: str) -> str:
    """Shorten an Obsidian wikilink inner text (`target|alias`) to compact `[[short]]` form."""
    target = inner.split("|", 1)[0]
    target = target.split("#", 1)[0]
    target = target.strip()
    if not target:
        raise ValueError(f"Empty wikilink target in [[{inner}]]")

    luhmann_match = _LUHMANN_ID_RE.match(target)
    if luhmann_match:
        return luhmann_match.group(1)

    if target.startswith("REF-"):
        rest = target[4:].strip()
        parts = [p for p in _REF_SPLIT_RE.split(rest) if p]
        if not parts:
            raise ValueError(f"Unable to extract REF topic segment from [[{inner}]]")
        return f"REF-{parts[0]}"

    return target.split()[0]


def _transform_line_outside_inline_code(line: str) -> str:
    """Transform `[[...]]` in a single Markdown line while preserving inline code spans."""
    out: list[str] = []
    i = 0
    n = len(line)
    plain_start = 0

    def flush_plain(end: int) -> None:
        if end > plain_start:
            segment = line[plain_start:end]
            out.append(
                _WIKILINK_RE.sub(
                    lambda m: f"[[{shorten_wikilink_target(m.group(1))}]]",
                    segment,
                )
            )

    while i < n:
        if line[i] == "`":
            tick_end = i
            while tick_end < n and line[tick_end] == "`":
                tick_end += 1
            tick_len = tick_end - i
            # Search for matching closing backtick run of exact length.
            search = tick_end
            close_pos = -1
            while search < n:
                pos = line.find("`", search)
                if pos == -1:
                    break
                run_end = pos
                while run_end < n and line[run_end] == "`":
                    run_end += 1
                if run_end - pos == tick_len:
                    close_pos = run_end
                    break
                search = run_end
            if close_pos != -1:
                flush_plain(i)
                out.append(line[i:close_pos])
                i = close_pos
                plain_start = i
                continue
            i = tick_end
        else:
            i += 1

    flush_plain(n)
    return "".join(out)


def transform_wikilinks(body: str) -> str:
    """Shorten wikilinks outside fenced code blocks and inline code spans."""
    lines = body.split("\n")
    result: list[str] = []
    in_fence = False
    fence_char = ""
    fence_len = 0

    for line in lines:
        fence_match = _FENCE_RE.match(line)
        if fence_match:
            marker = fence_match.group(1)
            if not in_fence:
                in_fence = True
                fence_char = marker[0]
                fence_len = len(marker)
            elif marker[0] == fence_char and len(marker) >= fence_len:
                in_fence = False
            result.append(line)
            continue

        if in_fence:
            result.append(line)
        else:
            result.append(_transform_line_outside_inline_code(line))

    return "\n".join(result)


def compile_ethos_markdown(vault_markdown: str) -> str:
    """Compile Obsidian vault master note into global/ETHOS.md (LF-normalized)."""
    body = extract_vault_body(vault_markdown)
    transformed = transform_wikilinks(body)
    return f"{COMPILED_HEADER}\n\n{transformed}\n\n{MECHANICAL_CONVENTIONS}\n"


def measure_antigravity_block_bytes(body_lf: str, rule_name: str = ANTIGRAVITY_RULE_NAME) -> int:
    """Measure UTF-8 bytes after CRLF expansion inside a managed Antigravity rule block."""
    trimmed_lf = normalize_newlines(body_lf).rstrip("\n")
    crlf_body = trimmed_lf.replace("\n", "\r\n")
    expanded = (
        f"<!-- BEGIN claude_skills:{rule_name} -->\r\n"
        f"{crlf_body}\r\n"
        f"<!-- END claude_skills:{rule_name} -->\r\n"
    )
    return len(expanded.encode("utf-8"))


def measure_antigravity_expanded_bytes(compiled_lf: str) -> int:
    """Measure single-block CRLF UTF-8 bytes for backward-compatible callers."""
    return measure_antigravity_block_bytes(compiled_lf, ANTIGRAVITY_RULE_NAME)


def split_markdown_h2_sections(markdown_lf: str) -> list[str]:
    """Split normalized Markdown into top-level `## ` sections outside fenced code blocks."""
    normalized = normalize_newlines(markdown_lf).rstrip("\n")
    if not normalized:
        raise ValueError("Markdown body is empty")

    lines = normalized.split("\n")
    sections: list[str] = []
    current: list[str] = []
    in_fence = False
    fence_char = ""
    fence_len = 0

    for line in lines:
        fence_match = _FENCE_RE.match(line)
        if fence_match:
            marker = fence_match.group(1)
            if not in_fence:
                in_fence = True
                fence_char = marker[0]
                fence_len = len(marker)
            elif marker[0] == fence_char and len(marker) >= fence_len:
                in_fence = False
            current.append(line)
            continue

        if not in_fence and line.startswith("## ") and current:
            sections.append("\n".join(current))
            current = [line]
        else:
            current.append(line)

    if current:
        sections.append("\n".join(current))
    return sections


def shard_antigravity_sections(
    compiled_lf: str,
    max_shard_bytes: int = ANTIGRAVITY_DEFAULT_MAX_SHARD_BYTES,
    hard_limit_bytes: int = ANTIGRAVITY_BYTE_LIMIT,
    rule_name: str = ANTIGRAVITY_RULE_NAME,
) -> list[str]:
    """Deterministically pack `## ` sections into Antigravity rule shards under `hard_limit_bytes`."""
    if hard_limit_bytes <= 0:
        raise ValueError(f"hard_limit_bytes must be positive, got {hard_limit_bytes}")
    effective_target = min(max_shard_bytes, hard_limit_bytes - 1)
    if effective_target <= 0:
        raise ValueError(f"max_shard_bytes must be positive, got {max_shard_bytes}")

    sections = split_markdown_h2_sections(compiled_lf)
    shards: list[str] = []
    buffer = ""

    for sec in sections:
        single_bytes = measure_antigravity_block_bytes(sec, rule_name)
        if single_bytes >= hard_limit_bytes:
            first_line = sec.split("\n", 1)[0]
            raise ValueError(
                f"Single section '{first_line}' expands to {single_bytes} bytes "
                f">= Antigravity single-file limit {hard_limit_bytes} bytes"
            )
        if not buffer:
            buffer = sec
        else:
            candidate = buffer + "\n" + sec
            if measure_antigravity_block_bytes(candidate, rule_name) <= effective_target:
                buffer = candidate
            else:
                shards.append(buffer.rstrip("\n"))
                buffer = sec

    if buffer:
        shards.append(buffer.rstrip("\n"))
    if not shards or len(shards) > 99:
        raise ValueError(f"Unexpected Antigravity shard count: {len(shards)}")
    return shards


def resolve_vault_ops_script(repo_root: Path, explicit: str | None) -> Path:
    """Locate vault_ops.py across explicit arg, env var, runtime snapshot, or local-skills."""
    candidates: list[Path] = []
    if explicit:
        p = Path(explicit).expanduser().resolve()
        if not p.is_file():
            raise FileNotFoundError(f"Specified --vault-ops-script not found: {p}")
        return p

    env_path = os.environ.get("VAULT_OPS_SCRIPT", "").strip()
    if env_path:
        candidates.append(Path(env_path).expanduser())

    home = Path.home()
    candidates.extend(
        [
            repo_root / "vault-ops" / "scripts" / "vault_ops.py",
            home / ".claude" / "skills" / "vault-ops" / "scripts" / "vault_ops.py",
            home / ".claude" / "local-skills" / "vault-ops" / "scripts" / "vault_ops.py",
        ]
    )

    for candidate in candidates:
        if candidate.is_file():
            return candidate.resolve()

    searched = ", ".join(str(c) for c in candidates)
    raise FileNotFoundError(
        f"vault_ops.py not found (searched: {searched}); pass --vault-ops-script or --input <local-file>"
    )


def read_vault_master(repo_root: Path, vault_path: str, vault_ops_script: str | None) -> str:
    """Read Ethos master note from Obsidian vault via vault_ops.py."""
    script_path = resolve_vault_ops_script(repo_root, vault_ops_script)
    env = os.environ.copy()
    env.setdefault("PYTHONUTF8", "1")
    proc = subprocess.run(
        [sys.executable, str(script_path), "read", "--path", vault_path],
        capture_output=True,
        env=env,
        check=False,
    )
    if proc.returncode != 0:
        stderr_text = proc.stderr.decode("utf-8", errors="replace").strip()
        stdout_text = proc.stdout.decode("utf-8", errors="replace").strip()
        detail = stderr_text or stdout_text or f"exit code {proc.returncode}"
        raise RuntimeError(f"vault_ops.py read failed for '{vault_path}': {detail}")
    return proc.stdout.decode("utf-8")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Compile Obsidian 2201-4 Ethos.md into global/ETHOS.md with byte-budget enforcement."
    )
    parser.add_argument(
        "--input",
        help="Read vault master from a local Markdown file instead of calling vault_ops.py.",
    )
    parser.add_argument(
        "--vault-path",
        default=DEFAULT_VAULT_PATH,
        help=f"Obsidian vault note path (default: {DEFAULT_VAULT_PATH}).",
    )
    parser.add_argument(
        "--vault-ops-script",
        help="Explicit path to vault-ops/scripts/vault_ops.py.",
    )
    parser.add_argument(
        "--output",
        help="Output path (default: <repo_root>/global/ETHOS.md).",
    )
    parser.add_argument(
        "--max-antigravity-bytes",
        type=int,
        default=ANTIGRAVITY_BYTE_LIMIT,
        help=(
            "Strict per-file upper bound for each sharded Antigravity rule block in CRLF UTF-8 bytes "
            f"(default: {ANTIGRAVITY_BYTE_LIMIT})."
        ),
    )
    parser.add_argument(
        "--max-antigravity-shard-bytes",
        type=int,
        default=ANTIGRAVITY_DEFAULT_MAX_SHARD_BYTES,
        help=(
            "Target packing threshold for each Antigravity modular rule shard in CRLF UTF-8 bytes "
            f"(default: {ANTIGRAVITY_DEFAULT_MAX_SHARD_BYTES})."
        ),
    )
    parser.add_argument(
        "--max-total-bytes",
        type=int,
        default=DEFAULT_TOTAL_BYTE_LIMIT,
        help=f"Strict upper bound for total CRLF UTF-8 bytes of compiled ETHOS.md (default: {DEFAULT_TOTAL_BYTE_LIMIT}).",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify output file matches compiled result and passes byte gate without writing.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    repo_root = Path(__file__).resolve().parent.parent
    output_path = Path(args.output).expanduser().resolve() if args.output else (repo_root / DEFAULT_OUTPUT_REL)

    if args.input:
        input_path = Path(args.input).expanduser().resolve()
        if not input_path.is_file():
            print(f"ERROR: input file not found: {input_path}", file=sys.stderr)
            return 1
        vault_text = input_path.read_text(encoding="utf-8")
        source_label = str(input_path)
    else:
        try:
            vault_text = read_vault_master(repo_root, args.vault_path, args.vault_ops_script)
        except Exception as exc:
            print(f"ERROR: {exc}", file=sys.stderr)
            return 1
        source_label = f"vault:{args.vault_path}"

    try:
        compiled = compile_ethos_markdown(vault_text)
    except Exception as exc:
        print(f"ERROR: failed to compile Ethos: {exc}", file=sys.stderr)
        return 1

    lf_bytes = len(compiled.encode("utf-8"))
    crlf_bytes = len(compiled.replace("\n", "\r\n").encode("utf-8"))
    line_count = len(compiled.splitlines())
    char_count = len(compiled)

    if crlf_bytes >= args.max_total_bytes:
        print(
            f"ERROR: Total compiled CRLF size {crlf_bytes} bytes >= aggregate limit {args.max_total_bytes} bytes "
            f"(LF={lf_bytes}, lines={line_count}, chars={char_count})",
            file=sys.stderr,
        )
        return 1

    try:
        shards = shard_antigravity_sections(
            compiled,
            max_shard_bytes=args.max_antigravity_shard_bytes,
            hard_limit_bytes=args.max_antigravity_bytes,
        )
    except ValueError as exc:
        print(
            f"ERROR: Antigravity shard byte gate failed: {exc} "
            f"(LF={lf_bytes}, CRLF={crlf_bytes}, lines={line_count}, chars={char_count})",
            file=sys.stderr,
        )
        return 1

    shard_sizes = [measure_antigravity_block_bytes(s) for s in shards]
    max_shard_bytes = max(shard_sizes)
    shards_summary = "[" + ", ".join(f"{b}B" for b in shard_sizes) + "]"

    if max_shard_bytes >= args.max_antigravity_bytes:
        print(
            f"ERROR: Antigravity max shard CRLF size {max_shard_bytes} bytes >= limit {args.max_antigravity_bytes} bytes "
            f"(shards={shards_summary}, LF={lf_bytes}, CRLF={crlf_bytes})",
            file=sys.stderr,
        )
        return 1

    if args.check:
        if not output_path.is_file():
            print(f"ERROR: output file not found: {output_path}", file=sys.stderr)
            return 1
        raw_bytes = output_path.read_bytes()
        if raw_bytes.startswith(b"\xef\xbb\xbf"):
            print(f"ERROR: output file must not have UTF-8 BOM: {output_path}", file=sys.stderr)
            return 1
        existing_lf = normalize_newlines(raw_bytes.decode("utf-8"))
        if existing_lf != compiled:
            diff = "".join(
                difflib.unified_diff(
                    existing_lf.splitlines(keepends=True),
                    compiled.splitlines(keepends=True),
                    fromfile=str(output_path),
                    tofile=f"compiled({source_label})",
                )
            )
            print(f"ERROR: {output_path} is out of sync with {source_label}:", file=sys.stderr)
            print(diff, file=sys.stderr)
            return 1
        print(
            f"OK: {output_path} matches {source_label} "
            f"(lines={line_count}, chars={char_count}, LF={lf_bytes}B, CRLF={crlf_bytes}/{args.max_total_bytes}B, "
            f"AntigravityShards={len(shards)} {shards_summary}, maxShard={max_shard_bytes}/{args.max_antigravity_bytes}B)"
        )
        return 0

    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_bytes(compiled.encode("utf-8"))
    print(
        f"WROTE: {output_path} from {source_label} "
        f"(lines={line_count}, chars={char_count}, LF={lf_bytes}B, CRLF={crlf_bytes}/{args.max_total_bytes}B, "
        f"AntigravityShards={len(shards)} {shards_summary}, maxShard={max_shard_bytes}/{args.max_antigravity_bytes}B)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
