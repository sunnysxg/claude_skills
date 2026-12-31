import { execFileSync } from "node:child_process";
import { existsSync, lstatSync, readdirSync, readFileSync, renameSync, unlinkSync } from "node:fs";
import { dirname, join, relative, resolve, sep } from "node:path";
import { readBundle } from "./meta_signature.mjs";

const temporary = /\.(?:v[1-9]\d*|variant-[\w-]+)\./;
const source = /\.(?:[cm]?[jt]sx?|css|s[ac]ss|less|vue|svelte|html?|astro|mdx)$/i;
const marker = /data-ui-variant|dataset\s*(?:\??\.\s*(?:uiVariant|scene)\b|\[\s*["'](?:uiVariant|scene)["']\s*\])|\buiVariant\s*\(/;
const ignored = new Set([".git", "node_modules"]);
function* files(path) {
  const stat = lstatSync(path);
  if (stat.isSymbolicLink()) throw Error("拒绝扫描链接：" + path);
  if (stat.isFile()) { yield path; return; }
  for (const entry of readdirSync(path, { withFileTypes: true })) {
    if (!entry.isSymbolicLink() && !(entry.isDirectory() && ignored.has(entry.name))) yield* files(join(path, entry.name));
  }
}

export function checkClean(dirs) {
  if (!dirs.length) throw Error("check-clean 需要源码目录");
  const hits = [];
  for (const dir of dirs) for (const file of files(dir)) {
    if (temporary.test(file.split(sep).at(-1))) hits.push(file + ":1: 临时变体文件");
    if (source.test(file)) readFileSync(file, "utf8").split(/\r?\n/).forEach((line, i) => {
      const hit = line.match(marker);
      if (hit) hits.push(file + ":" + (i + 1) + ": " + hit[0]);
    });
  }
  if (hits.length) throw Error(hits.join("\n"));
}

export function promote({ from, pick, dirs = [] }) {
  if (!from || !/^[\w-]+$/.test(pick ?? "")) throw Error("需要 --from 和 --pick");
  let ref = from, variants;
  if (/\.html$/i.test(from)) {
    const { identity } = readBundle(readFileSync(from, "utf8"));
    ref = identity.archiveCommit;
    variants = identity.variants;
    if (!ref || !variants.includes(pick)) throw Error("缺少 archiveCommit 或找不到指定变体");
  }
  const root = resolve(execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim());
  function git(args, input) {
    return execFileSync("git", ["--literal-pathspecs", ...args], { cwd: root, input, encoding: "buffer", maxBuffer: 128 * 1024 ** 2 });
  }
  const rev = (...args) => git(args).toString().trim();
  const paths = (...args) => git(args).toString().split("\0").filter(Boolean);
  const archive = rev("rev-parse", "--verify", "--end-of-options", ref + "^{commit}");
  const base = rev("merge-base", "HEAD", archive);
  const scope = (dirs.length ? dirs : [root]).map(dir => {
    const name = relative(root, resolve(dir)).split(sep).join("/") || ".";
    if (name === ".." || name.startsWith("../") || name.includes(":")) throw Error("目录越出工作树");
    return name;
  });
  if (rev("status", "--porcelain", "--untracked-files=no", "--", ...scope)) throw Error("工作树有未提交改动");
  const tracked = paths("ls-tree", "-r", "-z", "--name-only", archive, "--", ...scope);
  const changed = paths("diff", "--name-only", "-z", "--no-renames", base, archive, "--", ...scope);
  const archiveChanges = new Set(base === archive
    ? paths("diff-tree", "--root", "--no-commit-id", "-r", "--name-only", "-z", archive, "--", ...scope)
    : changed);
  const groups = new Map();
  for (const name of tracked) {
    const match = name.match(/^(.+)\.([\w-]+)\.(tsx?|jsx?|css)$/);
    if (!match) continue;
    const [, stem, id, ext] = match;
    // A custom ID like "test" must not promote unrelated pre-existing *.test.ts files.
    if (!temporary.test("." + id + ".") && (!archiveChanges.has(name) || !(variants ?? [pick]).includes(id))) continue;
    const dest = stem + "." + ext;
    if (!groups.has(dest)) groups.set(dest, new Map());
    groups.get(dest).set(id, name);
  }
  const chosen = [...groups].filter(([, files]) => files.has(pick));
  if (!chosen.length && groups.size) throw Error("没有对应的并列变体：" + pick);
  if (!chosen.length && !changed.length) throw Error("没有可提取的变更");
  const affected = new Set([...changed, ...chosen.flatMap(([dest, group]) => [dest, ...group.values()])]);
  const current = new Set(paths("ls-files", "-z", "--", ...scope));
  const conflicts = paths("diff", "--name-only", "-z", "--no-renames", base, "HEAD", "--", ...scope)
    .filter(name => affected.has(name));
  if (conflicts.length) throw Error("实施分支已修改：" + conflicts.join(", "));
  for (const name of affected) {
    const path = join(root, name);
    for (let p = path; p !== root; p = dirname(p)) {
      if (existsSync(p) && lstatSync(p).isSymbolicLink()) throw Error("拒绝写入链接：" + name);
    }
    if (!current.has(name) && existsSync(path)) throw Error("未跟踪文件冲突：" + name);
  }
  if (base !== archive) {
    const patch = git(["diff", "--binary", "--no-renames", "--no-ext-diff", base, archive, "--", ...scope]);
    git(["apply", "--check", "-"], patch);
    git(["apply", "-"], patch);
  }
  for (const [dest, group] of chosen) {
    renameSync(join(root, group.get(pick)), join(root, dest));
    for (const [id, name] of group) if (id !== pick) unlinkSync(join(root, name));
  }
  // The comparison itself may be an untracked HTML in the checkout. Default to repository sources.
  const targets = dirs.length ? scope : [...new Set([...current, ...affected])]
    .filter(name => source.test(name) || temporary.test(name.split("/").at(-1)));
  checkClean(targets.map(name => join(root, name)).filter(existsSync));
}
