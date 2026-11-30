#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
version=4.2.1
sha512=2f76b113ebb2f3677766e38b6dc78f27756c5ae5a7c103f1a76dac523dba8e5f82077b7f480360391c0cceee79ad712d7843f23389fbfeb18bc018fb85e27866
dest="$here/.cache/spark.tgz"
mkdir -p "$here/.cache"
if ! echo "$sha512  $dest" | sha512sum -c --status &>/dev/null; then
  curl -fsSL --retry 3 -o "$dest.part" "https://archive.apache.org/dist/spark/spark-$version/spark-$version-bin-hadoop3.tgz"
  echo "$sha512  $dest.part" | sha512sum -c
  mv "$dest.part" "$dest"
fi
echo "$dest"
