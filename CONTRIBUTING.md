# Contributing

Thanks for taking a look at Codex Traffic Light. This is a small native macOS
utility, so contributions should stay focused and easy to review.

## Development Setup

Requirements:

- macOS 13 or later
- Xcode Command Line Tools
- iTerm2
- Optional: iTerm2 Python API runtime

Build locally:

```bash
./build.sh
open ./CodexTrafficLight.app
```

Run checks:

```bash
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --self-test
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --bridge-health
./CodexTrafficLight.app/Contents/MacOS/CodexTrafficLight --doctor
```

## Contribution Guidelines

- Keep the app lightweight. Avoid adding package managers or large dependencies
  unless they remove real complexity.
- Prefer the iTerm bridge path for remote-session behavior. Accessibility and
  AppleScript should remain fallbacks.
- Do not log full terminal contents. Diagnostics should expose enough state to
  debug without collecting private session text.
- Keep UI changes readable on both light and dark macOS menu bars.
- Update `README.md` when user-facing behavior changes.

## Pull Request Checklist

Before opening a PR:

- Run `./build.sh`.
- Run `--self-test`.
- If you changed bridge behavior, install the bridge and run `--bridge-health`.
- Confirm no built `.app`, logs, status files, or local editor state are
  included in the commit.

