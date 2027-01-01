"""平台 QA 与受保护的记录恢复（薄 CLI 入口）。"""

from pathlib import Path
from typing import Annotated

import typer

from emblem_dev.commands import first_battle, state, web_bridge
from emblem_dev.qa import android, records

app = typer.Typer(help="平台 QA 与受保护的记录恢复。")
app.add_typer(state.app, name="state")
app.add_typer(first_battle.app)
app.add_typer(web_bridge.app)


@app.command("android")
def qa_android(
    apk: Annotated[Path, typer.Option()],
    build: Annotated[str, typer.Option()],
    fixtures: Annotated[Path, typer.Option()],
    cases: Annotated[Path, typer.Option()],
    case: Annotated[list[str], typer.Option()],
    output: Annotated[Path, typer.Option()],
    serial: Annotated[str, typer.Option()],
    adb: str = "adb",
    stop_emulator: bool = False,
) -> None:
    """运行显式指定可信 case 的 Android 批次。"""
    android.run_case_module(
        apk=apk,
        build=build,
        fixtures=fixtures,
        cases=cases,
        case=case,
        output=output,
        serial=serial,
        adb=adb,
        stop_emulator=stop_emulator,
    )
    print("PASS protected Android", case, flush=True)


@app.command("restore-records")
def restore_records(backup: Path, serial: str | None = None) -> None:
    """校验备份并强制停止应用后恢复全部原始记录。"""
    records.force_stop_and_restore(backup=backup, serial=serial)
    print("Original record bytes restored and verified")
