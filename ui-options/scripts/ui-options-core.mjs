import { existsSync, readFileSync, realpathSync, mkdirSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { buildUiOptionsHtml } from "./compare_shell.mjs";
import { verifyUiOptionsHtml } from "./verify.mjs";
import { checkClean, promote } from "./variant_tools.mjs";

export { buildUiOptionsHtml, verifyUiOptionsHtml, checkClean, promote };
export { computeUiOptionsContentSha256, verifyUiOptionsHtmlMeta } from "./meta_signature.mjs";

const usage = [
  "node ui-options-core.mjs build config.json [--static | --pages | --new-surface 原因] [--bundle-only] --out compare.html [--shot selector]",
  "node ui-options-core.mjs verify pending.html [--out compare.html] [--shot selector]",
  "node ui-options-core.mjs promote --from compare.html|commit --pick v2 [src ...]",
  "node ui-options-core.mjs check-clean src ...",
].join("\n");

async function main() {
  const string = { type: "string" }, boolean = { type: "boolean" };
  const { values: args, positionals } = parseArgs({ allowPositionals: true, options: {
    help: boolean, static: boolean, pages: boolean, "new-surface": string, "bundle-only": boolean,
    out: string, shot: string, from: string, pick: string, timeout: string, "archive-commit": string,
  } });
  if (args.help) return console.log(usage);
  const command = ["build", "verify", "promote", "check-clean"].includes(positionals[0]) ? positionals.shift() : "build";
  if (command === "check-clean") return checkClean(positionals);
  if (command === "promote") return promote({ ...args, dirs: positionals });
  const [input] = positionals;
  const out = args.out ?? (command === "verify" ? input : null);
  if (positionals.length !== 1 || !out || !/\.html$/i.test(out) || args.shot === "") throw Error(usage);
  const modes = [args.static && "static-inline", args.pages && "self-contained-pages", args["new-surface"] !== undefined && "new-surface"].filter(Boolean);
  if (modes.length > 1 || (command === "verify" && (args["bundle-only"] || modes.length || args["archive-commit"]))) throw Error(usage);
  let html = readFileSync(input, "utf8");
  if (command === "build") {
    const config = JSON.parse(html.replace(/^\uFEFF/, ""));
    if (modes.length) config.mode = modes[0];
    if (config.mode === "new-surface") config.newSurfaceReason = args["new-surface"] ?? config.newSurfaceReason;
    if (args["archive-commit"]) config.archiveCommit = args["archive-commit"];
    html = buildUiOptionsHtml(config, dirname(resolve(input)));
  }
  if (args["bundle-only"]) {
    mkdirSync(dirname(out), { recursive: true });
    writeFileSync(out, html);
    console.log("待核验", out);
  } else {
    await verifyUiOptionsHtml(html, { out, shot: args.shot, timeout: Number(args.timeout ?? 10000) });
    console.log("已核验", out);
  }
}

if (process.argv[1] && existsSync(process.argv[1]) && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch(error => { console.error(error.message); process.exitCode = 1; });
}
