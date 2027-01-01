"""首关真实 ADB 自然回归 CLI 薄入口。"""

from pathlib import Path
from typing import Annotated

import typer

from emblem_dev.qa import client, playtest

app = typer.Typer()


def _parse_speed(value: int) -> int:
    try:
        return client.validate_speed(value)
    except ValueError as error:
        raise typer.BadParameter(str(error)) from error


@app.command("first-battle")
def run_playtest(
    *,
    speed: Annotated[int, typer.Option(callback=_parse_speed, help=client.SPEED_HELP)] = 32,
    serial: str | None = None,
    apk: Path | None = None,
    keep_emulator: bool = False,
) -> None:
    """通过真实 ADB 输入执行受记录保护的首关自然回归。"""
    playtest.run_first_battle(
        speed=speed,
        serial=serial,
        apk=apk,
        keep_emulator=keep_emulator,
    )
