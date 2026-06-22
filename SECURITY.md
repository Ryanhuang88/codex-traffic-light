# Security Policy

## Supported Versions

This project is currently pre-1.0. Security fixes target the `main` branch.

## Reporting a Vulnerability

Please do not open public issues for vulnerabilities that expose private
terminal contents, local file paths, tokens, or command output.

Report privately through GitHub Security Advisories when available, or contact
the repository owner directly from the GitHub profile.

## Privacy Model

Codex Traffic Light is designed to run locally on your Mac.

It may inspect:

- Current visible iTerm session text through the iTerm Python API bridge.
- Current visible iTerm session text through macOS Accessibility fallback.
- iTerm through AppleScript fallback.
- Local process names as a last-resort local-only fallback.

It writes local status and logs under:

```text
~/Library/Application Support/CodexTrafficLight/
```

The project should not transmit terminal contents, status files, or logs to a
remote server.

