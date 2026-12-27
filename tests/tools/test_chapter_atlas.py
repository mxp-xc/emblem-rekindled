"""Atlas v2 lifecycle bucketing, usedRect metadata, boundary validation, and slice extraction."""

import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from emblem_dev.content.atlas import ATLAS_SIZE, extract_texture, pack_chapter
from PIL import Image


class ChapterAtlasTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.chapter = self.root / "game/content/chapter_1"
        self.generated = self.chapter / "generated"
        self.shared = self.generated / "shared"
        self.sidecar = (
            '[remap]\nimporter="texture"\ntype="CompressedTexture2D"\n\n[params]\ncompress/mode=0\n'
        )
        self.pixels: dict[str, bytes] = {}
        # Populate textures across all four lifecycle buckets + standalone exclusions.
        specs = [
            ("shared/ui/window_frame.png", (4, 3), (10, 20, 30, 255)),
            ("shared/map_units/unit_0/active_0.png", (3, 4), (40, 50, 60, 200)),
            ("shared/story/images/splash.png", (5, 2), (70, 80, 90, 255)),
            ("shared/ui/portrait_0.png", (4, 4), (95, 85, 75, 255)),
            ("shared/battle/appearances/unit_0_weapon_0/frame_0.png", (3, 2), (100, 110, 120, 128)),
        ]
        for rel, size, color in specs:
            path = self.generated / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            image = Image.new("RGBA", size, color)
            image.save(path)
            Path(str(path) + ".import").write_text(self.sidecar)
            self.pixels[rel] = image.tobytes()

        # Trimmed transparent-margin texture and completely transparent texture for usedRect.
        padded = Image.new("RGBA", (6, 5), (0, 0, 0, 0))
        for px in range(2, 5):
            for py in range(1, 4):
                padded.putpixel((px, py), (200, 150, 100, 255))
        padded_path = self.generated / "shared/story/images/padded.png"
        padded.save(padded_path)
        self.pixels["shared/story/images/padded.png"] = padded.tobytes()

        blank = Image.new("RGBA", (3, 2), (10, 20, 30, 0))
        blank_path = self.generated / "shared/battle/appearances/unit_0_weapon_0/blank.png"
        blank.save(blank_path)
        self.pixels["shared/battle/appearances/unit_0_weapon_0/blank.png"] = blank.tobytes()

        # Standalone textures must stay unpacked in generated/.
        for standalone in ("icon.png", "tileset.png"):
            Image.new("RGBA", (2, 2), (1, 2, 3, 255)).save(self.generated / standalone)

    def test_pack_chapter_buckets_by_lifecycle_writes_v2_manifest_and_keeps_standalones(self):
        summary = pack_chapter(self.chapter)
        self.assertEqual(summary, {"textures": 7, "atlases": 4})
        atlas = self.generated / "atlas"
        self.assertFalse((atlas / "provenance.json").exists())
        self.assertTrue((self.generated / "icon.png").is_file())
        self.assertTrue((self.generated / "tileset.png").is_file())
        self.assertEqual(list(self.shared.rglob("*.png")), [])
        self.assertEqual(list(self.shared.rglob("*.import")), [])

        manifest = json.loads((atlas / "manifest.json").read_text())
        self.assertEqual(manifest["schemaVersion"], 2)
        expected_atlases = {
            "res://content/chapter_1/generated/atlas/atlas_battle.png",
            "res://content/chapter_1/generated/atlas/atlas_map_units.png",
            "res://content/chapter_1/generated/atlas/atlas_story.png",
            "res://content/chapter_1/generated/atlas/atlas_ui.png",
        }
        self.assertEqual(set(manifest["atlases"]), expected_atlases)
        for res_path, dimensions in manifest["atlases"].items():
            physical = self.root / "game" / res_path.removeprefix("res://")
            with Image.open(physical) as image:
                self.assertEqual([image.width, image.height], dimensions)
            sidecar = Path(str(physical) + ".import")
            self.assertIn("process/fix_alpha_border=false", sidecar.read_text())

        textures = manifest["textures"]
        self.assertEqual(
            textures["res://content/chapter_1/generated/shared/ui/window_frame.png"]["texture"],
            "res://content/chapter_1/generated/atlas/atlas_ui.png",
        )
        self.assertEqual(
            textures["res://content/chapter_1/generated/shared/ui/portrait_0.png"]["texture"],
            "res://content/chapter_1/generated/atlas/atlas_story.png",
        )
        self.assertEqual(
            textures["res://content/chapter_1/generated/shared/map_units/unit_0/active_0.png"][
                "texture"
            ],
            "res://content/chapter_1/generated/atlas/atlas_map_units.png",
        )
        self.assertEqual(
            textures["res://content/chapter_1/generated/shared/story/images/padded.png"][
                "usedRect"
            ],
            [2, 1, 3, 3],
        )
        self.assertEqual(
            textures[
                "res://content/chapter_1/generated/shared/battle/appearances/unit_0_weapon_0/blank.png"
            ]["usedRect"],
            [0, 0, 0, 0],
        )

    def test_pack_chapter_splits_multi_page_bucket_with_indexed_names(self):
        for idx in range(3):
            large = Image.new("RGBA", (600, 600), (idx, 20, 30, 255))
            large.save(self.generated / f"shared/battle/appearances/large_{idx}.png")
        pack_chapter(self.chapter)
        manifest = json.loads((self.generated / "atlas/manifest.json").read_text())
        battle_atlases = sorted(k for k in manifest["atlases"] if "atlas_battle" in k)
        self.assertEqual(
            battle_atlases,
            [
                "res://content/chapter_1/generated/atlas/atlas_battle_0.png",
                "res://content/chapter_1/generated/atlas/atlas_battle_1.png",
                "res://content/chapter_1/generated/atlas/atlas_battle_2.png",
            ],
        )

    def test_extract_texture_preserves_pixels_without_provenance_and_refuses_overwrite(self):
        pack_chapter(self.chapter)
        for index, (rel, expected) in enumerate(self.pixels.items()):
            target = self.root / f"extracted_{index}.png"
            logical = "res://content/chapter_1/generated/" + rel
            extract_texture(self.chapter, logical, target)
            with Image.open(target) as image:
                self.assertEqual(image.convert("RGBA").tobytes(), expected)
        existing = self.root / "extracted_0.png"
        before = existing.read_bytes()
        with self.assertRaises(FileExistsError):
            extract_texture(
                self.chapter,
                "res://content/chapter_1/generated/" + next(iter(self.pixels)),
                existing,
            )
        self.assertEqual(existing.read_bytes(), before)

    def test_extract_texture_enforces_manifest_containment_and_region_bounds(self):
        pack_chapter(self.chapter)
        atlas_dir = self.generated / "atlas"
        manifest_path = atlas_dir / "manifest.json"
        original = json.loads(manifest_path.read_text())
        logical = "res://content/chapter_1/generated/shared/ui/window_frame.png"
        outside = self.generated / "icon.png"
        (atlas_dir / "link.png").symlink_to(outside)

        with self.assertRaisesRegex(ValueError, "Unknown atlas texture"):
            extract_texture(
                self.chapter, "res://content/chapter_1/generated/missing.png", self.root / "a.png"
            )

        cases = []
        bad_schema = json.loads(json.dumps(original))
        bad_schema["schemaVersion"] = 1
        cases.append((bad_schema, "Invalid atlas manifest"))

        escape = json.loads(json.dumps(original))
        escape["textures"][logical]["texture"] = "res://content/chapter_1/generated/icon.png"
        cases.append((escape, "outside the chapter atlas directory"))

        non_canonical = json.loads(json.dumps(original))
        non_canonical["textures"][logical]["texture"] = (
            "res://content/chapter_1/generated/atlas/../atlas/atlas_ui.png"
        )
        cases.append((non_canonical, "not canonical"))

        symlink_ref = json.loads(json.dumps(original))
        symlink_ref["atlases"]["res://content/chapter_1/generated/atlas/link.png"] = [2, 2]
        symlink_ref["textures"][logical]["texture"] = (
            "res://content/chapter_1/generated/atlas/link.png"
        )
        cases.append((symlink_ref, "symlink"))

        wrong_dims = json.loads(json.dumps(original))
        wrong_dims["atlases"]["res://content/chapter_1/generated/atlas/atlas_ui.png"] = [999, 999]
        cases.append((wrong_dims, "dimensions disagree"))

        oob = json.loads(json.dumps(original))
        oob["textures"][logical]["region"] = [0, 0, 500, 500]
        cases.append((oob, "out of bounds"))

        bool_region = json.loads(json.dumps(original))
        bool_region["textures"][logical]["region"] = [True, 0, 2, 2]
        cases.append((bool_region, "Invalid atlas region"))

        for index, (mutated, pattern) in enumerate(cases):
            with self.subTest(index=index):
                manifest_path.write_text(json.dumps(mutated))
                out = self.root / f"bad_{index}.png"
                with self.assertRaisesRegex(ValueError, pattern):
                    extract_texture(self.chapter, logical, out)
                self.assertFalse(out.exists())

    def test_unsupported_import_settings_and_oversized_textures_leave_sources_untouched(self):
        sidecar = self.generated / "shared/ui/window_frame.png.import"
        sidecar.write_text(self.sidecar + "mipmaps/generate=true\n")
        before = {
            path.relative_to(self.chapter): path.read_bytes()
            for path in self.chapter.rglob("*")
            if path.is_file()
        }
        with self.assertRaisesRegex(ValueError, "Unsupported atlas import settings"):
            pack_chapter(self.chapter)
        self.assertEqual(
            {
                path.relative_to(self.chapter): path.read_bytes()
                for path in self.chapter.rglob("*")
                if path.is_file()
            },
            before,
        )
        sidecar.write_text(self.sidecar)
        oversized = self.generated / "shared/ui/huge.png"
        Image.new("RGBA", (ATLAS_SIZE, 2), (0, 0, 0, 255)).save(oversized)
        with self.assertRaisesRegex(ValueError, "too large"):
            pack_chapter(self.chapter)
        self.assertFalse((self.generated / "atlas").exists())

    def test_write_failure_restores_inputs_and_allows_retry(self):
        before = {
            path.relative_to(self.chapter): path.read_bytes()
            for path in self.chapter.rglob("*")
            if path.is_file()
        }
        original = Path.write_bytes
        failed = False

        def fail_once(path, data):
            nonlocal failed
            if path.name == "manifest.json" and not failed:
                failed = True
                raise OSError("controlled write failure")
            return original(path, data)

        with patch.object(Path, "write_bytes", fail_once), self.assertRaises(OSError):
            pack_chapter(self.chapter)
        after = {
            path.relative_to(self.chapter): path.read_bytes()
            for path in self.chapter.rglob("*")
            if path.is_file()
        }
        self.assertEqual(after, before)
        self.assertEqual(pack_chapter(self.chapter)["textures"], 7)


class ChapterResourceBudgetTest(unittest.TestCase):
    def test_chapter_resource_files_do_not_exceed_original_pak_entries(self):
        chapter = Path(__file__).resolve().parents[2] / "game/content/chapter_1"
        files = [path for path in chapter.rglob("*") if path.is_file()]
        self.assertLessEqual(len(files), 402, f"Chapter contains {len(files)} resource files")
        self.assertEqual(list(chapter.rglob("provenance.json")), [])

    def test_game_assets_including_fixtures_stay_within_original_pak_entries(self):
        game = Path(__file__).resolve().parents[2] / "game"
        source_suffixes = {".gd", ".uid", ".godot", ".cfg"}
        files = []
        for directory, children, names in os.walk(game):
            children[:] = [name for name in children if name != ".godot"]
            files.extend(
                Path(directory) / name for name in names if Path(name).suffix not in source_suffixes
            )
        self.assertLessEqual(len(files), 402, f"Game contains {len(files)} asset files")

    def test_live_v2_atlas_manifest_and_texture_references_are_resolvable(self):
        game = Path(__file__).resolve().parents[2] / "game"
        chapter = game / "content/chapter_1"
        manifest = json.loads((chapter / "generated/atlas/manifest.json").read_text())
        self.assertEqual(manifest["schemaVersion"], 2)
        atlases = manifest["atlases"]
        textures = manifest["textures"]
        self.assertTrue(atlases)
        for res_path, size in atlases.items():
            physical = game / res_path.removeprefix("res://")
            self.assertTrue(physical.is_file(), f"Missing physical atlas: {res_path}")
            with Image.open(physical) as image:
                self.assertEqual([image.width, image.height], size)

        for entry in textures.values():
            atlas_w, atlas_h = atlases[entry["texture"]]
            x, y, w, h = entry["region"]
            ux, uy, uw, uh = entry["usedRect"]
            self.assertTrue(0 <= x and 0 <= y and w > 0 and h > 0)
            self.assertTrue(x + w <= atlas_w and y + h <= atlas_h)
            self.assertTrue(0 <= ux and 0 <= uy and 0 <= uw <= w and 0 <= uh <= h)

        missing_references = set()

        def collect(value, directory: Path, texture_base: str = "") -> None:
            if isinstance(value, dict):
                for key, child in value.items():
                    if key == "source":
                        continue
                    collect(child, directory, texture_base)
            elif isinstance(value, list):
                for child in value:
                    collect(child, directory, texture_base)
            elif isinstance(value, str) and value.endswith(".png"):
                if value.startswith("res://"):
                    logical = value
                    path = game / value[6:]
                elif texture_base:
                    logical = texture_base + value
                    path = game / logical[6:]
                else:
                    path = (directory / value).resolve()
                    logical = "res://" + path.relative_to(game.resolve()).as_posix()
                if not path.is_file() and logical not in textures:
                    missing_references.add(logical)

        for json_path in chapter.rglob("*.json"):
            if json_path.parent.name == "atlas":
                continue
            payload = json.loads(json_path.read_text())
            base = payload.get("textureBase", "") if isinstance(payload, dict) else ""
            collect(payload, json_path.parent, base)

        self.assertFalse(
            missing_references, f"Missing live textures: {sorted(missing_references)[:5]}"
        )


if __name__ == "__main__":
    unittest.main()
