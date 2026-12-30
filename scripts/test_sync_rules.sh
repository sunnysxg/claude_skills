#!/usr/bin/env bash
# Run the real Linux installer against a disposable HOME, source tree and manifest.
set -euo pipefail
here="$(cd -- "$(dirname -- "$0")" && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp/home" TMPDIR="$tmp"
repo="$tmp/source"
mkdir -p "$repo/global" "$repo/demo" "$HOME/.claude" "$HOME/.codex" "$tmp/private dir"
echo demo >"$repo/demo/SKILL.md"
echo public-one >"$repo/global/ETHOS.md"
manifest="$tmp/manifest.json"
jq --arg root "$repo" '.source_root=$root | .retired_skills=[] | .aliases=[] |
  .skills=[{name:"demo",source:"demo",platforms:["linux"],targets:["codex","cursor","antigravity"]}]' \
  "$here/../skills.manifest.json" >"$manifest"
cfg="$tmp/local.json"
facts="$tmp/private dir/facts.md"
claude="$HOME/.claude/CLAUDE.md"
codex="$HOME/.codex/AGENTS.md"
cursor="$HOME/.cursor/rules/claude-skills-local-machine-facts.mdc"
agy="$HOME/.gemini/config/rules/claude-skills-local-machine-facts"
public="$HOME/.gemini/config/rules/claude-skills-ethos-01.md"
entry='{"name":"machine-facts","source":"private dir/facts.md"}'
run() {
  bash "$here/sync_skills.sh" --manifest "$manifest" --local-config "$cfg" "$@" >"$tmp/log" 2>&1 ||
    { cat "$tmp/log" >&2; exit 1; }
}
reject() {
  if bash "$here/sync_skills.sh" --manifest "$manifest" --local-config "$cfg" "$@" >"$tmp/log" 2>&1; then
    cat "$tmp/log" >&2
    echo "Unexpected success: $*" >&2
    exit 1
  fi
}
check_body() {
  local target
  for target in "$claude" "$codex" "$cursor" "$agy-01.md"; do
    sed 's/\r$//' "$target" | sed -n '/^<!-- BEGIN claude_skills:local-machine-facts -->$/,/^<!-- END claude_skills:local-machine-facts -->$/p' |
      sed '1d;$d' | cmp - "$facts"
    ! grep -Fq 'private dir' "$target" || exit 1
  done
}

echo "[1/6] Public baseline and skills ($SECONDS s)"
echo '{}' >"$cfg"
run sync --dry-run
[[ ! -e "$codex" && ! -e "$claude" ]]
run sync
[[ -L "$HOME/.agents/skills/demo" && -L "$HOME/.cursor/skills/demo" && ! -e "$claude" && ! -e "$cursor" ]]
grep -q public-one "$public"
run doctor
grep -q 'missing/stale 0, conflicts 0' "$tmp/log"

echo "[2/6] Public migration and private projections ($SECONDS s)"
printf '@skills/global/CLAUDE.md\r\nkeep me\r\n' >"$claude"
printf 'before\n<!-- BEGIN claude_skills:global-common -->\nold\n<!-- END claude_skills:global-common -->\nafter' >"$codex"
echo "private-one 规则" >"$facts"
echo "{\"local_rules\":[$entry]}" >"$cfg"
run sync --dry-run --scope rules
reject doctor --scope rules
[[ ! -e "$cursor" && ! -e "$agy-01.md" ]]
grep -q global-common "$codex"
run sync
check_body
grep -q public-one "$codex"
grep -q '^@skills/global/CLAUDE.md' "$claude"
grep -q 'alwaysApply: true' "$cursor"
grep -q 'trigger: always_on' "$agy-01.md"

echo "[3/6] Simultaneous updates and idempotence ($SECONDS s)"
echo public-two >"$repo/global/ETHOS.md"
echo "private-two 新规则" >"$facts"
reject doctor --scope rules
run sync --scope rules
check_body
for line in before after public-two; do grep -Fxq "$line" "$codex"; done
printf '@skills/global/CLAUDE.md\r\nkeep me\r\n\r\n<!-- BEGIN claude_skills:local-machine-facts -->\r\nprivate-two 新规则\r\n<!-- END claude_skills:local-machine-facts -->\r\n' | cmp - "$claude"
grep -q public-two "$public"
grep -q public-two "$HOME/.cursor/rules/claude-skills-ethos.mdc"
run doctor
run sync --scope rules
grep -q 'create/update 0,' "$tmp/log"

echo "[4/6] Client selection, byte limits and cleanup ($SECONDS s)"
printf '## One\n' >"$facts"
awk 'BEGIN{for(i=0;i<3700;i++)printf "甲";print "\n## Two";for(i=0;i<3700;i++)printf "乙";print ""}' >>"$facts"
run sync --scope rules --client antigravity
[[ "$(wc -c <"$agy-01.md")" -lt 24000 && "$(wc -c <"$agy-02.md")" -lt 24000 ]]
grep -q private-two "$codex"
printf 'private-title%023850d\n' 0 >"$facts"
reject sync --scope rules
if grep -q private-title "$tmp/log"; then exit 1; fi
echo private-three >"$facts"
echo "{\"clients\":{\"claude\":{\"enabled\":false}},\"local_rules\":[$entry]}" >"$cfg"
run sync --scope rules
[[ ! -e "$agy-02.md" && -e "$public" ]]
grep -q private-two "$claude"
grep -q private-three "$cursor"

echo "[5/6] Preflight conflicts and reserved markers ($SECONDS s)"
echo unmanaged >"$cursor"
echo public-four >"$repo/global/ETHOS.md"
echo private-four >"$facts"
reject sync --scope rules
grep -q unmanaged "$cursor"
grep -q public-two "$codex"
rm -- "$cursor"
ln -s "$facts" "$cursor"
reject sync --scope rules
[[ -L "$cursor" ]]
rm -- "$cursor"
echo '<!-- BEGIN claude_skills:global-ethos -->' >"$facts"
reject sync --scope rules
echo private-four >"$facts"
sed -i '/public-two/i<!-- BEGIN claude_skills:local-machine-facts -->' "$codex"
reject sync --scope rules
grep -q public-two "$codex"
rm -- "$codex"
echo "{\"local_rules\":[$entry,{\"name\":\"extra\",\"source\":\"private dir/facts.md\",\"targets\":[\"codex\"],\"platforms\":[\"linux\"]}]}" >"$cfg"
run sync --scope rules
check_body
grep -q public-four "$codex"
grep -q local-extra "$codex"

echo "[6/6] Invalid declarations, scope and opting out ($SECONDS s)"
for bad in "[$entry,$entry]" "$entry" \
  '[{"name":"bad","source":"private dir/facts.md","targets":[["codex"]]}]' \
  '[{"name":"bad","source":"private dir/facts.md","targets":["other"]}]' \
  '[{"name":"bad","source":"private dir/facts.md","platforms":["macos"]}]' \
  '[{"name":"bad","source":"source/global/ETHOS.md"}]' \
  '[{"name":"bad","source":"missing.md"}]'; do
  echo "{\"local_rules\":$bad}" >"$cfg"
  reject sync --scope rules
done
run sync --scope skills --dry-run
echo '{"local_rules":[{"name":"disabled","source":"missing.md","enabled":false},{"name":"other","source":"missing.md","platforms":["windows"]}]}' >"$cfg"
run sync --scope rules
echo '{}' >"$cfg"
echo public-five >"$repo/global/ETHOS.md"
run sync --scope rules
grep -q public-five "$codex"
grep -q private-four "$codex"
echo "PASS: 6 Linux sync groups ($SECONDS s)"
