# Codex Traffic Light

Codex Traffic Light is an unofficial macOS menu bar indicator for Codex sessions
running in iTerm2.

It is built for people who keep Codex running across several local terminals or
SSH sessions and want a small always-visible signal:

- Green: no running or waiting Codex task was found.
- Yellow: at least one Codex task appears to be running.
- Flashing red: at least one Codex task appears to be waiting for approval.
- Gray: iTerm2 cannot be read because bridge data and fallback permissions are
  unavailable.

The app is a small native AppKit utility. It prefers an iTerm2 Python API bridge
for accurate local and remote-session detection, then falls back to macOS
Accessibility, AppleScript, and local process checks.

This project is not affiliated with OpenAI.

## Features

- Native macOS menu bar app.
- Works with Codex running inside iTerm2 tabs, panes, and SSH sessions.
- Detects running Codex work and approval prompts.
- Supports multiple visible iTerm2 sessions at once.
- Uses a local iTerm2 bridge for accurate remote-session status.
- Includes diagnostics, self-tests, and demo states.
- Does not send terminal text or status data to a remote server.

## Requirements

- macOS 13 or later
- Xcode Command Line Tools with `swiftc`
- iTerm2
- Optional but recommended: iTerm2 Python API runtime

## Build

```bash
git clone https://github.com/Ryanhuang88/codex-traffic-light.git
cd codex-traffic-light
chmod +x build.sh install_iterm_bridge.sh
./build.sh
open ./CodexTrafficLight.app
```

The build script creates `CodexTrafficLight.app`, embeds
`CodexTrafficBridge.py`, and ad-hoc signs the app with this bundle identifier:

```text
local.codex.traffic-light
```

## Recommended Setup

Install the iTerm2 bridge:

```bash
./install_iterm_bridge.sh
```

Then either:

- Run `Scripts -> CodexTrafficBridge` from the iTerm2 menu.
- Restart iTerm2 so the AutoLaunch copy starts automatically.

The bridge writes local status to:

```text
~/Library/Application Support/CodexTrafficLight/status.json
```

Bridge logs are written to:

```text
~/Library/Application Support/CodexTrafficLight/bridge.log
```

If iTerm2 has not installed its Python runtime yet, open:

```text
Scripts -> Manage -> Console
Scripts -> Manage -> Check for updated runtime
```

## Permissions

The iTerm2 bridge is the recommended path and usually avoids Accessibility
permission prompts.

If the bridge is unavailable, Codex Traffic Light can use macOS fallback paths:

- `System Settings -> Privacy & Security -> Accessibility`
- `System Settings -> Privacy & Security -> Automation`

Grant access to `CodexTrafficLight` or to the terminal app that launched it.

If `--doctor` reports that the bridge is fresh, Accessibility is only an
optional fallback.

## Diagnostics

The app binary supports command-line checks:

```bash
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --probe
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --self-test
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --bridge-health
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --doctor
```

`--doctor` is the best first check. It reports whether iTerm2 is visible,
whether the bridge is installed, whether the iTerm2 Python runtime exists,
whether the status file is fresh, and whether Accessibility is available.

Useful demo states:

```bash
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --demo-state idle
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --demo-state running
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --demo-state confirm
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --demo-state clear
```

## How It Works

Every few seconds the app scans Codex state in this order:

1. Read the fresh status file written by the iTerm2 bridge.
2. If the bridge is stale or missing, read iTerm2 text through macOS
   Accessibility.
3. If Accessibility is unavailable, try AppleScript against iTerm2.
4. As a final local-only fallback, inspect local Codex CLI processes.

The iTerm2 bridge is important for SSH workflows because Codex often runs on
remote servers while the only local signal is terminal text.

The detector prioritizes approval prompts over running-state text. If any
session appears to need confirmation, the menu bar dot flashes red even if other
sessions are still running.

## Privacy

Codex Traffic Light runs locally on your Mac.

It may inspect current visible iTerm2 session text to classify whether a Codex
task is idle, running, or waiting for approval. It does not read shell history,
crawl the filesystem, or upload terminal contents.

Local app data is stored under:

```text
~/Library/Application Support/CodexTrafficLight/
```

## Uninstall

Quit the app, then remove the app bundle and bridge scripts:

```bash
rm -rf ./CodexTrafficLight.app
rm -f "$HOME/Library/Application Support/iTerm2/Scripts/CodexTrafficBridge.py"
rm -f "$HOME/Library/Application Support/iTerm2/Scripts/AutoLaunch/CodexTrafficBridge.py"
rm -rf "$HOME/Library/Application Support/CodexTrafficLight"
```

If you used the alternate iTerm2 config path, also remove:

```bash
rm -f "$HOME/.config/iterm2/AppSupport/Scripts/CodexTrafficBridge.py"
rm -f "$HOME/.config/iterm2/AppSupport/Scripts/AutoLaunch/CodexTrafficBridge.py"
```

## Project Files

- `CodexTrafficLight.swift`: native menu bar app and detector logic.
- `CodexTrafficBridge.py`: iTerm2 Python API bridge.
- `build.sh`: builds and signs the `.app` bundle.
- `install_iterm_bridge.sh`: installs the bridge into iTerm2 Scripts and
  AutoLaunch.
- `simulate_confirmation_prompt.py`: optional iTerm2 test helper.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## Security

See [SECURITY.md](SECURITY.md).

## License

MIT. See [LICENSE](LICENSE).
