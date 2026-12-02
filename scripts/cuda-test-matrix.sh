#!/usr/bin/env bash
# =============================================================================
# CUDA Docker Test Matrix + Report Generator
#
# Pulls (and, when a GPU is available, runs) nvidia/cuda container images for a
# matrix of CUDA versions x CPU architectures (amd64 / arm64) and writes
# Markdown + CSV compatibility reports.
#
# Run with --help for all options. See README.md for the full documentation.
# =============================================================================

set -euo pipefail

SCRIPT_NAME=$(basename "$0")
SCRIPT_VERSION="2.0.0"

# ==================== DEFAULT CONFIGURATION ====================
# Precedence (lowest -> highest):
#   built-in defaults  <  config file  <  CTM_* environment variables  <  CLI flags
#
# All of these tags were verified to exist on Docker Hub (linux/amd64 + linux/arm64)
# for ubuntu22.04 on 2026-12-02. Use --discover to look up the newest ones.
VERSIONS="12.4.1 12.6.3 12.9.1 13.0.2 13.3.0 13.5.0"
BASE_OS="ubuntu22.04"          # ubuntu22.04 | ubuntu24.04 | ubi9 | rockylinux9 | ...
IMAGE_TYPE="base"              # base | runtime | devel | cudnn-runtime | cudnn-devel
ARCH_SPEC="auto"               # auto | amd64 | arm64 | all
IMAGE_REPO="nvidia/cuda"       # e.g. nvcr.io/nvidia/cuda or a private mirror
REPORT_DIR="./cuda-test-reports"
GPU_MODE="auto"                # auto (use GPU if host has one) | off
REQUIRE_GPU=0                  # 1 = abort if the host has no usable GPU
DETAILED=1                     # 1 = also detect the toolkit version inside the container
FAIL_ON_ERROR=1                # 1 = exit non-zero if any test fails
SKIP_MISSING=0                 # 1 = report missing tags as SKIPPED instead of failing
CLEANUP=0                      # 1 = remove images this run pulled
RUN_TIMEOUT=300                # seconds allowed for each `docker run`
DISCOVER=0                     # 1 = look up latest tags on Docker Hub
DISCOVER_COUNT=8               # how many newest CUDA minor series to keep
DRY_RUN=0
CONFIG_FILE="${CTM_CONFIG:-}"
DISCOVER_HUB_REPO="nvidia/cuda"
# ================================================================

# ---------------------------------------------------------------- helpers ---
log()  { printf '%s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 2; }

have() { command -v "$1" >/dev/null 2>&1; }

trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

to_bool() { # true/yes/1/on -> 1, everything else -> 0
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    1|true|yes|on) printf '1' ;;
    *) printf '0' ;;
  esac
}

csv_field() { # RFC 4180 quoting: wrap in quotes, double embedded quotes, no newlines
  local s=$1
  s=${s//$'\n'/ }
  s=${s//$'\r'/ }
  s=${s//\"/\"\"}
  printf '"%s"' "$s"
}

md_escape() { # keep table cells intact
  local s=$1
  s=${s//$'\n'/ }
  s=${s//$'\r'/ }
  s=${s//|/\\|}
  printf '%s' "$s"
}

# kv_get "<multi-line text>" KEY  -> value of the first KEY=value line
kv_get() {
  printf '%s\n' "$1" | awk -v k="$2=" 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }' || true
}

first_error_line() {
  printf '%s\n' "$1" | grep -iE 'error|failed|unsatisfied|insufficient|denied|unknown|not found|cannot|timeout' | head -n 1 | cut -c1-220 || true
}

usage() {
  cat <<EOF
CUDA Docker Test Matrix ${SCRIPT_VERSION}

Pulls nvidia/cuda images for a matrix of CUDA versions and CPU architectures,
runs them with --gpus all (when a GPU is available), and writes Markdown + CSV
reports.

Usage: ${SCRIPT_NAME} [options]

Matrix selection:
  -v, --versions LIST     CUDA versions, comma or space separated
                          (default: ${VERSIONS})
  -o, --os NAME           Image OS suffix: ubuntu22.04, ubuntu24.04, ubi9,
                          rockylinux9, ...                    (default: ${BASE_OS})
  -t, --type TYPE         base | runtime | devel | cudnn-runtime | cudnn-devel
                          ('cudnn' is an alias for cudnn-runtime)
                                                              (default: ${IMAGE_TYPE})
  -a, --arch ARCH         auto | amd64 | arm64 | all          (default: ${ARCH_SPEC})
                          auto = host architecture (uname -m). Architectures other
                          than the host's are checked with manifest + pull only,
                          because a foreign-arch container cannot use the GPU.
      --repo IMAGE        Image repository                    (default: ${IMAGE_REPO})
      --discover          Look up the newest tags on Docker Hub for the chosen
                          --os/--type instead of using --versions (needs curl)
      --discover-count N  With --discover: newest N CUDA minor series (default: ${DISCOVER_COUNT})

Behaviour:
      --no-gpu            Do not use the GPU: verify manifest/platforms/pull, and
                          read the toolkit version without --gpus
      --require-gpu       Abort (exit 2) if the host has no working nvidia-smi
      --detailed          Detect toolkit version inside the container (default)
      --no-detailed       Only run nvidia-smi inside the container
      --timeout SEC       Per-container run timeout, if 'timeout' exists (default: ${RUN_TIMEOUT})
      --skip-missing      Tags that do not exist are SKIPPED, not failures
      --cleanup           Remove images that this run pulled
      --no-fail           Always exit 0, even if tests failed
      --dry-run           Print the planned matrix and exit; needs no Docker/GPU

Output / config:
  -r, --report-dir DIR    Where to write reports               (default: ${REPORT_DIR})
  -c, --config FILE       Read settings from FILE (KEY=value lines; see
                          config/versions.conf). Also: CTM_CONFIG env var, or
                          ./cuda-test-matrix.conf if it exists.
  -h, --help              Show this help
  -V, --version           Show the script version

Environment overrides (below config file, above built-in defaults; flags win):
  CTM_VERSIONS CTM_OS CTM_TYPE CTM_ARCH CTM_REPO CTM_REPORT_DIR CTM_TIMEOUT

Exit codes:  0 all tests passed   1 at least one test failed   2 usage/environment error

Examples:
  ${SCRIPT_NAME}                                  # defaults, host architecture
  ${SCRIPT_NAME} -v 12.6.3,13.5.0 -t runtime      # two versions, runtime images
  ${SCRIPT_NAME} --os ubuntu24.04 --arch all      # check amd64 AND arm64 manifests
  ${SCRIPT_NAME} --discover --discover-count 4    # newest four CUDA minor series
  ${SCRIPT_NAME} --no-gpu                         # laptop / CI runner without GPU
EOF
}

# ------------------------------------------------------- config handling ---
load_config_file() {
  local file=$1 line key val
  [ -r "$file" ] || die "config file not readable: $file"
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%%#*}
    line=$(trim "$line")
    [ -z "$line" ] && continue
    case "$line" in
      *=*) ;;
      *) warn "ignoring malformed config line: $line"; continue ;;
    esac
    key=$(trim "${line%%=*}")
    val=$(trim "${line#*=}")
    val=${val#\"}; val=${val%\"}
    val=${val#\'}; val=${val%\'}
    case "$key" in
      VERSIONS)       VERSIONS=$val ;;
      BASE_OS|OS)     BASE_OS=$val ;;
      IMAGE_TYPE|TYPE) IMAGE_TYPE=$val ;;
      ARCH|ARCH_SPEC) ARCH_SPEC=$val ;;
      IMAGE_REPO|REPO) IMAGE_REPO=$val ;;
      REPORT_DIR)     REPORT_DIR=$val ;;
      GPU)            if [ "$(to_bool "$val")" = 1 ]; then GPU_MODE=auto; else GPU_MODE=off; fi ;;
      REQUIRE_GPU)    REQUIRE_GPU=$(to_bool "$val") ;;
      DETAILED|RUN_DETAILED_TEST) DETAILED=$(to_bool "$val") ;;
      FAIL_ON_ERROR)  FAIL_ON_ERROR=$(to_bool "$val") ;;
      SKIP_MISSING)   SKIP_MISSING=$(to_bool "$val") ;;
      CLEANUP)        CLEANUP=$(to_bool "$val") ;;
      TIMEOUT|RUN_TIMEOUT) RUN_TIMEOUT=$val ;;
      DISCOVER)       DISCOVER=$(to_bool "$val") ;;
      DISCOVER_COUNT) DISCOVER_COUNT=$val ;;
      *) warn "unknown config key ignored: $key" ;;
    esac
  done < "$file"
}

apply_env_overrides() {
  VERSIONS=${CTM_VERSIONS:-$VERSIONS}
  BASE_OS=${CTM_OS:-$BASE_OS}
  IMAGE_TYPE=${CTM_TYPE:-$IMAGE_TYPE}
  ARCH_SPEC=${CTM_ARCH:-$ARCH_SPEC}
  IMAGE_REPO=${CTM_REPO:-$IMAGE_REPO}
  REPORT_DIR=${CTM_REPORT_DIR:-$REPORT_DIR}
  RUN_TIMEOUT=${CTM_TIMEOUT:-$RUN_TIMEOUT}
}

parse_args() {
  local arg val
  while [ $# -gt 0 ]; do
    arg=$1
    val=""
    case "$arg" in
      --*=*) val=${arg#*=}; arg=${arg%%=*}; set -- "$arg" "$val" "${@:2}" ;;
    esac
    # needs-a-value helper
    case "$1" in
      -v|--versions|-o|--os|-t|--type|-a|--arch|-r|--report-dir|-c|--config|--repo|--timeout|--discover-count)
        [ $# -ge 2 ] || die "option $1 requires a value (see --help)" ;;
    esac
    case "$1" in
      -v|--versions)   VERSIONS=$2; shift 2 ;;
      -o|--os)         BASE_OS=$2; shift 2 ;;
      -t|--type)       IMAGE_TYPE=$2; shift 2 ;;
      -a|--arch)       ARCH_SPEC=$2; shift 2 ;;
      -r|--report-dir) REPORT_DIR=$2; shift 2 ;;
      -c|--config)     shift 2 ;;                # handled in the pre-scan
      --repo)          IMAGE_REPO=$2; shift 2 ;;
      --timeout)       RUN_TIMEOUT=$2; shift 2 ;;
      --discover-count) DISCOVER_COUNT=$2; shift 2 ;;
      --discover)      DISCOVER=1; shift ;;
      --no-gpu)        GPU_MODE=off; shift ;;
      --require-gpu)   REQUIRE_GPU=1; shift ;;
      --detailed)      DETAILED=1; shift ;;
      --no-detailed)   DETAILED=0; shift ;;
      --skip-missing)  SKIP_MISSING=1; shift ;;
      --cleanup)       CLEANUP=1; shift ;;
      --no-fail)       FAIL_ON_ERROR=0; shift ;;
      --dry-run)       DRY_RUN=1; shift ;;
      --print-probe)   probe_script; exit 0 ;;    # for tests/debugging
      -h|--help)       usage; exit 0 ;;
      -V|--version)    log "$SCRIPT_NAME $SCRIPT_VERSION"; exit 0 ;;
      *) printf 'ERROR: unknown option: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
  done
}

# Find --config FILE before the real parse so the file sits below CLI flags.
prescan_config() {
  local prev=""
  local a
  for a in "$@"; do
    case "$a" in
      --config=*) CONFIG_FILE=${a#--config=} ;;
      *) if [ "$prev" = "-c" ] || [ "$prev" = "--config" ]; then CONFIG_FILE=$a; fi ;;
    esac
    prev=$a
  done
}

validate_config() {
  case "$IMAGE_TYPE" in
    cudnn) IMAGE_TYPE="cudnn-runtime" ;;
  esac
  [[ "$IMAGE_TYPE" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || die "invalid --type: $IMAGE_TYPE"
  [[ "$BASE_OS" =~ ^[a-z0-9][a-z0-9.]*$ ]] || die "invalid --os: $BASE_OS"
  [[ "$RUN_TIMEOUT" =~ ^[0-9]+$ ]] || die "invalid --timeout: $RUN_TIMEOUT"
  [[ "$DISCOVER_COUNT" =~ ^[0-9]+$ ]] && [ "$DISCOVER_COUNT" -ge 1 ] || die "invalid --discover-count: $DISCOVER_COUNT"
  [[ "$IMAGE_REPO" =~ ^[a-zA-Z0-9._:/-]+$ ]] || die "invalid --repo: $IMAGE_REPO"
  case "$ARCH_SPEC" in
    auto|amd64|arm64|all) ;;
    x86_64|x64) ARCH_SPEC=amd64 ;;
    aarch64) ARCH_SPEC=arm64 ;;
    *) die "invalid --arch: $ARCH_SPEC (use auto|amd64|arm64|all)" ;;
  esac
}

validate_versions() {
  local v
  VERSIONS=${VERSIONS//,/ }
  VERSIONS=$(trim "$VERSIONS")
  [ -n "$VERSIONS" ] || die "no CUDA versions given"
  for v in $VERSIONS; do
    [[ "$v" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "invalid CUDA version: $v (expected e.g. 12.6.3)"
  done
}

# ------------------------------------------------------------ host facts ---
detect_host_arch() {
  case "$(uname -m)" in
    x86_64|amd64)  printf 'amd64' ;;
    aarch64|arm64) printf 'arm64' ;;
    *)             printf 'unknown' ;;
  esac
}

detect_host_os() {
  if [ -r /etc/os-release ]; then
    grep -E '^PRETTY_NAME=' /etc/os-release | head -n 1 | cut -d= -f2- | tr -d '"' || true
  elif have sw_vers; then
    printf '%s %s' "$(sw_vers -productName)" "$(sw_vers -productVersion)"
  else
    uname -sr
  fi
}

HOST_ARCH="unknown"; HOST_UNAME=""; HOST_OS=""; DOCKER_VERSION="N/A"
HOST_GPU="N/A"; HOST_DRIVER="N/A"; HOST_DRIVER_MAX_CUDA="N/A"; HOST_GPU_OK=0

query_host_gpu() { # run ONCE; fills HOST_* globals
  local q
  HOST_GPU_OK=0
  have nvidia-smi || return 0
  q=$(nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null) || q=""
  [ -n "$q" ] || return 0
  HOST_GPU_OK=1
  HOST_DRIVER=$(printf '%s\n' "$q" | awk -F', *' 'NR == 1 { print $2 }')
  HOST_GPU=$(printf '%s\n' "$q" | awk -F', *' '{ print $1 }' | sort | uniq -c |
    awk '{ c = $1; $1 = ""; sub(/^ /, ""); printf "%s%s x%d", sep, $0, c; sep = "; " }')
  HOST_DRIVER_MAX_CUDA=$(nvidia-smi 2>/dev/null | sed -n 's/.*CUDA Version: *\([0-9][0-9.]*\).*/\1/p' | head -n 1 || true)
  [ -n "$HOST_DRIVER_MAX_CUDA" ] || HOST_DRIVER_MAX_CUDA="N/A"
}

# ----------------------------------------------- probe run inside container ---
# This POSIX sh snippet runs INSIDE the CUDA container and prints KEY=value lines.
# Toolkit version lookup order:
#   1. $CUDA_HOME/version.json   (CUDA >= 11.1)
#   2. $CUDA_HOME/version.txt    (CUDA <= 11.0)
#   3. nvcc --version            (devel images only)
#   4. $CUDA_VERSION             (baked into every nvidia/cuda image)
probe_script() {
  cat <<'PROBE_EOF'
CUDA_HOME="${CTM_CUDA_HOME:-/usr/local/cuda}"
echo "ENV_CUDA_VERSION=${CUDA_VERSION:-}"
if [ "${CTM_DETAILED:-1}" = "1" ]; then
  tv=""; ts=""
  if [ -r "$CUDA_HOME/version.json" ]; then
    tv=$(tr -d '\r\n' < "$CUDA_HOME/version.json" |
      sed -E 's/.*"cuda"[[:space:]]*:[[:space:]]*\{[^}]*"version"[[:space:]]*:[[:space:]]*"([0-9][0-9.]*)".*/\1/;t;d')
    [ -n "$tv" ] && ts="version.json"
  fi
  if [ -z "$tv" ] && [ -r "$CUDA_HOME/version.txt" ]; then
    tv=$(sed -n 's/^CUDA Version \([0-9][0-9.]*\).*/\1/p' "$CUDA_HOME/version.txt" | head -n 1)
    [ -n "$tv" ] && ts="version.txt"
  fi
  if [ -z "$tv" ]; then
    nvcc_bin=$(command -v nvcc 2>/dev/null || true)
    if [ -z "$nvcc_bin" ] && [ -x "$CUDA_HOME/bin/nvcc" ]; then nvcc_bin="$CUDA_HOME/bin/nvcc"; fi
    if [ -n "$nvcc_bin" ]; then
      tv=$("$nvcc_bin" --version 2>/dev/null | sed -n 's/.*release \([0-9][0-9.]*\).*/\1/p' | head -n 1)
      [ -n "$tv" ] && ts="nvcc"
    fi
  fi
  if [ -z "$tv" ] && [ -n "${CUDA_VERSION:-}" ]; then
    tv="$CUDA_VERSION"; ts="env CUDA_VERSION"
  fi
  echo "TOOLKIT_VERSION=$tv"
  echo "TOOLKIT_SOURCE=$ts"
fi
if [ "${CTM_GPU:-1}" = "1" ]; then
  if command -v nvidia-smi >/dev/null 2>&1; then
    smi=$(nvidia-smi 2>&1); rc=$?
  else
    smi="nvidia-smi not found in container (is the NVIDIA Container Toolkit configured?)"; rc=127
  fi
  echo "SMI_RC=$rc"
  echo "DRIVER_MAX_CUDA=$(printf '%s\n' "$smi" | sed -n 's/.*CUDA Version: *\([0-9][0-9.]*\).*/\1/p' | head -n 1)"
  if [ "$rc" != "0" ]; then
    echo "SMI_ERR=$(printf '%s' "$smi" | tr '\n' ' ' | cut -c1-200)"
  fi
fi
PROBE_EOF
}

# -------------------------------------------------------- tag discovery ---
discover_versions() {
  have curl || die "--discover requires curl"
  local url page next names="" count=0 esc_os
  esc_os=${BASE_OS//./\\.}
  url="https://hub.docker.com/v2/repositories/${DISCOVER_HUB_REPO}/tags?page_size=100&name=-${IMAGE_TYPE}-${BASE_OS}"
  while [ -n "$url" ] && [ "$count" -lt 10 ]; do
    page=$(curl -fsS --max-time 30 "$url") || die "Docker Hub API request failed: $url"
    names+=$'\n'$(printf '%s' "$page" | grep -oE '"name": ?"[0-9]+\.[0-9]+\.[0-9]+-'"${IMAGE_TYPE}-${esc_os}"'"' || true)
    if have jq; then
      next=$(printf '%s' "$page" | jq -r '.next // empty' 2>/dev/null || true)
    else
      next=$(printf '%s' "$page" | sed -n 's/.*"next": *"\([^"]*\)".*/\1/p' | head -n 1 || true)
    fi
    url=$next
    count=$((count + 1))
  done
  # newest patch release of each major.minor series, newest N series
  printf '%s\n' "$names" |
    sed -E 's/^"name": ?"([0-9]+\.[0-9]+\.[0-9]+)-.*/\1/' |
    grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' |
    sort -t. -k1,1n -k2,2n -k3,3n -u |
    awk -F. '{ k = $1 "." $2; last[k] = $0; if (!(k in seen)) { seen[k] = 1; order[++n] = k } }
             END { for (i = 1; i <= n; i++) print last[order[i]] }' |
    tail -n "$DISCOVER_COUNT" | tr '\n' ' '
}

# ------------------------------------------------------ result recording ---
CSV_REPORT=""; MD_REPORT=""
MD_ROWS=()
N_TOTAL=0; N_PASS=0; N_FAIL=0; N_SKIP=0

status_label() {
  case "$1" in
    PASS)             printf '✅ PASS' ;;
    PASS_NO_GPU)      printf '✅ PASS (no GPU)' ;;
    PULL_OK)          printf '✅ PULL OK' ;;
    SKIPPED)          printf '⏭️ SKIPPED' ;;
    NOT_FOUND)        printf '❌ NOT FOUND' ;;
    ARCH_UNSUPPORTED) printf '❌ ARCH UNSUPPORTED' ;;
    PULL_FAILED)      printf '❌ PULL FAILED' ;;
    RUN_FAILED)       printf '❌ RUN FAILED' ;;
    DRIVER_TOO_OLD)   printf '❌ DRIVER TOO OLD' ;;
    *)                printf '%s' "$1" ;;
  esac
}

# add_row VERSION IMAGE ARCH PLATFORMS DRIVER_MAX_CUDA TOOLKIT SOURCE STATUS NOTES
add_row() {
  local ver=$1 image=$2 arch=$3 platforms=$4 dmax=$5 tk=$6 src=$7 status=$8 notes=$9
  N_TOTAL=$((N_TOTAL + 1))
  case "$status" in
    PASS|PASS_NO_GPU|PULL_OK) N_PASS=$((N_PASS + 1)) ;;
    SKIPPED)                  N_SKIP=$((N_SKIP + 1)) ;;
    *)                        N_FAIL=$((N_FAIL + 1)) ;;
  esac
  {
    csv_field "$ver"; printf ','
    csv_field "$image"; printf ','
    csv_field "$arch"; printf ','
    csv_field "$platforms"; printf ','
    csv_field "$HOST_DRIVER"; printf ','
    csv_field "$dmax"; printf ','
    csv_field "$tk"; printf ','
    csv_field "$src"; printf ','
    csv_field "$status"; printf ','
    csv_field "$notes"; printf '\n'
  } >> "$CSV_REPORT"
  MD_ROWS+=("| $(md_escape "$ver") | $(md_escape "$arch") | $(md_escape "$platforms") | $(md_escape "${dmax:--}") | $(md_escape "${tk:--}") | $(md_escape "${src:--}") | $(status_label "$status") | $(md_escape "$notes") |")
  log "  → CUDA ${ver} [${arch}]: $(status_label "$status")${notes:+ — $notes}"
}

# major_of / minor_of for "12.6" style versions
major_of() { printf '%s' "${1%%.*}"; }
minor_of() { local r=${1#*.}; [ "$r" = "$1" ] && r=0; printf '%s' "${r%%.*}"; }

compat_note() { # driver_max_cuda toolkit_version -> note about driver/toolkit relationship
  local dmax=$1 tk=$2 dM dm tM tm
  [[ "$dmax" =~ ^[0-9]+\.[0-9]+ ]] && [[ "$tk" =~ ^[0-9]+\.[0-9]+ ]] || return 0
  dM=$(major_of "$dmax"); dm=$(minor_of "$dmax"); tM=$(major_of "$tk"); tm=$(minor_of "$tk")
  if [ "$dM" -lt "$tM" ]; then
    printf 'driver max CUDA %s < toolkit %s (major): needs the forward-compat package' "$dmax" "$tk"
  elif [ "$dM" -eq "$tM" ] && [ "$dm" -lt "$tm" ]; then
    printf 'driver max CUDA %s < toolkit %s: running via minor-version compatibility' "$dmax" "$tk"
  fi
}

# ----------------------------------------------------------- the test ---
TIMEOUT_BIN=""

test_image_arch() { # ver image arch platforms manifest_state
  local ver=$1 image=$2 arch=$3 plist=$4 mstate=$5
  local platforms=${plist// /+}
  local platform="linux/${arch}" out rc existed=0
  local dmax="" tk="" src="" note="" status=""
  local -a cmd pre

  # --- architecture support (from the manifest list) ---
  platforms=${platforms:-?}
  if [ "$mstate" = "ok" ] && [ -n "$plist" ]; then
    case " ${plist} " in
      *" ${arch} "*) ;;
      *) add_row "$ver" "$image" "$arch" "$platforms" "" "" "" ARCH_UNSUPPORTED "tag has no ${platform} image"; return 0 ;;
    esac
  fi

  # --- pull ---
  docker image inspect "$image" >/dev/null 2>&1 && existed=1
  if ! out=$(docker pull --platform "$platform" "$image" 2>&1); then
    add_row "$ver" "$image" "$arch" "$platforms" "" "" "" PULL_FAILED "$(first_error_line "$out")"
    return 0
  fi
  local actual
  actual=$(docker image inspect --format '{{.Architecture}}' "$image" 2>/dev/null || true)
  if [ -n "$actual" ] && [ "$actual" != "$arch" ]; then
    note="pulled image reports arch ${actual}"
  fi

  # --- cross-architecture: pull + inspect only ---
  if [ "$arch" != "$HOST_ARCH" ]; then
    add_row "$ver" "$image" "$arch" "$platforms" "" "" "" PULL_OK "cross-arch (host is ${HOST_ARCH}): manifest + pull only; a GPU run needs a native ${arch} host${note:+; $note}"
    cleanup_image "$image" "$existed"
    return 0
  fi

  # --- native run ---
  local use_gpu=0
  [ "$GPU_ACTIVE" = 1 ] && use_gpu=1
  pre=()
  [ -n "$TIMEOUT_BIN" ] && pre=("$TIMEOUT_BIN" "$RUN_TIMEOUT")
  cmd=(docker run --rm --platform "$platform")
  [ "$use_gpu" = 1 ] && cmd+=(--gpus all)
  cmd+=(-e "CTM_GPU=${use_gpu}" -e "CTM_DETAILED=${DETAILED}" "$image" sh -c "$PROBE")

  rc=0
  out=$("${pre[@]+"${pre[@]}"}" "${cmd[@]}" 2>&1) || rc=$?

  if [ "$rc" -ne 0 ]; then
    if printf '%s' "$out" | grep -qiE 'driver version is insufficient|unsatisfied condition|please update your (nvidia )?driver|requirement error'; then
      status="DRIVER_TOO_OLD"
      note="host driver ${HOST_DRIVER} (max CUDA ${HOST_DRIVER_MAX_CUDA}) too old for ${ver}: $(first_error_line "$out")"
    elif [ "$rc" -eq 124 ]; then
      status="RUN_FAILED"; note="timed out after ${RUN_TIMEOUT}s"
    elif printf '%s' "$out" | grep -qiE 'could not select device driver|invalid runtime name: nvidia|nvidia-container-cli|nvidia-container-runtime'; then
      status="RUN_FAILED"; note="NVIDIA Container Toolkit missing/misconfigured? $(first_error_line "$out")"
    else
      status="RUN_FAILED"; note="docker run exit ${rc}: $(first_error_line "$out")"
    fi
    add_row "$ver" "$image" "$arch" "$platforms" "" "" "" "$status" "$note"
    cleanup_image "$image" "$existed"
    return 0
  fi

  dmax=$(kv_get "$out" DRIVER_MAX_CUDA)
  tk=$(kv_get "$out" TOOLKIT_VERSION)
  src=$(kv_get "$out" TOOLKIT_SOURCE)
  local smi_rc
  smi_rc=$(kv_get "$out" SMI_RC)

  if [ "$use_gpu" = 1 ] && [ -n "$smi_rc" ] && [ "$smi_rc" != 0 ]; then
    add_row "$ver" "$image" "$arch" "$platforms" "" "$tk" "$src" RUN_FAILED "nvidia-smi failed in container: $(kv_get "$out" SMI_ERR)"
    cleanup_image "$image" "$existed"
    return 0
  fi

  if [ "$use_gpu" = 1 ]; then
    status="PASS"
    local cn
    cn=$(compat_note "$dmax" "$tk")
    [ -n "$cn" ] && note="${note:+$note; }$cn"
  else
    status="PASS_NO_GPU"
    note="${note:+$note; }GPU not exercised (--no-gpu or none on host)"
  fi
  if [ "$DETAILED" = 1 ] && [ -z "$tk" ]; then
    note="${note:+$note; }toolkit version not detectable"
  fi
  add_row "$ver" "$image" "$arch" "$platforms" "$dmax" "$tk" "$src" "$status" "$note"
  cleanup_image "$image" "$existed"
}

cleanup_image() { # image existed_before
  if [ "$CLEANUP" = 1 ] && [ "$2" = 0 ]; then
    docker rmi "$1" >/dev/null 2>&1 || true
  fi
  return 0
}

manifest_platforms() { # manifest json -> "amd64 arm64"
  printf '%s\n' "$1" | grep -oE '"architecture": *"[a-z0-9]+"' | sed -E 's/.*"([a-z0-9]+)"$/\1/' |
    grep -v '^unknown$' | sort -u | tr '\n' ' ' | sed 's/ $//' || true
}

test_version() { # ver
  local ver=$1 image arch mout mrc=0 mstate="unknown" platforms="" a
  image="${IMAGE_REPO}:${ver}-${IMAGE_TYPE}-${BASE_OS}"
  log "Testing ${image} ..."

  mout=$(docker manifest inspect "$image" 2>&1) || mrc=$?
  if [ "$mrc" -eq 0 ]; then
    mstate="ok"
    platforms=$(manifest_platforms "$mout")
  elif printf '%s' "$mout" | grep -qiE 'no such manifest|manifest unknown|not found|name unknown'; then
    mstate="missing"
  else
    warn "could not check manifest for ${image} (continuing with pull): $(first_error_line "$mout")"
  fi

  if [ "$mstate" = "missing" ]; then
    for a in $ARCHS; do
      if [ "$SKIP_MISSING" = 1 ]; then
        add_row "$ver" "$image" "$a" "" "" "" "" SKIPPED "tag does not exist on the registry"
      else
        add_row "$ver" "$image" "$a" "" "" "" "" NOT_FOUND "tag does not exist on the registry (try --discover)"
      fi
    done
    return 0
  fi
  for a in $ARCHS; do
    test_image_arch "$ver" "$image" "$a" "$platforms" "$mstate"
  done
}

# --------------------------------------------------------------- reports ---
write_markdown() {
  {
    echo "# CUDA Docker Compatibility Test Report"
    echo
    echo "**Generated:** ${START_TIME}  "
    echo "**Script:** ${SCRIPT_NAME} ${SCRIPT_VERSION}"
    echo
    echo "## Host"
    echo
    echo "| Item | Value |"
    echo "|------|-------|"
    echo "| Architecture | ${HOST_UNAME} (${HOST_ARCH}) |"
    echo "| OS | $(md_escape "$HOST_OS") |"
    echo "| Docker | ${DOCKER_VERSION} |"
    echo "| GPU | $(md_escape "$HOST_GPU") |"
    echo "| NVIDIA driver | ${HOST_DRIVER} |"
    echo "| Driver max CUDA (nvidia-smi) | ${HOST_DRIVER_MAX_CUDA} |"
    echo "| GPU tests | ${GPU_NOTE} |"
    echo
    echo "## Configuration"
    echo
    echo "- **Image:** \`${IMAGE_REPO}:<version>-${IMAGE_TYPE}-${BASE_OS}\`"
    echo "- **Architectures tested:** ${ARCHS}"
    echo "- **Detailed toolkit detection:** $([ "$DETAILED" = 1 ] && echo yes || echo no)"
    echo
    echo "## Results"
    echo
    echo "| CUDA tag | Arch | Platforms in tag | Driver max CUDA | Container toolkit CUDA | Toolkit source | Status | Notes |"
    echo "|----------|------|------------------|-----------------|------------------------|----------------|--------|-------|"
    local i
    for ((i = 0; i < ${#MD_ROWS[@]}; i++)); do echo "${MD_ROWS[$i]}"; done
    echo
    echo "## Summary"
    echo
    echo "**${N_TOTAL}** checks: **${N_PASS}** passed, **${N_FAIL}** failed, **${N_SKIP}** skipped."
    echo
    echo "## How to read this report"
    echo
    echo "- **Driver max CUDA** is what \`nvidia-smi\` prints inside the container. It is the highest CUDA version the *host driver* supports, **not** the toolkit version in the image."
    echo "- **Container toolkit CUDA** is the CUDA toolkit version shipped in the image (version.json, version.txt, nvcc or \`CUDA_VERSION\`; see *Toolkit source*)."
    echo "- A test passes when the container can run with the host driver. Driver max CUDA may be lower than the toolkit within the same major version (minor-version compatibility)."
    echo "- **PULL OK** on a non-host architecture means only the manifest and image pull were verified."
  } > "${MD_REPORT}.tmp"
  mv "${MD_REPORT}.tmp" "$MD_REPORT"
}

# ------------------------------------------------------------------ main ---
main() {
  prescan_config "$@"
  if [ -z "$CONFIG_FILE" ] && [ -r ./cuda-test-matrix.conf ]; then
    CONFIG_FILE=./cuda-test-matrix.conf
  fi
  [ -n "$CONFIG_FILE" ] && load_config_file "$CONFIG_FILE"
  apply_env_overrides
  parse_args "$@"

  HOST_UNAME=$(uname -m)
  HOST_ARCH=$(detect_host_arch)
  HOST_OS=$(detect_host_os)

  validate_config
  if [ "$DISCOVER" = 1 ]; then
    log "Discovering newest ${IMAGE_TYPE}-${BASE_OS} tags on Docker Hub ..."
    VERSIONS=$(discover_versions)
    VERSIONS=$(trim "$VERSIONS")
    [ -n "$VERSIONS" ] || die "discovery found no tags for ${IMAGE_TYPE}-${BASE_OS}"
    log "Discovered: ${VERSIONS}"
  fi
  validate_versions

  case "$ARCH_SPEC" in
    auto)
      [ "$HOST_ARCH" != unknown ] || die "unsupported host architecture '$(uname -m)'; pass --arch amd64|arm64"
      ARCHS=$HOST_ARCH ;;
    all)   ARCHS="amd64 arm64" ;;
    *)     ARCHS=$ARCH_SPEC ;;
  esac

  if [ "$DRY_RUN" = 1 ]; then
    log "=== DRY RUN (no Docker commands executed) ==="
    log "Host: ${HOST_UNAME} (${HOST_ARCH}), ${HOST_OS}"
    local v a
    for v in $VERSIONS; do
      for a in $ARCHS; do
        log "  ${IMAGE_REPO}:${v}-${IMAGE_TYPE}-${BASE_OS}  [linux/${a}]$([ "$a" != "$HOST_ARCH" ] && echo '  (cross-arch: pull only)')"
      done
    done
    exit 0
  fi

  have docker || die "docker not found in PATH (use --dry-run to preview the matrix without Docker)"
  docker info >/dev/null 2>&1 || die "cannot talk to the Docker daemon (is it running? do you have permission?)"
  DOCKER_VERSION=$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo "N/A")

  if [ -e /etc/nv_tegra_release ]; then
    warn "Jetson (L4T) detected: nvidia/cuda images target server-class ARM (sbsa). Use nvcr.io/nvidia/l4t-* images for Jetson."
  fi

  query_host_gpu
  GPU_ACTIVE=0
  GPU_NOTE="enabled"
  if [ "$GPU_MODE" = off ]; then
    GPU_NOTE="disabled (--no-gpu): manifest/pull checks only"
  elif [ "$HOST_GPU_OK" = 0 ]; then
    [ "$REQUIRE_GPU" = 1 ] && die "no working nvidia-smi on this host and --require-gpu was set"
    warn "no NVIDIA GPU/driver detected on the host; falling back to --no-gpu behaviour"
    GPU_NOTE="not available on host: manifest/pull checks only"
  else
    GPU_ACTIVE=1
  fi
  [ "$GPU_MODE" = off ] && [ "$REQUIRE_GPU" = 1 ] && die "--no-gpu and --require-gpu are contradictory"

  if have timeout; then TIMEOUT_BIN=timeout; elif have gtimeout; then TIMEOUT_BIN=gtimeout; fi
  PROBE=$(probe_script)

  START_TIME=$(date +"%Y-%m-%d %H:%M:%S %Z")
  local ts
  ts=$(date +"%Y-%m-%d_%H-%M-%S")
  mkdir -p "$REPORT_DIR"
  MD_REPORT="${REPORT_DIR}/cuda_test_report_${ts}.md"
  CSV_REPORT="${REPORT_DIR}/cuda_test_report_${ts}.csv"
  echo "version,image,arch,platforms_in_tag,host_driver,driver_max_cuda,container_toolkit_cuda,toolkit_source,status,notes" > "$CSV_REPORT"

  log "=== Running CUDA Test Matrix (${SCRIPT_NAME} ${SCRIPT_VERSION}) ==="
  log "Host: ${HOST_UNAME} | ${HOST_OS} | Docker ${DOCKER_VERSION}"
  log "GPU : ${HOST_GPU} | driver ${HOST_DRIVER} | driver max CUDA ${HOST_DRIVER_MAX_CUDA}"
  log "Mode: ${GPU_NOTE} | archs: ${ARCHS}"
  log ""

  local ver
  for ver in $VERSIONS; do
    test_version "$ver"
  done

  write_markdown

  log ""
  log "=== Test Complete: ${N_TOTAL} checks, ${N_PASS} passed, ${N_FAIL} failed, ${N_SKIP} skipped ==="
  log "Markdown Report: $MD_REPORT"
  log "CSV Report:      $CSV_REPORT"

  if [ "$N_FAIL" -gt 0 ] && [ "$FAIL_ON_ERROR" = 1 ]; then
    exit 1
  fi
  exit 0
}

GPU_ACTIVE=0; GPU_NOTE=""; ARCHS=""; PROBE=""; START_TIME=""; DOCKER_VERSION="N/A"
main "$@"
