"""导出带 buildId 的资源包（薄 CLI 入口）。"""

from pathlib import Path
from typing import Annotated

import typer

from emblem_dev import delivery

app = typer.Typer(help="导出带 buildId 的资源包。")

RELEASE_HELP = (
    "使用 Godot --export-release 导出发布包；默认关闭（使用 --export-debug），"
    "以免本地无 release keystore 签名配置时破坏 Android 构建。"
)


@app.command("web")
def build_web(
    release: Annotated[bool, typer.Option("--release", help=RELEASE_HELP)] = False,
) -> None:
    """导出带 buildId 的 Web 资源包（默认 debug）。"""
    delivery.export("web", release=release)


@app.command("android")
def build_android(
    release: Annotated[bool, typer.Option("--release", help=RELEASE_HELP)] = False,
) -> None:
    """导出带 buildId 的 Android APK（默认 debug 以兼容无签名 keystore 本地环境）。"""
    delivery.export("android", release=release)


@app.command("templates")
def prepare_templates(
    tpz: Path,
    sha256: Annotated[
        str | None,
        typer.Option("--sha256", help="可选：校验模板归档的预期 SHA-256 摘要。"),
    ] = None,
) -> None:
    """从已有 Godot 模板归档安装导出模板到 Godot 系统默认目录（按归档内版本号分目录）。"""
    target = delivery.prepare_templates(tpz, sha256=sha256)
    print(f"Prepared Android/Web/ICU templates ({target.name}) in {target}")
