#!/usr/bin/env python3
"""直接搜 Claude / Codex / Antigravity / Cursor 的原始对话记录，不建索引、不落库。

  session_search.py find 词 [词…] [--who 哪家] [--since YYYY-MM-DD] [--until YYYY-MM-DD] [--limit N]
  session_search.py read 会话号 [词…] [--full]

只看人和 agent 说的话，工具输出和自动注入的规则不算。运行要求：Python 3.10+ 和 rg。
模型机从看板配置 ~/.taskboard/data/remote-claude.json 读取：它的记录大多在本机有镜像，
没镜像或镜像落后的部分经 ssh 现取，用完即删。
"""
import argparse
import collections
import concurrent.futures
import datetime as dt
import glob
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

HOME = Path.home()
UUID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", re.I)
CARD = re.compile(r"\b([A-Z][A-Z0-9]*-\d+)\b")
WHO = {"claude": "Claude", "codex": "Codex", "antigravity": "Antigravity", "cursor": "Cursor"}
SELF_VARS = ("CLAUDE_CODE_SESSION_ID", "CODEX_THREAD_ID", "ANTIGRAVITY_CONVERSATION_ID", "CURSOR_CONVERSATION_ID")
# 客户端以 user 身份塞进对话的内容，不是谁说的话
INJECTED = ("# AGENTS.md instructions", "<environment_context", "<codex_internal_context", "<user_instructions",
            "<INSTRUCTIONS", "<skill>", "<system-reminder", "<task-notification", "<local-command", "<command-name",
            "Base directory for this skill:", "This session is being continued")

# 看板自己起的讲解员和咨询者会整段引用别的对话，同词命中时排在真对话后面
HELPER = ("你是看板的只读讲解员", "你是一次性只读咨询者", "这是一次独立的只读咨询")

# 在模型机上跑：stdin 收 {ids: 镜像大小表, terms, want}，stdout 每行一份需要补搜的记录
REMOTE_JS = r"""
const fs=require('fs'),path=require('path'),os=require('os');
const q=JSON.parse(process.env.Q||fs.readFileSync(0,'utf8'));
const root=path.join(os.homedir(),'.claude','projects'),all=[];
for(const d of fs.readdirSync(root)){let n=[];try{n=fs.readdirSync(path.join(root,d))}catch{continue}
 for(const f of n)if(f.endsWith('.jsonl')){const id=f.slice(0,-6),p=path.join(root,d,f);all.push(id);
  if(q.want?!id.startsWith(q.want):(q.sizes[id]??-1)>=fs.statSync(p).size)continue;
  const s=fs.readFileSync(p,'utf8'),low=s.toLowerCase();
  if(q.want||q.terms.some(t=>low.includes(t)))
   console.log(JSON.stringify({id,path:p,text:s.split('\n').filter(l=>/"type":"(user|assistant|ai-title|custom-title)"/.test(l)).join('\n')}));}}
console.log(JSON.stringify({all}));
"""


def needle(term):
    """记录是 JSON，引号、反斜杠在文件里是转义过的。"""
    return json.dumps(term, ensure_ascii=False)[1:-1]


def parse_time(value):
    try:
        return dt.datetime.fromisoformat(str(value).replace("Z", "+00:00")).astimezone()
    except ValueError:
        return None


def text_of(content, kinds=("text", "input_text", "output_text")):
    if isinstance(content, str):
        return content
    return "\n".join(b.get("text", "") for b in content or [] if isinstance(b, dict) and b.get("type") in kinds)


def message(who, row):
    """一行记录 → (说话方, 文字, 时间)；不是人或 agent 说的话返回 None。"""
    when = parse_time(row.get("timestamp") or row.get("created_at") or "")
    if who == "claude":
        role = row.get("type")
        if role not in ("user", "assistant") or row.get("isMeta") or row.get("isSidechain"):
            return None
        text = text_of((row.get("message") or {}).get("content"))
    elif who == "codex":
        item = row.get("payload") or {}
        role = item.get("role")
        if row.get("type") != "response_item" or item.get("type") != "message" or role not in ("user", "assistant"):
            return None
        text = text_of(item.get("content"))
    elif who == "antigravity":
        role = {"USER_INPUT": "user", "PLANNER_RESPONSE": "assistant"}.get(row.get("type"))
        text = row.get("content") if role else None
        if role == "user" and text:
            found = re.search(r"<USER_REQUEST>\s*(.*?)\s*(?:</USER_REQUEST>|$)", text, re.S)
            text = found.group(1) if found else text
    else:
        role = row.get("role")
        if role not in ("user", "assistant"):
            return None
        text = text_of((row.get("message") or {}).get("content"))
        stamp = re.search(r"<timestamp>\w+, (\w+ \d+, \d+, \d+:\d+ [AP]M) \(UTC([+-]\d+)(?::(\d+))?\)</timestamp>", text)
        if stamp:
            hours = int(stamp.group(2))
            minutes = int(stamp.group(3) or 0) * (-1 if stamp.group(2)[0] == "-" else 1)
            zone = dt.timezone(dt.timedelta(hours=hours, minutes=minutes))
            when = dt.datetime.strptime(stamp.group(1), "%b %d, %Y, %I:%M %p").replace(tzinfo=zone).astimezone()
        found = re.search(r"<user_query>\s*(.*?)\s*</user_query>", text, re.S)
        text = found.group(1) if found else re.sub(r"<timestamp>.*?</timestamp>", "", text)
    if not text or not text.strip() or (role == "user" and text.lstrip().startswith(INJECTED)):
        return None
    return role, text.strip(), when


class Session:
    def __init__(self, who, sid, path, host="", origin=""):
        self.who, self.sid, self.path, self.host, self.origin = who, sid, Path(path), host, origin
        self.hits, self.terms, self.gone = [], set(), False
        self.title = self.cwd = ""
        self.sub = False

    def rows(self):
        with open(self.path, encoding="utf-8", errors="replace") as handle:
            for line in handle:
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                if isinstance(row, dict):
                    yield row

    def messages(self):
        for row in self.rows():
            found = message(self.who, row)
            if found:
                yield found

    def load_head(self):
        """首句、工作目录、是不是子代理；只读到第一句人话为止。"""
        for row in self.rows():
            meta = row.get("payload") if row.get("type") == "session_meta" else None
            if meta:
                self.cwd = meta.get("cwd") or ""
                self.sub = isinstance(meta.get("source"), dict) and "subagent" in meta["source"]
            self.cwd = self.cwd or row.get("cwd") or ""
            found = message(self.who, row)
            if found and found[0] == "user":
                self.title = found[1]
                break
        if self.who == "cursor":
            for meta in glob.glob(str(HOME / ".cursor/chats/*" / self.sid / "meta.json")):
                self.cwd = json.loads(Path(meta).read_text(encoding="utf-8")).get("cwd") or ""

    def last_time(self):
        times = [h[2] for h in self.hits if h[2]]
        return max(times) if times else dt.datetime.fromtimestamp(self.path.stat().st_mtime).astimezone()

    def resume(self):
        where = f"在 {self.cwd} 里运行 " if self.cwd else ""
        if self.gone:
            return f"原件已不在 {self.host}，不能续聊，只能读镜像"
        if self.who == "claude":
            return (f"先 ssh 到 {self.host}，" if self.host else "") + f"{where}`claude --resume {self.sid}`"
        if self.who == "codex":
            return f"{where}`codex resume {self.sid}`"
        if self.who == "antigravity":
            return f"`agy --conversation {self.sid}`"
        return f"{where}`cursor-agent --resume {self.sid}`" if self.cwd else "在 Cursor 的聊天历史里按首句找"


def remote_config():
    try:
        config = json.loads((HOME / ".taskboard/data/remote-claude.json").read_text(encoding="utf-8-sig"))
        return config if config.get("sshAlias") and config.get("expectedHostname") else None
    except (OSError, ValueError):
        return None


def session_for(path, config):
    """按路径认出是哪一家的哪一场；子代理记录不算。"""
    parts = Path(path).as_posix()
    name = Path(path).name
    if "/subagents/" in parts:
        return None
    if "/antigravity-cli/brain/" in parts:
        return Session("antigravity", parts.split("/brain/")[1].split("/")[0], path)
    if "/.codex/" in parts:
        ids = UUID.findall(name)
        return Session("codex", ids[-1], path) if ids else None
    if "/.cursor/" in parts:
        return Session("cursor", Path(path).stem, path) if "/agent-transcripts/" in parts else None
    host = config["expectedHostname"] if config and f"/taskboard-remote-{config['expectedHostname']}/" in parts else ""
    return Session("claude", Path(path).stem, path, host)


def roots(who):
    table = {
        "claude": [".claude/projects"],
        "codex": [".codex/sessions", ".codex/archived_sessions"],
        "antigravity": [".gemini/antigravity-cli/brain"],
        "cursor": [".cursor/projects"],
    }
    return [str(HOME / r) for name in who for r in table[name] if (HOME / r).is_dir()]


GLOBS = ["-g", "transcript*.jsonl", "-g", "rollout-*.jsonl", "-g", "*-*-*-*-*.jsonl", "-g", "!subagents/**"]


def remote_fetch(config, folder, terms=(), want=""):
    mirror = HOME / ".claude/projects" / f"taskboard-remote-{config['expectedHostname']}"
    sizes = {p.stem: p.stat().st_size for p in mirror.glob("*.jsonl")}
    query = {"sizes": sizes, "terms": [needle(t).lower() for t in terms], "want": want}
    script = f"process.env.Q={json.dumps(json.dumps(query, ensure_ascii=True))};\n{REMOTE_JS}"
    run = subprocess.run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", config["sshAlias"],
                          f"\"{config.get('nodeExecutable') or 'node'}\" -"],
                         input=script.encode("utf-8"), capture_output=True, timeout=90)
    if run.returncode:
        raise RuntimeError(run.stderr.decode("utf-8", "replace").strip()[-200:] or f"ssh 退出码 {run.returncode}")
    sessions, everything = [], None
    for line in run.stdout.decode("utf-8", "replace").splitlines():
        item = json.loads(line)
        if "all" in item:
            everything = set(item["all"])
            continue
        path = Path(folder) / f"{item['id']}.jsonl"
        path.write_text(item["text"], encoding="utf-8")
        sessions.append(Session("claude", item["id"], path, config["expectedHostname"], item["path"]))
    if everything is None:
        raise RuntimeError("返回内容不完整")
    return sessions, everything


def add_hits(session, rows, lowered):
    for row in rows:
        found = message(session.who, row)
        if not found:
            continue
        low = found[1].lower()
        matched = {t for t in lowered if t in low}
        if matched:
            session.terms |= matched
            session.hits.append((*found, matched))


def find_local(who, terms, config):
    lowered = [t.lower() for t in terms]
    where = roots(who)
    sessions = {}
    if not where:
        return sessions
    if not shutil.which("rg"):
        sys.exit("缺少 rg（ripgrep），装好再搜")
    patterns = [x for t in terms for x in ("-e", needle(t))]
    with subprocess.Popen(["rg", "-F", "-i", "--no-messages", "--no-ignore", "--hidden", "--no-heading", "-N",
                           "-H", "--null", "--no-config", *GLOBS, *patterns, "--", *where],
                           stdout=subprocess.PIPE) as process:
        for raw in process.stdout:
            name, _, line = raw.partition(b"\0")
            path = os.fsdecode(name)
            if path not in sessions:
                sessions[path] = session_for(path, config)
            session = sessions[path]
            if session is None:
                continue
            # 先看行内标记再解析，跳过几 MB 一行的工具输出
            if session.who == "codex" and b'"type":"message"' not in line:
                continue
            try:
                row = json.loads(line)
            except ValueError:
                continue
            if isinstance(row, dict):
                add_hits(session, [row], lowered)
    if process.returncode not in (0, 1, 2):
        sys.exit(f"rg 异常退出：{process.returncode}")
    return {k: v for k, v in sessions.items() if v and v.hits}


class BoardDown(Exception):
    """taskctl 没装、没连上或执行失败：对话照样列，只是标不出卡号。"""


class BoardChanged(Exception):
    """taskctl 成功返回，但缺了要读的字段：不能当成「没有卡」，整次搜索报错。"""


def taskctl(*argv):
    exe = shutil.which("taskctl")
    if not exe:
        raise BoardDown("没装 taskctl")
    try:
        run = subprocess.run([exe, *argv], capture_output=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise BoardDown(str(error)) from error
    if run.returncode:
        raise BoardDown(run.stderr.decode("utf-8", "replace").strip()[-300:] or f"taskctl 退出码 {run.returncode}")
    try:
        return json.loads(run.stdout.decode("utf-8"))
    except ValueError as error:
        raise BoardChanged(f"`taskctl {' '.join(argv)}` 的输出不是 JSON：{error}") from error


def field(row, key, where, kind=object):
    """取看板输出里必有的字段；值可以是空，字段不能没有。"""
    if not isinstance(row, dict) or key not in row:
        raise BoardChanged(f"{where} 缺 {key}")
    if not isinstance(row[key], kind):
        raise BoardChanged(f"{where} 的 {key} 类型不对，读到 {type(row[key]).__name__}")
    return row[key]


def board_cards():
    """会话号 → {卡号: 是不是这张卡的工作会话}。"""
    cards = collections.defaultdict(dict)
    source = "`taskctl issue list --archived all --full`"
    for task in field(taskctl("issue", "list", "--archived", "all", "--full"), "tasks", source, list):
        card = field(task, "identifier", f"{source} 的 tasks[]")
        where = f"{source} 的 {card}"
        for ref in field(task, "conversationRefs", where, list):
            known = cards[field(ref, "threadId", f"{where} conversationRefs[]")]
            known[card] = known.get(card, False) or bool(field(ref, "worker", f"{where} conversationRefs[]"))
        thread = field(task, "threadId", where)
        if thread:
            cards[thread][card] = True
    return cards


def card_from_rounds(session):
    """列表里没有的旧轮次：首句带卡号的，回那张卡的 rounds 核对会话号。"""
    found = CARD.search(session.title[:200])
    if not found:
        return {}
    card = found.group(1)
    try:
        answer = taskctl("issue", "get", card, "--full")
    except BoardDown as error:
        if "TASK_NOT_FOUND" in str(error):  # 首句里像卡号的词，比如 UTF-8
            return {}
        raise
    source = f"`taskctl issue get {card} --full`"
    rounds = field(field(answer, "task", source), "rounds", f"{source} 的 task", list)
    ids = [field(r, "sessionId", f"{source} 的 task.rounds[]") for r in rounds]
    return {card: True} if session.sid in ids else {}


def one_line(text, limit):
    text = " ".join(text.split())
    return text if len(text) <= limit else text[:limit] + "…"


def snippet(hit, width=70):
    text, matched = " ".join(hit[1].split()), hit[3]
    spots = [text.lower().find(t) for t in matched]
    at = min([s for s in spots if s >= 0], default=0)
    start, end = max(0, at - width), at + width * 2
    return ("…" if start else "") + text[start:end] + ("…" if end < len(text) else "")


def dedupe(sessions):
    """同一场只留一份：优先补取的新件，其次没截断的 transcript_full。"""
    best = {}
    for s in sessions:
        rank = (bool(s.origin), s.path.name == "transcript_full.jsonl")
        if (s.who, s.sid) not in best or rank > best[s.who, s.sid][0]:
            best[s.who, s.sid] = (rank, s)
    return [s for _, s in best.values()]


def find(args):
    who = args.who or list(WHO)
    terms = list(dict.fromkeys(args.terms))
    config = remote_config() if "claude" in who else None
    notes = []
    with tempfile.TemporaryDirectory() as folder, concurrent.futures.ThreadPoolExecutor() as pool:
        remote = pool.submit(remote_fetch, config, folder, terms) if config else None
        board = pool.submit(board_cards)
        sessions = list(find_local(who, terms, config).values())
        if remote:
            try:
                extra, everything = remote.result()
                for s in extra:
                    add_hits(s, s.rows(), [t.lower() for t in terms])
                sessions += [s for s in extra if s.hits]
                for s in sessions:
                    s.gone = bool(s.host) and s.sid not in everything
            except (RuntimeError, OSError, ValueError, subprocess.TimeoutExpired) as error:
                notes.append(f"没连上 {config['expectedHostname']}，只搜了它在本机的镜像，最近的或在那台直接开的对话可能漏掉：{error}")
        own = {os.environ.get(v) for v in SELF_VARS}
        sessions = [s for s in dedupe(sessions) if s.sid not in own]
        if args.since:
            sessions = [s for s in sessions if s.last_time().date() >= args.since]
        if args.until:
            sessions = [s for s in sessions if s.last_time().date() <= args.until]
        sessions.sort(key=lambda s: (len(s.terms), s.last_time()), reverse=True)
        top = len(sessions[0].terms) if sessions else 0
        if sessions and top < len(terms):
            notes.append(f"没有一场同时出现全部 {len(terms)} 个词，下面是命中 {top} 个词的")
        sessions = [s for s in sessions if len(s.terms) == top]
        shown, helpers, total = [], [], len(sessions)
        for s in sessions:
            if len(shown) == args.limit:
                break
            s.load_head()
            if s.sub:
                total -= 1
            else:
                (helpers if s.title.startswith(HELPER) else shown).append(s)
        shown += helpers[:args.limit - len(shown)]
        links = {}
        try:
            cards = board.result()
            for s in shown:
                links[s.sid] = cards.get(s.sid) or card_from_rounds(s)
        except BoardDown as error:
            notes.append(f"看板没连上，结果里的卡号不全：{error}")
        print(f"搜「{'」「'.join(terms)}」：{total} 场，列出 {len(shown)} 场")
        for note in notes:
            print(f"注意：{note}")
        for number, s in enumerate(shown, 1):
            linked = links.get(s.sid, {})
            worker = [c for c, w in linked.items() if w]
            other = [c for c, w in linked.items() if not w]
            host = f"（{s.host}）" if s.host else ""
            print(f"\n{number}. {s.last_time():%Y-%m-%d %H:%M} {WHO[s.who]}{host} · {one_line(s.title, 80) or '（无首句）'}")
            said = sorted(s.hits, key=lambda h: (-len(h[3]), h[0] != "user"))[:2]
            for hit in said:
                print(f"   {'发给它' if hit[0] == 'user' else '它说'}：{snippet(hit)}")
            if worker:
                print(f"   看板卡：{'、'.join(worker)}（在卡上留言就能接着聊）")
            if other:
                print(f"   相关的卡：{'、'.join(other[:6])}")
            print(f"   接着聊：{s.resume()}")
            print(f"   会话号：{s.sid}")
            print(f"   原文：{s.origin or s.path}")
    return 0 if shown else 1


def read(args):
    config = remote_config()
    with tempfile.TemporaryDirectory() as folder:
        found = []
        for root in roots(WHO):
            for path in glob.glob(root + f"/**/*{args.session}*.jsonl", recursive=True):
                found.append(session_for(path, config))
            for path in glob.glob(root + f"/{args.session}*/.system_generated/logs/transcript*.jsonl"):
                found.append(session_for(path, config))
        found = [s for s in found if s and s.sid.startswith(args.session)]
        if config and (not found or any(s.host for s in found)):
            try:
                found += remote_fetch(config, folder, want=args.session)[0]
            except (RuntimeError, OSError, ValueError, subprocess.TimeoutExpired) as error:
                print(f"注意：没连上 {config['expectedHostname']}：{error}")
        found = dedupe(found)
        if len(found) != 1:
            print("没找到这个会话号" if not found else "会话号不唯一：" + "、".join(s.sid for s in found))
            return 1
        session = found[0]
        session.load_head()
        rows = list(session.messages())
        lowered = [t.lower() for t in args.terms]
        keep = set(range(len(rows)))
        if lowered:
            keep = {j for i, r in enumerate(rows) if any(t in r[1].lower() for t in lowered) for j in (i - 1, i, i + 1)}
        print(f"{WHO[session.who]} {session.sid} · 共 {len(rows)} 条 · 接着聊：{session.resume()}")
        for i, (role, text, when) in enumerate(rows):
            if i not in keep:
                continue
            if not args.full and len(text) > 1500:
                text = text[:1500] + f"…（还有 {len(text) - 1500} 字，加 --full 看全）"
            print(f"\n[{i + 1}] {'发给它' if role == 'user' else '它说'} {when:%Y-%m-%d %H:%M}" if when else
                  f"\n[{i + 1}] {'发给它' if role == 'user' else '它说'}")
            print(text)
    return 0


def main():
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="replace")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    f = commands.add_parser("find", help="按词找对话")
    f.add_argument("terms", nargs="+")
    f.add_argument("--who", action="append", choices=WHO)
    f.add_argument("--since", type=dt.date.fromisoformat)
    f.add_argument("--until", type=dt.date.fromisoformat)
    f.add_argument("--limit", type=int, default=8)
    r = commands.add_parser("read", help="读一场对话")
    r.add_argument("session")
    r.add_argument("terms", nargs="*")
    r.add_argument("--full", action="store_true")
    args = parser.parse_args()
    try:
        return find(args) if args.command == "find" else read(args)
    except BoardChanged as error:
        print(f"错误：看板输出变了，会话对不回卡：{error}。要改 {Path(__file__).name} 里读看板的地方。", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
