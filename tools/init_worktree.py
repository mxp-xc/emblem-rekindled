#!/usr/bin/env python3
"""Zero-dependency bootstrap entrypoint for freshly created Git worktrees.

Run directly inside a newly created worktree before `.venv` exists:
    uv run --no-project python tools/init_worktree.py
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from emblem_dev import workspace  # noqa: E402


def main(argv: list[str] | None = None) -> int:
    """Parse CLI arguments and run idempotent worktree bootstrap."""
    parser = argparse.ArgumentParser(
        description="Idempotently initialize a freshly created emblem-rekindled worktree."
    )
    parser.add_argument(
        "target",
        nargs="?",
        type=Path,
        default=TOOLS_DIR.parent,
        help="Target worktree root (defaults to the current checkout).",
    )
    parser.add_argument(
        "--hooks",
        action="store_true",
        help="Also configure shared repository Git hooks (.githooks).",
    )
    parser.add_argument(
        "--skip-godot-import",
        action="store_true",
        help="Skip headless Godot resource import.",
    )
    args = parser.parse_args(argv)
    workspace.bootstrap(
        args.target,
        hooks=args.hooks,
        import_godot=not args.skip_godot_import,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
