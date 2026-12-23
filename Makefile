.DEFAULT_GOAL := build

SWIFT ?= swift
APPLICATIONS_DIR ?= /Applications
# Empty: the script picks the best certificate in the keychain, or signs ad hoc.
SIGNING_IDENTITY ?=

.PHONY: build test screenshots stop install start reinstall

build:
	$(SWIFT) build -c release

test:
	$(SWIFT) test

# Redraws docs/images from the real views with made-up data.
screenshots:
	AMCP_SCREENSHOTS=1 $(SWIFT) test --filter writeScreenshots

stop:
	python3 scripts/reinstall.py stop

install:
	python3 scripts/reinstall.py install --applications-dir "$(APPLICATIONS_DIR)" --signing-identity "$(SIGNING_IDENTITY)"

start:
	"$(APPLICATIONS_DIR)/AMCP.app/Contents/MacOS/amcp" install-agent

# The old app stays usable during the build and the signing. The install stops it only for the swap.
reinstall:
	$(MAKE) build
	$(MAKE) install
	$(MAKE) start
