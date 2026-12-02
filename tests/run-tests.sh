#!/usr/bin/env bash
# Offline test suite: runs scripts/cuda-test-matrix.sh against a mock docker/nvidia-smi
# (tests/mock-bin). Needs no Docker, GPU or network. See tests/mock-bin/docker for the
# fake tags used below.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT="$ROOT/scripts/cuda-test-matrix.sh"
export PATH="$ROOT/tests/mock-bin:$PATH"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export MOCK_STATE_DIR="$WORK/state"

PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }
expect_rc() { # description wanted_rc actual_rc
  if [ "$3" -eq "$2" ]; then ok "$1"; else fail "$1 (got exit $3)"; fi
}
check() { # description command...
  local d=$1; shift
  if "$@" >/dev/null 2>&1; then ok "$d"; else fail "$d"; fi
}

run() { # populates OUT and RC; each run gets its own report dir
  REPORTS="$WORK/reports-$((++N))"
  OUT=$("$SCRIPT" -r "$REPORTS" "$@" 2>&1); RC=$?
  MD=""; CSV=""
  local f
  for f in "$REPORTS"/*.md;  do [ -e "$f" ] && MD=$f; done
  for f in "$REPORTS"/*.csv; do [ -e "$f" ] && CSV=$f; done
  return 0
}
N=0

echo "== help / version / dry-run / bad input"
OUT=$("$SCRIPT" --help); check "--help exits 0 and shows usage" grep -q 'Usage:' <<<"$OUT"
OUT=$("$SCRIPT" --version); check "--version prints version" grep -qE '[0-9]+\.[0-9]+\.[0-9]+' <<<"$OUT"
OUT=$("$SCRIPT" --dry-run -a all -v 12.6.3); check "--dry-run lists both arches" grep -q 'linux/arm64' <<<"$OUT"
"$SCRIPT" --bogus >/dev/null 2>&1; expect_rc "unknown option exits 2" 2 $?
"$SCRIPT" -v 12.x >/dev/null 2>&1; expect_rc "invalid version exits 2" 2 $?
(PATH=/usr/bin:/bin "$SCRIPT" >/dev/null 2>&1); expect_rc "missing docker exits 2" 2 $?

echo "== happy path (x86_64 host, GPU)"
run -v 12.6.3,10.2.89,95.0.0
expect_rc "exit 0 when all pass" 0 "$RC"
check "version.json parsed"          grep -q '"amd64","amd64+arm64","570.86.15","12.8","12.6.3","version.json","PASS"' "$CSV"
check "version.txt fallback parsed"  grep -q '"10.2.89".*"version.txt","PASS"' "$CSV"
check "env CUDA_VERSION fallback"    grep -q '"95.0.0".*"env CUDA_VERSION","PASS"' "$CSV"
check "driver-max-cuda column set"   grep -q 'driver_max_cuda' "$CSV"

echo "== failure statuses"
run -v 99.0.0,98.0.0,97.0.0,96.0.0,94.0.0 -a all
expect_rc "exit 1 when tests fail" 1 "$RC"
for s in NOT_FOUND DRIVER_TOO_OLD PULL_FAILED ARCH_UNSUPPORTED RUN_FAILED; do
  check "status $s reported" grep -q ",\"$s\"," "$CSV"
done
check "CSV escapes embedded quotes"  grep -q 'Get ""https://registry-1.docker.io' "$CSV"
run -v 99.0.0 --no-fail;       expect_rc "--no-fail forces exit 0" 0 "$RC"
run -v 99.0.0 --skip-missing;  expect_rc "--skip-missing exits 0" 0 "$RC"
check "--skip-missing reports SKIPPED" grep -q ',"SKIPPED",' "$CSV"

echo "== Markdown structure"
run -v 12.6.3,13.0.2 -a all
check "exactly one results header"   test "$(grep -c '^| CUDA tag ' "$MD")" -eq 1
check "header precedes first row"    test "$(grep -n '^| CUDA tag ' "$MD" | cut -d: -f1)" -lt "$(grep -n '^| 12.6.3 ' "$MD" | head -n 1 | cut -d: -f1)"
check "4 result rows"                test "$(grep -c '^| 1[23]\.' "$MD")" -eq 4
check "host section present"         grep -q '^| Architecture | x86_64 (amd64) |' "$MD"
check "cross-arch row is PULL OK"    grep -q '| arm64 | .*PULL OK' "$MD"

echo "== no GPU / ARM host"
MOCK_NO_GPU=1 run -v 12.6.3
check "no-GPU host degrades to PASS_NO_GPU" grep -q ',"PASS_NO_GPU",' "$CSV"
MOCK_NO_GPU=1 run --require-gpu; expect_rc "--require-gpu aborts with 2" 2 "$RC"
MOCK_UNAME_M=aarch64 run -v 12.6.3 -a all
check "arm64 host: arm64 row is native PASS" grep -q '"arm64","amd64+arm64".*,"PASS",' "$CSV"
check "arm64 host: amd64 row is PULL_OK"     grep -q '"amd64","amd64+arm64".*,"PULL_OK",' "$CSV"

echo "== config / env precedence"
printf 'VERSIONS="12.4.1"\nOS=ubuntu24.04\n' > "$WORK/c.conf"
OUT=$("$SCRIPT" --dry-run -c "$WORK/c.conf"); check "config file applies" grep -q '12.4.1-base-ubuntu24.04' <<<"$OUT"
OUT=$(CTM_OS=ubi9 "$SCRIPT" --dry-run -c "$WORK/c.conf"); check "env beats config" grep -q 'ubi9' <<<"$OUT"
OUT=$(CTM_OS=ubi9 "$SCRIPT" --dry-run -c "$WORK/c.conf" --os=rockylinux9); check "flag beats env" grep -q 'rockylinux9' <<<"$OUT"

echo
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
