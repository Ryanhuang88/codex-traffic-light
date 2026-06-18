# Codex Traffic Light

A lightweight macOS menu bar status light for Codex sessions running in iTerm.

It watches visible iTerm sessions and shows:

- Green: no running or waiting Codex task was found.
- Yellow: at least one Codex task appears to be running.
- Flashing red: at least one Codex task appears to be waiting for approval.
- Gray: iTerm cannot be read because permissions or bridge data are unavailable.

The app is built as a small native AppKit utility. It prefers an iTerm Python bridge for accurate remote-session detection, then falls back to Accessibility, AppleScript, and local process checks.

## Requirements

- macOS 13 or later
- Xcode Command Line Tools with `swiftc`
- iTerm2
- Optional but recommended: iTerm2 Python API runtime

## Build And Run

```bash
chmod +x build.sh
./build.sh
open ./CodexTrafficLight.app
```

The build script creates `CodexTrafficLight.app`, embeds `CodexTrafficBridge.py`, and ad-hoc signs the app with a stable bundle identifier:

```text
local.codex.traffic-light
```

## Recommended Setup: iTerm Bridge

Install the iTerm bridge script:

```bash
chmod +x install_iterm_bridge.sh
./install_iterm_bridge.sh
```

Then either:

- Run `Scripts -> CodexTrafficBridge` from the iTerm menu.
- Restart iTerm so the AutoLaunch copy starts automatically.

The bridge writes status to:

```bash
cat "$HOME/Library/Application Support/CodexTrafficLight/status.json"
```

Bridge logs are written to:

```bash
cat "$HOME/Library/Application Support/CodexTrafficLight/bridge.log"
```

If iTerm has not installed its Python runtime yet, open:

```text
Scripts -> Manage -> Console
Scripts -> Manage -> Check for updated runtime
```

## Diagnostics

The app binary supports several command-line checks:

```bash
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --probe
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --self-test
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --bridge-health
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --doctor
```

Useful demo states:

```bash
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --demo-state idle
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --demo-state running
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --demo-state confirm
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --demo-state clear
```

`--doctor` is the best first check. It reports whether iTerm is running, whether the bridge is installed, whether the iTerm Python runtime exists, whether the status file is fresh, and whether Accessibility permission is granted.

## Permissions

For best results, use the iTerm bridge. If the bridge is unavailable, Codex Traffic Light may ask macOS for permissions to inspect iTerm windows:

- `System Settings -> Privacy & Security -> Accessibility`
- `System Settings -> Privacy & Security -> Automation`

Grant access to `CodexTrafficLight` or to the terminal app that launched it.

## How It Works

Every few seconds the app scans Codex state in this order:

1. Read the fresh status file written by the iTerm bridge.
2. If the bridge is stale or missing, read iTerm text through macOS Accessibility.
3. If Accessibility is unavailable, try AppleScript against iTerm.
4. As a final local-only fallback, inspect local Codex CLI processes.

The iTerm bridge is important for SSH workflows because Codex often runs on remote servers while the only local signal is the terminal text.

The detector prioritizes approval prompts over running-state text. If any session appears to need confirmation, the menu bar dot flashes red even if other sessions are still running.

## Files

- `CodexTrafficLight.swift`: native menu bar app and detector logic.
- `CodexTrafficBridge.py`: iTerm2 Python API bridge.
- `build.sh`: builds and signs the `.app` bundle.
- `install_iterm_bridge.sh`: installs the bridge into iTerm Scripts and AutoLaunch.
- `simulate_confirmation_prompt.py`: optional iTerm test helper.

## Notes

This project was designed around practical Codex usage across local terminals and SSH sessions. It does not read shell history or crawl the filesystem; it only inspects current iTerm session text or the local bridge status file.
