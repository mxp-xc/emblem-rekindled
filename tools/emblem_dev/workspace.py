"""Initialize an existing checkout; never create a worktree or share Python environments."""

import os
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

from .paths import ROOT

LOCAL_FILES = ("AGENTS.local.md",)
ENV_PREFIXES = (".env",)


def main_worktree(root: Path = ROOT) -> Path | None:
    """Return the main worktree path if root is a linked worktree, else None."""
    result = subprocess.run(
        ["git", "-C", str(root), "worktree", "list", "--porcelain"],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        return None
    for line in result.stdout.splitlines():
        if line.startswith("worktree "):
            candidate = Path(line.removeprefix("worktree ").strip()).resolve()
            return candidate if candidate != root.resolve() else None
    return None


def sync_main_worktree(target: Path = ROOT) -> list[str]:
    """Idempotently link shared local files/node_modules and copy ignored .env* from main."""
    root = checkout(target)
    source = main_worktree(root)
    if source is None:
        return []
    actions: list[str] = []
    for name in LOCAL_FILES:
        origin, destination = source / name, root / name
        if not origin.is_file() or origin.is_symlink():
            continue
        if destination.exists() or destination.is_symlink():
            continue
        ignored(root, (name,))
        destination.symlink_to(origin)
        actions.append(f"LINK {destination} -> {origin}")
    modules = root / "node_modules"
    if not modules.exists() and not modules.is_symlink():
        try:
            compatible_js(root, source)
            ignored(root, ("node_modules",))
            modules.symlink_to(source / "node_modules", target_is_directory=True)
            actions.append(f"LINK {modules} -> {source / 'node_modules'}")
        except (ValueError, OSError):
            pass
    for origin in sorted(source.glob(".env*")):
        if not origin.is_file() or origin.is_symlink():
            continue
        destination = root / origin.name
        if destination.exists() or destination.is_symlink():
            continue
        try:
            ignored(root, (origin.name,))
        except ValueError:
            continue
        destination.write_bytes(origin.read_bytes())
        actions.append(f"COPY {destination}")
    return actions


def import_godot_assets(target: Path = ROOT) -> bool:
    """Import Godot resources once if game/.godot/imported is missing and godot is installed."""
    root = checkout(target)
    game_dir = root / "game"
    if not (game_dir / "project.godot").is_file() or (game_dir / ".godot/imported").is_dir():
        return False
    if not shutil.which("godot"):
        return False
    subprocess.run(
        ["godot", "--headless", "--path", str(game_dir), "--import", "--quit"],
        cwd=root,
        check=True,
    )
    return True


def bootstrap(target: Path = ROOT, *, hooks: bool = False, import_godot: bool = True) -> None:
    """Idempotently initialize a fresh worktree: sync main files, install deps, import Godot."""
    root = checkout(target)
    for line in sync_main_worktree(root):
        print(line)
    setup(root, hooks=hooks)
    if import_godot and import_godot_assets(root):
        print(f"Imported Godot assets: {root / 'game/.godot/imported'}")


CONFIGURATION = (
    "pyproject.toml",
    "uv.lock",
    "package.json",
    "bun.lock",
    ".prettierrc.json",
    ".editorconfig",
    "gdlintrc",
)
JS_CONFIGURATION = ("package.json", "bun.lock", ".prettierrc.json")


def checkout(path: Path) -> Path:
    root = path.resolve(strict=True)
    if not root.is_dir() or not (root / ".git").exists():
        raise ValueError(f"Not an existing checkout: {root}")
    with (root / "pyproject.toml").open("rb") as stream:
        project = tomllib.load(stream).get("project", {})
    if project.get("name") != "emblem-rekindled-tools":
        raise ValueError(f"Not an emblem-rekindled checkout: {root}")
    for name in CONFIGURATION:
        if not (root / name).is_file():
            raise ValueError(f"Missing checkout configuration: {root / name}")
    return root


def ignored(root: Path, names: tuple[str, ...]) -> None:
    # Names without trailing slash: slash-only ignores do not cover symlinks.
    result = subprocess.run(
        ["git", "-C", str(root), "check-ignore", "--no-index", "--stdin"],
        input="\n".join(names) + "\n",
        text=True,
        capture_output=True,
        check=False,
    )
    if result.returncode or set(result.stdout.splitlines()) != set(names):
        raise ValueError(f"Paths must be Git-ignored: {names}; {result.stderr.strip()}")


def compatible_js(target: Path, source: Path) -> None:
    source = checkout(source)
    if source == target:
        raise ValueError("Dependency source must be a distinct checkout")
    for name in JS_CONFIGURATION:
        if (target / name).read_bytes() != (source / name).read_bytes():
            raise ValueError(f"Configuration differs: {name}")
    modules = source / "node_modules"
    if modules.is_symlink() or not modules.is_dir():
        raise ValueError(f"Source node_modules must be a real directory: {modules}")
    executable = modules / ".bin/prettier"
    if not executable.is_file() or not os.access(executable, os.X_OK):
        raise ValueError(f"Installed executable is unavailable: {executable}")


def setup(target: Path = ROOT, *, hooks: bool = False) -> None:
    checkout(ROOT)
    root = checkout(target)
    environment = root / ".venv"
    if environment.is_symlink() or (environment.exists() and not environment.is_dir()):
        raise ValueError(f"Python environment must be a real local directory: {environment}")
    modules = root / "node_modules"
    linked_js = modules.is_symlink()
    if linked_js:
        resolved = modules.resolve(strict=True)
        if resolved.name != "node_modules":
            raise ValueError(f"Invalid node_modules link: {modules}")
        compatible_js(root, resolved.parent)
    elif modules.exists() and not modules.is_dir():
        raise ValueError(f"node_modules must be a directory: {modules}")
    for command in ("git", "uv", *(() if linked_js else ("bun",))):
        if not shutil.which(command):
            raise ValueError(f"Required executable is unavailable: {command}")
    ignored(root, (".venv", "node_modules"))
    env = os.environ.copy()
    for name in ("VIRTUAL_ENV", "UV_ACTIVE", "PYTHONHOME", "PYTHONPATH"):
        env.pop(name, None)
    env["UV_PROJECT_ENVIRONMENT"] = str(environment)
    env["UV_PYTHON_DOWNLOADS"] = "never"
    subprocess.run(
        ["uv", "sync", "--locked", "--project", str(root)], cwd=root, env=env, check=True
    )
    if linked_js:
        print(f"Validated node_modules link; installation skipped: {modules} -> {resolved}")
    else:
        subprocess.run(["bun", "install", "--frozen-lockfile"], cwd=root, env=env, check=True)
    if hooks:
        print("Hooks use Git --local config, shared by linked worktrees of this repository.")
        install_hooks(root)


def install_hooks(root: Path = ROOT) -> None:
    def git(*args):
        return subprocess.run(
            ["git", "-C", str(root), *args], capture_output=True, text=True, check=False
        )

    configured = git("config", "--get", "core.hooksPath")
    if configured.returncode not in (0, 1):
        raise RuntimeError(configured.stderr)
    path = configured.stdout.strip()
    if path and path != ".githooks":
        raise RuntimeError(f"Existing core.hooksPath retained: {path}; integrate hooks manually")
    if not path:
        hooks_result = git("rev-parse", "--git-path", "hooks")
        if hooks_result.returncode:
            raise RuntimeError(hooks_result.stderr)
        hooks = Path(hooks_result.stdout.strip())
        if not hooks.is_absolute():
            hooks = root / hooks
        active = [p.name for p in hooks.glob("*") if p.is_file() and not p.name.endswith(".sample")]
        if active:
            raise RuntimeError(f"Existing hooks retained: {', '.join(active)}; integrate manually")
    for name in ("pre-commit", "pre-push"):
        hook = root / ".githooks" / name
        if not hook.is_file():
            raise RuntimeError(f"Missing repository hook: {hook}")
        hook.chmod(hook.stat().st_mode | 0o111)
    result = git("config", "--local", "core.hooksPath", ".githooks")
    if result.returncode:
        raise RuntimeError(result.stderr)
    print("Repository hook path configured; commit and push do not run checks automatically")


def status() -> None:
    """Print read-only dependency, executable, and CodeGraph status for this checkout."""
    root = ROOT
    print(f"Checkout: {root}\nBootstrap source: {Path(__file__).resolve()}")
    print(f"Python executable: {sys.executable}\nPython prefix: {sys.prefix}")
    for name in (".venv", "node_modules"):
        path = root / name
        state = (
            f"link -> {path.readlink()}"
            if path.is_symlink()
            else (
                "directory" if path.is_dir() else "missing" if not path.exists() else "invalid file"
            )
        )
        print(f"{name}: {state}")
    for name in (".venv/bin/python", ".venv/bin/ruff", "node_modules/.bin/prettier"):
        path = root / name
        available = path.is_file() and os.access(path, os.X_OK)
        print(f"{name}: {'available' if available else 'missing or not executable'}")
    print(f"CodeGraph: {'present' if (root / '.codegraph').is_dir() else 'absent'}")


def reuse_js(source: Path) -> Path:
    """Create a validated symlink to a compatible node_modules directory in another checkout."""
    root = checkout(ROOT)
    source = checkout(source)
    destination = root / "node_modules"
    if destination.exists() or destination.is_symlink():
        raise FileExistsError(f"Refusing to replace {destination}")
    compatible_js(root, source)
    ignored(root, ("node_modules",))
    destination.symlink_to(source / "node_modules", target_is_directory=True)
    return destination


def copy_local(source: Path) -> list[Path]:
    """Copy whitelisted local configuration files from a distinct checkout without overwriting."""
    root, source = checkout(ROOT), checkout(source)
    if source == root:
        raise ValueError("Local configuration source must be a distinct checkout")
    # Preflight the complete whitelist before creating any destination.
    for name in LOCAL_FILES:
        origin, destination = source / name, root / name
        if origin.is_symlink() or not origin.is_file():
            raise ValueError(f"Missing real local configuration file: {origin}")
        if destination.exists() or destination.is_symlink():
            raise FileExistsError(f"Refusing to replace {destination}")
    ignored(root, LOCAL_FILES)
    created: list[Path] = []
    try:
        for name in LOCAL_FILES:
            destination = root / name
            with destination.open("xb") as stream:
                created.append(destination)
                stream.write((source / name).read_bytes())
    except BaseException:
        for destination in reversed(created):
            destination.unlink()
        raise
    return created


def fragments(text: str, needle: str, *, radius: int = 160, limit: int = 5) -> list[str]:
    """Extract bounded, single-line context fragments around occurrences of needle."""
    if not needle or not 0 <= radius <= 500 or not 1 <= limit <= 20 or len(needle) > 200:
        raise ValueError("Use a nonempty needle (<=200 chars), radius 0..500 and limit 1..20")
    result = []
    cursor = 0
    while len(result) < limit:
        offset = text.find(needle, cursor)
        if offset < 0:
            break
        start, end = max(0, offset - radius), min(len(text), offset + len(needle) + radius)
        result.append(f"offset {offset}: " + text[start:end].replace("\n", "\\n"))
        cursor = offset + len(needle)
    return result
