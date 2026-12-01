PYTHON ?= python3
QEMU_DISPLAY ?= terminal
.DEFAULT_GOAL := all

.PHONY: all image run test clean
all:
	$(PYTHON) tools/build.py build

image:
	$(PYTHON) tools/build.py image

run:
	$(PYTHON) tools/build.py run --display "$(QEMU_DISPLAY)"

test:
	$(PYTHON) tools/test.py

clean:
	$(PYTHON) tools/build.py clean
