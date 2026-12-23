#!/usr/bin/env bash
# Build dependencies from Chart.lock and render every chart under apps/ and mildlyimpressive/.
# Fails if a Chart.lock is out of sync with its Chart.yaml or a chart does not render.
set -euo pipefail

# helm dependency build needs each HTTP chart repository to be registered.
i=0
while read -r url; do
  helm repo add "repo$i" "$url" >/dev/null
  i=$((i + 1))
done < <(find apps mildlyimpressive -name Chart.yaml -exec sed -nE 's/^[[:space:]]*-?[[:space:]]*repository:[[:space:]]*"?(https:[^"[:space:]]+)"?.*/\1/p' {} + | sort -u)

failed=0
while read -r chart; do
  dir=$(dirname "$chart")
  # Release name and namespace match applicationSets/prodssd-apps.yaml.
  # </dev/null keeps helm from consuming the loop's input.
  if out=$(helm dependency build "$dir" --skip-refresh </dev/null 2>&1) &&
     out=$(helm template "$(basename "$dir")" "$dir" --namespace "$(basename "$dir")" </dev/null 2>&1 >/dev/null); then
    echo "ok    $dir"
  else
    echo "FAIL  $dir"
    echo "$out"
    failed=1
  fi
done < <(find apps mildlyimpressive -name Chart.yaml -not -path '*/charts/*' | sort)

exit "$failed"
