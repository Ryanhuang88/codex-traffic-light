#!/usr/bin/env python3
import asyncio
import json
import os
import re
import time
from pathlib import Path


STATUS_DIR = Path.home() / "Library" / "Application Support" / "CodexTrafficLight"
STATUS_FILE = STATUS_DIR / "status.json"
LOG_FILE = STATUS_DIR / "bridge.log"
CONFIRMATION_HOLD_SECONDS = 8.0
iterm2 = None
confirmation_hold_until = 0.0
last_confirmation_sessions = []

CONFIRM_PATTERNS = [
    "would you like to run the following command",
    "would you like to make the following edits",
    "would you like to make the following changes",
    "would you like to apply this patch",
    "would you like to grant",
    "would you like to allow",
    "do you want to allow",
    "do you want to run",
    "do you want to proceed",
    "allow codex to run",
    "allow this command",
    "allow command",
    "allow codex",
    "approval requested",
    "needs your approval",
    "requires approval",
    "needs approval",
    "requesting approval",
    "approval required",
    "approval needed",
    "waiting for approval",
    "approval requested by",
    "main needs approval",
    "parent needs approval",
    "approve this command",
    "run command outside the sandbox",
    "yes, proceed",
    "yes, just this once",
    "yes, and don't ask again",
    "no, continue without running it",
    "no, and tell codex what to do differently",
    "是否允许执行",
    "是否批准",
    "批准执行",
    "需要你确认",
    "等待你确认",
    "允许执行这个命令",
]

CODEX_PATTERNS = [
    "codex",
    "openai codex",
    "gpt-5",
    "approval mode",
    "sandbox",
    "worktree",
    "token budget",
    "exec_command",
    "apply_patch",
]

ACTIVE_PATTERNS = [
    "pursuing goal",
    "esc to interrupt",
    "running command",
    "running tool",
]

RESET_AFTER_CONFIRM_PATTERNS = [
    "\n›",
    "\n• working",
    "\n◦ working",
    "working(",
    "working (",
    "pursuing goal",
    "goal achieved",
    "goal blocked",
    "worked for",
]


def contains_any(text, patterns):
    lowered = text.lower()
    return any(pattern.lower() in lowered for pattern in patterns)


def recent_text(text, max_lines=35):
    cleaned = text.replace("\x00", "")
    lines = [line.strip() for line in cleaned.splitlines() if line.strip()]
    return "\n".join(lines[-max_lines:])


def is_codex_session(text):
    return contains_any(recent_text(text, 45), CODEX_PATTERNS)


def is_waiting_for_confirmation(text):
    recent = recent_text(text)
    lowered = recent.lower()
    last_match = -1
    for pattern in CONFIRM_PATTERNS:
        index = lowered.rfind(pattern.lower())
        if index > last_match:
            last_match = index
    if last_match < 0:
        return is_approval_choice_screen(lowered)

    after_confirmation = lowered[last_match:]
    return not contains_any(after_confirmation, RESET_AFTER_CONFIRM_PATTERNS)


def is_approval_choice_screen(lowered):
    option_pairs = [
        ("yes, proceed", "no, and tell codex what to do differently"),
        ("yes, just this once", "no, and tell codex what to do differently"),
        ("yes, and don't ask again", "no, and tell codex what to do differently"),
        ("yes, and don't ask again", "no, continue without running it"),
        ("approve", "reject"),
        ("批准", "拒绝"),
        ("允许", "拒绝"),
    ]

    matched_pair = None
    for approve_marker, reject_marker in option_pairs:
        if approve_marker in lowered and reject_marker in lowered:
            matched_pair = (approve_marker, reject_marker)
            break
    if matched_pair is None:
        return False

    if matched_pair in [("approve", "reject"), ("批准", "拒绝"), ("允许", "拒绝")]:
        has_prompt_context = (
            "allow codex to run" in lowered
            or "would you like to" in lowered
            or "approval requested" in lowered
            or "command" in lowered
            or "命令" in lowered
            or "操作" in lowered
        )
        if not has_prompt_context:
            return False

    last_choice = -1
    for marker in [
        "yes, proceed",
        "yes, just this once",
        "yes, and don't ask again",
        "no, continue without running it",
        "no, and tell codex what to do differently",
        "approve",
        "allow",
        "批准",
        "允许",
        "reject",
        "deny",
        "拒绝",
    ]:
        index = lowered.rfind(marker)
        if index > last_choice:
            last_choice = index
    if last_choice < 0:
        return False
    after_choice = lowered[last_choice:]
    return not contains_any(after_choice, RESET_AFTER_CONFIRM_PATTERNS)


def is_running_task(text):
    recent = recent_text(text)
    lowered = recent.lower()
    if re.search(r"\bworking\s*\(", lowered):
        return True
    return contains_any(lowered, ACTIVE_PATTERNS)


def classify(sessions):
    codex_sessions = [session for session in sessions if is_codex_session(session.get("text", ""))]
    confirmation_sessions = [
        session
        for session in codex_sessions
        if is_waiting_for_confirmation(session.get("text", ""))
    ]
    running_sessions = [
        session
        for session in codex_sessions
        if is_running_task(session.get("text", ""))
    ]
    if confirmation_sessions:
        return "needsConfirmation", confirmation_sessions
    if running_sessions:
        return "running", running_sessions
    return "idle", []


def screen_to_text(screen):
    lines = []
    for index in range(screen.number_of_lines):
        line = screen.line(index).string.rstrip()
        if line:
            lines.append(line)
    return "\n".join(lines)


async def scan_once(connection):
    global confirmation_hold_until, last_confirmation_sessions

    app = await iterm2.async_get_app(connection)
    sessions = []

    for window_index, window in enumerate(app.windows, start=1):
        window_title = f"Window {window_index}"
        try:
            window_title = f"Window {window.number}"
        except Exception:
            pass

        for tab_index, tab in enumerate(window.tabs, start=1):
            tab_title = f"Tab {tab_index}"
            for session_index, session in enumerate(tab.sessions, start=1):
                try:
                    screen = await session.async_get_screen_contents()
                    text = screen_to_text(screen)
                except Exception as exc:
                    text = f"ERROR reading session: {exc}"

                sessions.append(
                    {
                        "window": window_title,
                        "tab": tab_title,
                        "session": getattr(session, "session_id", f"Session {session_index}"),
                        "text": text,
                    }
                )

    now = time.time()
    state, matched = classify(sessions)
    if state == "needsConfirmation":
        confirmation_hold_until = now + CONFIRMATION_HOLD_SECONDS
        last_confirmation_sessions = matched
    elif now < confirmation_hold_until:
        state = "needsConfirmation"
        matched = last_confirmation_sessions

    return {
        "updated_at": now,
        "source": "iterm2-python-api",
        "state": state,
        "sessions": sessions,
        "matched_sessions": matched,
    }


def write_status(payload):
    STATUS_DIR.mkdir(parents=True, exist_ok=True)
    tmp_path = STATUS_FILE.with_suffix(".json.tmp")
    tmp_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(tmp_path, STATUS_FILE)


def write_log(message):
    STATUS_DIR.mkdir(parents=True, exist_ok=True)
    with LOG_FILE.open("a", encoding="utf-8") as handle:
        handle.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {message}\n")


async def main(connection):
    while True:
        try:
            payload = await scan_once(connection)
        except Exception as exc:
            write_log(f"scan error: {exc!r}")
            payload = {
                "updated_at": time.time(),
                "source": "iterm2-python-api",
                "state": "unavailable",
                "sessions": [],
                "matched_sessions": [],
                "error": str(exc),
            }
        write_status(payload)
        await asyncio.sleep(1.0)


write_status(
    {
        "updated_at": time.time(),
        "source": "iterm2-python-api",
        "state": "unavailable",
        "sessions": [],
        "matched_sessions": [],
        "error": "bridge script launched; waiting for iTerm2 Python API connection",
    }
)
write_log("bridge script launched")

try:
    import iterm2 as iterm2_module
except Exception as exc:
    write_log(f"failed to import iterm2: {exc!r}")
    write_status(
        {
            "updated_at": time.time(),
            "source": "iterm2-python-api",
            "state": "unavailable",
            "sessions": [],
            "matched_sessions": [],
            "error": f"failed to import iterm2: {exc}",
        }
    )
else:
    iterm2 = iterm2_module
    iterm2.run_forever(main)
