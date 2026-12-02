# Changelog

All notable changes to this project are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [2.0.0] - 2026-12-02

First release as a full repository. Rewrite of the original single-file script.

### Added
- Support for **arm64 (aarch64/sbsa)** as well as **amd64 (x86_64)**: `--arch auto|amd64|arm64|all`, `docker pull/run --platform`, per-row architecture; cross-architecture rows are manifest + pull only.
- Pre-flight `docker manifest inspect` to confirm the tag exists and which platforms it supports.
- CLI flags (`--versions`, `--os`, `--type`, `--arch`, `--repo`, `--report-dir`, `--no-gpu`, `--require-gpu`, `--detailed`, `--timeout`, `--skip-missing`, `--cleanup`, `--no-fail`, `--dry-run`, `--help`, `--version`).
- Config file (`--config`, `config/versions.conf`, `./cuda-test-matrix.conf`) and `CTM_*` environment variables.
- `--discover`: look up the newest tags on Docker Hub (curl required, jq optional).
- Support for other image types (`runtime`, `devel`, `cudnn-*`) and OS variants (`ubuntu24.04`, `ubi9`, `rockylinux9`, …).
- Host facts in the report: architecture, OS, Docker version, GPU model(s), driver version, driver max CUDA.
- Exit codes: `0` pass, `1` test failure, `2` usage/environment error.
- Offline test suite with a mock `docker`/`nvidia-smi`; GitHub Actions workflows for lint and (self-hosted) GPU runs.
- README, CONTRIBUTING, issue/PR templates, example reports.

### Changed
- Default versions updated to tags verified on Docker Hub: `12.4.1 12.6.3 12.9.1 13.0.2 13.3.0 13.5.0` (ubuntu22.04, amd64 + arm64).
- The report column formerly called `cuda_reported` is now `driver_max_cuda` (what `nvidia-smi` reports is the **driver's** maximum CUDA version), with a separate `container_toolkit_cuda` column for the image's real toolkit version.
- Statuses now distinguish `PASS`, `PASS_NO_GPU`, `PULL_OK`, `SKIPPED`, `NOT_FOUND`, `ARCH_UNSUPPORTED`, `PULL_FAILED`, `DRIVER_TOO_OLD`, `RUN_FAILED`.
- Host driver/GPU is queried once instead of once per row.
- Script shebang is `#!/usr/bin/env bash` for portability.

### Fixed
- Broken Markdown report: rows were appended before the table header and then reshuffled with `tail -n +7`, producing a malformed, duplicated table. Rows are now collected and written once (header → rows → summary).
- `/usr/local/cuda/version.txt` does not exist for CUDA ≥ 11.1; the toolkit version is now read from `version.json`, then `version.txt`, then `nvcc --version`, then `$CUDA_VERSION`.
- `grep -oP` (GNU-only) replaced with portable `sed`/`grep -E`/`awk`.
- Run failures (including "driver too old") are no longer reported as passes.
- CSV fields are properly quoted and escaped.

## [1.0.0] - original script

Single `bash` script (not versioned in this repo): looped over a hard-coded list of CUDA versions, ran `nvidia-smi` in each image, and wrote Markdown + CSV reports.

[Unreleased]: https://github.com/YOUR-ACCOUNT/cuda-docker-test-matrix/compare/v2.0.0...HEAD
[2.0.0]: https://github.com/YOUR-ACCOUNT/cuda-docker-test-matrix/releases/tag/v2.0.0
