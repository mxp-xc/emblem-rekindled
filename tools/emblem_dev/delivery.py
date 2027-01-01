"""Shared build, export, local web preview, and artifact identity verification."""

import gzip
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
import zipfile
from contextlib import contextmanager
from datetime import datetime
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.request import urlopen
from zoneinfo import ZoneInfo

from .paths import GAME, GODOT, ROOT

INFO = GAME / "content/build_info.json"
INCLUDE_FILTER_RE = re.compile(rb'^include_filter="([^"\n]*)"$', re.MULTILINE)
EXCLUDE_FILTER_RE = re.compile(rb'^exclude_filter="([^"\n]*)"$', re.MULTILINE)
MUSIC_FIELDS = (
    "music",
    "battleMusic",
    "titleMusic",
    "worldMusic",
    "victoryMusic",
    "defeatMusic",
)
TEMPLATE_VERSION_RE = re.compile(r"^\d+\.\d+(?:\.\d+)?\.[A-Za-z0-9._-]+$")
FILES = (
    "android_debug.apk",
    "android_release.apk",
    "web_nothreads_debug.zip",
    "web_nothreads_release.zip",
    "icudt_godot.dat",
    "version.txt",
)


class WebPreviewHandler(SimpleHTTPRequestHandler):
    """Static HTTP handler enforcing no-store caching for local web build verification."""

    def end_headers(self) -> None:
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


def run(*command: str, timeout: int = 180) -> str:
    """Run an external export/verification tool and fail on non-zero exit or Godot errors."""
    result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, check=False)
    if result.returncode or re.search(r"(?:SCRIPT ERROR|ERROR):", result.stdout + result.stderr):
        raise RuntimeError(result.stdout + result.stderr)
    return result.stdout


def _rewrite_preset_filters(original_presets: bytes) -> bytes:
    include_matches = list(INCLUDE_FILTER_RE.finditer(original_presets))
    exclude_matches = list(EXCLUDE_FILTER_RE.finditer(original_presets))
    if (
        len(include_matches) != 2
        or len(exclude_matches) != 2
        or any(
            b"content/**/*.json" not in [item.strip() for item in match.group(1).split(b",")]
            for match in include_matches
        )
        or any(
            b"tests/*" not in [item.strip() for item in match.group(1).split(b",")]
            for match in exclude_matches
        )
    ):
        raise ValueError("Export presets do not match the expected catalog filters")

    def add_token(match: re.Match[bytes], field: bytes, token: bytes) -> bytes:
        items = [item.strip() for item in match.group(1).split(b",") if item.strip()]
        if token not in items:
            items.append(token)
        return field + b'="' + b",".join(items) + b'"'

    rewritten = INCLUDE_FILTER_RE.sub(
        lambda m: add_token(m, b"include_filter", b"content/**/*.json.gz"),
        original_presets,
    )
    return EXCLUDE_FILTER_RE.sub(
        lambda m: add_token(m, b"exclude_filter", b"**/generated/library/catalog.json"),
        rewritten,
    )


def _validate_catalog_payload(value: object) -> None:
    if not isinstance(value, dict) or not isinstance(value.get("profiles"), dict):
        raise ValueError("Invalid chapter catalog structure")
    schema_version = value.get("schemaVersion")
    if schema_version is not None and schema_version not in (1, 2):
        raise ValueError(f"Unsupported catalog schemaVersion: {schema_version}")
    if schema_version == 2 and not isinstance(value.get("archetypes"), dict):
        raise ValueError("Catalog schemaVersion 2 requires archetypes")


@contextmanager
def compressed_catalog():
    """Generate a compact export-only catalog.json.gz without replacing checkout data."""
    source = GAME / "content/chapter_1/generated/library/catalog.json"
    target = source.with_name(source.name + ".gz")
    presets = GAME / "export_presets.cfg"
    original_presets = presets.read_bytes()
    temporary_presets = _rewrite_preset_filters(original_presets)
    value = json.loads(source.read_text(encoding="utf-8"))
    _validate_catalog_payload(value)
    compact = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()
    compressed = gzip.compress(compact, mtime=0)
    if gzip.decompress(compressed) != compact:
        raise ValueError("Compressed catalog differs from the source")
    del value, compact
    with target.open("xb") as output:
        output.write(compressed)
    try:
        if presets.read_bytes() != original_presets:
            raise RuntimeError("Export presets changed during preparation")
        presets.write_bytes(temporary_presets)
        yield compressed
    finally:
        current = presets.read_bytes()
        preset_changed = current not in (temporary_presets, original_presets)
        if current == temporary_presets:
            presets.write_bytes(original_presets)
        if target.read_bytes() != compressed:
            raise RuntimeError(f"Export catalog changed; preserving it: {target}")
        target.unlink()
        if preset_changed:
            raise RuntimeError(f"Export presets changed; preserving them: {presets}")


def verify_exported_apk_assets(apk: Path, expected_catalog: bytes) -> None:
    """Verify APK catalog.json.gz, schemaVersion 2 atlas manifest, and .mp3 assets."""
    with zipfile.ZipFile(apk) as archive:
        names = set(archive.namelist())
        if "assets/content/chapter_1/generated/library/catalog.json" in names:
            raise RuntimeError("APK must not contain uncompressed catalog.json")
        packed = archive.read("assets/content/chapter_1/generated/library/catalog.json.gz")
        if packed != expected_catalog:
            raise RuntimeError("APK compressed catalog differs from the source")
        chapter_entry = "assets/content/chapter_1/chapter.json"
        if chapter_entry in names:
            chapter = json.loads(archive.read(chapter_entry))
            atlas_ref = chapter.get("atlas")
            if isinstance(atlas_ref, str) and atlas_ref.startswith("res://"):
                atlas_entry = "assets/" + atlas_ref.removeprefix("res://")
                manifest = json.loads(archive.read(atlas_entry))
                if manifest.get("schemaVersion") not in (1, 2) or not isinstance(
                    manifest.get("textures"), dict
                ):
                    raise RuntimeError("APK atlas manifest is invalid")
                if manifest.get("schemaVersion") == 2 and not isinstance(
                    manifest.get("atlases"), dict
                ):
                    raise RuntimeError("APK schemaVersion 2 atlas manifest lacks atlases map")
            for field in MUSIC_FIELDS:
                music_ref = chapter.get(field)
                if isinstance(music_ref, str) and music_ref.startswith("res://"):
                    asset_rel = "assets/" + music_ref.removeprefix("res://")
                    if asset_rel not in names and (asset_rel + ".import") not in names:
                        raise RuntimeError(f"APK missing exported audio resource: {music_ref}")


def publish_android(source: Path, destination: Path, identity: dict) -> None:
    """Prepare both files before publication; the stable APK is the commit point.

    A failed commit restores the old metadata. After an uncatchable interruption,
    package identity remains authoritative rather than the advisory sidecar.
    """
    metadata = destination / "build-info.json"
    with tempfile.TemporaryDirectory(prefix=".android-publish-", dir=destination) as directory:
        staged = Path(directory)
        shutil.copy2(source, staged / "emblem-rekindled.apk")
        (staged / "build-info.json").write_text(json.dumps(identity, indent=2) + "\n")
        old_metadata = staged / "previous-info.json"
        if metadata.exists():
            old_metadata.write_bytes(metadata.read_bytes())
        (staged / "build-info.json").replace(metadata)
        try:
            (staged / "emblem-rekindled.apk").replace(destination / "emblem-rekindled.apk")
        except BaseException:
            if old_metadata.exists():
                old_metadata.replace(metadata)
            else:
                metadata.unlink()
            raise


def publish_web(source: Path, destination: Path, build_id: str) -> None:
    """Publish a buildId-scoped web export directory and atomically swap index.html."""
    markup = (source / "index.html").read_text()
    if markup.count("<head>") != 1 or "<base " in markup:
        raise RuntimeError("Godot export must have one head and no existing asset base")
    # The stable entry points at a new asset URL for every build, including WASM/PCK/worklets.
    # Previous directories stay available to pages that are already running.
    assets = destination / build_id
    assets.mkdir(exist_ok=False)
    for file in source.iterdir():
        shutil.copy2(file, assets / file.name)
    markup = markup.replace("<head>", f'<head>\n\t\t<base href="./{build_id}/">', 1)
    temporary = destination / "index.html.tmp"
    temporary.write_text(markup)
    temporary.replace(destination / "index.html")


def export(platform: str, *, release: bool = False) -> dict:
    """Export a buildId-stamped Web or Android artifact.

    Defaults to `--export-debug` (`release=False`) so local Android builds work
    with the standard debug keystore when no release signing keystore is configured.
    """
    if platform not in ("web", "android"):
        raise ValueError(f"Unsupported export platform: {platform}")
    # Keep debug as default so unsigned local machines can build/install Android APKs;
    # pass --release explicitly when release templates and signing credentials are present.
    export_flag = "--export-release" if release else "--export-debug"
    now = datetime.now(ZoneInfo("Asia/Shanghai"))
    identity = {
        "buildId": now.strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:8],
        "builtAt": now.strftime("%Y-%m-%d %H:%M:%S"),
        "revision": run("git", "-C", str(ROOT), "rev-parse", "--short", "HEAD").strip(),
        "dirty": bool(run("git", "-C", str(ROOT), "status", "--porcelain").strip()),
    }
    previous = INFO.read_bytes() if INFO.exists() else None
    try:
        INFO.write_text(json.dumps(identity, ensure_ascii=False, indent=2) + "\n")
        with tempfile.TemporaryDirectory(prefix="emblem-export-") as directory:
            filename = "index.html" if platform == "web" else "emblem-rekindled.apk"
            output = Path(directory) / filename
            with compressed_catalog() as catalog:
                mode = "release" if release else "debug"
                print(f"[EXPORT] {platform} ({mode}) {identity['buildId']}", flush=True)
                run(
                    "godot",
                    "--headless",
                    "--path",
                    str(GAME),
                    export_flag,
                    "Web" if platform == "web" else "Android",
                    str(output),
                )
                if platform == "web":
                    verify_pack(
                        output.with_suffix(".pck"),
                        identity["buildId"],
                        require_compressed_catalog=True,
                    )
                else:
                    verify_apk(output, identity["buildId"])
                    verify_exported_apk_assets(output, catalog)
            destination = ROOT / "build" / platform
            destination.mkdir(parents=True, exist_ok=True)
            if platform == "web":
                publish_web(Path(directory), destination, identity["buildId"])
                (destination / "build-info.json").write_text(json.dumps(identity, indent=2) + "\n")
            else:
                publish_android(output, destination, identity)
    finally:
        if previous is None:
            INFO.unlink(missing_ok=True)
        else:
            INFO.write_bytes(previous)
    return identity


def godot_export_templates_root() -> Path:
    """Return the platform-default Godot export templates directory shared across worktrees."""
    if sys.platform == "darwin":
        return Path.home() / "Library/Application Support/Godot/export_templates"
    if sys.platform == "win32":
        appdata = os.environ.get("APPDATA")
        base = Path(appdata) if appdata else Path.home() / "AppData/Roaming"
        return base / "Godot/export_templates"
    xdg_data = os.environ.get("XDG_DATA_HOME")
    base = Path(xdg_data) if xdg_data else Path.home() / ".local/share"
    return base / "godot/export_templates"


def prepare_templates(tpz: Path, sha256: str | None = None) -> Path:
    """Extract Godot export templates into the system default directory keyed by archive version."""
    if sha256 is not None:
        with tpz.open("rb") as source:
            actual = hashlib.file_digest(source, "sha256").hexdigest()
            if actual != sha256.strip().lower():
                raise ValueError("Godot template SHA-256 mismatch")
    with zipfile.ZipFile(tpz) as archive:
        version = archive.read("templates/version.txt").decode("utf-8").strip()
        if not TEMPLATE_VERSION_RE.fullmatch(version):
            raise ValueError(f"Invalid Godot template version: {version!r}")
        target = godot_export_templates_root() / version
        target.mkdir(parents=True, exist_ok=True)
        for name in FILES:
            (target / name).write_bytes(archive.read("templates/" + name))
    return target


def serve_web(port: int = 8765) -> None:
    """Serve the checkout's local web export over 127.0.0.1 with no-store headers."""
    directory = ROOT / "build" / "web"
    if not (directory / "index.html").is_file():
        raise ValueError("Web export missing; run er build web")
    handler = partial(WebPreviewHandler, directory=str(directory))
    with ThreadingHTTPServer(("127.0.0.1", port), handler) as server:
        print(f"Game preview: http://127.0.0.1:{port}/", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            # Ctrl-C is the ordinary local-server shutdown path.
            pass


def verify_web(origin: str = "http://127.0.0.1:8765") -> str:
    """Verify the served web entry HTML, cache headers, and PCK build identity."""
    expected = json.loads((ROOT / "build/web/build-info.json").read_text())["buildId"]
    with tempfile.TemporaryDirectory(prefix="emblem-served-pack-") as directory:
        for resource in ("", expected + "/index.pck"):
            with urlopen(origin.rstrip("/") + "/" + resource, timeout=30) as response:
                if response.headers.get("Cache-Control") != "no-store":
                    raise RuntimeError("Preview server must disable HTTP caching")
                if response.headers.get("Clear-Site-Data") is not None:
                    raise RuntimeError("Preview navigation must not clear browser data")
                if not resource:
                    markup = response.read().decode()
                    if f'<base href="./{expected}/">' not in markup:
                        raise RuntimeError(
                            "Served HTML does not point at the expected build assets"
                        )
                if resource:
                    pack = Path(directory) / "index.pck"
                    with pack.open("wb") as output:
                        shutil.copyfileobj(response, output)
                    verify_pack(pack, expected)
    return expected


def verify_pack(pack: Path, expected: str, *, require_compressed_catalog: bool = False) -> None:
    """Verify an exported PCK contains the expected buildId and optional compressed catalog."""
    run(
        "godot",
        "--headless",
        "--main-pack",
        str(pack),
        "--script",
        str(GODOT / "verify_web_build.gd"),
        "--",
        expected,
        *(["--compressed-catalog"] if require_compressed_catalog else []),
    )


def verify_apk(apk: Path, expected: str) -> None:
    """Verify an exported APK's embedded build_info.json matches the expected buildId."""
    with zipfile.ZipFile(apk) as archive:
        identity = json.loads(archive.read("assets/content/build_info.json"))
    if identity.get("buildId") != expected:
        raise RuntimeError(f"APK identity mismatch: expected {expected}, got {identity}")


def verify_android(serial: str | None = None, apk: Path | None = None) -> None:
    """Pull and verify the installed Android APK matches the expected buildId."""
    from .qa.client import Playtest

    if apk is None:
        apk = ROOT / "build/android/emblem-rekindled.apk"
    with zipfile.ZipFile(apk) as archive:
        expected = json.loads(archive.read("assets/content/build_info.json"))["buildId"]
    client = Playtest(serial)
    with tempfile.TemporaryDirectory(prefix="emblem-installed-apk-") as directory:
        verify_installed_apk(client, expected, Path(directory) / "base.apk")
    print(f"PASS installed APK {expected}")


def verify_installed_apk(client, expected: str, target: Path) -> None:
    """Pull the base APK from an Android device and verify its embedded buildId."""
    from .qa.client import PACKAGE

    paths = client.adb("shell", "pm", "path", PACKAGE).decode().splitlines()
    base = next(
        (path.removeprefix("package:") for path in paths if path.endswith("/base.apk")), None
    )
    if base is None:
        raise RuntimeError("Installed base APK not found")
    client.adb("pull", base, str(target))
    verify_apk(target, expected)
