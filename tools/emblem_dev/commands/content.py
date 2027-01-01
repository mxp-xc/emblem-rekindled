"""显式导入原始内容（薄 CLI 入口）。"""

import json
from pathlib import Path
from typing import Annotated

import typer

from emblem_dev.content import chapter1
from emblem_dev.paths import ROOT

app = typer.Typer(help="显式导入原始内容。")


@app.command("chapter-1")
def import_chapter(
    emulator: Path | None = None,
    battle: Annotated[str | None, typer.Option(help="初章关卡 m0～m19。")] = None,
    route: int | None = None,
    chapter: Path = ROOT / "game/content/chapter_1",
    native_input: Annotated[list[Path] | None, typer.Option()] = None,
    report: Path | None = None,
    jdk: Path | None = None,
    native_output: Path | None = None,
    plan: bool = False,
    refresh_motion: bool = False,
    adaptive: bool = False,
    evidence_output: Path | None = None,
    encounter_step: Annotated[
        int | None, typer.Option(help="遭遇战采样时已完成的主线节点数。")
    ] = None,
) -> None:
    """导入初章资源，或只输出计划。"""
    payload = chapter1.run_import_workflow(
        emulator=emulator,
        battle=battle,
        route=route,
        chapter=chapter,
        native_input=native_input,
        report=report,
        jdk=jdk,
        native_output=native_output,
        plan=plan,
        refresh_motion=refresh_motion,
        adaptive=adaptive,
        evidence_output=evidence_output,
        encounter_step=encounter_step,
    )
    typer.echo(json.dumps(payload, ensure_ascii=False, indent=2))


@app.command("deployment")
def import_deployment(source: Path, output: Path, battle: Annotated[int, typer.Option()]) -> None:
    """从定义文件导出关卡部署。"""
    deployment = chapter1.export_deployment(source, output, battle)
    typer.echo(json.dumps(deployment, ensure_ascii=False, indent=2))
