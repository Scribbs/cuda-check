# Contributing

Thanks for helping improve CUDA Docker Test Matrix! Bug reports, new OS/arch coverage, and docs fixes are all welcome.

## Quick setup

```bash
git clone https://github.com/YOUR-ACCOUNT/cuda-docker-test-matrix.git
cd cuda-docker-test-matrix
make check        # bash -n + shellcheck + offline tests
```

You need `bash`, [`shellcheck`](https://www.shellcheck.net/) (`apt install shellcheck`, `brew install shellcheck`), and nothing else for development: the test-suite uses a mock `docker` and `nvidia-smi` (see `tests/mock-bin/`), so no GPU or Docker daemon is required.

## Making changes

1. Branch from `main`.
2. Keep the script **POSIX-tool portable**: no `grep -P`, no GNU-only `sed`/`date`/`sort` flags, no Bash 4+ features (associative arrays, `mapfile`, `${var,,}`) – macOS ships Bash 3.2.
3. Keep `set -euo pipefail` working: guard commands that may legitimately fail with `|| true` or `if`.
4. Anything that runs *inside* the container (`probe_script`) must be plain POSIX `sh` and use only `sed`, `tr`, `cut`, `head`.
5. Add or update tests in `tests/run-tests.sh` (and fake tags in `tests/mock-bin/docker` if you need a new scenario).
6. Update `README.md` (options table, examples) and `CHANGELOG.md` under **Unreleased**.
7. Run `make check` before opening a PR. CI runs the same.

## Adding a CUDA version, OS or architecture

- New CUDA version: see "Adding new CUDA versions" in the README. Verify the tag exists first (`./scripts/cuda-test-matrix.sh --discover --dry-run`, or `docker manifest inspect nvidia/cuda:<tag>`); do not guess tags.
- New default list: change `VERSIONS` in both `scripts/cuda-test-matrix.sh` and `config/versions.conf`, then note the verification date in the comment and CHANGELOG.
- New architecture (e.g. `ppc64le`): extend `detect_host_arch`, the `--arch` validation, `ARCHS` handling in `main`, and the README ARM/x86 section.

## Real-hardware testing

The mock suite cannot prove GPU behavior. If you change container-run logic, please also run the script on a real GPU host (amd64 and, if possible, arm64) and mention the hardware, driver and Docker version in the PR.

## Reporting bugs

Use the bug-report template. Please attach the Markdown report (it includes host, driver and Docker details) and the full console output. Remove any hostnames or paths you don't want to share.

## Releasing (maintainers)

1. Bump `SCRIPT_VERSION` in `scripts/cuda-test-matrix.sh`.
2. Move `Unreleased` entries in `CHANGELOG.md` under a new version heading with the date.
3. `make check`, commit, `git tag vX.Y.Z`, push the tag.

## Code of conduct

Be kind and constructive. Assume good faith. Harassment of any kind is not tolerated.
