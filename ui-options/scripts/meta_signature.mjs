import { createHash } from "node:crypto";
import { isDeepStrictEqual } from "node:util";

const block = /<script type="application\/json" id="taskboard-ui-options-meta">([\s\S]*?)<\/script>/g;
const stamp = /<meta name="ui-verified-at" content="([^"]*)">/;
export const matrix = Object.freeze({
  csp: "sandbox allow-scripts", offline: true,
  viewports: Object.freeze(["1280x800", "390x844"]), themes: Object.freeze(["light", "dark"]), safari15Checked: true,
});
export const json = value => JSON.stringify(value).replaceAll("<", "\\u003c");
export const metaTag = meta => '<script type="application/json" id="taskboard-ui-options-meta">' + json(meta) + '</script>';

export function computeUiOptionsContentSha256(html) {
  return createHash("sha256").update(html.replaceAll("\r\n", "\n")
    .replace(block, "<!--TASKBOARD_UI_OPTIONS_META-->"), "utf8").digest("hex");
}

export function validateIdentity(meta) {
  const { schema, project, mode, newSurfaceReason, archiveCommit, variants } = meta;
  if (schema !== "taskboard-ui-options/v1" || typeof project !== "string" || !project.trim()
    || !["app-root", "static-inline", "self-contained-pages", "new-surface"].includes(mode)
    || (mode === "new-surface" ? typeof newSurfaceReason !== "string" || !newSurfaceReason.trim() : newSurfaceReason !== null)
    || (archiveCommit !== null && !(typeof archiveCommit === "string" && /^[a-f0-9]{40}$/.test(archiveCommit)))
    || !Array.isArray(variants) || !variants.length
    || variants.some(id => typeof id !== "string" || !/^[\w-]+$/.test(id))
    || new Set(variants.map(id => id.toLowerCase())).size !== variants.length) {
    throw Error("无效的项目、模式、newSurfaceReason、archiveCommit 或 variants");
  }
}

// Bind the archive and variant IDs to the hashed body too. The public digest is not an authentication key.
export function readBundle(html, allowPending = false) {
  const matches = [...html.matchAll(block)];
  if (matches.length !== 1 || html.match(/\bid\s*=\s*["']?taskboard-ui-options-meta\b/gi)?.length !== 1)
    throw Error("必须有唯一的 taskboard-ui-options-meta");
  const meta = JSON.parse(matches[0][1]);
  const { sandboxVerified, contentSha256, ...identity } = meta;
  validateIdentity(identity);
  const payload = JSON.parse(html.match(/<script type="application\/json" id="ui-payload">([\s\S]*?)<\/script>/)?.[1] ?? "null");
  if (!isDeepStrictEqual(identity, payload?.identity)
    || !isDeepStrictEqual(identity.variants, payload.scenes.map(s => s.id))) throw Error("元信息与对比内容不符");
  if (!allowPending || sandboxVerified !== undefined || contentSha256 !== undefined) {
    const { verifiedAt, ...actual } = sandboxVerified ?? {};
    if (!isDeepStrictEqual(actual, matrix) || typeof verifiedAt !== "string" || !Number.isFinite(Date.parse(verifiedAt))
      || matches[0][0] !== metaTag(meta) || html.match(stamp)?.[1] !== verifiedAt
      || contentSha256 !== computeUiOptionsContentSha256(html)) throw Error("缺少核验记录或内容摘要不符");
  }
  return { identity, payload };
}

export function verifyUiOptionsHtmlMeta(html) {
  try { readBundle(html); return true; }
  catch { return false; }
}

export function verifiedHtml(html, identity) {
  const verifiedAt = new Date().toISOString();
  // The digest omits the whole JSON tag. Bind its only non-deterministic field outside the tag.
  html = html.replace(stamp, "").replace(block, tag => '<meta name="ui-verified-at" content="' + verifiedAt + '">' + tag);
  const meta = { ...identity, sandboxVerified: { ...matrix, verifiedAt },
    contentSha256: computeUiOptionsContentSha256(html) };
  return html.replace(block, () => metaTag(meta));
}
