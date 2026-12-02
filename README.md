# CUDA Docker Test Matrix

[![Lint](https://img.shields.io/badge/lint-shellcheck-brightgreen)](.github/workflows/lint.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A single-file Bash tool that answers one question:

> **"Which `nvidia/cuda` container images actually work on this machine, with this driver, on this CPU architecture?"**

It takes a matrix of CUDA versions (× CPU architectures), checks that each image tag exists and supports your platform, pulls it, runs it with `--gpus all`, records what it found, and writes a **Markdown** report (for wikis and pull requests) and a **CSV** report (for spreadsheets and dashboards). It supports **x86_64 (amd64)** and **ARM64 (aarch64/sbsa)** hosts, including newer CUDA 12.x and 13.x releases.

- [What it does](#what-it-does)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Options](#options)
- [Configuration file and environment variables](#configuration-file-and-environment-variables)
- [Understanding the results: driver vs. toolkit](#understanding-the-results-driver-vs-toolkit)
- [Example output](#example-output)
- [Suggested use cases](#suggested-use-cases)
- [Adding new CUDA versions](#adding-new-cuda-versions)
- [ARM and x86 notes](#arm-and-x86-notes)
- [CI](#ci)
- [Troubleshooting](#troubleshooting)
- [Roadmap](#roadmap)
- [Repository layout](#repository-layout)
- [Contributing and license](#contributing-and-license)

## What it does

For every `CUDA version × architecture` combination the script:

1. **Builds the image name** – `nvidia/cuda:<version>-<type>-<os>`, e.g. `nvidia/cuda:12.6.3-base-ubuntu22.04`.
2. **Checks the registry first** – `docker manifest inspect` confirms the tag exists and lists the platforms (`linux/amd64`, `linux/arm64`) it was published for. Missing tags and unsupported architectures are reported precisely instead of as a vague "pull failed".
3. **Pulls the image** with `docker pull --platform linux/<arch>`.
4. **Runs it** (native architecture only) with `docker run --rm --gpus all --platform linux/<arch>` and a small probe that records:
   - the **driver's maximum CUDA version** from `nvidia-smi` (a property of the *host driver*),
   - the **CUDA toolkit version inside the image**, read from `/usr/local/cuda/version.json` → `version.txt` → `nvcc --version` → the `CUDA_VERSION` environment variable (first one that works).
5. **Classifies the result** – `PASS`, `DRIVER_TOO_OLD`, `RUN_FAILED`, `PULL_FAILED`, `NOT_FOUND`, `ARCH_UNSUPPORTED`, … (see [status values](#status-values)).
6. **Writes reports** with host facts (architecture, OS, Docker version, GPU model, driver) and one row per tested combination, and **exits non-zero if anything failed** so it can gate CI jobs or upgrade scripts.

Foreign architectures (say `--arch all` on an x86 box) are checked with **manifest + pull only**: a container built for another CPU architecture can only run under QEMU emulation, which cannot use the GPU, so the script does not pretend to test it.

### Improvements over the original script

This repo grew out of a ~60 line script. The original logic is still recognizable, but these problems were fixed:

| Original behavior | Problem | Now |
|---|---|---|
| Rows appended before the table header, then `cat \| tail -n +7` | Malformed, duplicated Markdown table | Rows are collected, then written once as header → rows → summary |
| Column named `cuda_reported` | `nvidia-smi` in a container reports the **host driver's** max CUDA, not the image's toolkit — misleading | Separate `driver_max_cuda` and `container_toolkit_cuda` columns, explained below |
| Read `/usr/local/cuda/version.txt` | File does not exist since CUDA 11.1 → always `N/A` | `version.json` → `version.txt` → `nvcc` → `$CUDA_VERSION` |
| `grep -oP` | GNU-only; fails on macOS/BusyBox | Portable `sed`/`grep -E`/`awk` |
| `nvidia-smi` host query repeated for every row | Slow, noisy | Queried once |
| Always `✅ Passed` unless pull failed | A failed `docker run` still looked green | Distinct failure statuses, driver-too-old detection, non-zero exit code |
| Hand-rolled CSV quoting | Embedded quotes/newlines break the file | RFC 4180 escaping |
| Hard-coded list, x86 only, no flags | Edit the script to change anything | CLI flags, config file, env vars, `--discover`, amd64 + arm64 |
| `13.3.0` etc. assumed to exist | Silent "pull failed" for typos / retired tags | Manifest check with a clear `NOT_FOUND` status |

## Requirements

| Requirement | Needed for | Notes |
|---|---|---|
| **Bash 3.2+**, `sed`, `awk`, `grep`, `sort` | everything | Written to avoid GNU-only flags and Bash 4 features (macOS default Bash works for `--dry-run` / `--no-gpu`). Primarily tested on Linux with Bash 5. |
| **Docker Engine** 20.10+ (or Docker Desktop) | everything except `--dry-run` | `docker manifest` and `docker pull --platform` must be available. |
| **NVIDIA driver** on the host | GPU runs | `nvidia-smi` must work on the host. Without it the script automatically drops to manifest/pull-only mode (or aborts with `--require-gpu`). |
| **[NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)** | GPU runs | Provides `--gpus all`. Verify with `docker run --rm --gpus all nvidia/cuda:12.6.3-base-ubuntu22.04 nvidia-smi`. |
| `curl` | `--discover` only | `jq` is used if present, but is optional. |
| `timeout` (GNU coreutils) | optional | Used to cap each container run if available (`gtimeout` on macOS with Homebrew coreutils). |
| `qemu-user-static` / binfmt | *not required* | Only needed if *you* want to emulate a foreign architecture; this script never runs foreign-arch containers. |

## Quick start

```bash
git clone https://github.com/YOUR-ACCOUNT/cuda-docker-test-matrix.git
cd cuda-docker-test-matrix

# 1. See what would run - no Docker or GPU needed
./scripts/cuda-test-matrix.sh --dry-run

# 2. Run the default matrix on this machine's architecture
./scripts/cuda-test-matrix.sh

# 3. Reports are in ./cuda-test-reports/
ls cuda-test-reports/
```

The default matrix is `12.4.1 12.6.3 12.9.1 13.0.2 13.3.0 13.5.0` on `ubuntu22.04`, `base` images, host architecture. Every one of those tags was verified on Docker Hub for both `linux/amd64` and `linux/arm64` on 2026-12-02. Use `make`, if you prefer: `make run`, `make test`, `make lint`.

## Options

Run `./scripts/cuda-test-matrix.sh --help` for the authoritative list. Long options also accept `--opt=value`.

| Option | Default | Description |
|---|---|---|
| `-v, --versions LIST` | `12.4.1 12.6.3 12.9.1 13.0.2 13.3.0 13.5.0` | CUDA versions, comma or space separated. |
| `-o, --os NAME` | `ubuntu22.04` | OS suffix of the image tag: `ubuntu22.04`, `ubuntu24.04`, `ubuntu26.04`, `ubi9`, `ubi10`, `rockylinux9`, `oraclelinux9`, … |
| `-t, --type TYPE` | `base` | `base`, `runtime`, `devel`, `cudnn-runtime`, `cudnn-devel` (`cudnn` = `cudnn-runtime`). |
| `-a, --arch ARCH` | `auto` | `auto` (host via `uname -m`: `x86_64`→`amd64`, `aarch64`/`arm64`→`arm64`), `amd64`, `arm64`, or `all`. |
| `--repo IMAGE` | `nvidia/cuda` | Image repository; e.g. `nvcr.io/nvidia/cuda` or a private mirror. |
| `--discover` | off | Look up the newest tags on Docker Hub for the chosen `--os`/`--type` instead of `--versions`. |
| `--discover-count N` | `8` | With `--discover`: keep the newest patch release of the latest *N* CUDA minor series. |
| `--no-gpu` | off | Skip GPU use: verify manifest/platforms/pull, and read the toolkit version without `--gpus`. Result: `PASS_NO_GPU`. |
| `--require-gpu` | off | Abort with exit 2 if the host has no working `nvidia-smi` (otherwise the script degrades to `--no-gpu` with a warning). |
| `--detailed` / `--no-detailed` | detailed | Detect the toolkit version inside the container, or only run `nvidia-smi`. |
| `--timeout SEC` | `300` | Maximum time per `docker run` (needs `timeout`/`gtimeout`). |
| `--skip-missing` | off | Tags that don't exist are `SKIPPED` rather than failures (handy for a shared version list across several OS images). |
| `--cleanup` | off | `docker rmi` images that this run pulled (large `devel`/`cudnn` images add up). |
| `--no-fail` | off | Always exit 0, even when tests failed. |
| `--dry-run` | off | Print the planned matrix and exit. No Docker or GPU required. |
| `-r, --report-dir DIR` | `./cuda-test-reports` | Output directory. |
| `-c, --config FILE` | – | Read settings from a file ([format below](#configuration-file-and-environment-variables)). |
| `-V, --version` / `-h, --help` | | |

**Exit codes:** `0` every check passed (or was skipped) · `1` at least one check failed · `2` usage or environment problem (bad flag, no Docker, no GPU with `--require-gpu`).

### Examples

```bash
# Only the versions you ship, runtime images
./scripts/cuda-test-matrix.sh -v 12.6.3,13.0.2 -t runtime

# Ubuntu 24.04, both architectures (x86 host: amd64 run + arm64 manifest/pull check)
./scripts/cuda-test-matrix.sh --os ubuntu24.04 --arch all

# The four newest CUDA minor series that exist for Rocky Linux 9 devel images
./scripts/cuda-test-matrix.sh --discover --discover-count 4 --os rockylinux9 --type devel

# Laptop or CI runner without a GPU: verify tags + platforms + pulls only
./scripts/cuda-test-matrix.sh --no-gpu --arch all

# Reports to a specific folder, never fail the shell
./scripts/cuda-test-matrix.sh -r /var/reports/cuda --no-fail

# cuDNN images, pulling from NGC to avoid Docker Hub rate limits
./scripts/cuda-test-matrix.sh --type cudnn-runtime --repo nvcr.io/nvidia/cuda
```

### Status values

| Status | Meaning | Counts as |
|---|---|---|
| `PASS` | Container started with the GPU; `nvidia-smi` worked inside it | pass |
| `PASS_NO_GPU` | Container started, toolkit version read, GPU not exercised (`--no-gpu` or no GPU on host) | pass |
| `PULL_OK` | Foreign architecture: manifest verified and image pulled (not run) | pass |
| `SKIPPED` | Tag missing and `--skip-missing` was given | neutral |
| `NOT_FOUND` | Tag does not exist on the registry | **fail** |
| `ARCH_UNSUPPORTED` | Tag exists but has no image for that architecture | **fail** |
| `PULL_FAILED` | Registry/network/auth/disk error while pulling | **fail** |
| `DRIVER_TOO_OLD` | Container refused to start: the image requires a newer driver (`unsatisfied condition: cuda>=…`, "CUDA driver version is insufficient") | **fail** |
| `RUN_FAILED` | Any other run failure: toolkit missing/misconfigured, `nvidia-smi` failing inside the container, timeout | **fail** |

## Configuration file and environment variables

Precedence, lowest to highest: **built-in defaults → config file → `CTM_*` environment variables → command-line flags**.

A config file is simple `KEY=value` lines (it is *parsed*, never sourced, so it cannot run code). See [`config/versions.conf`](config/versions.conf) for every key. Use it with `--config FILE`, the `CTM_CONFIG` variable, or by copying it to `./cuda-test-matrix.conf`, which is picked up automatically.

```ini
VERSIONS="12.6.3 13.0.2 13.5.0"
OS=ubuntu24.04
TYPE=runtime
ARCH=auto
FAIL_ON_ERROR=true
```

Environment variables: `CTM_VERSIONS`, `CTM_OS`, `CTM_TYPE`, `CTM_ARCH`, `CTM_REPO`, `CTM_REPORT_DIR`, `CTM_TIMEOUT`, `CTM_CONFIG`.

## Understanding the results: driver vs. toolkit

This is the most commonly misunderstood part of CUDA in containers, so the report keeps the two numbers apart.

```
┌───────────────────────── container ─────────────────────────┐
│  CUDA toolkit  (runtime libs, nvcc, cuBLAS … from the image)│  ← "Container toolkit CUDA"
└───────────────▲─────────────────────────────────────────────┘
                │  libcuda.so injected at start-up by the
                │  NVIDIA Container Toolkit
┌───────────────┴──────────── host ───────────────────────────┐
│  NVIDIA kernel driver + libcuda.so                           │  ← "Driver max CUDA"
└──────────────────────────────────────────────────────────────┘
```

- The **toolkit** (what the image tag selects, like `12.6.3`) lives *inside* the image.
- The **driver** lives on the *host*; the container borrows it. Images do not contain a driver.
- `nvidia-smi` prints a `CUDA Version: X.Y` in its header. That is **the newest CUDA version the host driver can support**, *not* the toolkit installed in the container. Running `nvidia-smi` inside `nvidia/cuda:12.4.1-base` on a host with a CUDA 13.0 driver prints `13.0`. That is why the report's column is called **`driver_max_cuda`**, and the *actual* image version is a separate column, **`container_toolkit_cuda`**.

Rules of thumb (verify against [NVIDIA's CUDA compatibility documentation](https://docs.nvidia.com/deploy/cuda-compatibility/) for your exact versions):

- **Newer driver, older toolkit: works.** Drivers are backward compatible, so a CUDA 13-era driver runs CUDA 12.x images.
- **Older driver, newer toolkit: usually blocked.** The images carry `NVIDIA_REQUIRE_CUDA` constraints, so the container refuses to start with `unsatisfied condition: cuda>=…` (reported here as `DRIVER_TOO_OLD`).
- **Minor-version compatibility:** within one major release (all of CUDA 12.x, for example) an application built with a newer minor toolkit can run on any driver that supports the major's first release (R525+ for CUDA 12.x on Linux, R580+ for CUDA 13.x), with some features unavailable. When the report shows `driver max CUDA` lower than the toolkit in the same major, the note column says so.
- **Forward-compatibility package (`cuda-compat-*`):** data-center GPUs can run a *newer major* toolkit on an older driver via NVIDIA's compat libraries. Not applicable to GeForce/Quadro boards. The script does not enable it.
- A driver upgrade does **not** require rebuilding images; a toolkit upgrade can require a newer driver. That asymmetry is why validating the driver against a version matrix before a rollout is useful.

## Example output

> The following is **example output**, generated with the offline mock in `tests/mock-bin` (no real GPU was involved) to show the format. Your hardware, driver and results will differ. Full files are in [`examples/`](examples/).

**Markdown** (`cuda_test_report_<timestamp>.md`) – results section of an *example* run on an **x86_64** host with `--arch all`:

> *Example output – not a real run.*

| CUDA tag | Arch | Platforms in tag | Driver max CUDA | Container toolkit CUDA | Toolkit source | Status | Notes |
|----------|------|------------------|-----------------|------------------------|----------------|--------|-------|
| 12.4.1 | amd64 | amd64+arm64 | 13.0 | 12.4.1 | version.json | ✅ PASS |  |
| 12.4.1 | arm64 | amd64+arm64 | - | - | - | ✅ PULL OK | cross-arch (host is amd64): manifest + pull only; a GPU run needs a native arm64 host |
| 12.6.3 | amd64 | amd64+arm64 | 13.0 | 12.6.3 | version.json | ✅ PASS |  |
| 12.6.3 | arm64 | amd64+arm64 | - | - | - | ✅ PULL OK | cross-arch (host is amd64): manifest + pull only; a GPU run needs a native arm64 host |
| 12.9.1 | amd64 | amd64+arm64 | 13.0 | 12.9.1 | version.json | ✅ PASS |  |
| 12.9.1 | arm64 | amd64+arm64 | - | - | - | ✅ PULL OK | cross-arch (host is amd64): manifest + pull only; a GPU run needs a native arm64 host |
| 13.0.2 | amd64 | amd64+arm64 | 13.0 | 13.0.2 | version.json | ✅ PASS |  |
| 13.0.2 | arm64 | amd64+arm64 | - | - | - | ✅ PULL OK | cross-arch (host is amd64): manifest + pull only; a GPU run needs a native arm64 host |

**8** checks: **8** passed, **0** failed, **0** skipped.

**CSV** (`cuda_test_report_<timestamp>.csv`) – first rows of the same *example* run:

```csv
version,image,arch,platforms_in_tag,host_driver,driver_max_cuda,container_toolkit_cuda,toolkit_source,status,notes
"12.4.1","nvidia/cuda:12.4.1-base-ubuntu22.04","amd64","amd64+arm64","580.65.06","13.0","12.4.1","version.json","PASS",""
"12.4.1","nvidia/cuda:12.4.1-base-ubuntu22.04","arm64","amd64+arm64","580.65.06","","","","PULL_OK","cross-arch (host is amd64): manifest + pull only; a GPU run needs a native arm64 host"
"12.6.3","nvidia/cuda:12.6.3-base-ubuntu22.04","amd64","amd64+arm64","580.65.06","13.0","12.6.3","version.json","PASS",""
"12.6.3","nvidia/cuda:12.6.3-base-ubuntu22.04","arm64","amd64+arm64","580.65.06","","","","PULL_OK","cross-arch (host is amd64): manifest + pull only; a GPU run needs a native arm64 host"
```

CSV columns: `version, image, arch, platforms_in_tag, host_driver, driver_max_cuda, container_toolkit_cuda, toolkit_source, status, notes`. All fields are quoted and embedded quotes are doubled, so the file opens cleanly in Excel, Google Sheets, pandas and `csvkit`.

## Suggested use cases

1. **Validate a new NVIDIA driver before a fleet rollout.** Install the candidate driver on one canary node, run `./scripts/cuda-test-matrix.sh --require-gpu`, and only proceed if the exit code is `0`. A `DRIVER_TOO_OLD` or `RUN_FAILED` row names the exact CUDA version that would break.
2. **Pre-upgrade checks.** Before bumping Docker, the NVIDIA Container Toolkit, the kernel, or the driver, capture a baseline report; re-run afterwards and diff the CSVs.
3. **Choose a base image for ML projects.** Run the matrix with `--type runtime` / `cudnn-runtime` and your target OS to see which CUDA versions your fleet's drivers can run, then pin the highest one all nodes support.
4. **CI regression on GPU runners.** Use [`gpu-matrix.yml`](.github/workflows/gpu-matrix.yml) on self-hosted runners; the job fails when a CUDA/driver combination regresses, and the Markdown report appears in the job summary.
5. **Documenting compatibility for a team wiki.** Commit the Markdown report, or paste it into Confluence/Notion/GitHub wiki. The "How to read this report" footer and host table make it self-explanatory.
6. **Mixed x86/ARM clusters.** Run on one node of each type (`--arch auto`) *and* `--arch all` from either to confirm every tag is published for both architectures. Typical ARM+GPU targets: **NVIDIA Grace Hopper (GH200)/Grace Blackwell (GB200)** servers and **AWS Graviton + GPU (g5g, NVIDIA T4G)** instances.
7. **Scheduled "new CUDA release" watcher.** Run `--discover --no-gpu --arch all` weekly from any CI runner to catch new tags, removed tags, or missing ARM builds.
8. **Support triage.** Ask users to attach the Markdown report to bug reports: it contains the driver, GPU, Docker version, and what actually ran.

## Adding new CUDA versions

NVIDIA publishes new CUDA images regularly and retires old tags, so treat the version list as data that you maintain.

1. **Find what exists**
   - Quickest: `./scripts/cuda-test-matrix.sh --discover --dry-run --os ubuntu22.04` prints the newest tags.
   - Or browse <https://hub.docker.com/r/nvidia/cuda/tags> (filter by e.g. `base-ubuntu24.04`).
   - Or by API: `curl -s 'https://hub.docker.com/v2/repositories/nvidia/cuda/tags?page_size=100&name=-base-ubuntu24.04'`.
2. **Add it to the list** – edit `VERSIONS` in [`config/versions.conf`](config/versions.conf) (and, if you want it as a built-in default, the `VERSIONS=` line at the top of `scripts/cuda-test-matrix.sh`; the `--help` text updates itself).
3. **Try it**: `./scripts/cuda-test-matrix.sh -v 13.6.0 --arch all`. A `NOT_FOUND` row means the tag isn't published yet (or for that OS).
4. **Record it** in [`CHANGELOG.md`](CHANGELOG.md).

Things worth knowing about the tag landscape (checked on Docker Hub, 2026-12-02):

- Tags are `<major>.<minor>.<patch>-<type>-<os>`; there is no `12.7.x` and no `13.4.0` (the series jump from `13.3.x` to `13.4.1`). Do not guess – use `--discover`.
- `ubuntu22.04` carries 12.0.0 → 12.9.2 and 13.0.0 → 13.5.0; `ubuntu24.04` starts at 12.5.1 (so `12.4.1` is `NOT_FOUND` there – use `--skip-missing` for shared lists); `ubuntu26.04` already exists for 13.5.0.
- Besides Ubuntu, `ubi8/9/10`, `rockylinux8/9/10`, `oraclelinux8/9/10`, `amzn2023`, `opensuse15`/`suse16` and Azure Linux (`azl3`/`azl4`) variants are published for recent CUDA versions. Not every type exists for every OS (e.g. `suse16` has no `cudnn-*` images).
- Both `linux/amd64` and `linux/arm64` were published for every `ubuntu22.04`/`ubuntu24.04` `base` tag in the ranges above. The `arm64` images are **SBSA** (server-class ARM) builds.
- NVIDIA eventually deletes end-of-life tags. If an old tag in your config becomes `NOT_FOUND`, remove it or use `--skip-missing`.

## ARM and x86 notes

- **Detection:** `--arch auto` maps `uname -m` → `x86_64`/`amd64` ⇒ `amd64`, `aarch64`/`arm64` ⇒ `arm64`. Every row records its architecture.
- **Native vs. cross-architecture:** the script passes `--platform linux/<arch>` to both `docker pull` and `docker run`. A *native* row is fully executed with the GPU. A *cross-architecture* row (e.g. `arm64` on an x86 host) is **manifest + pull only**, because running it needs QEMU/binfmt emulation (`docker run --privileged --rm tonistiigi/binfmt --install arm64`) and emulated containers cannot access the GPU.
- **Classic image store caveat:** with Docker's classic (non-containerd) image store, a local tag can only point at one platform at a time; pulling `arm64` replaces a local `amd64` copy of the same tag. The script always re-pulls with `--platform` before running, so results stay correct, but you may see repeated downloads. Enable Docker's containerd image store to keep both, or use `--cleanup`.
- **Server ARM (`sbsa`):** the `nvidia/cuda` `arm64` images target ARM server platforms such as **Grace Hopper / Grace Blackwell** and **AWS Graviton + NVIDIA T4G (g5g)**. They work on any ARM64 host with an NVIDIA driver and Container Toolkit installed.
- **NVIDIA Jetson is a different case.** Jetson (Orin, Xavier, Nano, …) uses an integrated GPU, the L4T/JetPack software stack, and its own images (`nvcr.io/nvidia/l4t-base`, `l4t-jetpack`, `l4t-cuda`, …) – not `nvidia/cuda`. The script warns if it detects `/etc/nv_tegra_release`. Point `--repo` at an L4T repository and supply tags that exist there if you want to adapt it; see NVIDIA's documentation for your JetPack release.
- **Apple Silicon / Docker Desktop:** `arm64` images can be pulled and manifest-checked (`--no-gpu`), but there is no NVIDIA GPU to run them on.
- **Mixed fleets:** run the script on one node of each architecture. Reports include the host architecture so results can be merged side by side.

## CI

| Workflow | Runs on | Purpose |
|---|---|---|
| [`lint.yml`](.github/workflows/lint.yml) | GitHub-hosted `ubuntu-latest` | `bash -n`, ShellCheck, and the offline mock test-suite (`tests/run-tests.sh`) on every push/PR. |
| [`gpu-matrix.yml`](.github/workflows/gpu-matrix.yml) | **self-hosted** GPU runners (manual `workflow_dispatch`) | Runs the real matrix on your x64 and ARM64 GPU machines, publishes the report to the job summary and as an artifact. |

GitHub-hosted runners have no GPUs. To use `gpu-matrix.yml`, register self-hosted runners with the labels `self-hosted`, `linux`, `gpu` plus `X64` or `ARM64` (the architecture labels GitHub assigns automatically), with Docker, the NVIDIA driver and Container Toolkit installed. Adjust the `runs-on` labels in the workflow to match your runners.

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `could not select device driver "" with capabilities: [[gpu]]` | NVIDIA Container Toolkit not installed or Docker not configured: `sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker`. |
| `DRIVER_TOO_OLD` / `unsatisfied condition: cuda>=13.0` / "CUDA driver version is insufficient for CUDA runtime version" | Host driver is older than the image needs. Upgrade the driver, or test an older CUDA tag. (Advanced: `-e NVIDIA_DISABLE_REQUIRE=true` bypasses the check, but CUDA calls may still fail.) |
| `NOT_FOUND` | Tag doesn't exist for that OS/type. Run with `--discover --dry-run` or check Docker Hub. Remember `12.4.1` isn't published for `ubuntu24.04`. |
| `ARCH_UNSUPPORTED` | The tag has no image for that platform, e.g. an older tag with no `arm64` build. |
| `PULL_FAILED` with `toomanyrequests` | Docker Hub rate limit. `docker login`, or use `--repo nvcr.io/nvidia/cuda`, or a mirror. |
| `nvidia-smi failed in container` | The container started but couldn't talk to the driver: driver/library version mismatch (reboot after a driver upgrade, or reload the kernel module), or the GPU is in a bad state. Check `nvidia-smi` on the host. |
| "no NVIDIA GPU/driver detected … falling back" | Host `nvidia-smi` doesn't work. Fix the driver, or pass `--no-gpu` intentionally. Use `--require-gpu` in CI to make this fatal. |
| `Toolkit source` is `env CUDA_VERSION` for a `base` image | Normal: `base` images contain no toolkit files, so the script falls back to the `CUDA_VERSION` variable the image sets. `runtime`/`devel` images report `version.json`. |
| `toolkit version not detectable` | The image lacks `sh`/`sed`/`tr`, or is not a standard `nvidia/cuda` image. |
| `cannot talk to the Docker daemon` | Daemon not running, or your user isn't in the `docker` group. |
| Docker < 20.10 | `--gpus` is unavailable; upgrade Docker. |
| Cross-arch rows say `PULL OK` only | By design. See [ARM and x86 notes](#arm-and-x86-notes). |
| Jetson | Not supported by `nvidia/cuda` images; see the Jetson note above. |

## Roadmap

- [ ] Scheduled workflow that opens an issue when `--discover` finds a CUDA release newer than the defaults.
- [ ] Optional forward-compatibility mode (`cuda-compat` package) to test a newer major on an older driver.
- [ ] Jetson/L4T profile with the right image repository and tag scheme.
- [ ] Optional smoke test inside the container, such as a tiny `cudaMalloc`/vector-add in `devel` images, beyond `nvidia-smi`.
- [ ] JSON output for dashboards, and a `--compare previous.csv` mode that highlights regressions.
- [ ] Parallel pulls, and a `--driver-min` table that cross-checks the host driver against NVIDIA's published minimums.
- [ ] macOS runner in CI to guard Bash 3.2 compatibility.
- [ ] Sample Prometheus/Grafana exporter for fleet-wide compatibility.

Ideas and PRs welcome - see [CONTRIBUTING.md](CONTRIBUTING.md).

## Repository layout

```
cuda-docker-test-matrix/
├── README.md
├── LICENSE                      MIT (placeholder copyright holder: YOUR NAME)
├── CHANGELOG.md
├── CONTRIBUTING.md
├── Makefile                     make lint | test | check | run | dry-run
├── .gitignore  .editorconfig
├── scripts/
│   └── cuda-test-matrix.sh      the tool
├── config/
│   └── versions.conf            example config file
├── examples/                    EXAMPLE reports (x86_64 and ARM64/Grace Hopper style)
├── tests/
│   ├── run-tests.sh             offline test-suite
│   └── mock-bin/                mock docker / nvidia-smi / uname
└── .github/
    ├── workflows/lint.yml       ShellCheck + bash -n + offline tests (GitHub-hosted)
    ├── workflows/gpu-matrix.yml real matrix on self-hosted x64 + ARM64 GPU runners
    ├── dependabot.yml
    ├── PULL_REQUEST_TEMPLATE.md
    └── ISSUE_TEMPLATE/
```

## Testing status

The script is checked with ShellCheck and `bash -n`, and the offline suite in `tests/run-tests.sh` (30+ assertions) exercises report generation, every status value, flags, config/env precedence and the in-container probe against a mock `docker`/`nvidia-smi`. It does **not** replace a run on real GPU hardware; the first run on your own x86_64 and ARM64 GPU hosts is the real integration test, and issues are welcome.

## Contributing and license

See [CONTRIBUTING.md](CONTRIBUTING.md). Licensed under the [MIT License](LICENSE).

CUDA, NVIDIA, Jetson, Grace Hopper and related names are trademarks of NVIDIA Corporation. This project is not affiliated with or endorsed by NVIDIA.
