#!/usr/bin/env bash
# Linux skill installer. The manifest is the only install list.
set -euo pipefail

command_name="sync"
dry_run=false
repair_links=false
scope="all"
manifest_path=""
local_config_path=""
local_config_explicit=false
declare -a requested_clients=()

usage() {
  cat <<'EOF'
Usage:
  bash scripts/sync_skills.sh [sync|doctor] [options]

Options:
  --client NAME[,NAME]  Select clients explicitly. May be repeated.
  --dry-run             Report changes without writing.
  --repair-links        Replace only existing symlinks that point elsewhere.
  --scope all|skills|rules
                        Manage both kinds, only skill links, or only rules.
  --manifest PATH       Use a non-default manifest.
  --local-config PATH   Use a non-default machine-local override.
  -h, --help            Show this help.

Without --client, enabled clients come from skills.manifest.json plus
the untracked sync.local.json override. The same override can disable a
canonical skill with skills.<name>.enabled=false.
EOF
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

require_value() {
  local option="$1"
  local value="${2:-}"
  [[ -n "$value" ]] || die "$option requires a value"
}

while (($#)); do
  case "$1" in
    sync|doctor)
      command_name="$1"
      shift
      ;;
    --client)
      require_value "$1" "${2:-}"
      IFS=',' read -r -a split_clients <<<"$2"
      requested_clients+=("${split_clients[@]}")
      shift 2
      ;;
    --dry-run)
      dry_run=true
      shift
      ;;
    --repair-links)
      repair_links=true
      shift
      ;;
    --scope)
      require_value "$1" "${2:-}"
      scope="$2"
      shift 2
      ;;
    --manifest)
      require_value "$1" "${2:-}"
      manifest_path="$2"
      shift 2
      ;;
    --local-config)
      require_value "$1" "${2:-}"
      local_config_path="$2"
      local_config_explicit=true
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown argument: $1"
      ;;
  esac
done

case "$scope" in
  all|skills|rules) ;;
  *) die "--scope must be one of: all, skills, rules" ;;
esac

manage_skills=false
manage_rules=false
[[ "$scope" == "all" || "$scope" == "skills" ]] && manage_skills=true
[[ "$scope" == "all" || "$scope" == "rules" ]] && manage_rules=true

[[ "$(uname -s)" == "Linux" ]] || die "this script is tested and supported on Linux only"
platform_name="linux"
command -v jq >/dev/null 2>&1 || die "jq is required"
command -v realpath >/dev/null 2>&1 || die "realpath is required"

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
repo_root="$(realpath -m -- "$script_dir/..")"
manifest_path="${manifest_path:-$repo_root/skills.manifest.json}"

expand_path() {
  local value="$1"
  local base="$2"
  case "$value" in
    "~")
      value="$HOME"
      ;;
    "~/"*)
      value="$HOME/${value:2}"
      ;;
    /*)
      ;;
    *)
      value="$base/$value"
      ;;
  esac
  if [[ "${3:-}" == target && -L "$value" ]]; then
    # Keep the final component visible for symlink checks.
    printf '%s/%s\n' "$(realpath -m -- "$(dirname -- "$value")")" "$(basename -- "$value")"
  else
    realpath -m -- "$value"
  fi
}

get_releases_root_from_source() {
  local src="$1"
  local leaf parent parent_leaf
  leaf="$(basename -- "$src")"
  parent="$(dirname -- "$src")"
  parent_leaf="$(basename -- "$parent")"
  if [[ "$parent_leaf" == "releases" && "$leaf" =~ ^[0-9a-fA-F]{7,40}(-[0-9a-fA-F]{8})?$ ]]; then
    printf '%s\n' "$parent"
  fi
}

if $local_config_explicit; then
  local_config_path="$(expand_path "$local_config_path" "$repo_root")"
  [[ -f "$local_config_path" ]] || die "specified local config does not exist: $local_config_path"
else
  local_config_path=""
  default_runtime_root="$(expand_path "~/.claude/skills-runtime" "$repo_root")"
  releases_root_from_repo="$(get_releases_root_from_source "$repo_root")"
  if [[ -n "$releases_root_from_repo" ]]; then
    inferred_runtime_root="$(dirname -- "$releases_root_from_repo")"
    if [[ -f "$inferred_runtime_root/sync.local.json" ]]; then
      local_config_path="$inferred_runtime_root/sync.local.json"
    fi
  fi
  if [[ -z "$local_config_path" && -f "$repo_root/sync.local.json" ]]; then
    local_config_path="$repo_root/sync.local.json"
  fi
  if [[ -z "$local_config_path" ]]; then
    is_foreign_runtime_root=false
    if [[ -n "$releases_root_from_repo" ]]; then
      inferred_runtime_root="$(dirname -- "$releases_root_from_repo")"
      if [[ "$inferred_runtime_root" != "$default_runtime_root" ]]; then
        is_foreign_runtime_root=true
      fi
    fi
    if ! $is_foreign_runtime_root && [[ -f "$default_runtime_root/sync.local.json" ]]; then
      local_config_path="$default_runtime_root/sync.local.json"
    fi
  fi
fi

[[ -f "$manifest_path" ]] || die "manifest not found: $manifest_path"
jq -e . "$manifest_path" >/dev/null || die "manifest is not valid JSON: $manifest_path"
[[ "$(jq -r '.version // empty' "$manifest_path")" == "1" ]] ||
  die "unsupported manifest version"
jq -e '.supported_platforms | index("linux") != null' "$manifest_path" >/dev/null ||
  die "manifest does not declare Linux support"

local_json="{}"
if [[ -n "$local_config_path" && -f "$local_config_path" ]]; then
  jq -e 'type == "object"' "$local_config_path" >/dev/null ||
    die "local config must be a valid JSON object: $local_config_path"
  local_json="$(<"$local_config_path")"
fi

assert_safe_client_root() {
  local client_root="$1"
  local source_root="$2"
  [[ "$client_root" != "/" ]] || die "refusing filesystem root as client root"
  [[ "$client_root" != "$(realpath -m -- "$HOME")" ]] ||
    die "refusing HOME itself as client root"
  [[ "$client_root" != "$source_root" && "$client_root" != "$source_root/"* ]] ||
    die "refusing client root inside source repository: $client_root"
}

normalize_link_target() {
  local link_path="$1"
  local raw_target
  raw_target="$(readlink -- "$link_path")"
  if [[ "$raw_target" == /* ]]; then
    realpath -m -- "$raw_target"
  else
    realpath -m -- "$(dirname -- "$link_path")/$raw_target"
  fi
}

normalize_machine_id() {
  local raw="$1"
  local normalized
  normalized="$(
    printf '%s' "$raw" |
      tr '[:upper:]' '[:lower:]' |
      sed -E 's/[^a-z0-9._-]+/-/g; s/^[-._]+//; s/[-._]+$//'
  )"
  [[ -n "$normalized" ]] || die "machine_id is empty after normalization"
  ((${#normalized} <= 64)) || die "machine_id must be 64 characters or fewer"
  printf '%s\n' "$normalized"
}

managed_begin_marker() {
  printf '<!-- BEGIN claude_skills:%s -->' "$1"
}

managed_end_marker() {
  printf '<!-- END claude_skills:%s -->' "$1"
}

count_marker_lines() {
  local path="$1"
  local marker="$2"
  awk -v marker="$marker" '
    {
      sub(/\r$/, "")
      if ($0 == marker) count += 1
    }
    END { print count + 0 }
  ' "$path"
}

normalize_text_file() {
  local input_path="$1"
  local output_path="$2"
  awk '
    {
      sub(/\r$/, "")
      lines[NR] = $0
    }
    END {
      last = NR
      while (last > 0 && lines[last] == "") last -= 1
      for (line_no = 1; line_no <= last; line_no += 1) print lines[line_no]
    }
  ' "$input_path" >"$output_path"
}

preferred_newline_name() {
  local path="$1"
  if [[ -f "$path" ]] && LC_ALL=C grep -q $'\r$' "$path"; then
    printf 'crlf\n'
  else
    printf 'lf\n'
  fi
}

render_managed_block() {
  local name="$1"
  local source_path="$2"
  local newline_name="$3"
  local output_path="$4"
  local newline=$'\n'
  [[ "$newline_name" == "crlf" ]] && newline=$'\r\n'

  : >"$output_path"
  printf '%s%s' "$(managed_begin_marker "$name")" "$newline" >>"$output_path"
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    printf '%s%s' "$line" "$newline" >>"$output_path"
  done <"$source_path"
  printf '%s' "$(managed_end_marker "$name")" >>"$output_path"
}

render_cursor_rule() {
  local name="$1"
  local source_path="$2"
  local description="$3"
  local newline_name="$4"
  local output_path="$5"
  local block_path="$6"
  local newline=$'\n'
  [[ "$newline_name" == "crlf" ]] && newline=$'\r\n'

  render_managed_block "$name" "$source_path" "$newline_name" "$block_path"
  {
    printf '%s' "---${newline}"
    printf '%s' "description: ${description}${newline}"
    printf '%s' "alwaysApply: true${newline}"
    printf '%s' "---${newline}"
    cat -- "$block_path"
    printf '%s' "$newline"
  } >"$output_path"
}

antigravity_header() {
  local description="$1" part="$2" total="$3" newline="$4"
  printf '%s' "---${newline}trigger: always_on${newline}description: \"${description} (part ${part}/${total})\"${newline}---${newline}"
}

render_antigravity_rule_shard() {
  local name="$1"
  local source_path="$2"
  local description="$3"
  local part_num="$4"
  local total_parts="$5"
  local newline_name="$6"
  local output_path="$7"
  local block_path="$8"
  local newline=$'\n'
  [[ "$newline_name" == "crlf" ]] && newline=$'\r\n'

  render_managed_block "$name" "$source_path" "$newline_name" "$block_path"
  {
    antigravity_header "$description" "$part_num" "$total_parts" "$newline"
    cat -- "$block_path"
    printf '%s' "$newline"
  } >"$output_path"
}

assert_source_marker_hygiene() {
  local name="$1"
  local source_path="$2"
  local legacy_names_csv="$3"
  local begin_marker end_marker legacy_name leg_begin leg_end
  local -a legacy_name_arr=()

  begin_marker="$(managed_begin_marker "$name")"
  end_marker="$(managed_end_marker "$name")"
  [[ "$(count_marker_lines "$source_path" "$begin_marker")" == "0" ]] ||
    die "managed rule source contains its own begin marker: $name"
  [[ "$(count_marker_lines "$source_path" "$end_marker")" == "0" ]] ||
    die "managed rule source contains its own end marker: $name"

  if [[ -n "$legacy_names_csv" ]]; then
    IFS=',' read -r -a legacy_name_arr <<<"$legacy_names_csv"
    for legacy_name in "${legacy_name_arr[@]}"; do
      [[ -n "$legacy_name" ]] || continue
      leg_begin="$(managed_begin_marker "$legacy_name")"
      leg_end="$(managed_end_marker "$legacy_name")"
      [[ "$(count_marker_lines "$source_path" "$leg_begin")" == "0" ]] ||
        die "managed rule source contains legacy begin marker: $name -> $legacy_name"
      [[ "$(count_marker_lines "$source_path" "$leg_end")" == "0" ]] ||
        die "managed rule source contains legacy end marker: $name -> $legacy_name"
    done
  fi
}

compute_antigravity_shards_json() {
  local name="$1"
  local source_path="$2"
  local max_shard_bytes="$3"
  local hard_limit_bytes=24000 header_bytes
  if [[ "$5" == local ]]; then
    header_bytes="$(antigravity_header "$4" 99 99 $'\r\n' | wc -c)"
    hard_limit_bytes=$((hard_limit_bytes - header_bytes))
  fi

  [[ "$max_shard_bytes" =~ ^[0-9]+$ ]] ||
    die "invalid max_shard_bytes ($max_shard_bytes) for $name"
  ((max_shard_bytes >= 200 && max_shard_bytes < hard_limit_bytes)) ||
    die "invalid max_shard_bytes ($max_shard_bytes) for $name: must be between 200 and $((hard_limit_bytes - 1))"

  jq -Rs \
    --arg name "$name" \
    --argjson max_bytes "$max_shard_bytes" \
    --argjson hard_limit "$hard_limit_bytes" '
    def block_bytes($body):
      ("<!-- BEGIN claude_skills:" + $name + " -->\r\n" +
       ($body | sub("\n+$"; "") | gsub("\n"; "\r\n")) +
       "\r\n<!-- END claude_skills:" + $name + " -->\r\n") | utf8bytelength;

    (gsub("\r\n"; "\n") | gsub("\r"; "\n") | sub("\n+$"; "")) as $norm |
    if ($norm | length) == 0 then error("managed rule source is empty") else . end |
    (
      reduce ($norm | split("\n")[]) as $line (
        {sections: [], cur: [], in_fence: false, f_char: "", f_len: 0};
        ([ $line | capture("^[ \t]*(?<m>`{3,}|~{3,})") ][0]) as $fm |
        if $fm != null then
          ($fm.m | .[0:1]) as $mc |
          ($fm.m | length) as $ml |
          (if (.in_fence | not) then
            .in_fence = true | .f_char = $mc | .f_len = $ml
          elif ($mc == .f_char and $ml >= .f_len) then
            .in_fence = false
          else . end) |
          .cur += [$line]
        elif ((.in_fence | not) and ($line | startswith("## ")) and ((.cur | length) > 0)) then
          .sections += [(.cur | join("\n"))] |
          .cur = [$line]
        else
          .cur += [$line]
        end
      ) |
      if ((.cur | length) > 0) then .sections + [(.cur | join("\n"))] else .sections end
    ) as $sections |
    (
      reduce $sections[] as $sec (
        {shards: [], buf: ""};
        (block_bytes($sec)) as $single |
        if $single >= $hard_limit then
          error("single section in managed rule " + $name + " expands to " + ($single | tostring) + " bytes (>= " + ($hard_limit | tostring) + ")")
        elif (.buf == "") then
          .buf = $sec
        else
          (.buf + "\n" + $sec) as $cand |
          if (block_bytes($cand) <= $max_bytes) then
            .buf = $cand
          else
            .shards += [(.buf | sub("\n+$"; ""))] |
            .buf = $sec
          end
        end
      ) |
      if (.buf != "") then .shards + [(.buf | sub("\n+$"; ""))] else .shards end
    ) as $shards |
    if (($shards | length) == 0 or ($shards | length) > 99) then
      error("unexpected Antigravity shard count")
    else
      $shards
    end
  ' "$source_path"
}

inspect_antigravity_rule_shard() {
  local name="$1"
  local target_path="$2"
  local shard_source_path="$3"
  local description="$4"
  local part_num="$5"
  local total_parts="$6"
  local allowed_names_csv="$7"
  local scratch_dir expected_path expected_block normalized_existing normalized_expected
  local marker_name m_begin m_end b_count e_count b_line e_line
  local has_malformed=false valid_count=0 matched_name=""
  local -a marker_arr=()
  local -A checked_markers=()

  if [[ ! -e "$target_path" && ! -L "$target_path" ]]; then
    printf 'MissingFile\n'
    return
  fi
  if [[ -L "$target_path" || -d "$target_path" || ! -f "$target_path" ]]; then
    printf 'UnsafeTarget\n'
    return
  fi

  scratch_dir="$(mktemp -d)"
  expected_path="$scratch_dir/expected"
  expected_block="$scratch_dir/block"
  normalized_existing="$scratch_dir/existing.norm"
  normalized_expected="$scratch_dir/expected.norm"
  render_antigravity_rule_shard "$name" "$shard_source_path" "$description" "$part_num" "$total_parts" \
    "$(preferred_newline_name "$target_path")" "$expected_path" "$expected_block"
  normalize_text_file "$target_path" "$normalized_existing"
  normalize_text_file "$expected_path" "$normalized_expected"
  if cmp -s -- "$normalized_existing" "$normalized_expected"; then
    rm -rf -- "$scratch_dir"
    printf 'Current\n'
    return
  fi
  rm -rf -- "$scratch_dir"

  if [[ -n "$allowed_names_csv" ]]; then
    IFS=',' read -r -a marker_arr <<<"$allowed_names_csv"
    for marker_name in "${marker_arr[@]}"; do
      [[ -n "$marker_name" ]] || continue
      [[ -z "${checked_markers[$marker_name]+x}" ]] || continue
      checked_markers["$marker_name"]=1
      m_begin="$(managed_begin_marker "$marker_name")"
      m_end="$(managed_end_marker "$marker_name")"
      b_count="$(count_marker_lines "$target_path" "$m_begin")"
      e_count="$(count_marker_lines "$target_path" "$m_end")"
      if [[ "$b_count" == "0" && "$e_count" == "0" ]]; then
        continue
      fi
      if [[ "$b_count" == "1" && "$e_count" == "1" ]]; then
        b_line="$(LC_ALL=C grep -nFx -- "$m_begin" <(sed 's/\r$//' "$target_path") | cut -d: -f1)"
        e_line="$(LC_ALL=C grep -nFx -- "$m_end" <(sed 's/\r$//' "$target_path") | cut -d: -f1)"
        if [[ -n "$b_line" && -n "$e_line" && "$b_line" -lt "$e_line" ]]; then
          valid_count=$((valid_count + 1))
          matched_name="$marker_name"
        else
          has_malformed=true
        fi
      else
        has_malformed=true
      fi
    done
  fi

  if $has_malformed || ((valid_count > 1)); then
    printf 'Malformed\n'
  elif ((valid_count == 1)); then
    if [[ "$matched_name" == "$name" ]]; then
      printf 'Stale\n'
    else
      printf 'Legacy\n'
    fi
  else
    printf 'UnmanagedFile\n'
  fi
}

inspect_managed_rule() {
  local name="$1"
  local mode="$2"
  local target_path="$3"
  local source_path="$4"
  local description="$5"
  local legacy_exact="$6"
  local legacy_names_csv="$7"
  local begin_marker end_marker begin_count end_count begin_line end_line
  local scratch_dir expected_path expected_block normalized_existing normalized_expected
  local legacy_name leg_begin leg_end leg_begin_count leg_end_count leg_begin_line leg_end_line
  local has_any_legacy=false has_malformed_legacy=false valid_legacy_count=0 matched_legacy_name=""
  local -a legacy_name_arr=()

  assert_source_marker_hygiene "$name" "$source_path" "$legacy_names_csv"
  begin_marker="$(managed_begin_marker "$name")"
  end_marker="$(managed_end_marker "$name")"
  if [[ -n "$legacy_names_csv" ]]; then
    IFS=',' read -r -a legacy_name_arr <<<"$legacy_names_csv"
  fi

  if [[ ! -e "$target_path" && ! -L "$target_path" ]]; then
    printf 'MissingFile\n'
    return
  fi
  if [[ -L "$target_path" || -d "$target_path" || ! -f "$target_path" ]]; then
    printf 'UnsafeTarget\n'
    return
  fi

  begin_count="$(count_marker_lines "$target_path" "$begin_marker")"
  end_count="$(count_marker_lines "$target_path" "$end_marker")"

  if [[ "$mode" == "cursor_mdc" ]]; then
    scratch_dir="$(mktemp -d)"
    expected_path="$scratch_dir/expected"
    expected_block="$scratch_dir/block"
    normalized_existing="$scratch_dir/existing.norm"
    normalized_expected="$scratch_dir/expected.norm"
    render_cursor_rule "$name" "$source_path" "$description" "$(preferred_newline_name "$target_path")" \
      "$expected_path" "$expected_block"
    normalize_text_file "$target_path" "$normalized_existing"
    normalize_text_file "$expected_path" "$normalized_expected"
    if cmp -s -- "$normalized_existing" "$normalized_expected"; then
      rm -rf -- "$scratch_dir"
      printf 'Current\n'
      return
    fi
    rm -rf -- "$scratch_dir"
    if [[ "$begin_count" == "1" && "$end_count" == "1" ]]; then
      begin_line="$(LC_ALL=C grep -nFx -- "$begin_marker" <(sed 's/\r$//' "$target_path") | cut -d: -f1)"
      end_line="$(LC_ALL=C grep -nFx -- "$end_marker" <(sed 's/\r$//' "$target_path") | cut -d: -f1)"
      if [[ -n "$begin_line" && -n "$end_line" && "$begin_line" -lt "$end_line" ]]; then
        printf 'Stale\n'
      else
        printf 'Malformed\n'
      fi
    elif [[ "$begin_count" == "0" && "$end_count" == "0" ]]; then
      printf 'UnmanagedFile\n'
    else
      printf 'Malformed\n'
    fi
    return
  fi

  [[ "$mode" == "managed_block" ]] || die "unsupported managed rule mode: $mode"
  if [[ -n "$legacy_exact" ]]; then
    local legacy_actual
    legacy_actual="$(sed 's/\r$//' "$target_path")"
    if [[ "$legacy_actual" == "$legacy_exact" ]]; then
      printf 'Legacy\n'
      return
    fi
  fi

  if ((${#legacy_name_arr[@]})); then
    for legacy_name in "${legacy_name_arr[@]}"; do
      [[ -n "$legacy_name" ]] || continue
      leg_begin="$(managed_begin_marker "$legacy_name")"
      leg_end="$(managed_end_marker "$legacy_name")"
      leg_begin_count="$(count_marker_lines "$target_path" "$leg_begin")"
      leg_end_count="$(count_marker_lines "$target_path" "$leg_end")"
      if [[ "$leg_begin_count" == "0" && "$leg_end_count" == "0" ]]; then
        continue
      fi
      has_any_legacy=true
      if [[ "$leg_begin_count" == "1" && "$leg_end_count" == "1" ]]; then
        leg_begin_line="$(LC_ALL=C grep -nFx -- "$leg_begin" <(sed 's/\r$//' "$target_path") | cut -d: -f1)"
        leg_end_line="$(LC_ALL=C grep -nFx -- "$leg_end" <(sed 's/\r$//' "$target_path") | cut -d: -f1)"
        if [[ -n "$leg_begin_line" && -n "$leg_end_line" && "$leg_begin_line" -lt "$leg_end_line" ]]; then
          valid_legacy_count=$((valid_legacy_count + 1))
          matched_legacy_name="$legacy_name"
        else
          has_malformed_legacy=true
        fi
      else
        has_malformed_legacy=true
      fi
    done
  fi

  if [[ "$begin_count" == "0" && "$end_count" == "0" ]]; then
    if $has_malformed_legacy || ((valid_legacy_count > 1)); then
      printf 'Malformed\n'
      return
    fi
    if ((valid_legacy_count == 1)); then
      printf 'LegacyBlock:%s\n' "$matched_legacy_name"
      return
    fi
    printf 'Unmanaged\n'
    return
  fi

  if $has_any_legacy; then
    printf 'Malformed\n'
    return
  fi

  if [[ "$begin_count" != "1" || "$end_count" != "1" ]]; then
    printf 'Malformed\n'
    return
  fi

  begin_line="$(LC_ALL=C grep -nFx -- "$begin_marker" <(sed 's/\r$//' "$target_path") | cut -d: -f1)"
  end_line="$(LC_ALL=C grep -nFx -- "$end_marker" <(sed 's/\r$//' "$target_path") | cut -d: -f1)"
  if [[ -z "$begin_line" || -z "$end_line" || "$begin_line" -ge "$end_line" ]]; then
    printf 'Malformed\n'
    return
  fi

  scratch_dir="$(mktemp -d)"
  expected_block="$scratch_dir/expected.block"
  normalized_existing="$scratch_dir/existing.norm"
  normalized_expected="$scratch_dir/expected.norm"
  render_managed_block "$name" "$source_path" "$(preferred_newline_name "$target_path")" \
    "$expected_block"
  sed -n "${begin_line},${end_line}p" "$target_path" >"$scratch_dir/current.block"
  normalize_text_file "$scratch_dir/current.block" "$normalized_existing"
  normalize_text_file "$expected_block" "$normalized_expected"
  if cmp -s -- "$normalized_existing" "$normalized_expected"; then
    rm -rf -- "$scratch_dir"
    printf 'Current\n'
  else
    rm -rf -- "$scratch_dir"
    printf 'Stale\n'
  fi
}

inspect_legacy_managed_file() {
  local legacy_path="$1"
  local allowed_names_csv="$2"
  local marker_name leg_begin leg_end leg_begin_count leg_end_count leg_begin_line leg_end_line
  local has_malformed=false valid_count=0
  local -a marker_name_arr=()
  local -A checked_markers=()

  if [[ ! -e "$legacy_path" && ! -L "$legacy_path" ]]; then
    printf 'Absent\n'
    return
  fi
  if [[ -L "$legacy_path" || -d "$legacy_path" || ! -f "$legacy_path" ]]; then
    printf 'LegacyUnmanagedSkipped\n'
    return
  fi

  if [[ -n "$allowed_names_csv" ]]; then
    IFS=',' read -r -a marker_name_arr <<<"$allowed_names_csv"
    for marker_name in "${marker_name_arr[@]}"; do
      [[ -n "$marker_name" ]] || continue
      [[ -z "${checked_markers[$marker_name]+x}" ]] || continue
      checked_markers["$marker_name"]=1
      leg_begin="$(managed_begin_marker "$marker_name")"
      leg_end="$(managed_end_marker "$marker_name")"
      leg_begin_count="$(count_marker_lines "$legacy_path" "$leg_begin")"
      leg_end_count="$(count_marker_lines "$legacy_path" "$leg_end")"
      if [[ "$leg_begin_count" == "0" && "$leg_end_count" == "0" ]]; then
        continue
      fi
      if [[ "$leg_begin_count" == "1" && "$leg_end_count" == "1" ]]; then
        leg_begin_line="$(LC_ALL=C grep -nFx -- "$leg_begin" <(sed 's/\r$//' "$legacy_path") | cut -d: -f1)"
        leg_end_line="$(LC_ALL=C grep -nFx -- "$leg_end" <(sed 's/\r$//' "$legacy_path") | cut -d: -f1)"
        if [[ -n "$leg_begin_line" && -n "$leg_end_line" && "$leg_begin_line" -lt "$leg_end_line" ]]; then
          valid_count=$((valid_count + 1))
        else
          has_malformed=true
        fi
      else
        has_malformed=true
      fi
    done
  fi

  if $has_malformed || ((valid_count > 1)); then
    printf 'Malformed\n'
  elif ((valid_count == 1)); then
    printf 'LegacyCleanup\n'
  else
    printf 'LegacyUnmanagedSkipped\n'
  fi
}

inspect_and_render_legacy_block_strip() {
  local legacy_path="$1"
  local allowed_names_csv="$2"
  local stripped_output_path="$3"
  local marker_name leg_begin leg_end leg_begin_count leg_end_count leg_begin_line leg_end_line
  local has_malformed=false valid_count=0 matched_begin="" matched_end="" newline_name last_byte
  local -a marker_name_arr=()
  local -A checked_markers=()

  if [[ ! -e "$legacy_path" && ! -L "$legacy_path" ]]; then
    printf 'Absent\n'
    return
  fi
  if [[ -L "$legacy_path" || -d "$legacy_path" || ! -f "$legacy_path" ]]; then
    printf 'LegacyUnmanagedSkipped\n'
    return
  fi

  if [[ -n "$allowed_names_csv" ]]; then
    IFS=',' read -r -a marker_name_arr <<<"$allowed_names_csv"
    for marker_name in "${marker_name_arr[@]}"; do
      [[ -n "$marker_name" ]] || continue
      [[ -z "${checked_markers[$marker_name]+x}" ]] || continue
      checked_markers["$marker_name"]=1
      leg_begin="$(managed_begin_marker "$marker_name")"
      leg_end="$(managed_end_marker "$marker_name")"
      leg_begin_count="$(count_marker_lines "$legacy_path" "$leg_begin")"
      leg_end_count="$(count_marker_lines "$legacy_path" "$leg_end")"
      if [[ "$leg_begin_count" == "0" && "$leg_end_count" == "0" ]]; then
        continue
      fi
      if [[ "$leg_begin_count" == "1" && "$leg_end_count" == "1" ]]; then
        leg_begin_line="$(LC_ALL=C grep -nFx -- "$leg_begin" <(sed 's/\r$//' "$legacy_path") | cut -d: -f1)"
        leg_end_line="$(LC_ALL=C grep -nFx -- "$leg_end" <(sed 's/\r$//' "$legacy_path") | cut -d: -f1)"
        if [[ -n "$leg_begin_line" && -n "$leg_end_line" && "$leg_begin_line" -lt "$leg_end_line" ]]; then
          valid_count=$((valid_count + 1))
          matched_begin="$leg_begin"
          matched_end="$leg_end"
        else
          has_malformed=true
        fi
      else
        has_malformed=true
      fi
    done
  fi

  if $has_malformed || ((valid_count > 1)); then
    printf 'Malformed\n'
    return
  fi
  if ((valid_count == 0)); then
    printf 'Absent\n'
    return
  fi

  newline_name="$(preferred_newline_name "$legacy_path")"
  last_byte=""
  if [[ -s "$legacy_path" ]]; then
    last_byte="$(tail -c 1 -- "$legacy_path" | od -An -t u1 | tr -d '[:space:]')"
  fi

  local strip_kind
  strip_kind="$(
    awk -v begin="$matched_begin" -v end="$matched_end" -v nl_mode="$newline_name" -v last_b="$last_byte" -v out="$stripped_output_path" '
      BEGIN {
        eol = (nl_mode == "crlf") ? "\r\n" : "\n"
        b_idx = 0
        e_idx = 0
      }
      {
        line = $0
        sub(/\r$/, "", line)
        lines[NR] = line
        if (b_idx == 0 && line == begin) b_idx = NR
        else if (b_idx > 0 && e_idx == 0 && line == end) e_idx = NR
      }
      END {
        before_has = 0
        for (i = 1; i < b_idx; i++) {
          if (lines[i] ~ /[^[:space:]]/) { before_has = 1; break }
        }
        after_has = 0
        for (i = e_idx + 1; i <= NR; i++) {
          if (lines[i] ~ /[^[:space:]]/) { after_has = 1; break }
        }
        if (!before_has && !after_has) {
          print "LegacyCleanup"
          exit 0
        }
        last_before = b_idx - 1
        while (last_before >= 1 && lines[last_before] == "") last_before--
        first_after = e_idx + 1
        while (first_after <= NR && lines[first_after] == "") first_after++
        ended_with_nl = (last_b == "10")

        printf "" > out
        if (before_has && !after_has) {
          for (i = 1; i <= last_before; i++) printf "%s%s", lines[i], eol >> out
        } else if (!before_has && after_has) {
          for (i = first_after; i <= NR; i++) {
            if (i < NR || ended_with_nl) printf "%s%s", lines[i], eol >> out
            else printf "%s", lines[i] >> out
          }
        } else {
          for (i = 1; i <= last_before; i++) printf "%s%s", lines[i], eol >> out
          printf "%s", eol >> out
          for (i = first_after; i <= NR; i++) {
            if (i < NR || ended_with_nl) printf "%s%s", lines[i], eol >> out
            else printf "%s", lines[i] >> out
          }
        }
        close(out)
        print "LegacyBlockStrip"
      }
    ' "$legacy_path"
  )"
  printf '%s\n' "$strip_kind"
}

render_managed_rule_target() {
  local name="$1"
  local mode="$2"
  local state="$3"
  local target_path="$4"
  local source_path="$5"
  local description="$6"
  local output_path="$7"
  local part_num="${8:-1}"
  local total_parts="${9:-1}"
  local scratch_dir block_path newline_name begin_marker end_marker replace_begin replace_end legacy_name

  newline_name="$(preferred_newline_name "$target_path")"
  scratch_dir="$(dirname -- "$output_path")"
  block_path="$(mktemp "$scratch_dir/.managed-block.XXXXXX")"
  rule_temp_files+=("$block_path")
  begin_marker="$(managed_begin_marker "$name")"
  end_marker="$(managed_end_marker "$name")"

  if [[ "$mode" == "cursor_mdc" ]]; then
    render_cursor_rule "$name" "$source_path" "$description" "$newline_name" "$output_path" "$block_path"
    rm -f -- "$block_path"
    return
  fi

  if [[ "$mode" == "antigravity_rules_dir" ]]; then
    render_antigravity_rule_shard "$name" "$source_path" "$description" "$part_num" "$total_parts" \
      "$newline_name" "$output_path" "$block_path"
    rm -f -- "$block_path"
    return
  fi

  render_managed_block "$name" "$source_path" "$newline_name" "$block_path"
  local newline=$'\n'
  [[ "$newline_name" == crlf ]] && newline=$'\r\n'
  case "$state" in
    MissingFile|Legacy)
      cat -- "$block_path" >"$output_path"
      printf '%s' "$newline" >>"$output_path"
      ;;
    Unmanaged)
      cat -- "$target_path" >"$output_path"
      if [[ -s "$target_path" ]]; then
        local ending
        ending="$(tail -c 4 -- "$target_path"; printf .)"
        if [[ "$ending" != *"$newline$newline." ]]; then
          [[ "$ending" == *"$newline." ]] || printf '%s' "$newline" >>"$output_path"
          printf '%s' "$newline" >>"$output_path"
        fi
      fi
      cat -- "$block_path" >>"$output_path"
      printf '%s' "$newline" >>"$output_path"
      ;;
    Stale|LegacyBlock:*)
      if [[ "$state" == LegacyBlock:* ]]; then
        legacy_name="${state#LegacyBlock:}"
        replace_begin="$(managed_begin_marker "$legacy_name")"
        replace_end="$(managed_end_marker "$legacy_name")"
      else
        replace_begin="$begin_marker"
        replace_end="$end_marker"
      fi
      # Match whole marker lines and preserve both surrounding byte ranges, even without a final LF.
      local begin_line end_line
      begin_line="$(grep -nFx -- "$replace_begin" <(sed 's/\r$//' "$target_path") | cut -d: -f1)"
      end_line="$(grep -nFx -- "$replace_end" <(sed 's/\r$//' "$target_path") | cut -d: -f1)"
      {
        head -n "$((begin_line - 1))" -- "$target_path"
        cat -- "$block_path"
        sed -n "${end_line}s/^<!-- END claude_skills:[^ ]* -->//p" "$target_path"
        tail -n "+$((end_line + 1))" -- "$target_path"
      } >"$output_path"
      ;;
    *)
      die "cannot render managed rule state: $state"
      ;;
  esac
  rm -f -- "$block_path"
}

inspect_and_render_antigravity_skills_json() {
  local target_path="$1"
  local source_root_path="$2"
  local include_json="$3"
  local output_path="$4"

  if [[ ! -e "$target_path" && ! -L "$target_path" ]]; then
    jq -n --arg path "$source_root_path" --argjson include_only "$include_json" \
      '{entries: [{path: $path, include_only: $include_only}]}' >"$output_path"
    printf 'MissingFile\n'
    return
  fi
  if [[ -L "$target_path" || -d "$target_path" || ! -f "$target_path" ]]; then
    printf 'UnsafeTarget\n'
    return
  fi
  if ! jq -e 'type == "object" and ((.entries == null) or (.entries | type == "array"))' "$target_path" >/dev/null 2>&1; then
    printf 'Malformed\n'
    return
  fi

  local target_dir releases_root
  target_dir="$(dirname -- "$target_path")"
  releases_root="$(get_releases_root_from_source "$source_root_path")"
  local match_count=0
  local match_index=-1
  local idx=0
  while IFS= read -r entry_path; do
    if [[ -n "$entry_path" ]]; then
      local resolved_entry matched=false
      resolved_entry="$(expand_path "$entry_path" "$target_dir")"
      if [[ "$resolved_entry" == "$source_root_path" ]]; then
        matched=true
      elif [[ -n "$releases_root" ]]; then
        local entry_parent entry_leaf
        entry_parent="$(dirname -- "$resolved_entry")"
        entry_leaf="$(basename -- "$resolved_entry")"
        if [[ "$entry_parent" == "$releases_root" && "$entry_leaf" =~ ^[0-9a-fA-F]{7,40}(-[0-9a-fA-F]{8})?$ ]]; then
          matched=true
        fi
      fi
      if $matched; then
        match_count=$((match_count + 1))
        match_index=$idx
      fi
    fi
    idx=$((idx + 1))
  done < <(jq -r '(.entries // [])[] | if type == "object" and (.path | type == "string") then .path else "" end' "$target_path")

  if ((match_count > 1)); then
    printf 'DuplicateRepoEntry\n'
    return
  fi

  if ((match_count == 1)); then
    if jq -e \
      --argjson idx "$match_index" \
      --arg path "$source_root_path" \
      --argjson include_only "$include_json" \
      '.entries[$idx] == {path: $path, include_only: $include_only}' \
      "$target_path" >/dev/null 2>&1; then
      printf 'Current\n'
      return
    fi
    jq \
      --argjson idx "$match_index" \
      --arg path "$source_root_path" \
      --argjson include_only "$include_json" \
      '.entries[$idx] = {path: $path, include_only: $include_only}' \
      "$target_path" >"$output_path"
  else
    jq \
      --arg path "$source_root_path" \
      --argjson include_only "$include_json" \
      '.entries = ((.entries // []) + [{path: $path, include_only: $include_only}])' \
      "$target_path" >"$output_path"
  fi
  printf 'Stale\n'
}

source_root_value="$(jq -r '.source_root // "."' "$manifest_path")"
source_root="$(expand_path "$source_root_value" "$repo_root")"
machine_id_raw="$(
  jq -r --arg host "$(hostname -s)" '.machine_id // $host' <<<"$local_json"
)"
machine_id="$(normalize_machine_id "$machine_id_raw")"

mapfile -t manifest_clients < <(jq -r '.clients | keys[]' "$manifest_path")
# Only the override supplies private sources. Destinations and modes belong to the manifest.
local_rules='[]'
if $manage_rules && jq -e 'has("local_rules")' <<<"$local_json" >/dev/null; then
  local_rules="$(jq -ce --argjson cfg "$local_json" '
    (.local_rule_targets // []) as $templates |
    [$templates[].client] as $clients |
    [(.managed_rules // [])[] | .name, .legacy_names[]?] as $public |
    def subset($allowed):
      type == "array" and length > 0 and all(.[]; type == "string" and (. as $v | $allowed | index($v) != null));
    $cfg.local_rules |
    if type != "array" or (length != (map(.name) | unique | length)) then error("invalid or duplicate local_rules") else . end |
    map(
      if type != "object" or (.name | type != "string" or (test("^[a-z0-9][a-z0-9-]{0,43}\\z") | not)) or
         (.source | type != "string" or (test("\\S") | not) or test("[[:cntrl:]]")) or
         (has("enabled") and (.enabled | type != "boolean")) or
         (has("platforms") and (.platforms | subset(["windows","linux"]) | not)) or
         (has("targets") and (.targets | subset($clients) | not))
      then error("invalid local_rules entry") else . end |
      select(.enabled != false and ((.platforms // ["linux"]) | index("linux"))) |
      . as $entry | ("local-" + .name) as $id |
      if ($public | index($id)) != null or ($clients | length) == 0 then error("missing local_rule_targets or conflicting rule name") else . end |
      {name:$id, source:.source, platforms:["linux"], targets:[
        $templates[] | .client as $client | select(($entry.targets // $clients) | index($client)) |
        {client,mode,path:(.path | gsub("\\{name\\}"; $entry.name))}
      ]}
    )' "$manifest_path")" || die "invalid local_rules"
fi
selectable_clients=("${manifest_clients[@]}")
if jq -e 'any(.[].targets[]; .client=="claude")' <<<"$local_rules" >/dev/null; then
  selectable_clients+=("claude")
fi
declare -a selected_clients=()

if ((${#requested_clients[@]})); then
  for client in "${requested_clients[@]}"; do
    [[ -n "$client" ]] || continue
    selected_clients+=("$client")
  done
else
  for client in "${selectable_clients[@]}"; do
    enabled="$(
      jq -r \
        --arg client "$client" \
        --argjson local "$local_json" \
        'if $local.clients[$client].enabled != null
         then $local.clients[$client].enabled
         elif $client == "claude" then true
         else .clients[$client].enabled_by_default
         end' \
        "$manifest_path"
    )"
    [[ "$enabled" == "true" ]] && selected_clients+=("$client")
  done
fi

((${#selected_clients[@]})) || die "no clients are enabled or selected"

for client in "${selected_clients[@]}"; do
  printf '%s\n' "${selectable_clients[@]}" | grep -Fxq -- "$client" ||
    die "client is not declared in manifest: $client"
done

declare -a op_clients=()
declare -a op_roots=()
declare -a op_names=()
declare -a op_sources=()
declare -a op_targets=()
declare -a retirement_candidates=()
declare -a manifest_op_clients=()
declare -a manifest_op_targets=()
declare -a manifest_op_includes=()
declare -a antigravity_external_notes=()

if $manage_skills; then
retired_json="$(jq -c '.retired_skills // []' "$manifest_path")"
jq -e 'type == "array" and all(.[]; type == "string" and test("^[a-z0-9][a-z0-9-]{0,63}$"))' \
  <<<"$retired_json" >/dev/null || die "invalid retired skill names"
mapfile -t retired_skills < <(jq -r '.[]' <<<"$retired_json")
retirement_releases_root="$(get_releases_root_from_source "$source_root")"

for client in "${selected_clients[@]}"; do
  [[ "$client" != claude ]] || continue
  unix_link_type="$(jq -r --arg client "$client" '.clients[$client].unix_link_type' "$manifest_path")"
  [[ "$unix_link_type" == "symlink" || "$unix_link_type" == "antigravity_skills_json" ]] ||
    die "client declares unsupported unix_link_type: $client -> $unix_link_type"
done

declare -a entry_names=()
declare -a entry_rel_sources=()
declare -a entry_sources=()
declare -a entry_targets=()
declare -a entry_kinds=()
declare -a entry_inside_source_root=()
declare -A seen_names=()
declare -A canonical_skill_names=()

while IFS=$'\t' read -r name source targets platforms kind override_key; do
  [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,63}$ ]] || die "invalid skill or alias name: $name"
  [[ -z "${seen_names[$name]+x}" ]] || die "duplicate skill or alias name: $name"
  seen_names["$name"]=1
  if [[ "$kind" == "skill" ]]; then
    canonical_skill_names["$name"]=1
  else
    [[ -n "$override_key" ]] || die "alias must declare canonical: $name"
    [[ -n "${canonical_skill_names[$override_key]+x}" ]] ||
      die "alias canonical skill is not declared: $name -> $override_key"
  fi

  source_path="$(expand_path "$source" "$source_root")"
  [[ "$source_path" == "$source_root" || "$source_path" == "$source_root/"* ]] ||
    die "skill source escapes repository: $name -> $source_path"
  [[ -f "$source_path/SKILL.md" ]] ||
    die "skill source is missing SKILL.md: $name -> $source_path"

  [[ -n "$platforms" ]] || die "entry must declare at least one platform: $name"
  platform_selected=false
  IFS=',' read -r -a platform_values <<<"$platforms"
  for platform in "${platform_values[@]}"; do
    jq -e --arg platform "$platform" \
      '.supported_platforms | index($platform) != null' "$manifest_path" >/dev/null ||
      die "entry declares an unsupported platform: $name -> $platform"
    [[ "$platform" == "$platform_name" ]] && platform_selected=true
  done
  $platform_selected || continue

  enabled="$(
    jq -r \
      --arg skill "$override_key" \
      --argjson local "$local_json" \
      'if $local.skills[$skill].enabled == null
       then true
       else $local.skills[$skill].enabled
       end' \
      "$manifest_path"
  )"
  [[ "$enabled" == "true" ]] || continue

  entry_names+=("$name")
  entry_rel_sources+=("$source")
  entry_sources+=("$source_path")
  entry_targets+=("$targets")
  entry_kinds+=("$kind")
  entry_inside_source_root+=("true")
done < <(
  jq -r '
    (
      [.skills[] | {
        name: .name,
        source: .source,
        targets: .targets,
        platforms: .platforms,
        kind: "skill",
        override_key: .name
      }] +
      [(.aliases // [])[] | {
        name: .name,
        source: .source,
        targets: .targets,
        platforms: .platforms,
        kind: "alias",
        override_key: .canonical
      }]
    )[] |
    [.name, .source, (.targets | join(",")), (.platforms | join(",")), .kind, .override_key] |
    @tsv
  ' "$manifest_path"
)

declare -A snapshot_local_skills=()
if [[ -f "$source_root/.deploy-meta.json" ]]; then
  jq -e 'type == "object"' "$source_root/.deploy-meta.json" >/dev/null ||
    die "snapshot .deploy-meta.json is malformed: $source_root/.deploy-meta.json"
  while IFS= read -r meta_skill_name; do
    [[ -n "$meta_skill_name" ]] && snapshot_local_skills["$meta_skill_name"]=1
  done < <(jq -r '(.localSkills // [])[] | select(type == "string")' "$source_root/.deploy-meta.json")
fi

jq -e '(.local_skills == null) or (.local_skills | type == "array")' <<<"$local_json" >/dev/null ||
  die "local_skills in local config must be a JSON array"

if [[ "$(jq -r '(.local_skills // []) | length' <<<"$local_json")" -gt 0 ]]; then
  local_config_dir="$(dirname -- "$local_config_path")"
  declare -a pending_local_rows=()
  local_skill_count="$(jq -r '.local_skills | length' <<<"$local_json")"
  for ((ls_idx = 0; ls_idx < local_skill_count; ls_idx += 1)); do
    jq -e --argjson i "$ls_idx" '.local_skills[$i] | type == "object"' <<<"$local_json" >/dev/null ||
      die "each item in local_skills must be a JSON object"

    name="$(jq -r --argjson i "$ls_idx" 'if (.local_skills[$i].name | type) == "string" then .local_skills[$i].name else "" end' <<<"$local_json")"
    [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,63}$ ]] || die "invalid local skill name: $name"
    [[ -z "${seen_names[$name]+x}" ]] || die "duplicate local skill name or conflict with public manifest: $name"
    seen_names["$name"]=1
    canonical_skill_names["$name"]=1

    raw_source="$(jq -r --argjson i "$ls_idx" 'if (.local_skills[$i].source | type) == "string" then .local_skills[$i].source else "" end' <<<"$local_json")"
    [[ -n "${raw_source//[[:space:]]/}" ]] || die "local skill must declare a non-empty source: $name"

    jq -e --argjson i "$ls_idx" '
      (.local_skills[$i].platforms == null) or
      ((.local_skills[$i].platforms | type == "array") and (.local_skills[$i].platforms | length > 0) and all(.local_skills[$i].platforms[]; type == "string"))
    ' <<<"$local_json" >/dev/null ||
      die "local skill platforms must be a non-empty array of strings: $name"

    platforms="$(jq -r --argjson i "$ls_idx" '(.local_skills[$i].platforms // ["windows", "linux"]) | join(",")' <<<"$local_json")"
    platform_selected=false
    IFS=',' read -r -a platform_values <<<"$platforms"
    for platform in "${platform_values[@]}"; do
      jq -e --arg platform "$platform" \
        '.supported_platforms | index($platform) != null' "$manifest_path" >/dev/null ||
        die "local skill declares an unsupported platform: $name -> $platform"
      [[ "$platform" == "$platform_name" ]] && platform_selected=true
    done

    jq -e --argjson i "$ls_idx" '
      (.local_skills[$i].targets == null) or
      ((.local_skills[$i].targets | type == "array") and all(.local_skills[$i].targets[]; type == "string"))
    ' <<<"$local_json" >/dev/null ||
      die "local skill targets must be an array of strings: $name"

    targets="$(jq -r --argjson i "$ls_idx" '(.local_skills[$i].targets // ["cursor", "codex", "antigravity"]) | join(",")' <<<"$local_json")"
    if [[ -n "$targets" ]]; then
      IFS=',' read -r -a target_values <<<"$targets"
      for target_client in "${target_values[@]}"; do
        printf '%s\n' "${manifest_clients[@]}" | grep -Fxq -- "$target_client" ||
          die "local skill declares an undeclared target client: $name -> $target_client"
      done
    fi

    jq -e --argjson i "$ls_idx" '
      (.local_skills[$i].enabled == null) or (.local_skills[$i].enabled | type == "boolean")
    ' <<<"$local_json" >/dev/null ||
      die "local skill enabled must be a boolean: $name"

    entry_enabled="$(jq -r --argjson i "$ls_idx" 'if .local_skills[$i].enabled == null then true else .local_skills[$i].enabled end' <<<"$local_json")"
    override_enabled="$(
      jq -r \
        --arg skill "$name" \
        --argjson local "$local_json" \
        'if $local.skills[$skill].enabled == null
         then true
         else $local.skills[$skill].enabled
         end' \
        "$manifest_path"
    )"

    $platform_selected || continue
    [[ "$entry_enabled" == "true" && "$override_enabled" == "true" ]] || continue

    if [[ -n "${snapshot_local_skills[$name]+x}" && -f "$source_root/$name/SKILL.md" ]]; then
      effective_source_path="$source_root/$name"
      effective_rel="$name"
      inside_source_root="true"
    else
      expanded_local_source="$(expand_path "$raw_source" "$local_config_dir")"
      [[ -d "$expanded_local_source" ]] || die "local skill source directory not found: $name -> $expanded_local_source"
      [[ -f "$expanded_local_source/SKILL.md" ]] || die "local skill is missing SKILL.md: $name -> $expanded_local_source"
      effective_source_path="$expanded_local_source"
      if [[ "$effective_source_path" == "$source_root/"* ]]; then
        effective_rel="${effective_source_path#"$source_root/"}"
        inside_source_root="true"
      else
        effective_rel=""
        inside_source_root="false"
      fi
    fi

    pending_local_rows+=("${name}"$'\x1f'"${effective_rel}"$'\x1f'"${effective_source_path}"$'\x1f'"${targets}"$'\x1f'"${inside_source_root}")
  done

  if ((${#pending_local_rows[@]})); then
    while IFS=$'\x1f' read -r l_name l_rel l_src l_targets l_inside; do
      entry_names+=("$l_name")
      entry_rel_sources+=("$l_rel")
      entry_sources+=("$l_src")
      entry_targets+=("$l_targets")
      entry_kinds+=("local_skill")
      entry_inside_source_root+=("$l_inside")
    done < <(printf '%s\n' "${pending_local_rows[@]}" | LC_ALL=C sort -t $'\x1f' -k1,1)
  fi
fi

while IFS= read -r local_skill; do
  [[ -z "$local_skill" ]] && continue
  [[ -n "${canonical_skill_names[$local_skill]+x}" ]] ||
    jq -e --arg name "$local_skill" 'index($name) != null' <<<"$retired_json" >/dev/null ||
    die "local config references an undeclared skill: $local_skill"
done < <(jq -r '(.skills // {}) | keys[]' <<<"$local_json")

for client in "${selected_clients[@]}"; do
  [[ "$client" != claude ]] || continue
  root_value="$(
    jq -r \
      --arg client "$client" \
      --argjson local "$local_json" \
      'if ($local.clients[$client].root // "") != ""
       then $local.clients[$client].root
       else .clients[$client].root
       end' \
      "$manifest_path"
  )"
  client_root="$(expand_path "$root_value" "$repo_root")"
  assert_safe_client_root "$client_root" "$source_root"
  unix_link_type="$(jq -r --arg client "$client" '.clients[$client].unix_link_type' "$manifest_path")"

  if [[ "$unix_link_type" == "antigravity_skills_json" ]]; then
    declare -a client_rel_paths=()
    for index in "${!entry_names[@]}"; do
      IFS=',' read -r -a targets <<<"${entry_targets[$index]}"
      selected=false
      for target_client in "${targets[@]}"; do
        if [[ "$target_client" == "$client" ]]; then
          selected=true
          break
        fi
      done
      $selected || continue
      if [[ "${entry_inside_source_root[$index]}" != "true" || -z "${entry_rel_sources[$index]}" ]]; then
        antigravity_external_notes+=("[$client] skipped external local_skill '${entry_names[$index]}' outside source_root (${entry_sources[$index]})")
        continue
      fi
      rel="${entry_rel_sources[$index]}"
      already=false
      for existing_rel in "${client_rel_paths[@]}"; do
        [[ "$existing_rel" == "$rel" ]] && already=true && break
      done
      $already || client_rel_paths+=("$rel")
    done
    if ((${#client_rel_paths[@]})); then
      include_json="$(printf '%s\n' "${client_rel_paths[@]}" | jq -R . | jq -s .)"
    else
      include_json="[]"
    fi
    manifest_op_clients+=("$client")
    manifest_op_targets+=("$client_root")
    manifest_op_includes+=("$include_json")
    continue
  fi

  for name in "${retired_skills[@]}"; do
    retirement_candidates+=("$client_root/$name")
  done

  for index in "${!entry_names[@]}"; do
    IFS=',' read -r -a targets <<<"${entry_targets[$index]}"
    selected=false
    for target_client in "${targets[@]}"; do
      if [[ "$target_client" == "$client" ]]; then
        selected=true
        break
      fi
    done
    $selected || continue

    op_clients+=("$client")
    op_roots+=("$client_root")
    op_names+=("${entry_names[$index]}")
    op_sources+=("${entry_sources[$index]}")
    op_targets+=("$client_root/${entry_names[$index]}")
  done
done
fi

declare -a rule_names=()
declare -a rule_marker_names=()
declare -a rule_clients=()
declare -a rule_modes=()
declare -a rule_sources=()
declare -a rule_descriptions=()
declare -a rule_targets=()
declare -a rule_legacy=()
declare -a rule_states=()
declare -a rule_part_nums=()
declare -a rule_total_parts=()
declare -a legacy_cleanup_names=()
declare -a legacy_cleanup_clients=()
declare -a legacy_cleanup_targets=()
declare -a legacy_cleanup_states=()
declare -a legacy_cleanup_staged=()
declare -A seen_rule_targets=() block_indices=() staged_blocks=() local_sources=()

assert_separate_blocks() {
  awk '
    /^<!-- (BEGIN|END) claude_skills:[^ ]+ -->\r?$/ {
      if ($2 == "BEGIN" && !opened && !seen[$3]++) opened=$3
      else if ($2 == "END" && opened == $3) opened=""
      else exit 1
    }
    END { if (opened) exit 1 }
  ' "$1" || die "malformed or overlapping managed blocks in $1"
}

declare -a rule_temp_files=()
cleanup_temp_files() {
  for tmp_file in "${rule_temp_files[@]}"; do
    rm -f -- "$tmp_file"
  done
}
trap cleanup_temp_files EXIT

if $manage_rules; then
  jq -e '
    all((.managed_rules // [])[];
      ((.legacy_names == null) or ((.legacy_names | type == "array") and all(.legacy_names[]; type == "string"))) and
      all((.targets // [])[];
        ((.legacy_paths == null) or ((.legacy_paths | type == "array") and all(.legacy_paths[]; type == "string"))) and
        ((.legacy_block_paths == null) or ((.legacy_block_paths | type == "array") and all(.legacy_block_paths[]; type == "string"))) and
        ((.file_prefix == null) or (.file_prefix | type == "string")) and
        ((.max_shard_bytes == null) or (.max_shard_bytes | type == "number"))
      )
    )
  ' "$manifest_path" >/dev/null ||
    die "managed_rules target fields (legacy_names/legacy_paths/legacy_block_paths/file_prefix/max_shard_bytes) have invalid types"

  rule_rows="$(
    jq -r --argjson private "$local_rules" '
      (((.managed_rules // [])[] | ["public", .]), ($private[] | ["local", .])) |
      .[0] as $origin | .[1] as $rule |
      $rule.targets[] |
      [
        $origin, $rule.name,
        $rule.source,
        ($rule.platforms | join(",")),
        (($rule.legacy_names // []) | join(",")),
        .client,
        .path,
        .mode,
        (.legacy_exact_content // ""),
        (.file_prefix // ""),
        (if .max_shard_bytes == null then "" else (.max_shard_bytes | tostring) end),
        ((.legacy_paths // []) | join(",")),
        ((.legacy_block_paths // []) | join(","))
      ] |
      join("\u001f")
    ' "$manifest_path"
  )" || die "cannot enumerate rule targets"

  while IFS=$'\x1f' read -r origin rule_name rule_source rule_platforms rule_legacy_names target_client target_value rule_mode legacy_exact file_prefix max_shard_bytes legacy_paths_csv legacy_block_paths_csv; do
    [[ -n "$rule_name" ]] || continue
    [[ "$rule_name" =~ ^[a-z0-9][a-z0-9-]{0,63}$ ]] ||
      die "invalid managed rule name: $rule_name"
    if [[ -n "$rule_legacy_names" ]]; then
      IFS=',' read -r -a validated_legacy_names <<<"$rule_legacy_names"
      for ln in "${validated_legacy_names[@]}"; do
        [[ "$ln" =~ ^[a-z0-9][a-z0-9-]{0,63}$ ]] ||
          die "invalid managed rule legacy_name: $rule_name -> $ln"
        [[ "$ln" != "$rule_name" ]] ||
          die "managed rule legacy_name must differ from current name: $rule_name"
      done
    fi
    printf '%s\n' "${selectable_clients[@]}" | grep -Fxq -- "$target_client" ||
      die "managed rule target client is not declared: $rule_name -> $target_client"

    client_selected=false
    for selected_client in "${selected_clients[@]}"; do
      [[ "$selected_client" == "$target_client" ]] && client_selected=true
    done
    $client_selected || continue

    [[ -n "$rule_platforms" ]] || die "managed rule must declare at least one platform: $rule_name"
    platform_selected=false
    IFS=',' read -r -a rule_platform_values <<<"$rule_platforms"
    for platform in "${rule_platform_values[@]}"; do
      jq -e --arg platform "$platform" \
        '.supported_platforms | index($platform) != null' "$manifest_path" >/dev/null ||
        die "managed rule declares an unsupported platform: $rule_name -> $platform"
      [[ "$platform" == "$platform_name" ]] && platform_selected=true
    done
    $platform_selected || continue

    [[ "$rule_mode" == "managed_block" || "$rule_mode" == "cursor_mdc" || "$rule_mode" == "antigravity_rules_dir" ]] ||
      die "unsupported managed rule mode: $rule_name -> $rule_mode"
    if [[ "$origin" == local ]]; then
      source_file="$(expand_path "$rule_source" "$(dirname -- "$local_config_path")")"
      [[ "$source_file" != "$source_root/"* && -f "$source_file" ]] ||
        die "local rule requires a file outside the repository: $rule_name"
      if [[ -z "${local_sources[$rule_name]+x}" ]]; then
        # Snapshot once so a concurrent edit cannot split a run across two versions.
        snapshot="$(mktemp)"
        rule_temp_files+=("$snapshot")
        jq -Rrs 'sub("^\uFEFF"; "") | gsub("\r\n?"; "\n") | sub("\n+$"; "") |
          if (test("\\S") | not) or test("<!-- (BEGIN|END) claude_skills:"; "i") or (index("\u0000") != null)
          then error("empty local rule or reserved managed markers") else . end' "$source_file" >"$snapshot"
        local_sources[$rule_name]="$snapshot"
      fi
      rule_source_path="${local_sources[$rule_name]}"
      rule_source="Local rules generated by claude_skills ($rule_name)"
    else
      rule_source_path="$(expand_path "$rule_source" "$source_root")"
      [[ "$rule_source_path" == "$source_root/"* ]] ||
        die "managed rule source escapes repository: $rule_name -> $rule_source_path"
      [[ -f "$rule_source_path" ]] ||
        die "managed rule source not found: $rule_name -> $rule_source_path"
      rule_source="Global rules generated from claude_skills/$rule_source"
    fi

    rule_target_path="$(expand_path "$target_value" "$repo_root" target)"
    if [[ "$origin" == local && "$rule_target_path" == "$source_file" ]]; then
      die "local rule source is also a target: $rule_target_path"
    fi
    [[ "$rule_target_path" != "$source_root" && "$rule_target_path" != "$source_root/"* ]] ||
      die "refusing to manage a rule target inside the source repository: $rule_target_path"

    allowed_markers_csv="$rule_name"
    if [[ -n "$rule_legacy_names" ]]; then
      allowed_markers_csv="${rule_name},${rule_legacy_names}"
    fi

    declare -a target_protected_paths=("$rule_target_path")

    if [[ "$rule_mode" == "antigravity_rules_dir" ]]; then
      assert_source_marker_hygiene "$rule_name" "$rule_source_path" "$rule_legacy_names"
      if [[ -z "${file_prefix//[[:space:]]/}" ]]; then
        file_prefix="claude-skills-${rule_name}"
      fi
      [[ "$file_prefix" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] ||
        die "invalid Antigravity rule file_prefix: $file_prefix"
      [[ -n "$max_shard_bytes" ]] || max_shard_bytes="18000"

      dir_prefix_key="${rule_target_path}::${file_prefix}"
      [[ -z "${seen_rule_targets[$dir_prefix_key]+x}" ]] ||
        die "duplicate Antigravity rules dir + file_prefix target: $rule_target_path ($file_prefix)"
      seen_rule_targets["$dir_prefix_key"]=1

      if [[ -L "$rule_target_path" || ( -e "$rule_target_path" && ! -d "$rule_target_path" ) ]]; then
        rule_names+=("$rule_name")
        rule_marker_names+=("$rule_name")
        rule_clients+=("$target_client")
        rule_modes+=("$rule_mode")
        rule_sources+=("$rule_source_path")
        rule_descriptions+=("$rule_source")
        rule_targets+=("$rule_target_path")
        rule_legacy+=("")
        rule_states+=("UnsafeTarget")
        rule_part_nums+=("1")
        rule_total_parts+=("1")
      else
        shards_json="$(compute_antigravity_shards_json "$rule_name" "$rule_source_path" "$max_shard_bytes" "$rule_source" "$origin")"
        total_shards="$(jq 'length' <<<"$shards_json")"
        total_label="$(printf '%02d' "$total_shards")"
        declare -A desired_shard_names=()

        for ((s_idx = 0; s_idx < total_shards; s_idx += 1)); do
          part_num=$((s_idx + 1))
          part_label="$(printf '%02d' "$part_num")"
          shard_filename="${file_prefix}-${part_label}.md"
          desired_shard_names["$shard_filename"]=1
          shard_target_path="${rule_target_path}/${shard_filename}"
          [[ -z "${seen_rule_targets[$shard_target_path]+x}" ]] ||
            die "duplicate managed rule target path: $shard_target_path"
          seen_rule_targets["$shard_target_path"]=1
          target_protected_paths+=("$shard_target_path")

          shard_tmp="$(mktemp)"
          rule_temp_files+=("$shard_tmp")
          jq -r --argjson i "$s_idx" '.[$i]' <<<"$shards_json" >"$shard_tmp"

          shard_state="$(inspect_antigravity_rule_shard "$rule_name" "$shard_target_path" "$shard_tmp" \
            "$rule_source" "$part_num" "$total_shards" "$allowed_markers_csv")"

          rule_names+=("${rule_name}[${part_label}/${total_label}]")
          rule_marker_names+=("$rule_name")
          rule_clients+=("$target_client")
          rule_modes+=("$rule_mode")
          rule_sources+=("$shard_tmp")
          rule_descriptions+=("$rule_source")
          rule_targets+=("$shard_target_path")
          rule_legacy+=("")
          rule_states+=("$shard_state")
          rule_part_nums+=("$part_num")
          rule_total_parts+=("$total_shards")
        done

        if [[ -d "$rule_target_path" ]]; then
          while IFS= read -r existing_child; do
            [[ -n "$existing_child" ]] || continue
            child_base="$(basename -- "$existing_child")"
            [[ "$child_base" =~ ^${file_prefix}-[0-9]+\.md$ ]] || continue
            [[ -z "${desired_shard_names[$child_base]+x}" ]] || continue
            extra_state="$(inspect_legacy_managed_file "$existing_child" "$allowed_markers_csv")"
            if [[ "$extra_state" != "Absent" ]]; then
              legacy_cleanup_names+=("$rule_name")
              legacy_cleanup_clients+=("$target_client")
              legacy_cleanup_targets+=("$existing_child")
              legacy_cleanup_states+=("$extra_state")
              legacy_cleanup_staged+=("")
            fi
          done < <(find "$rule_target_path" -mindepth 1 -maxdepth 1 | LC_ALL=C sort)
        fi
        unset desired_shard_names
      fi
    else
      previous="${block_indices[$rule_target_path]:-}"
      input="$rule_target_path"
      if [[ -n "${seen_rule_targets[$rule_target_path]+x}" ]]; then
        [[ "$origin" == local && "$rule_mode" == managed_block && -n "$previous" &&
           "${rule_clients[$previous]}" == "$target_client" ]] || die "duplicate managed rule target path: $rule_target_path"
        case "${rule_states[$previous]}" in UnsafeTarget|Malformed|UnmanagedFile) continue ;; esac
        input="${staged_blocks[$rule_target_path]:-$rule_target_path}"
      elif [[ "$local_rules" != '[]' && "$rule_mode" == managed_block && -f "$input" && ! -L "$input" ]]; then
        assert_separate_blocks "$input"
      fi
      seen_rule_targets["$rule_target_path"]=1
      rule_state="$(inspect_managed_rule "$rule_name" "$rule_mode" "$input" \
        "$rule_source_path" "$rule_source" "$legacy_exact" "$rule_legacy_names")"

      if [[ "$local_rules" != '[]' && "$rule_mode" == managed_block ]]; then
        # Compose all blocks against the planned file, then commit it once after preflight.
        case "$rule_state" in
          MissingFile|Legacy|LegacyBlock:*|Unmanaged|Stale)
            staged="$(mktemp)"
            rule_temp_files+=("$staged")
            render_managed_rule_target "$rule_name" "$rule_mode" "$rule_state" "$input" "$rule_source_path" "$rule_source" "$staged"
            staged_blocks["$rule_target_path"]="$staged"
            ;;
        esac
        if [[ -n "$previous" ]]; then
          rule_names[$previous]+=" + $rule_name"
          if [[ "$rule_state" != Current ]]; then rule_states[$previous]="$rule_state"; fi
          continue
        fi
        block_indices["$rule_target_path"]="${#rule_names[@]}"
      fi

      rule_names+=("$rule_name")
      rule_marker_names+=("$rule_name")
      rule_clients+=("$target_client")
      rule_modes+=("$rule_mode")
      rule_sources+=("$rule_source_path")
      rule_descriptions+=("$rule_source")
      rule_targets+=("$rule_target_path")
      rule_legacy+=("$legacy_exact")
      rule_states+=("$rule_state")
      rule_part_nums+=("1")
      rule_total_parts+=("1")
    fi

    if [[ -n "$legacy_paths_csv" ]]; then
      declare -A seen_legacy_paths=()
      IFS=',' read -r -a legacy_path_values <<<"$legacy_paths_csv"
      for raw_legacy_path in "${legacy_path_values[@]}"; do
        [[ -n "${raw_legacy_path//[[:space:]]/}" ]] ||
          die "managed rule target legacy_paths contains empty path: $rule_name -> $target_client"
        expanded_legacy_path="$(expand_path "$raw_legacy_path" "$repo_root")"
        [[ "$expanded_legacy_path" != "$source_root" && "$expanded_legacy_path" != "$source_root/"* ]] ||
          die "refusing to inspect legacy rule path inside the source repository: $expanded_legacy_path"
        for prot_p in "${target_protected_paths[@]}"; do
          [[ "$expanded_legacy_path" != "$prot_p" ]] ||
            die "legacy rule path must differ from target path: $expanded_legacy_path"
        done
        [[ -z "${seen_legacy_paths[$expanded_legacy_path]+x}" ]] || continue
        seen_legacy_paths["$expanded_legacy_path"]=1
        legacy_state="$(inspect_legacy_managed_file "$expanded_legacy_path" "$allowed_markers_csv")"
        if [[ "$legacy_state" != "Absent" ]]; then
          legacy_cleanup_names+=("$rule_name")
          legacy_cleanup_clients+=("$target_client")
          legacy_cleanup_targets+=("$expanded_legacy_path")
          legacy_cleanup_states+=("$legacy_state")
          legacy_cleanup_staged+=("")
        fi
      done
      unset seen_legacy_paths
    fi

    if [[ -n "$legacy_block_paths_csv" ]]; then
      declare -A seen_legacy_block_paths=()
      IFS=',' read -r -a legacy_block_path_values <<<"$legacy_block_paths_csv"
      for raw_lb_path in "${legacy_block_path_values[@]}"; do
        [[ -n "${raw_lb_path//[[:space:]]/}" ]] ||
          die "managed rule target legacy_block_paths contains empty path: $rule_name -> $target_client"
        expanded_lb_path="$(expand_path "$raw_lb_path" "$repo_root")"
        [[ "$expanded_lb_path" != "$source_root" && "$expanded_lb_path" != "$source_root/"* ]] ||
          die "refusing to inspect legacy block rule path inside the source repository: $expanded_lb_path"
        for prot_p in "${target_protected_paths[@]}"; do
          [[ "$expanded_lb_path" != "$prot_p" ]] ||
            die "legacy block rule path must differ from target path: $expanded_lb_path"
        done
        [[ -z "${seen_legacy_block_paths[$expanded_lb_path]+x}" ]] || continue
        seen_legacy_block_paths["$expanded_lb_path"]=1
        stripped_tmp="$(mktemp)"
        rule_temp_files+=("$stripped_tmp")
        lb_state="$(inspect_and_render_legacy_block_strip "$expanded_lb_path" "$allowed_markers_csv" "$stripped_tmp")"
        if [[ "$lb_state" != "Absent" ]]; then
          legacy_cleanup_names+=("$rule_name")
          legacy_cleanup_clients+=("$target_client")
          legacy_cleanup_targets+=("$expanded_lb_path")
          legacy_cleanup_states+=("$lb_state")
          legacy_cleanup_staged+=("$stripped_tmp")
        fi
      done
      unset seen_legacy_block_paths
    fi
    unset target_protected_paths
  done <<<"$rule_rows"
fi

echo "machine_id: $machine_id"
echo "platform: $platform_name"
echo "command: $command_name"
echo "scope: $scope"
echo "clients: ${selected_clients[*]}"
echo "manifest: $manifest_path"
if [[ -n "$local_config_path" && -f "$local_config_path" ]]; then
  echo "local override: $local_config_path"
else
  echo "local override: not configured (using hostname and manifest defaults)"
fi
echo "---"

rule_changes=0
rule_ok=0
rule_conflicts=0
rule_missing_or_stale=0
preflight_rule_conflicts=0
if ((${#rule_states[@]})); then
  for state in "${rule_states[@]}"; do
    case "$state" in
      UnmanagedFile|Malformed|UnsafeTarget)
        preflight_rule_conflicts=$((preflight_rule_conflicts + 1))
        ;;
    esac
  done
fi
if ((${#legacy_cleanup_states[@]})); then
  for state in "${legacy_cleanup_states[@]}"; do
    case "$state" in
      UnmanagedFile|Malformed|UnsafeTarget)
        preflight_rule_conflicts=$((preflight_rule_conflicts + 1))
        ;;
    esac
  done
fi
block_rule_writes=false
if [[ "$command_name" == "sync" ]] && ! $dry_run && ((preflight_rule_conflicts > 0)); then
  block_rule_writes=true
fi

for index in "${!rule_names[@]}"; do
  number=$((index + 1))
  prefix="[$number/${#rule_names[@]}] [rule:${rule_clients[$index]}] ${rule_names[$index]}"
  state="${rule_states[$index]}"
  target_path="${rule_targets[$index]}"

  case "$state" in
    Current)
      echo "$prefix OK -> $target_path"
      rule_ok=$((rule_ok + 1))
      ;;
    MissingFile|Unmanaged|Legacy|LegacyBlock:*|Stale)
      display_state="${state%%:*}"
      [[ "$display_state" == "LegacyBlock" ]] && display_state="Legacy"
      if [[ "$command_name" == "doctor" ]]; then
        echo "$prefix ${display_state^^} -> $target_path"
        rule_missing_or_stale=$((rule_missing_or_stale + 1))
      elif $dry_run; then
        echo "$prefix would create/update -> $target_path"
        rule_changes=$((rule_changes + 1))
      elif $block_rule_writes; then
        echo "$prefix not updated because managed-rule preflight found a conflict"
      else
        target_parent="$(dirname -- "$target_path")"
        mkdir -p -- "$target_parent"
        temp_path="$(mktemp "$target_parent/.managed-rule.XXXXXX")"
        rule_temp_files+=("$temp_path")
        if [[ -n "${staged_blocks[$target_path]+x}" ]]; then
          cat -- "${staged_blocks[$target_path]}" >"$temp_path"
        else
          render_managed_rule_target \
            "${rule_marker_names[$index]}" \
            "${rule_modes[$index]}" \
            "$state" \
            "$target_path" \
            "${rule_sources[$index]}" \
            "${rule_descriptions[$index]}" \
            "$temp_path" \
            "${rule_part_nums[$index]}" \
            "${rule_total_parts[$index]}"
        fi
        if [[ -f "$target_path" ]]; then
          chmod --reference="$target_path" "$temp_path"
        fi
        mv -f -- "$temp_path" "$target_path"
        echo "$prefix created/updated -> $target_path"
        rule_changes=$((rule_changes + 1))
      fi
      ;;
    *)
      echo "$prefix CONFLICT: $state -> $target_path" >&2
      rule_conflicts=$((rule_conflicts + 1))
      ;;
  esac
done

for index in "${!legacy_cleanup_names[@]}"; do
  number=$((index + 1))
  prefix="[legacy $number/${#legacy_cleanup_names[@]}] [rule:${legacy_cleanup_clients[$index]}] ${legacy_cleanup_names[$index]}"
  state="${legacy_cleanup_states[$index]}"
  target_path="${legacy_cleanup_targets[$index]}"

  case "$state" in
    LegacyCleanup)
      if [[ "$command_name" == "doctor" ]]; then
        echo "$prefix LEGACYCLEANUP -> $target_path"
        rule_missing_or_stale=$((rule_missing_or_stale + 1))
      elif $dry_run; then
        echo "$prefix would remove legacy managed file -> $target_path"
        rule_changes=$((rule_changes + 1))
      elif $block_rule_writes; then
        echo "$prefix not removed because managed-rule preflight found a conflict -> $target_path"
      else
        rm -f -- "$target_path"
        echo "$prefix removed legacy managed file -> $target_path"
        rule_changes=$((rule_changes + 1))
      fi
      ;;
    LegacyBlockStrip)
      if [[ "$command_name" == "doctor" ]]; then
        echo "$prefix LEGACYBLOCKSTRIP -> $target_path"
        rule_missing_or_stale=$((rule_missing_or_stale + 1))
      elif $dry_run; then
        echo "$prefix would strip legacy managed block (preserving local content) -> $target_path"
        rule_changes=$((rule_changes + 1))
      elif $block_rule_writes; then
        echo "$prefix not updated because managed-rule preflight found a conflict -> $target_path"
      else
        target_parent="$(dirname -- "$target_path")"
        temp_path="$(mktemp "$target_parent/.legacy-strip.XXXXXX")"
        cp -- "${legacy_cleanup_staged[$index]}" "$temp_path"
        if [[ -f "$target_path" ]]; then
          chmod --reference="$target_path" "$temp_path"
        fi
        mv -f -- "$temp_path" "$target_path"
        echo "$prefix stripped legacy managed block (preserved local content) -> $target_path"
        rule_changes=$((rule_changes + 1))
      fi
      ;;
    LegacyUnmanagedSkipped)
      echo "$prefix SKIP: unmanaged legacy path left untouched -> $target_path"
      ;;
    *)
      echo "$prefix CONFLICT: $state -> $target_path" >&2
      rule_conflicts=$((rule_conflicts + 1))
      ;;
  esac
done

if [[ "$command_name" == "sync" && "$rule_conflicts" -gt 0 ]]; then
  echo "---"
  echo "Skills: not processed because managed-rule preflight failed"
  echo "Rules: OK $rule_ok, create/update $rule_changes, missing/stale $rule_missing_or_stale, conflicts $rule_conflicts"
  exit 1
fi

created=0
ok=0
conflicts=0
missing=0

for target_path in "${retirement_candidates[@]}"; do
  [[ -L "$target_path" ]] || continue
  link_target="$(normalize_link_target "$target_path")"
  [[ "${link_target##*/}" == "${target_path##*/}" ]] || continue
  link_source_root="${link_target%/*}"
  if [[ "$link_source_root" != "$source_root" ]]; then
    [[ -n "$retirement_releases_root" &&
      "$(get_releases_root_from_source "$link_source_root")" == "$retirement_releases_root" ]] || continue
  fi

  if [[ "$command_name" == "doctor" ]]; then
    echo "Retired skill link remains: $target_path"
    missing=$((missing + 1))
  elif $dry_run; then
    echo "Would remove retired skill link: $target_path"
  else
    unlink -- "$target_path"
    echo "Removed retired skill link: $target_path"
  fi
done

for index in "${!op_names[@]}"; do
  number=$((index + 1))
  prefix="[$number/${#op_names[@]}] [${op_clients[$index]}] ${op_names[$index]}"
  client_root="${op_roots[$index]}"
  source_path="${op_sources[$index]}"
  target_path="${op_targets[$index]}"

  if [[ ! -e "$target_path" && ! -L "$target_path" ]]; then
    if [[ "$command_name" == "doctor" ]]; then
      echo "$prefix MISSING -> $source_path"
      missing=$((missing + 1))
      continue
    fi
    if $dry_run; then
      echo "$prefix would create symlink -> $source_path"
    else
      mkdir -p -- "$client_root"
      ln -s -- "$source_path" "$target_path"
      echo "$prefix created symlink -> $source_path"
    fi
    created=$((created + 1))
    continue
  fi

  if [[ -L "$target_path" ]]; then
    link_target="$(normalize_link_target "$target_path")"
    if [[ "$link_target" == "$source_path" ]]; then
      echo "$prefix OK -> $link_target"
      ok=$((ok + 1))
      continue
    fi

    if [[ "$command_name" == "sync" ]] && $repair_links; then
      if $dry_run; then
        echo "$prefix would repair symlink: $link_target -> $source_path"
      else
        unlink -- "$target_path"
        ln -s -- "$source_path" "$target_path"
        echo "$prefix repaired symlink -> $source_path"
      fi
      created=$((created + 1))
      continue
    fi

    echo "$prefix CONFLICT: existing symlink points to $link_target; use --repair-links to replace it" >&2
    conflicts=$((conflicts + 1))
    continue
  fi

  echo "$prefix CONFLICT: target is a regular file or real directory; it will not be overwritten" >&2
  conflicts=$((conflicts + 1))
done

for note in "${antigravity_external_notes[@]}"; do
  echo "$note"
done

for index in "${!manifest_op_clients[@]}"; do
  number=$((index + 1))
  prefix="[$number/${#manifest_op_clients[@]}] [${manifest_op_clients[$index]}] skills.json"
  target_path="${manifest_op_targets[$index]}"
  include_json="${manifest_op_includes[$index]}"
  staged_json="$(mktemp)"
  rule_temp_files+=("$staged_json")
  manifest_state="$(inspect_and_render_antigravity_skills_json "$target_path" "$source_root" "$include_json" "$staged_json")"
  case "$manifest_state" in
    Current)
      echo "$prefix OK -> $target_path"
      ok=$((ok + 1))
      ;;
    MissingFile|Stale)
      if [[ "$command_name" == "doctor" ]]; then
        echo "$prefix ${manifest_state^^} -> $target_path"
        missing=$((missing + 1))
      elif $dry_run; then
        echo "$prefix would create/update -> $target_path"
        created=$((created + 1))
      else
        target_parent="$(dirname -- "$target_path")"
        mkdir -p -- "$target_parent"
        temp_path="$(mktemp "$target_parent/.skills-manifest.XXXXXX")"
        cp -- "$staged_json" "$temp_path"
        if [[ -f "$target_path" ]]; then
          chmod --reference="$target_path" "$temp_path"
        fi
        mv -f -- "$temp_path" "$target_path"
        echo "$prefix created/updated -> $target_path"
        created=$((created + 1))
      fi
      ;;
    *)
      echo "$prefix CONFLICT: $manifest_state -> $target_path" >&2
      conflicts=$((conflicts + 1))
      ;;
  esac
done

echo "---"
echo "Skills: OK $ok, create/repair $created, missing $missing, conflicts $conflicts"
echo "Rules: OK $rule_ok, create/update $rule_changes, missing/stale $rule_missing_or_stale, conflicts $rule_conflicts"

if [[ "$command_name" == "doctor" ]]; then
  if ! command -v git >/dev/null 2>&1; then
    echo "Git transport: SKIP (git executable not found in PATH)"
  else
    has_conn_close=false
    while IFS= read -r hdr; do
      if [[ "${hdr,,}" =~ (^|;[[:space:]]*)connection[[:space:]]*:[[:space:]]*close([[:space:]]*;|[[:space:]]*$) ]]; then
        has_conn_close=true
        break
      fi
    done < <(
      git config --global --get-all http.extraHeader 2>/dev/null || true
      git config --global --get-all "http.https://github.com/.extraHeader" 2>/dev/null || true
    )
    if $has_conn_close; then
      echo "Git transport: OK (http.extraHeader includes 'Connection: close')"
    else
      echo "Git transport: NOTE - git global http.extraHeader lacks 'Connection: close' (recommended on proxy-chain machines: git config --global http.extraHeader \"Connection: close\")"
    fi
  fi
fi

if ((conflicts > 0 || rule_conflicts > 0)) ||
  [[ "$command_name" == "doctor" && ($missing -gt 0 || $rule_missing_or_stale -gt 0) ]]; then
  exit 1
fi
exit 0
