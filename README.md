# Portkey Mac Tray

macOS menu-bar app that shows current-month Portkey usage cost.

![Portkey cost in the menu bar](assets/screenshots/menu-bar.avif)

![Portkey tray menu](assets/screenshots/tray-menu.avif)

## Features

- Displays aggregated cost in the menu-bar title
- Refreshes Portkey usage every minute
- Stores API key in macOS Keychain
- Supports setting, changing, or deleting the API key from tray menu
- Runs without a Dock icon

## Requirements

- macOS 11 or later
- Rust with stable toolchain
- Portkey admin API key

## Setup

```bash
cargo build
cargo run -- -v
```

Open tray menu and select **Set API Key**. The key is stored as:

- Service: `portkey-mac-tray`
- Account: `portkey-api-key`

Restart app after setting or changing the key.

API key menu:

- **Set API Key**: stores key in macOS Keychain
- **Change API Key**: replaces stored key
- **Quit**: exits app

## Build macOS App

```bash
./script/build.sh --debug
./script/build.sh --release
./script/build.sh --sign
./script/build.sh --dmg
./script/build.sh --dmg --arch arm64    # Apple Silicon
./script/build.sh --dmg --arch x86_64   # Intel (cross-compiled on Apple Silicon)
```

Running `./script/build.sh` with no arguments creates release app, ad-hoc signs it, and builds DMG for the host architecture.

Build outputs:

- `target/<target>/debug/PortkeyMacTray.app`
- `target/<target>/release/PortkeyMacTray.app`
- `target/<target>/release/PortkeyMacTray-0.3.0-<arch>.dmg`

Launch app bundle:

```bash
open target/release/PortkeyMacTray.app
```

## Development

```bash
cargo test --locked --all-targets
cargo build --locked --release
cargo run -- --verbose
```

Nix shell environment:

```bash
nix develop
nix run
```
