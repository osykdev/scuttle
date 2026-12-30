<p align="center">
  <img src="Resources/AppIcon.svg" width="96" height="96" alt="">
</p>

# Scuttle

Find out which local model, development server or container is using your Mac’s memory. Unload a model, free a port or stop a project from the menu bar.

<p align="center">
  <img src="docs/images/runtime.png" width="345" alt="Runtime showing a loaded Ollama model, three listening ports and two running containers">
  <img src="docs/images/projects.png" width="345" alt="Projects showing a Java server and two databases grouped under atlas">
</p>

*Scuttle’s native macOS views with sample data. Runtime in light mode and Projects in dark mode.*

## Install

Requires macOS 14 Sonoma or later. Release builds support Apple silicon and Intel.

> [!IMPORTANT]
> Scuttle is ad hoc signed, without a Developer ID signature or Apple notarization. macOS may block the downloaded app, including Homebrew installs. If you prefer to inspect and compile the code, [build from source](#build-from-source).

### Homebrew

Install from the [Scuttle tap](https://github.com/osykdev/homebrew-tap) using the fully qualified [Homebrew cask name](https://docs.brew.sh/Tap-Trust).

```sh
brew install --cask osykdev/tap/scuttle
open -a Scuttle
```

Use `brew upgrade --cask osykdev/tap/scuttle` to update or `brew uninstall --cask osykdev/tap/scuttle` to remove the app.

### GitHub Releases

Get the ZIP and its matching `.zip.sha256` from the [same release](https://github.com/osykdev/scuttle/releases). In the download directory, verify the archive before extracting it. For v0.1.0, run

```sh
shasum -a 256 -c Scuttle-0.1.0.zip.sha256
```

Stop if verification fails. A matching checksum confirms the file matches the published digest. It does not establish the publisher’s identity. If you trust the source, extract the ZIP, move `Scuttle.app` to Applications and open it.

If macOS cannot verify the developer, review [Apple’s guidance](https://support.apple.com/en-us/102445). Only use **System Settings → Privacy & Security → Open Anyway** if you trust the download. Do not override a malware or damage warning.

## Using Scuttle

- **Memory** — Click the heading to see the five largest consumers, the memory breakdown and swap usage.
- **Runtime** — Unload a model without stopping Ollama. Find the process listening on a port, open the service in a browser or inspect a container’s memory and logs. The port filter starts at **Dev**. Choose **Dev + Apps** or **All** to see more listeners.
- **Projects** — Inspect servers and running Compose containers together. Scuttle matches project names, so two folders with the same name can share a group. Check the expanded list before using **Stop project**.
- **Scuttle…** — Review the estimated memory and the containers to remove before selecting **Scuttle Selected**. The estimate counts each server process once across its ports. Actual memory recovered can vary.

The cleanup panel initially selects loaded Ollama models, possible orphan servers and stopped MCP containers when present. Other active servers, running containers and other stopped containers require an explicit selection. **Orphan** is a hint based on the process’s parent and other checks. A background service may still be intentional. **Pruning deletes a container and its writable layer.**

### Shortcuts

| Keys | Action |
| --- | --- |
| ⌘F | Search the current view, including stopped containers in Runtime |
| ⌘K | Open or close the cleanup panel |
| ↑ / ↓ | Move through visible Runtime rows |
| Return | Run the selected row’s primary action, which can stop a service |
| ⌘⌫ | Stop or unload the selected Runtime item |
| Esc | Back out of the current interaction |

## How it works

Scuttle uses SwiftUI and AppKit with no third-party runtime dependencies. It reads memory statistics through Mach and inspects processes and listening sockets through `libproc`. It queries Ollama over loopback and Docker-compatible engines over a local Unix socket. OrbStack, Docker Desktop and Colima sockets are detected automatically. You can change the endpoints in **Settings → Collectors**.

Scuttle can also detect `llama-server` and MLX servers. Closing the popover pauses full runtime scans. Memory checks continue at a lower frequency unless you choose **Icon Only**.

## Build from source

Use Xcode with Swift 6 or later.

```sh
git clone https://github.com/osykdev/scuttle.git
cd scuttle
swift test
bash scripts/bundle.sh
open dist/Scuttle.app
```

For a universal build, run `bash scripts/bundle.sh --universal`. The app, archive, checksum and generated cask are written to `dist/`.

[Changelog](CHANGELOG.md) · [Release process](docs/RELEASING.md)

## License

Scuttle is distributed under the [MIT License](LICENSE). Every packaged app includes a copy at `Scuttle.app/Contents/Resources/LICENSE.txt`.
