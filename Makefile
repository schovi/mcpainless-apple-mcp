.DEFAULT_GOAL := build

SWIFT ?= swift
APPLICATIONS_DIR ?= /Applications
SIGNING_IDENTITY ?= Developer ID Application

.PHONY: build stop install reinstall

build:
	$(SWIFT) build -c release

stop:
	python3 scripts/reinstall.py stop

install:
	python3 scripts/reinstall.py install --applications-dir "$(APPLICATIONS_DIR)" --signing-identity "$(SIGNING_IDENTITY)"

reinstall:
	$(MAKE) stop
	$(MAKE) build
	$(MAKE) install
