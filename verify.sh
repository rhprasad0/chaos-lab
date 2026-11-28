#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

targets=("$@")
if ((${#targets[@]} == 0)); then
  for dir in tests pipelines/tests; do
    [[ -d "$dir" ]] && targets+=("$dir")
  done
fi
if ((${#targets[@]} == 0)); then
  echo "verify: no tests yet"
  exit 0
fi
requirements=()
[[ -f requirements.txt ]] && requirements=(--with-requirements requirements.txt)
exec uv run --no-project --python 3.13 --with pytest "${requirements[@]}" \
  python -m pytest -p no:cacheprovider -q "${targets[@]}"
