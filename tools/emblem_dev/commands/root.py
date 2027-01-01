"""独立的顶层开发命令（薄 CLI 入口）。"""

from pathlib import Path
from typing import Annotated

import typer

from emblem_dev import delivery, workspace
from emblem_dev.content import atlas
from emblem_dev.paths import ROOT

app = typer.Typer(help="独立的顶层开发命令。")


@app.command()
def setup(hooks: Annotated[bool, typer.Option(help="显式启用仓库 hooks")] = False) -> None:
    """安装本 checkout 的锁定依赖。"""
    workspace.setup(hooks=hooks)


@app.command("serve")
def serve_web(port: int = 8765) -> None:
    """在本机提供本 checkout 的 Web 导出。"""
    delivery.serve_web(port=port)


@app.command("source-context")
def show_source(file: Path, needle: str, radius: int = 160, limit: int = 5) -> None:
    """按字符范围读取生成源码的有限上下文。"""
    for fragment in workspace.fragments(file.read_text(), needle, radius=radius, limit=limit):
        print(fragment)


@app.command("extract-texture")
def extract_texture(
    logical: str,
    output: Path,
    chapter: Annotated[Path, typer.Option(help="章节目录路径。")] = ROOT / "game/content/chapter_1",
) -> None:
    """从指定章节图集导出一张图片，供人工制作替换素材。"""
    atlas.extract_texture(chapter, logical, output)
    print(f"已导出: {output}")
