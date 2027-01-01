"""Web QA 证据桥薄 CLI 入口。"""

from pathlib import Path
from typing import Annotated

import typer

from emblem_dev.qa import web_bridge

app = typer.Typer()


@app.command("web-bridge")
def serve(
    output: Annotated[Path, typer.Option()], origin: str = "http://127.0.0.1:8765", port: int = 8766
) -> None:
    """启动仅监听本机回环地址的 Web QA 证据桥。"""
    web_bridge.serve(output=output, origin=origin, port=port)
