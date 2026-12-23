#!/usr/bin/env bash
# Usage: render-diff.sh BASE_DIR HEAD_DIR OUT_DIR
# Renders every chart that differs between two checkouts and writes OUT_DIR/report.md
# and OUT_DIR/full.diff. Exits 1 if a change endangers data (PVCs) or changes an
# immutable selector. ALLOW_SELECTOR_CHANGE=true downgrades selector changes only.
set -euo pipefail

base=$1 head=$2 out=$3
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$out" "$work/compare"
cp -r "$here/compare-chart/." "$work/compare/"
: >"$work/summary"
: >"$work/diffs"
: >"$out/full.diff"
failed=0

# helm dependency build needs each HTTP chart repository to be registered.
i=0
while read -r url; do
  helm repo add "repo$i" "$url" >/dev/null
  i=$((i + 1))
done < <(find "$base" "$head" \( -path "*/apps/*" -o -path "*/mildlyimpressive/*" \) -name Chart.yaml -exec sed -nE 's/^[[:space:]]*-?[[:space:]]*repository:[[:space:]]*"?(https:[^"[:space:]]+)"?.*/\1/p' {} + | sort -u)

# render CHART_DIR OUTPUT: an absent chart renders as an empty file.
render() {
  : >"$2"
  [ -f "$1/Chart.yaml" ] || return 0
  cp -r "$1" "$work/chart"
  local rc=0 name
  name=$(basename "$1")
  { helm dependency build "$work/chart" --skip-refresh </dev/null >"$work/log" 2>&1 &&
    helm template "$name" "$work/chart" --namespace "$name" </dev/null >"$2" 2>"$work/log"; } || rc=1
  rm -rf "$work/chart"
  return "$rc"
}

compare() { helm template compare "$work/compare" "$@" </dev/null | sed '/^# Source: compare-chart/d'; }

error() {
  failed=1
  echo "- :x: **$1**: $2" >>"$work/summary"
  echo "FAIL  $1: $2"
}

charts=$(for d in "$base" "$head"; do (cd "$d" && find . \( -path "./apps/*" -o -path "./mildlyimpressive/*" \) -name Chart.yaml -not -path '*/charts/*' -exec dirname {} \; | sed 's|^[.]/||'); done | sort -u)
for chart in $charts; do
  if [ -d "$base/$chart" ] && [ -d "$head/$chart" ] && diff -rq "$base/$chart" "$head/$chart" >/dev/null; then
    continue
  fi
  if ! render "$base/$chart" "$work/compare/old.yaml"; then
    error "$chart" "the current version does not render, so nothing was compared"
    cat "$work/log"
    continue
  fi
  if ! render "$head/$chart" "$work/compare/new.yaml"; then
    error "$chart" "does not render with this change"
    cat "$work/log"
    continue
  fi
  if ! compare --set mode=normalize,file=old.yaml >"$work/old" 2>"$work/log" ||
    ! compare --set mode=normalize,file=new.yaml >"$work/new" 2>"$work/log" ||
    ! compare --set mode=check >"$work/check" 2>"$work/log" ||
    ! grep -q '^problems:' "$work/check"; then
    error "$chart" "could not be compared"
    cat "$work/log"
    continue
  fi

  while read -r level text; do
    case "$level" in
      DATA) error "$chart" "possible data loss: $text" ;;
      SELECTOR)
        if [ "${ALLOW_SELECTOR_CHANGE:-false}" = true ]; then
          echo "- :warning: **$chart**: $text (allowed by label)" >>"$work/summary"
        else
          error "$chart" "$text; the workload must be deleted and recreated"
        fi
        ;;
      NOTE) echo "- :information_source: **$chart**: $text" >>"$work/summary" ;;
    esac
  done < <(sed -n 's/^- //p' "$work/check")

  if diff -u --label "a/$chart" --label "b/$chart" "$work/old" "$work/new" >"$work/one"; then
    echo "- **$chart**: rendered output is unchanged" >>"$work/summary"
  else
    cat "$work/one" >>"$out/full.diff"
    {
      printf '\n<details><summary>%s</summary>\n\n``````diff\n' "$chart"
      cat "$work/one"
      printf '``````\n\n</details>\n'
    } >"$work/block"
    # GitHub rejects comments over 65536 characters; the artifact has the full diff.
    if [ $(($(wc -c <"$work/diffs") + $(wc -c <"$work/block"))) -lt 50000 ]; then
      cat "$work/block" >>"$work/diffs"
    else
      printf '\n%s: diff too large to show here, see the rendered-diff artifact.\n' "$chart" >>"$work/diffs"
    fi
  fi
done

{
  echo "## Rendered diff"
  echo
  if [ -s "$work/summary" ]; then
    cat "$work/summary"
  elif [ -s "$work/diffs" ]; then
    echo "No PVC or selector problems found."
  else
    echo "No chart changes."
  fi
  cat "$work/diffs"
} >"$out/report.md"

exit "$failed"
