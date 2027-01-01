"""查看或初始化已有 checkout（薄 CLI 入口）。"""

from pathlib import Path
from typing import Annotated

import typer

from emblem_dev import workspace

app = typer.Typer(help="查看或初始化已有 checkout。")


@app.callback(invoke_without_command=True)
def workspace_default(ctx: typer.Context) -> None:
    """未指定子命令时默认只读查看本 checkout 依赖状态。"""
    if ctx.invoked_subcommand is None:
        workspace.status()


@app.command("status")
def workspace_status() -> None:
    """只读查看本 checkout 的依赖状态。"""
    workspace.status()


@app.command("init")
def workspace_init(
    target: Annotated[Path | None, typer.Argument()] = None, hooks: bool = False
) -> None:
    """初始化 worktree（无参数时一键同步当前 worktree；指定路径时按旧接口初始化目标 checkout）。"""
    if target is None:
        workspace.bootstrap(hooks=hooks)
    else:
        workspace.setup(target, hooks=hooks)


@app.command("hooks")
def workspace_hooks() -> None:
    """显式安装仓库 hooks。"""
    workspace.install_hooks()


@app.command("reuse-js")
def reuse_js(source: Annotated[Path, typer.Option()]) -> None:
    """显式复用兼容的 node_modules。"""
    destination = workspace.reuse_js(source)
    typer.echo(f"LINK {destination} -> {destination.readlink()}")


@app.command("copy-local")
def copy_local(source: Annotated[Path, typer.Option()]) -> None:
    """按白名单复制本机配置，拒绝覆盖。"""
    for path in workspace.copy_local(source):
        typer.echo(f"COPY {path}")
