#!/usr/bin/env bash
# The checks that finish in seconds, in one place. Every check runs even when
# an earlier one fails, and the failures are listed together at the end, so
# one push shows everything that is wrong instead of the first thing.
#
# CI and the pre-push hook both run this file, so they cannot drift apart.
set -uo pipefail
cd "$(dirname "$0")/../.."

names=() results=() seconds=()
failed=0

check() {
  local name=$1 start end
  shift
  echo "::group::$name"
  start=$(date +%s.%N)
  if "$@"; then
    results+=("ok")
  else
    results+=("FAILED")
    failed=1
  fi
  end=$(date +%s.%N)
  echo "::endgroup::"
  names+=("$name")
  seconds+=("$(awk -v s="$start" -v e="$end" 'BEGIN { printf "%.1f", e - s }')")
}

picooc() (cd app/worker/picooc && go test -mod=readonly ./...)
toolchain() {
  local version
  version=$(sed -n 's/^channel = "\(.*\)"/\1/p' rust-toolchain.toml)
  grep -q "^FROM rust:$version-" Dockerfile || { echo "Dockerfile does not build with Rust $version"; return 1; }
}

check "Rust formatting: cargo fmt --all --check" cargo fmt --all --check
check "Browser scripts: node --test app/tests/*.test.cjs" node --test app/tests/*.test.cjs
check "Dependencies: cargo deny check" cargo deny check
check "PICOOC helper: go test ./..." picooc
check "One Rust version: Dockerfile matches rust-toolchain.toml" toolchain

echo
for i in "${!names[@]}"; do
  printf '%-7s %6ss  %s\n' "${results[$i]}" "${seconds[$i]}" "${names[$i]}"
  if [[ ${results[$i]} == FAILED ]]; then
    echo "::error title=Small check failed::${names[$i]}"
  fi
done
exit "$failed"
