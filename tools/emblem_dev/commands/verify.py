"""核对服务或已安装包（薄 CLI 入口）。"""

from pathlib import Path

import typer

from emblem_dev import delivery

app = typer.Typer(help="核对服务或已安装包。")


@app.command("web")
def verify_web(origin: str = "http://127.0.0.1:8765") -> None:
    """核对本地 Web 预览服务的入口 HTML、响应头与 PCK 身份。"""
    expected = delivery.verify_web(origin=origin)
    print(f"PASS served PCK {expected}; browser runtime still requires canvas dataset check")


@app.command("android")
def verify_android(serial: str | None = None, apk: Path | None = None) -> None:
    """核对 Android 设备上已安装 APK 的构建身份。"""
    delivery.verify_android(serial=serial, apk=apk)
