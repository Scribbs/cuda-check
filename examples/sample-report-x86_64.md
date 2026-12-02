> **EXAMPLE OUTPUT (illustrative).** Produced with the offline mock in `tests/mock-bin` to show the report format; hardware names, driver numbers and results are NOT from a real run.

# CUDA Docker Compatibility Test Report

**Generated:** 2026-12-02 10:15:42 EST  
**Script:** cuda-test-matrix.sh 2.0.0

## Host

| Item | Value |
|------|-------|
| Architecture | x86_64 (amd64) |
| OS | Ubuntu 24.04.3 LTS |
| Docker | 28.4.0 |
| GPU | NVIDIA A100-SXM4-80GB x1 |
| NVIDIA driver | 580.65.06 |
| Driver max CUDA (nvidia-smi) | 13.0 |
| GPU tests | enabled |

## Configuration

- **Image:** `nvidia/cuda:<version>-base-ubuntu22.04`
- **Architectures tested:** amd64 arm64
- **Detailed toolkit detection:** yes

## Results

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

## Summary

**8** checks: **8** passed, **0** failed, **0** skipped.

## How to read this report

- **Driver max CUDA** is what `nvidia-smi` prints inside the container. It is the highest CUDA version the *host driver* supports, **not** the toolkit version in the image.
- **Container toolkit CUDA** is the CUDA toolkit version shipped in the image (version.json, version.txt, nvcc or `CUDA_VERSION`; see *Toolkit source*).
- A test passes when the container can run with the host driver. Driver max CUDA may be lower than the toolkit within the same major version (minor-version compatibility).
- **PULL OK** on a non-host architecture means only the manifest and image pull were verified.
