# Build prometheus-nginxlog-exporter for Linux amd64.
#
# Usage:
#   make build          # cross-compile to dist/prometheus-nginxlog-exporter-linux-amd64
#   make build-local    # build for current OS/arch (development)
#   make test
#   make clean

BINARY_NAME   ?= prometheus-nginxlog-exporter
MODULE        := github.com/martin-helmich/prometheus-nginxlog-exporter
MAIN_PACKAGE  := .

GOOS          ?= linux
GOARCH        ?= amd64
CGO_ENABLED   ?= 0

DIST_DIR      ?= dist
OUTPUT        := $(DIST_DIR)/$(BINARY_NAME)-$(GOOS)-$(GOARCH)

VERSION       ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)
GIT_COMMIT    ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
GIT_BRANCH    ?= $(shell git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)
BUILD_USER    ?= $(shell whoami)@$(shell hostname)
BUILD_DATE    ?= $(shell date -u +%Y-%m-%dT%H:%M:%SZ)

LDFLAGS       := -s -w \
	-X github.com/prometheus/common/version.Version=$(VERSION) \
	-X github.com/prometheus/common/version.Branch=$(GIT_BRANCH) \
	-X github.com/prometheus/common/version.Revision=$(GIT_COMMIT) \
	-X github.com/prometheus/common/version.BuildUser=$(BUILD_USER) \
	-X github.com/prometheus/common/version.BuildDate=$(BUILD_DATE)

GOFLAGS       ?=
BUILD_FLAGS   := -trimpath $(GOFLAGS)

.PHONY: all build build-linux-amd64 build-local test clean verify help

all: build-linux-amd64

help:
	@echo "Targets:"
	@echo "  build-linux-amd64  Build $(OUTPUT) (default)"
	@echo "  build              Alias for build-linux-amd64"
	@echo "  build-local        Build ./$(BINARY_NAME) for host OS/arch"
	@echo "  test               Run unit tests"
	@echo "  verify-config      Show -verify-config usage hint"
	@echo "  clean              Remove build artifacts"
	@echo ""
	@echo "Variables: GOOS=$(GOOS) GOARCH=$(GOARCH) VERSION=$(VERSION)"

build: build-linux-amd64

build-linux-amd64:
	@mkdir -p $(DIST_DIR)
	GO111MODULE=on CGO_ENABLED=$(CGO_ENABLED) GOOS=$(GOOS) GOARCH=$(GOARCH) \
		go build $(BUILD_FLAGS) -ldflags "$(LDFLAGS)" \
		-o $(OUTPUT) $(MAIN_PACKAGE)
	@echo "Built $(OUTPUT)"

# Convenience symlink-style name for deployment
$(DIST_DIR)/$(BINARY_NAME): build-linux-amd64
	@ln -sf $(BINARY_NAME)-$(GOOS)-$(GOARCH) $(DIST_DIR)/$(BINARY_NAME)

build-local:
	CGO_ENABLED=$(CGO_ENABLED) go build $(BUILD_FLAGS) -ldflags "$(LDFLAGS)" \
		-o $(BINARY_NAME) $(MAIN_PACKAGE)
	@echo "Built ./$(BINARY_NAME)"

test:
	go test ./...

clean:
	rm -rf $(DIST_DIR) $(BINARY_NAME)

verify-config:
	@echo "After build: ./$(OUTPUT) -config-file config.yml -verify-config"
