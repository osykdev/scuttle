# Changelog

## 0.1.0

First public version of Scuttle for macOS 14 and later.

### Added

- Menu bar memory and pressure indicators, a memory breakdown, swap usage and the five largest consumers.
- Ollama model unloading and expiry times, plus detection of llama.cpp and MLX servers.
- Listening ports with process, project and memory details, filters and possible orphan detection.
- Docker-compatible container memory, logs, mapped ports and start, stop and removal actions.
- A Projects view for related development servers and running Compose containers.
- A cleanup preview with separate choices for stopped MCP containers and other stopped containers.
- Search, keyboard navigation, collapsible sections, section reordering and six menu bar display styles.

### Distribution

- Universal ZIP for Apple silicon and Intel, a SHA-256 checksum and a Homebrew cask.
- Ad hoc signing only. This version has no Developer ID signature or Apple notarization.

[Release notes](docs/releases/v0.1.0.md)
