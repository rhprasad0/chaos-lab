REFERENCE_TARBALL=https://codeload.github.com/adwitiyashukla/online-retail-data-profiling-and-analysis/tar.gz
REFERENCE_COMMIT=3035d4db2c07c2b272f723968ef0d0b6a9e6ef36

fetch_reference() {
  mkdir -p "$1"
  curl -fsSL --retry 3 "$REFERENCE_TARBALL/$REFERENCE_COMMIT" | tar -xz -C "$1" --strip-components=1
}
