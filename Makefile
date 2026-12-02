SCRIPTS := scripts/cuda-test-matrix.sh tests/run-tests.sh tests/mock-bin/docker tests/mock-bin/nvidia-smi tests/mock-bin/uname

.PHONY: help lint test check dry-run run clean

help:           ## Show this help
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | sed -E 's/:.*##/ -/'

lint:           ## bash -n + shellcheck
	@for f in $(SCRIPTS); do bash -n $$f || exit 1; done
	shellcheck -x $(SCRIPTS)

test:           ## offline test-suite (mock docker, no GPU needed)
	tests/run-tests.sh

check: lint test ## lint + test

dry-run:        ## print the default matrix without running Docker
	scripts/cuda-test-matrix.sh --dry-run --arch all

run:            ## run the default matrix on this machine
	scripts/cuda-test-matrix.sh

clean:          ## remove generated reports
	rm -rf cuda-test-reports
