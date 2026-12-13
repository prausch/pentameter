# Include .env file if it exists
-include .env

# Variables
BINARY_NAME=pentameter
DOCKER_IMAGE=pentameter
DOCKER_TAG=latest
VERSION ?= $(shell git describe --tags --always --dirty)
LATEST_TAG ?= $(shell git describe --tags --abbrev=0 2>/dev/null || echo "v0.1.0")

# Auto-detect docker command - can be overridden with: make DOCKER_CMD=docker <target>
DOCKER_CMD ?= $(shell command -v nerdctl >/dev/null 2>&1 && echo nerdctl || echo docker)

# Go parameters
GOCMD=go
GOBUILD=$(GOCMD) build
GOCLEAN=$(GOCMD) clean
GOTEST=$(GOCMD) test
GOGET=$(GOCMD) get
GOMOD=$(GOCMD) mod

# Install a missing tool. Homebrew's prebuilt binary when brew is present and has a formula,
# so nothing is compiled and the tool's dependencies never land in the module cache;
# otherwise `go install`. Usage: $(call ensure_tool,<command>,<brew formula or empty>,<go package>)
# (On paul/expanded-metrics golangci-lint has no formula: its .golangci.yml is still v1.)
define ensure_tool
command -v $(1) >/dev/null 2>&1 || { \
	if [ -n "$(2)" ] && command -v brew >/dev/null 2>&1; then \
		echo "Installing $(1) with Homebrew..."; brew install $(2); \
	else \
		echo "Installing $(1) with go install..."; go install $(3)@latest; \
	fi; \
}
endef

.PHONY: all build build-static build-macos-binaries package-macos-binaries generate-macos-checksums update-homebrew-formula clean deps test test-race bench docker-build docker-build-stack docker-flush lint fmt check-fmt gofumpt check-gofumpt vet govulncheck modcheck betteralign fieldalignment goleak go-licenses modverify depcount depoutdated dev help quality quality-strict quality-enhanced compose-up compose-down compose-logs compose-logs-once docker-tag docker-push docker-push-single docker-manifest docker-release release

# Default target - show help
all: help

# Build the binary
build:
	$(GOBUILD) -ldflags "-X main.version=$(VERSION)" -o $(BINARY_NAME) -v .

# Build static binary for containers
build-static:
	CGO_ENABLED=0 GOOS=linux $(GOBUILD) -ldflags "-X main.version=$(VERSION)" -a -installsuffix cgo -o $(BINARY_NAME) .

# Build macOS binaries for Homebrew distribution
build-macos-binaries:
	@echo "🍺 Building macOS binaries for Homebrew..."
	@mkdir -p dist
	@echo "Building darwin-amd64..."
	CGO_ENABLED=0 GOOS=darwin GOARCH=amd64 $(GOBUILD) -ldflags "-X main.version=$(VERSION)" -o dist/$(BINARY_NAME)-darwin-amd64 .
	@echo "Building darwin-arm64..."
	CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 $(GOBUILD) -ldflags "-X main.version=$(VERSION)" -o dist/$(BINARY_NAME)-darwin-arm64 .
	@echo "✓ macOS binaries built successfully"

# Package macOS binaries into tar.gz archives
package-macos-binaries: build-macos-binaries
	@echo "📦 Packaging macOS binaries..."
	@cd dist && tar -czf $(BINARY_NAME)-$(VERSION)-darwin-amd64.tar.gz $(BINARY_NAME)-darwin-amd64
	@cd dist && tar -czf $(BINARY_NAME)-$(VERSION)-darwin-arm64.tar.gz $(BINARY_NAME)-darwin-arm64
	@echo "✓ macOS packages created:"
	@echo "  dist/$(BINARY_NAME)-$(VERSION)-darwin-amd64.tar.gz"
	@echo "  dist/$(BINARY_NAME)-$(VERSION)-darwin-arm64.tar.gz"

# Generate SHA256 checksums for macOS packages
generate-macos-checksums: package-macos-binaries
	@echo "🔐 Generating SHA256 checksums..."
	@cd dist && shasum -a 256 $(BINARY_NAME)-$(VERSION)-darwin-*.tar.gz > checksums.txt
	@echo "✓ Checksums generated in dist/checksums.txt"
	@cat dist/checksums.txt

# Update Homebrew formula with new version and checksums
update-homebrew-formula: generate-macos-checksums
	@echo "🍺 Updating Homebrew formula..."
	@if [ ! -f "Formula/pentameter.rb" ]; then \
		echo "❌ Formula/pentameter.rb not found in current repository"; \
		exit 1; \
	fi
	@AMD64_SHA=$$(cd dist && shasum -a 256 $(BINARY_NAME)-$(VERSION)-darwin-amd64.tar.gz | cut -d' ' -f1); \
	ARM64_SHA=$$(cd dist && shasum -a 256 $(BINARY_NAME)-$(VERSION)-darwin-arm64.tar.gz | cut -d' ' -f1); \
	CLEAN_VERSION=$$(echo "$(VERSION)" | sed 's/^v//'); \
	sed -i '' "s/version \".*\"/version \"$$CLEAN_VERSION\"/" Formula/pentameter.rb; \
	sed -i '' "s|download/v.*/pentameter-v.*-darwin-amd64.tar.gz|download/$(VERSION)/pentameter-$(VERSION)-darwin-amd64.tar.gz|" Formula/pentameter.rb; \
	sed -i '' "s|download/v.*/pentameter-v.*-darwin-arm64.tar.gz|download/$(VERSION)/pentameter-$(VERSION)-darwin-arm64.tar.gz|" Formula/pentameter.rb; \
	sed -i '' "s/PLACEHOLDER_AMD64_SHA256/$$AMD64_SHA/g" Formula/pentameter.rb; \
	sed -i '' "s/PLACEHOLDER_ARM64_SHA256/$$ARM64_SHA/g" Formula/pentameter.rb
	@echo "✓ Homebrew formula updated with $(VERSION)"
	@echo "✓ SHA256 checksums updated"
	@echo "Formula ready for commit and release"

# Clean build artifacts
clean:
	$(GOCLEAN)
	rm -f $(BINARY_NAME)
	rm -rf dist

# Run tests
test:
	$(GOTEST) -v ./...

# Run tests with race detection
test-race:
	$(GOTEST) -race -v ./...

# Run benchmarks
bench:
	$(GOTEST) -bench=. -v ./...

# Format code
fmt:
	$(GOCMD) fmt ./...

# Check if code is formatted
check-fmt:
	@test -z "$(shell gofmt -l .)" || (echo "Code is not formatted. Run 'make fmt' to fix." && exit 1)

# golangci-lint runs the linters (gosec, staticcheck, gocritic, gocyclo,
# ineffassign, misspell, ...) and formatters (gofmt, gofumpt, goimports)
# enabled in .golangci.yml, so they need no separate install or target.

# Format code with the formatters in .golangci.yml (gofmt, gofumpt, goimports)
gofumpt:
	@$(call ensure_tool,golangci-lint,golangci-lint,github.com/golangci/golangci-lint/v2/cmd/golangci-lint)
	export PATH=$$PATH:$$(go env GOPATH)/bin && golangci-lint fmt

# Check if code is formatted with the formatters in .golangci.yml
check-gofumpt:
	@$(call ensure_tool,golangci-lint,golangci-lint,github.com/golangci/golangci-lint/v2/cmd/golangci-lint)
	@export PATH=$$PATH:$$(go env GOPATH)/bin && golangci-lint fmt --diff || (echo "Code is not formatted. Run 'make gofumpt' to fix." && exit 1)

# Run linter (every linter enabled in .golangci.yml)
lint:
	@$(call ensure_tool,golangci-lint,golangci-lint,github.com/golangci/golangci-lint/v2/cmd/golangci-lint)
	export PATH=$$PATH:$$(go env GOPATH)/bin && golangci-lint run

# Run go vet
vet:
	$(GOCMD) vet ./...

# Check for security vulnerabilities
govulncheck:
	@$(call ensure_tool,govulncheck,govulncheck,golang.org/x/vuln/cmd/govulncheck)
	export PATH=$$PATH:$$(go env GOPATH)/bin && govulncheck ./...

# Check module dependencies are tidy
modcheck:
	@echo "Checking if go.mod is tidy..."
	@$(GOCMD) mod tidy
	@git diff --exit-code go.mod go.sum || { \
		echo "⚠️  go.mod or go.sum needs to be updated. Run 'go mod tidy' and commit the changes."; \
		exit 1; \
	}

# Verify module dependencies
modverify:
	@echo "Verifying module dependencies..."
	@$(GOCMD) mod verify

# Check dependency count
depcount:
	@echo "Checking dependency count..."
	@DIRECT_COUNT=$$($(GOCMD) list -m -f '{{if not .Indirect}}{{.Path}}{{end}}' all | grep -v "^$$($(GOCMD) list -m)$$" | wc -l | tr -d ' '); \
	TOTAL_COUNT=$$($(GOCMD) mod graph | grep -v "^$$($(GOCMD) list -m)" | wc -l | tr -d ' '); \
	echo "Direct dependencies: $$DIRECT_COUNT"; \
	echo "Total dependencies (including transitive): $$TOTAL_COUNT"; \
	if [ $$DIRECT_COUNT -gt 10 ]; then \
		echo "⚠️  High direct dependency count ($$DIRECT_COUNT > 10). Consider dependency cleanup."; \
	else \
		echo "✓ Direct dependency count is reasonable ($$DIRECT_COUNT ≤ 10)"; \
	fi

# Check for outdated dependencies
depoutdated:
	@$(call ensure_tool,go-mod-outdated,,github.com/psampaz/go-mod-outdated)
	@echo "Checking for outdated dependencies..."
	@export PATH=$$PATH:$$(go env GOPATH)/bin && $(GOCMD) list -u -m -json all | go-mod-outdated -update -direct || { \
		echo "⚠️  Some dependencies have updates available. Run 'go get -u' to update."; \
	}

# Run betteralign for struct field alignment optimization
betteralign:
	@$(call ensure_tool,betteralign,,github.com/dkorunic/betteralign/cmd/betteralign)
	export PATH=$$PATH:$$(go env GOPATH)/bin && betteralign -apply ./...

# Run fieldalignment for memory layout optimization
fieldalignment:
	@$(call ensure_tool,fieldalignment,,golang.org/x/tools/go/analysis/passes/fieldalignment/cmd/fieldalignment)
	export PATH=$$PATH:$$(go env GOPATH)/bin && fieldalignment -fix ./...

# Check for goroutine leaks
goleak:
	@echo "Running goleak check..."
	@echo "Note: goleak is integrated into tests via go.uber.org/goleak import"
	@$(GOTEST) -v ./... -run="Test.*" || echo "⚠️  Tests with potential goroutine leaks detected (see above)"

# Check license compliance
go-licenses:
	@$(call ensure_tool,go-licenses,,github.com/google/go-licenses)
	@echo "Checking license compliance..."
	@export PATH=$$PATH:$$(go env GOPATH)/bin && go-licenses check . || echo "⚠️  License compliance issues detected (see above)"

# Development workflow (build + quality checks)
dev: build quality

# Run all quality checks
quality: check-fmt test
	@echo "Running go vet..."
	@$(MAKE) vet || echo "⚠️  Go vet found issues (see above)"
	@echo "Running linter (includes gosec, staticcheck, gocritic, gocyclo, ineffassign, misspell)..."
	@$(MAKE) lint || echo "⚠️  Linter found issues (see above)"
	@echo "Running vulnerability check..."
	@$(MAKE) govulncheck || echo "⚠️  Security vulnerabilities found (see above)"
	@echo "Running module dependency check..."
	@$(MAKE) modcheck || echo "⚠️  Module dependencies need updating (see above)"
	@echo "Running module verification..."
	@$(MAKE) modverify || echo "⚠️  Module verification failed (see above)"
	@echo "Running dependency count check..."
	@$(MAKE) depcount || echo "⚠️  Dependency count check failed (see above)"
	@echo "Running outdated dependency check..."
	@$(MAKE) depoutdated || echo "⚠️  Outdated dependency check failed (see above)"
	@echo "Running goroutine leak check..."
	@$(MAKE) goleak || echo "⚠️  Goroutine leak check failed (see above)"
	@echo "Running license compliance check..."
	@$(MAKE) go-licenses || echo "⚠️  License compliance check failed (see above)"
	@echo "✓ Core quality checks completed!"

# Run quality checks with strict enforcement
quality-strict: check-fmt vet lint govulncheck betteralign fieldalignment goleak go-licenses modcheck modverify depcount depoutdated test
	@echo "✓ All quality checks passed with strict enforcement!"

# Run enhanced quality checks (adds the gofumpt/goimports format check, race detection and benchmarks)
quality-enhanced: check-gofumpt vet lint govulncheck betteralign fieldalignment goleak go-licenses modcheck modverify depcount depoutdated test test-race bench
	@echo "✓ All enhanced quality checks passed!"

# Download dependencies
deps:
	$(GOMOD) download
	$(GOMOD) tidy

# Build Docker image (always nuclear - no cache)
docker-build:
	@echo "🚀 Building pentameter with aggressive cache clearing..."
	@$(DOCKER_CMD) compose stop pentameter-app 2>/dev/null || true
	@$(DOCKER_CMD) system prune -f
	@$(DOCKER_CMD) compose build --no-cache pentameter-app
	@$(DOCKER_CMD) compose start pentameter-app
	@echo "✓ Pentameter built and started"
	@echo "Verifying changes took effect:"
	@sleep 2
	@curl -s http://localhost:8080/metrics | head -5 || echo "⚠️  Metrics endpoint not ready yet"

# Full stack rebuild (if needed)
docker-build-stack:
	@echo "🚀 Full stack build with complete cache clearing..."
	@$(DOCKER_CMD) compose down
	@$(DOCKER_CMD) system prune -f
	@$(DOCKER_CMD) compose build --no-cache
	@$(DOCKER_CMD) compose up -d
	@echo "✓ Full stack built and started"

# Flush Prometheus and Grafana databases
docker-flush:
	@echo "🗑️  Flushing Prometheus and Grafana databases..."
	@$(DOCKER_CMD) compose down
	@$(DOCKER_CMD) volume rm pentameter_prometheus-data pentameter_grafana-data 2>/dev/null || true
	@$(DOCKER_CMD) compose up -d
	@echo "✓ Databases flushed and stack restarted"

# Docker Compose shortcuts (fallback to direct docker commands if compose fails)
compose-up:
	@$(DOCKER_CMD) compose up -d 2>/dev/null || { \
		$(DOCKER_CMD) stop $(BINARY_NAME) || true; \
		$(DOCKER_CMD) rm $(BINARY_NAME) || true; \
		$(DOCKER_CMD) run -d \
			--name $(BINARY_NAME) \
			-p 8080:8080 \
			-e PENTAMETER_IC_IP=$(PENTAMETER_IC_IP) \
			$(DOCKER_IMAGE):$(DOCKER_TAG); \
	}

compose-down:
	@$(DOCKER_CMD) compose down 2>/dev/null || { \
		$(DOCKER_CMD) stop $(BINARY_NAME) || true; \
		$(DOCKER_CMD) rm $(BINARY_NAME) || true; \
	}

compose-logs:
	@$(DOCKER_CMD) compose logs -f 2>/dev/null || $(DOCKER_CMD) logs -f $(BINARY_NAME)

compose-logs-once:
	@$(DOCKER_CMD) compose logs || $(DOCKER_CMD) logs $(BINARY_NAME)

# Docker publishing targets
docker-tag:
	$(DOCKER_CMD) tag pentameter:latest astrostl/pentameter:$(VERSION)

# Build and push multi-platform images (default behavior)
docker-push: docker-tag
	@echo "🚀 Building and pushing AMD64 image..."
	$(DOCKER_CMD) build --platform linux/amd64 -t astrostl/pentameter:latest-amd64 -t astrostl/pentameter:$(VERSION)-amd64 .
	$(DOCKER_CMD) push astrostl/pentameter:latest-amd64
	$(DOCKER_CMD) push astrostl/pentameter:$(VERSION)-amd64
	@echo "🚀 Building and pushing ARM64 image..."
	$(DOCKER_CMD) build --platform linux/arm64 -t astrostl/pentameter:latest-arm64 -t astrostl/pentameter:$(VERSION)-arm64 .
	$(DOCKER_CMD) push astrostl/pentameter:latest-arm64
	$(DOCKER_CMD) push astrostl/pentameter:$(VERSION)-arm64
	@echo "🏗️  Creating multi-platform manifests..."
	$(MAKE) docker-manifest

# Single-platform push (for testing/debugging)
docker-push-single: docker-tag
	$(DOCKER_CMD) push astrostl/pentameter:latest
	$(DOCKER_CMD) push astrostl/pentameter:$(VERSION)

# Multi-platform manifest creation using manifest-tool
docker-manifest:
	@echo "🚀 Installing manifest-tool if needed..."
	@$(call ensure_tool,manifest-tool,manifest-tool,github.com/estesp/manifest-tool/v2/cmd/manifest-tool)
	@echo "🏗️  Creating multi-platform manifest for latest..."
	@export PATH=$$PATH:$$(go env GOPATH)/bin && manifest-tool push from-args \
		--platforms linux/amd64,linux/arm64 \
		--template astrostl/pentameter:latest-ARCHVARIANT \
		--target astrostl/pentameter:latest
	@echo "🏗️  Creating multi-platform manifest for $(VERSION)..."
	@export PATH=$$PATH:$$(go env GOPATH)/bin && manifest-tool push from-args \
		--platforms linux/amd64,linux/arm64 \
		--template astrostl/pentameter:$(VERSION)-ARCHVARIANT \
		--target astrostl/pentameter:$(VERSION)

docker-release: docker-build docker-push
	@echo "Released astrostl/pentameter:$(VERSION) and astrostl/pentameter:latest"

# Release workflow
release: quality-strict docker-release update-homebrew-formula
	@echo "Release $(VERSION) complete"
	@echo "Docker images:"
	@echo "  astrostl/pentameter:latest"
	@echo "  astrostl/pentameter:$(VERSION)"
	@echo "macOS binaries:"
	@echo "  dist/$(BINARY_NAME)-$(VERSION)-darwin-amd64.tar.gz"
	@echo "  dist/$(BINARY_NAME)-$(VERSION)-darwin-arm64.tar.gz"
	@echo "  dist/checksums.txt"
	@echo "Homebrew formula:"
	@echo "  Formula/pentameter.rb (updated)"

# Show help
help:
	@echo "Available targets:"
	@echo ""
	@echo "Build & Clean:"
	@echo "  build        - Build the Go binary"
	@echo "  build-static - Build static binary for containers"
	@echo "  build-macos-binaries - Build macOS binaries for Homebrew (amd64 + arm64)"
	@echo "  package-macos-binaries - Package macOS binaries into tar.gz archives"
	@echo "  generate-macos-checksums - Generate SHA256 checksums for macOS packages"
	@echo "  update-homebrew-formula - Update Homebrew formula with new version and checksums"
	@echo "  clean        - Clean build artifacts including dist/ directory"
	@echo "  deps         - Download and tidy dependencies"
	@echo ""
	@echo "Testing:"
	@echo "  test         - Run tests"
	@echo "  test-race    - Run tests with race detection"
	@echo "  bench        - Run benchmarks"
	@echo ""
	@echo "Quality Suites:"
	@echo "  dev          - Build and run quality checks (build + quality)"
	@echo "  quality      - Core checks with warnings (CI-friendly)"
	@echo "  quality-strict - All checks must pass (release builds)"
	@echo "  quality-enhanced - Adds gofumpt/goimports format check, race detection and benchmarks"
	@echo ""
	@echo "Individual Quality Tools:"
	@echo "  fmt          - Format code with gofmt"
	@echo "  check-fmt    - Check if code is properly formatted"
	@echo "  gofumpt      - Format code with golangci-lint fmt (gofmt, gofumpt, goimports)"
	@echo "  check-gofumpt - Check formatting with golangci-lint fmt --diff"
	@echo "  lint         - Run golangci-lint (gosec, staticcheck, gocritic, gocyclo, ineffassign,"
	@echo "                 misspell and the other linters in .golangci.yml)"
	@echo "  vet          - Run go vet for suspicious constructs"
	@echo "  govulncheck  - Check for security vulnerabilities"
	@echo "  betteralign  - Optimize struct field alignment for better memory layout"
	@echo "  fieldalignment - Check and fix struct field memory layout optimization"
	@echo "  goleak       - Check for goroutine leaks in tests"
	@echo "  go-licenses  - Check license compliance of dependencies"
	@echo ""
	@echo "Dependency Management:"
	@echo "  modcheck     - Check if module dependencies are tidy"
	@echo "  modverify    - Verify module dependencies haven't been tampered with"
	@echo "  depcount     - Check dependency count and provide recommendations"
	@echo "  depoutdated  - Check for outdated dependencies and suggest updates"
	@echo ""
	@echo "Docker:"
	@echo "  docker-build - Build pentameter with aggressive cache clearing (nuclear by default)"
	@echo "  docker-build-stack - Build full stack with complete cache clearing"
	@echo "  docker-flush - Flush Prometheus and Grafana databases (stop, delete data, start)"
	@echo "  compose-up   - Start with docker compose (fallback to direct docker)"
	@echo "  compose-down - Stop docker compose (fallback to direct docker)"
	@echo "  compose-logs - View docker compose logs with tail (fallback to direct docker)"
	@echo "  compose-logs-once - View docker compose logs once (fallback to direct docker)"
	@echo ""
	@echo "Publishing:"
	@echo "  docker-tag   - Tag images for DockerHub publishing"
	@echo "  docker-push  - Build and push multi-platform images (linux/amd64,linux/arm64) - DEFAULT"
	@echo "  docker-push-single - Push single-platform images only (for testing)"
	@echo "  docker-manifest - Create multi-platform manifests using manifest-tool"
	@echo "  docker-release - Build and push multi-platform images to DockerHub"
	@echo "  release      - Full release workflow (quality-strict + docker-release + homebrew-formula)"
	@echo ""
	@echo "  help         - Show this help"