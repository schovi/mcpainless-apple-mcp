.DEFAULT_GOAL := build

SWIFT ?= swift
APPLICATIONS_DIR ?= /Applications
SIGNING_IDENTITY ?= Developer ID Application

.PHONY: build stop install start reinstall

build:
	$(SWIFT) build -c release

stop:
	python3 scripts/reinstall.py stop

install:
	python3 scripts/reinstall.py install --applications-dir "$(APPLICATIONS_DIR)" --signing-identity "$(SIGNING_IDENTITY)"

start:
	"$(APPLICATIONS_DIR)/AMCP.app/Contents/MacOS/amcp" install-agent

# Build first: the old app stays usable during the build and is stopped only for the swap.
reinstall:
	$(MAKE) build
	$(MAKE) stop
	$(MAKE) install
	$(MAKE) start
