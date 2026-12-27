"""Static architecture guardrails for GDScript layers, Python tooling, tests, and UIDs.

Enforces the boundaries documented in docs/CODING_STANDARDS.md:
- ARCH-01: Unidirectional GDScript layer dependencies and core/gameplay IO isolation.
- ARCH-02: Python tools/emblem_dev layer boundaries.
- ARCH-03: Black-box test seams (no cross-object private `_` access in game/tests).
- ARCH-04: Disallow file-size / public-method gdlint waivers in production GDScript.
- ARCH-05: UID integrity (no orphan .uid files; production .gd scripts must have paired .uid).
"""

from __future__ import annotations

import ast
import re
import sys
from pathlib import Path

from emblem_dev.paths import GAME, ROOT, TOOLS

PROD_LAYERS = ("core", "gameplay", "persistence", "ui", "features", "app")

ALLOWED_GDSCRIPT_DEPS: dict[str, set[str]] = {
    "core": {"core"},
    "gameplay": {"core", "gameplay"},
    "persistence": {"core", "gameplay", "persistence"},
    "ui": {"core", "ui"},
    "features": {"core", "ui", "features"},
    "app/catalog": {"core", "gameplay", "app/catalog"},
    "app": {"core", "gameplay", "persistence", "ui", "features", "app", "app/catalog"},
}

FORBIDDEN_PURE_LAYER_TOKENS = (
    "FileAccess",
    "DirAccess",
    "ResourceLoader",
    "SceneTree",
)

FORBIDDEN_PURE_EXTENDS = ("Node", "Node2D", "Control", "CanvasItem", "CanvasLayer")

RES_REF_RE = re.compile(r"""(?:preload|load|extends)\s*\(\s*["'](res://[^"']+)["']""")
EXTENDS_RES_RE = re.compile(r"""^\s*extends\s+["'](res://[^"']+)["']""", re.MULTILINE)
EXTENDS_CLASS_RE = re.compile(r"""^\s*extends\s+([A-Za-z_][A-Za-z0-9_]*)""", re.MULTILINE)
TSCN_RES_RE = re.compile(r"""path=["'](res://[^"']+)["']""")
GDLINT_WAIVER_RE = re.compile(
    r"""#\s*gdlint:\s*disable\s*=.*(?:max-file-lines|max-public-methods)"""
)
PRIVATE_ATTR_RE = re.compile(r"""(?<![A-Za-z0-9_])([A-Za-z][A-Za-z0-9_]*)\._([A-Za-z0-9_]+)""")
PRIVATE_REFLECT_RE = re.compile(
    r"""\.(?:get|set|call|call_deferred)\(\s*["']_([A-Za-z0-9_]+)["']"""
)


def _strip_comments(source: str) -> str:
    lines = []
    for line in source.splitlines():
        in_single = False
        in_double = False
        escaped = False
        cut = len(line)
        for index, ch in enumerate(line):
            if escaped:
                escaped = False
                continue
            if ch == "\\" and (in_single or in_double):
                escaped = True
                continue
            if ch == "'" and not in_double:
                in_single = not in_single
            elif ch == '"' and not in_single:
                in_double = not in_double
            elif ch == "#" and not in_single and not in_double:
                cut = index
                break
        lines.append(line[:cut])
    return "\n".join(lines)


def _gdscript_layer(rel_path: str) -> tuple[str | None, str | None]:
    parts = Path(rel_path).parts
    if not parts:
        return None, None
    top = parts[0]
    if top not in PROD_LAYERS:
        return None, None
    if top == "features" and len(parts) >= 2:
        return "features", parts[1]
    if top == "app" and len(parts) >= 2 and parts[1] == "catalog":
        return "app/catalog", None
    return top, None


def _target_layer(res_path: str) -> tuple[str | None, str | None]:
    rel = res_path.removeprefix("res://")
    parts = Path(rel).parts
    if not parts:
        return None, None
    top = parts[0]
    if top == "tests":
        return "tests", None
    if top == "content":
        return "content", None
    if top == "features" and len(parts) >= 2:
        return "features", parts[1]
    if top == "app" and len(parts) >= 2 and parts[1] == "catalog":
        return "app/catalog", None
    if top in PROD_LAYERS:
        return top, None
    return None, None


def check_gdscript_layers(game: Path) -> list[str]:
    """Check ARCH-01 (unidirectional layers & pure-layer IO isolation) and ARCH-04 (waivers)."""
    violations: list[str] = []
    for layer_dir in PROD_LAYERS:
        root = game / layer_dir
        if not root.is_dir():
            continue
        for path in sorted(root.rglob("*")):
            if not path.is_file() or path.suffix not in {".gd", ".tscn"}:
                continue
            rel = path.relative_to(game).as_posix()
            layer, domain = _gdscript_layer(rel)
            if layer is None:
                continue
            raw = path.read_text(encoding="utf-8")

            if path.suffix == ".gd":
                for lineno, line in enumerate(raw.splitlines(), start=1):
                    if GDLINT_WAIVER_RE.search(line):
                        violations.append(
                            f"ARCH-04 {rel}:{lineno}: forbidden gdlint size/method waiver"
                        )
                code = _strip_comments(raw)
                refs = RES_REF_RE.findall(code) + EXTENDS_RES_RE.findall(code)
                if layer in {"core", "gameplay"}:
                    for match in EXTENDS_CLASS_RE.finditer(code):
                        base = match.group(1)
                        if base in FORBIDDEN_PURE_EXTENDS:
                            violations.append(
                                f"ARCH-01 {rel}: pure layer '{layer}' must not extend '{base}'"
                            )
                    for token in FORBIDDEN_PURE_LAYER_TOKENS:
                        if re.search(rf"\b{token}\b", code):
                            violations.append(
                                f"ARCH-01 {rel}: pure layer '{layer}' must not use '{token}'"
                            )
            else:
                refs = TSCN_RES_RE.findall(raw)

            allowed = ALLOWED_GDSCRIPT_DEPS[layer]
            for ref in refs:
                target, target_domain = _target_layer(ref)
                if target is None or target == "content":
                    continue
                if target == "tests":
                    violations.append(f"ARCH-01 {rel}: production code imports test '{ref}'")
                    continue
                if target not in allowed:
                    violations.append(f"ARCH-01 {rel} ({layer}) -> {ref} ({target}) is forbidden")
                    continue
                if layer == "features" and target == "features" and target_domain != domain:
                    violations.append(
                        f"ARCH-01 {rel} (features/{domain}) -> {ref} (features/{target_domain})"
                        " cross-feature dependency is forbidden"
                    )
                if (
                    layer == "app/catalog"
                    and target == "app"
                    and not ref.startswith("res://app/catalog/")
                ):
                    if Path(ref.removeprefix("res://")).name not in {
                        "json_document.gd",
                        "atlas_texture_loader.gd",
                        "build_identity.gd",
                    }:
                        violations.append(
                            f"ARCH-01 {rel} (app/catalog) -> {ref} couples catalog to coordinator"
                        )
    return violations


def check_python_layers(tools_root: Path) -> list[str]:
    """Check ARCH-02 (tools/emblem_dev Python package layering)."""
    pkg = tools_root / "emblem_dev"
    if not pkg.is_dir():
        return []
    violations: list[str] = []
    base_modules = {"paths", "process"}
    domain_packages = {"checks", "content", "qa", "delivery", "workspace", "font_subset"}
    for path in sorted(pkg.rglob("*.py")):
        rel = path.relative_to(pkg).as_posix()
        parts = Path(rel).parts
        owner = parts[0].removesuffix(".py")
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        imports: list[tuple[int, str]] = []
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    imports.append((node.lineno, alias.name))
            elif isinstance(node, ast.ImportFrom) and node.module:
                imports.append((node.lineno, node.module))
        for lineno, mod in imports:
            if not mod.startswith("emblem_dev"):
                continue
            mod_parts = mod.split(".")
            target = mod_parts[1] if len(mod_parts) > 1 else ""
            if owner in base_modules and target and target not in base_modules:
                violations.append(
                    f"ARCH-02 tools/emblem_dev/{rel}:{lineno}: base module '{owner}' must not"
                    f" import '{mod}'"
                )
            if owner in domain_packages and target in {"commands", "cli"}:
                violations.append(
                    f"ARCH-02 tools/emblem_dev/{rel}:{lineno}: domain '{owner}' must not"
                    f" import CLI layer '{mod}'"
                )
    return violations


def check_test_seams(game: Path) -> list[str]:
    """Check ARCH-03 (tests must not access cross-object private `_` members)."""
    tests_dir = game / "tests"
    if not tests_dir.is_dir():
        return []
    violations: list[str] = []
    for path in sorted(tests_dir.rglob("*.gd")):
        rel = path.relative_to(game).as_posix()
        code = _strip_comments(path.read_text(encoding="utf-8"))
        for lineno, line in enumerate(code.splitlines(), start=1):
            for match in PRIVATE_ATTR_RE.finditer(line):
                receiver, member = match.group(1), match.group(2)
                if receiver in {"self", "super"}:
                    continue
                violations.append(
                    f"ARCH-03 {rel}:{lineno}: private member access '{receiver}._{member}'"
                )
            for match in PRIVATE_REFLECT_RE.finditer(line):
                member = match.group(1)
                violations.append(f"ARCH-03 {rel}:{lineno}: reflective private access '_{member}'")
    return violations


def check_uids(game: Path) -> list[str]:
    """Check ARCH-05 (no orphan .uid files; all production .gd scripts have paired .uid)."""
    violations: list[str] = []
    for uid_path in sorted(game.rglob("*.uid")):
        if ".godot" in uid_path.parts:
            continue
        source = uid_path.with_suffix("")
        if not source.exists():
            rel = uid_path.relative_to(game).as_posix()
            violations.append(f"ARCH-05 {rel}: orphan .uid without source file")
    for layer_dir in PROD_LAYERS:
        root = game / layer_dir
        if not root.is_dir():
            continue
        for path in sorted(root.rglob("*.gd")):
            if not path.is_file():
                continue
            uid = Path(str(path) + ".uid")
            if not uid.exists():
                rel = path.relative_to(game).as_posix()
                violations.append(f"ARCH-05 {rel}: missing paired .uid file")
    return violations


def check(
    game: Path = GAME,
    tools_root: Path = TOOLS,
    rules: set[str] | None = None,
) -> int:
    """Run all (or selected) architecture guardrail rules and report violations."""
    active = rules or {"ARCH-01", "ARCH-02", "ARCH-03", "ARCH-04", "ARCH-05"}
    violations: list[str] = []
    if "ARCH-01" in active or "ARCH-04" in active:
        for item in check_gdscript_layers(game.resolve()):
            if item.split()[0] in active:
                violations.append(item)
    if "ARCH-02" in active:
        violations.extend(check_python_layers(tools_root.resolve()))
    if "ARCH-03" in active:
        violations.extend(check_test_seams(game.resolve()))
    if "ARCH-05" in active:
        violations.extend(check_uids(game.resolve()))

    for item in violations:
        print(item, file=sys.stderr)
    if violations:
        print(
            f"FAIL architecture guardrails: {len(violations)} violation(s)",
            file=sys.stderr,
        )
        return 1
    print(f"OK architecture guardrails ({', '.join(sorted(active))})")
    return 0


def main() -> int:
    """CLI entrypoint running all architecture guardrails against the repository."""
    return check(GAME, ROOT / "tools")
