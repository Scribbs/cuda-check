# Examples

> **These files are example output, not results from real hardware.** They were produced with the offline mock in `tests/mock-bin` purely to show the report format. GPU names, driver versions and results are made up for illustration.

| File | Scenario |
|---|---|
| `sample-report-x86_64.md` / `.csv` | x86_64 host with a GPU, `--arch all`: amd64 rows executed, arm64 rows manifest + pull only |
| `sample-report-grace-hopper-arm64.md` / `.csv` | ARM64 (Grace Hopper-style) host, `--arch all`: arm64 rows executed, amd64 rows manifest + pull only |

Regenerate your own with:

```bash
./scripts/cuda-test-matrix.sh --arch all -r ./cuda-test-reports
```
