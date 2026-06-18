#!/usr/bin/env python3
import asyncio

import iterm2


async def main(connection):
    app = await iterm2.async_get_app(connection)
    window = app.current_terminal_window
    if window is None:
        window = await iterm2.Window.async_create(connection)

    tab = await window.async_create_tab()
    session = tab.current_session
    await asyncio.sleep(1.5)
    await session.async_send_text("clear\n")
    await asyncio.sleep(1.0)
    await session.async_send_text(
        "printf 'codex\\nDo you want to allow this command?\\ny/n\\n'\n"
    )
    await asyncio.sleep(20)
    await session.async_send_text("printf '\\n› approval test finished\\n'\n")


iterm2.run_until_complete(main)
