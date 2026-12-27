"""Map publication preserves authored content and validates bindings before mutation."""

import copy
import json
import tempfile
import unittest
from pathlib import Path

from emblem_dev.content.configuration import (
    normalize_deployment,
    prepare_map,
    publish_chapter,
    publish_map,
)
from texture_fixture import png


class ChapterConfigurationTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.chapter = self.root / "game/content/chapter_1"
        self.write(self.chapter / "chapter.json", {"id": "chapter_1", "battles": {}})
        self.write(
            self.chapter / "generated/shared/provenance.json",
            {"outputs": [], "textureImportParameters": {}},
        )
        self.story = self.chapter / "authored/battles/m2.json"
        self.write(
            self.story,
            {
                "deploymentAdjustments": [{"sourceId": 5, "position": [1, 1]}],
                "deploymentRevealFactions": [2],
            },
        )
        self.source = self.root / "native"
        self.write(self.source / "map.json", {"width": 2, "height": 2})
        (self.source / "map.png").write_bytes(png(b"map"))
        self.write(self.source / "provenance.json", {"source": "native"})
        self.deployment = {
            "battleId": "m2",
            "width": 2,
            "height": 2,
            "units": [
                {
                    "kind": 1,
                    "sourceId": 5,
                    "classId": 0,
                    "faction": 2,
                    "flags": 1,
                    "position": [0, 0],
                }
            ],
        }
        self.presentation = {
            "stage": "stage_0",
            "scene": "scene_0",
            "recipes": {"source_5_job_0_faction_2": "source_5_job_0_faction_2"},
        }

    def write(self, path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(value))

    def snapshot(self):
        return {
            path.relative_to(self.chapter): path.read_bytes()
            for path in self.chapter.rglob("*")
            if path.is_file()
        }

    def test_map_keeps_unresolved_deployment_and_explicit_normalization(self):
        original_story = self.story.read_bytes()
        publish_map(self.chapter, self.source, self.deployment, self.presentation)
        target = self.chapter / "generated/battles/m2"
        records = json.loads((target / "deployments.json").read_text())
        self.assertEqual(records[0]["position"], [1, 1])
        self.assertEqual(records[0]["flags"], 0)
        self.assertNotIn("id", records[0])
        self.assertEqual(self.deployment["units"][0]["position"], [0, 0])
        self.assertEqual(self.story.read_bytes(), original_story)
        before = self.snapshot()
        publish_map(self.chapter, self.source, self.deployment, self.presentation)
        self.assertEqual(self.snapshot(), before)

    def test_invalid_map_or_conflicting_recipe_cannot_modify_chapter(self):
        publish_map(self.chapter, self.source, self.deployment, self.presentation)
        before = self.snapshot()
        conflict = copy.deepcopy(self.presentation)
        conflict["recipes"]["source_5_job_0_faction_2"] = "different"
        with self.assertRaisesRegex(ValueError, "Conflicting map profile"):
            publish_map(self.chapter, self.source, self.deployment, conflict)
        invalid = {**self.deployment, "width": 3}
        with self.assertRaisesRegex(ValueError, "dimensions disagree"):
            publish_map(self.chapter, self.source, invalid, self.presentation)
        self.assertEqual(self.snapshot(), before)

    def test_index_adjustment_preserves_sources_order_and_rejects_ambiguous_identities(self):
        raw = {
            **self.deployment,
            "units": [
                {"sourceId": 46, "classId": 8, "faction": 2, "position": [0, 0]},
                {"sourceId": 46, "classId": 24, "faction": 2, "level": 5, "position": [1, 1]},
            ],
        }
        untouched = copy.deepcopy(raw)
        self.write(self.story, {"deploymentAdjustments": [{"deploymentIndex": 1, "id": 70}]})
        normalized = normalize_deployment(self.chapter, raw)
        self.assertEqual(raw, untouched)
        self.assertEqual(normalized["units"], [raw["units"][0], {**raw["units"][1], "id": 70}])
        for change in (
            {"deploymentIndex": 2, "id": 70},
            {"deploymentIndex": True, "id": 70},
            {"sourceId": 46, "id": 70},
            {"deploymentIndex": 1, "id": 46},
            {"deploymentIndex": 1, "id": True},
            {"deploymentIndex": 1, "sourceId": 46, "id": 70},
            {"deploymentIndex": 1, "classId": 8},
        ):
            self.write(self.story, {"deploymentAdjustments": [change]})
            with self.assertRaises(ValueError):
                normalize_deployment(self.chapter, raw)

    def test_prepare_and_publish_chapter_protects_authored_files(self):
        import shutil

        import test_chapter_library as library_fixture

        fixture = library_fixture.ChapterLibraryTest()
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        native = fixture.native("source")
        self.write(native / "map.json", {"width": 2, "height": 2})
        (native / "map.png").write_bytes(png(b"map"))
        self.write(native / "provenance.json", {"source": "native"})
        self.write(
            fixture.chapter / "chapter.json",
            {
                "id": "chapter_1",
                "battles": {},
                "library": "res://content/chapter_1/generated/library/catalog.json",
            },
        )
        self.write(fixture.chapter / "authored/battles/m2.json", {"keep": True})
        before = {
            p.relative_to(fixture.chapter): p.read_bytes()
            for p in fixture.chapter.rglob("*")
            if p.is_file()
        }
        staged = self.root / "staging/game/content/chapter_1"
        shutil.copytree(fixture.chapter, staged)
        result = prepare_map(staged, native, self.deployment)
        self.assertEqual(result["map"]["battleId"], "m2")
        publication = publish_chapter(fixture.chapter, staged, before)
        self.assertGreater(publication["filesWritten"], 0)
        entry = json.loads((fixture.chapter / "chapter.json").read_text())
        self.assertEqual(
            entry["battles"]["m2"], "res://content/chapter_1/generated/battles/m2/battle.json"
        )

        # Attempting to alter authored files during publication must fail closed.
        before_second = {
            p.relative_to(fixture.chapter): p.read_bytes()
            for p in fixture.chapter.rglob("*")
            if p.is_file()
        }
        tampered = self.root / "tampered/game/content/chapter_1"
        shutil.copytree(fixture.chapter, tampered)
        self.write(tampered / "authored/battles/m2.json", {"keep": False})
        with self.assertRaisesRegex(ValueError, "authored"):
            publish_chapter(fixture.chapter, tampered, before_second)


if __name__ == "__main__":
    unittest.main()
