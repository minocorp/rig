#!/usr/bin/env bash
# Reliability lint, design 2026-12-reliability section 11.1.
#
# Flags patterns that caused or hide crashes and hangs. Module code must go through the
# ModuleRuntime API instead of making OS resources itself.
#
# A line is exempt when it, or the line right above it, carries
#   // rig-allow: <rule> <reason>
# with a non-empty reason.
#
# Usage: scripts/lint-reliability.sh [--list] [--strict]
#   --list    print every finding, not only the counts
#   --strict  exit 1 when anything is found (default: warning mode, always exit 0)
set -euo pipefail

cd "$(dirname "$0")/.."

list=0
strict=0
for arg in "$@"; do
  case "$arg" in
    --list) list=1 ;;
    --strict) strict=1 ;;
    -h|--help)
      sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "lint-reliability: unknown option $arg" >&2
      exit 2
      ;;
  esac
done

if ! command -v rg >/dev/null 2>&1; then
  echo "lint-reliability: ripgrep (rg) is required" >&2
  exit 2
fi

all_paths=(App Packages/RigKit/Sources Workers)
module_paths=(Packages/RigKit/Sources/Modules)

total=0
rules_hit=0
report=""

# is_allowed <rule> <file> <line> <text>
is_allowed() {
  local rule=$1 file=$2 line=$3 text=$4
  local marker="rig-allow: $rule [^[:space:]]"
  if [[ $text =~ $marker ]]; then
    return 0
  fi
  if (( line > 1 )); then
    local previous
    previous=$(sed -n "$((line - 1))p" "$file")
    if [[ $previous =~ $marker ]]; then
      return 0
    fi
  fi
  return 1
}

# Lines above a hit, for rules whose exception depends on context.
context_above() {
  local file=$1 line=$2 count=$3
  local start=$(( line > count ? line - count : 1 ))
  sed -n "${start},${line}p" "$file"
}

# check <rule> <all|modules> <regex> [context-exception-regex]
check() {
  local rule=$1 scope=$2 pattern=$3 exception=${4:-}
  local paths
  if [[ $scope == modules ]]; then
    paths=("${module_paths[@]}")
  else
    paths=("${all_paths[@]}")
  fi

  local hits
  hits=$(rg --no-heading --line-number --with-filename --type swift -e "$pattern" "${paths[@]}" 2>/dev/null || true)

  local count=0 findings=""
  while IFS= read -r hit; do
    [[ -z $hit ]] && continue
    local file=${hit%%:*}
    local rest=${hit#*:}
    local line=${rest%%:*}
    local text=${rest#*:}
    local code
    code=$(printf '%s' "$text" | sed 's/^[[:space:]]*//')
    # Comments and documentation may mention anything.
    if [[ $code == //* || $code == \** ]]; then
      continue
    fi
    if is_allowed "$rule" "$file" "$line" "$text"; then
      continue
    fi
    if [[ -n $exception ]] && context_above "$file" "$line" 3 | rg -q -e "$exception"; then
      continue
    fi
    count=$((count + 1))
    findings+="    $file:$line: $code"$'\n'
  done <<< "$hits"

  total=$((total + count))
  if (( count > 0 )); then
    rules_hit=$((rules_hit + 1))
  fi
  report+=$(printf '  %-22s %-8s %5d' "$rule" "$scope" "$count")$'\n'
  if (( list == 1 && count > 0 )); then
    report+="$findings"
  fi
}

# Everywhere.
check unique-keys        all 'uniqueKeysWithValues'
check try-bang           all 'try!'
check first-bang         all '\.first!'
check last-bang          all '\.last!'
check as-bang            all '\bas!' 'CFGetTypeID'
check fatal-error        all '\bfatalError\(' 'init\??\(coder'
check assume-isolated    all 'assumeIsolated'

# Module code: these go through the ModuleRuntime API.
check timer              modules 'Timer\.scheduledTimer'
check add-observer       modules 'addObserver\('
check global-queue       modules 'DispatchQueue\.global'
check task-detached      modules 'Task\.detached'
check xpc-connection     modules 'NSXPCConnection\('
check ax-direct          modules '\bAX(UIElement|Observer)[A-Za-z]*\('
check tap-create         modules 'CGEvent\.tapCreate|CGEventTapCreate'
check process            modules '\bProcess\(\)'
check hidutil            modules 'hidutil'
check pmset              modules 'pmset'
check running-apps       modules 'runningApplications'
check user-defaults      modules 'UserDefaults\.standard'

mode="warning mode"
if (( strict == 1 )); then
  mode="strict"
fi
echo "Reliability lint ($mode). Exempt a line with: // rig-allow: <rule> <reason>"
printf '  %-22s %-8s %5s\n' rule scope count
printf '%s' "$report"
echo "Total: $total finding(s) in $rules_hit rule(s)."

if (( strict == 1 && total > 0 )); then
  exit 1
fi
exit 0
