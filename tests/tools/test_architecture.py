"""Unit tests for static architecture guardrails (ARCH-01..ARCH-07)."""

import tempfile
import unittest
from pathlib import Path

from emblem_dev.checks import architecture


class ArchitectureGuardrailTest(unittest.TestCase):
    def test_gdscript_layer_red_green(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            game = Path(tmp) / "game"
            (game / "core").mkdir(parents=True)
            (game / "gameplay").mkdir(parents=True)
            (game / "features/tactical_map").mkdir(parents=True)
            (game / "core/enums.gd").write_text("extends RefCounted\n", encoding="utf-8")
            (game / "core/enums.gd.uid").write_text("uid://core\n", encoding="utf-8")
            (game / "features/tactical_map/map_view.gd").write_text(
                "extends RefCounted\n", encoding="utf-8"
            )
            (game / "features/tactical_map/map_view.gd.uid").write_text(
                "uid://map\n", encoding="utf-8"
            )
            rule = game / "gameplay/map_rules.gd"
            rule.write_text(
                'extends RefCounted\nconst Enums = preload("res://core/enums.gd")\n',
                encoding="utf-8",
            )
            (game / "gameplay/map_rules.gd.uid").write_text("uid://rules\n", encoding="utf-8")

            self.assertEqual(architecture.check_gdscript_layers(game), [])
            self.assertEqual(architecture.check_uids(game), [])

            # Red: illegal reverse dependency gameplay -> features
            rule.write_text(
                'extends RefCounted\nconst Map = preload("res://features/tactical_map/map_view.gd")\n',
                encoding="utf-8",
            )
            violations = architecture.check_gdscript_layers(game)
            self.assertEqual(len(violations), 1)
            self.assertIn("ARCH-01", violations[0])

            # Red: forbidden gdlint waiver
            rule.write_text(
                "# gdlint: disable=max-file-lines\nextends RefCounted\n",
                encoding="utf-8",
            )
            violations = architecture.check_gdscript_layers(game)
            self.assertEqual(len(violations), 1)
            self.assertIn("ARCH-04", violations[0])

    def test_test_seam_and_uid_detection(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            game = Path(tmp) / "game"
            (game / "tests").mkdir(parents=True)
            (game / "tests/test_sample.gd").write_text(
                "extends SceneTree\nfunc _init() -> void:\n"
                '\tself._ok()\n\tscene._secret()\n\tscene.get("_hidden")\n',
                encoding="utf-8",
            )
            (game / "tests/orphan.gd.uid").write_text("uid://orphan\n", encoding="utf-8")
            seam = architecture.check_test_seams(game)
            self.assertEqual(len(seam), 2)
            self.assertTrue(all("ARCH-03" in item for item in seam))
            uids = architecture.check_uids(game)
            self.assertEqual(len(uids), 1)
            self.assertIn("orphan.gd.uid", uids[0])

    def test_python_layer_rules(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tools = Path(tmp) / "tools"
            pkg = tools / "emblem_dev"
            (pkg / "checks").mkdir(parents=True)
            (pkg / "commands").mkdir(parents=True)
            (pkg / "paths.py").write_text(
                "from emblem_dev.commands import check\n", encoding="utf-8"
            )
            (pkg / "checks/sample.py").write_text(
                "import emblem_dev.cli\nfrom ..commands import build\n", encoding="utf-8"
            )
            (pkg / "commands/bad.py").write_text(
                "import zipfile\n"
                "from . import other\n"
                "def handler():\n"
                "    class Nested:\n"
                "        pass\n",
                encoding="utf-8",
            )
            violations = architecture.check_python_layers(tools)
            self.assertEqual(len(violations), 6)
            self.assertTrue(all("ARCH-02" in item for item in violations))

    def test_ui_design_system_and_error_code_rules(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            game = Path(tmp) / "game"
            (game / "features/world").mkdir(parents=True)
            (game / "features/world/bad_ui.gd").write_text(
                "extends Control\n"
                'const F = preload("res://ui/fonts/Noto.woff2")\n'
                "func _f(interface: Dictionary) -> Dictionary:\n"
                '\tvar _c := Color("#112233")\n'
                "\tvar _b := StyleBoxEmpty.new()\n"
                '\tvar _t = interface["textures"]["a"]\n'
                "\tvar _m = SchemaChecks.failure(\n"
                '\t\t"bad_multiline"\n'
                "\t)\n"
                '\treturn {"ok": false, "error": "中文错误"}\n',
                encoding="utf-8",
            )
            ui_violations = architecture.check_ui_design_system(game)
            self.assertEqual(len(ui_violations), 4)
            self.assertTrue(all("ARCH-06" in item for item in ui_violations))
            err_violations = architecture.check_error_codes(game)
            self.assertEqual(len(err_violations), 2)
            self.assertTrue(all("ARCH-07" in item for item in err_violations))

    def test_coordinator_star_topology_and_class_name_rules(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            game = Path(tmp) / "game"
            (game / "app/coordinators").mkdir(parents=True)
            (game / "app/coordinators/bad_coord.gd").write_text(
                "class_name BadCoord\n"
                "extends RefCounted\n"
                'const Main = preload("res://app/main.gd")\n'
                'const Other = preload("res://app/coordinators/other.gd")\n'
                "func f() -> void:\n"
                "\t_shell.busy = true\n",
                encoding="utf-8",
            )
            violations = architecture.check_gdscript_layers(game)
            self.assertEqual(len(violations), 4)
            self.assertTrue(all("ARCH-01" in item for item in violations))


if __name__ == "__main__":
    unittest.main()
