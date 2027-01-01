"""Native FreeJ2ME-Plus sampling, evidence preservation, and spawn/promotion verification.

Encapsulates subprocess execution of the pinned Java extractor and FreeJ2ME-Plus JAR,
TSV variant/identity encoding, and validation of sampled spawns, summons, and promotions.
"""

import filecmp
import hashlib
import json
import shutil
import subprocess
import tempfile
import traceback
from pathlib import Path

from emblem_dev.content.configuration import ENCOUNTER_BATTLES
from emblem_dev.paths import JAVA, ROOT

EMULATOR_SHA = "9c59b74ae8e4fad205e5ff186940c24c53480918a3b180bb551559db9be3e7ff"
JAVA_SOURCES = (
    "ImportChapter1.java",
    "Chapter1Rules.java",
    "Chapter1MapAssets.java",
    "Chapter1BattleAssets.java",
    "Chapter1BattleClips.java",
    "Chapter1Story.java",
    "Chapter1Interface.java",
    "Chapter1Summons.java",
    "Chapter1Promotions.java",
)


def run(*args: str | Path, cwd: Path) -> None:
    """Run a native Java/Javac command in the isolated sampling directory."""
    subprocess.run(list(map(str, args)), cwd=cwd, check=True)


def preserve_native_sample(source: Path, destination: Path) -> None:
    """Copy completed native evidence to a new directory and verify every file."""
    if destination.exists() or destination.is_symlink():
        raise FileExistsError(destination)
    source, destination = source.resolve(), destination.resolve()
    if destination.is_relative_to(source) or source.is_relative_to(destination):
        raise ValueError("Native evidence overlaps its source")
    entries = list(source.rglob("*"))
    if any(path.is_symlink() for path in entries):
        raise ValueError("Native evidence source contains a symbolic link")
    source_files = {path.relative_to(source) for path in entries if path.is_file()}
    required = {
        Path(name)
        for name in ("provenance.json", "units.json", "spawns.json", "battle/clips/manifest.json")
    }
    if not required.issubset(source_files):
        raise ValueError("Native evidence source is incomplete")
    shutil.copytree(source, destination)
    copied_files = {
        path.relative_to(destination) for path in destination.rglob("*") if path.is_file()
    }
    if source_files != copied_files or any(
        not filecmp.cmp(source / path, destination / path, shallow=False) for path in source_files
    ):
        raise ValueError(f"Native evidence did not match source: {destination}")


def enemy_weapon_choices(record: dict, profiles: dict) -> set[int]:
    """Collect legal enemy weapon IDs from a deployment record and shared chapter profiles."""
    choices = {0, *record.get("itemChoices", []), record.get("dropTemplateId", 0)}
    for profile in profiles.values():
        if all(
            profile["unit"][field] == record.get(field)
            for field in ("sourceId", "classId", "faction")
        ):
            choices.update(int(weapon) for weapon in profile["appearances"])
    return {item for item in choices if 0 <= item <= 52}


def adaptive_class(record: dict) -> int:
    """Return the controlled adaptive class ID for non-player stage-0 regular enemies."""
    current = record["classId"]
    if record.get("kind") == 1 and record["faction"] != 0 and current % 4 == 0:
        return current + 1
    return current


def variant_requests(
    records: list[dict], profiles: dict | None = None, *, adaptive: bool = False
) -> str:
    """Allied legal weapons and enemy equipment registered for the same native recipe."""
    # Native weapon 52 is not obtainable from the verified chapter shops/deployments.
    # Keep its template and any explicit enemy request, without synthesizing allied use.
    requests = ["allies\t" + ",".join(map(str, range(52)))]
    for record in records:
        if record["faction"] != 2:
            continue
        selected = {**record, "classId": adaptive_class(record)} if adaptive else record
        weapons = sorted(enemy_weapon_choices(selected, profiles or {}))
        requests.append(f"{record.get('id', record['sourceId'])}\t{','.join(map(str, weapons))}")
    return "\n".join(requests) + "\n"


def sample_spawns(
    records: list[dict],
    units: list[dict],
    *,
    adaptive: bool = False,
    deployment_indices: list[int] | None = None,
    allow_empty_slots: bool = False,
) -> list[dict]:
    """Bind native samples by identity/slot, independently of the retained party vector."""
    if len({unit["id"] for unit in units}) != len(units):
        raise ValueError("Native sample changed deployment count or identities")
    if not allow_empty_slots and len(records) != len(units):
        raise ValueError("Native sample changed deployment count or identities")
    if deployment_indices is not None and len(deployment_indices) != len(records):
        raise ValueError("Native sample deployment indices disagree with records")
    result, used = [], set()
    direct_allies = {
        row["sourceId"] for row in records if row["faction"] == 0 and "deploymentSlot" not in row
    }
    inherited_count = sum(
        unit["faction"] == 0 and unit["id"] not in direct_allies for unit in units
    )
    for offset, record in enumerate(records):
        index = deployment_indices[offset] if deployment_indices is not None else offset
        expected_class = adaptive_class(record) if adaptive else record["classId"]
        if "deploymentSlot" in record:
            candidates = [
                unit
                for unit in units
                if unit["faction"] == 0
                and unit["id"] not in direct_allies
                and unit["nativePolicy"] == record["deploymentSlot"]
            ]
        else:
            candidates = [
                unit
                for unit in units
                if unit["id"] == record.get("id", record["sourceId"])
                and unit["sourceId"] == record["sourceId"]
                and unit["faction"] == record["faction"]
                and unit["classId"] == expected_class
                and unit.get("deploymentIndex", index) == index
                and ("id" not in record or unit.get("deploymentIndex") == index)
            ]
        if (
            allow_empty_slots
            and "deploymentSlot" in record
            and record["deploymentSlot"] >= inherited_count
            and not candidates
        ):
            continue
        if len(candidates) != 1 or candidates[0]["id"] in used:
            raise ValueError("Native deployment identity/class/slot disagrees with source")
        unit = candidates[0]
        if adaptive and record.get("kind") == 1 and record["faction"] != 0:
            if unit.get("level") != 10:
                raise ValueError("Native adaptive level disagrees with controlled cache")
        used.add(unit["id"])
        spawn = {**record, "id": unit["id"], "sourceId": unit["sourceId"], "formal": unit["formal"]}
        if (
            "deploymentSlot" in record
            and not unit["formal"]
            and record["deploymentSlot"] != unit["sourceId"]
        ):
            raise ValueError("Native temporary source disagrees with deployment slot")
        result.append(spawn)
    if len(used) != len(units):
        raise ValueError("Native sample contains unmatched units")
    return result


def validate_adaptive_summons(
    native: Path, records: list[dict], summon_class: int, *, battle_id: str = ""
) -> list[dict]:
    """Validate original deployment before and after controlled summon preparation."""
    sources = json.loads((native / "adaptive_sources.json").read_text())
    units = json.loads((native / "units.json").read_text())
    declarations = json.loads((native / "summons.json").read_text())
    casters = json.loads((native / "summon_casters.json").read_text())
    summoned = {
        (faction, identity, summon_class)
        for faction, first in ((1, 20), (2, 70))
        for identity in range(first, first + 10)
    }
    if (
        len(declarations) != 20
        or {(row["faction"], row["sourceId"], row["classId"]) for row in declarations} != summoned
    ):
        raise ValueError("Native summon declarations disagree with controlled family")
    if len(casters) != 2 or {row["faction"] for row in casters} != {0, 2}:
        raise ValueError("Native summon casters disagree with controlled preparation")
    caster_by_id = {row["id"]: row for row in casters}
    if len(caster_by_id) != 2:
        raise ValueError("Native summon caster identities are not unique")
    expected_sources = [
        row for row in sources if not (20 <= row["id"] <= 29 or 70 <= row["id"] <= 79)
    ]
    if not set(caster_by_id).issubset({row["id"] for row in expected_sources}):
        raise ValueError("Native summon caster is not an original deployment")
    original_spawns = sample_spawns(records, sources, adaptive=True)
    spawns = [
        row for row in original_spawns if not (20 <= row["id"] <= 29 or 70 <= row["id"] <= 79)
    ]
    by_id = {unit["id"]: unit for unit in units}
    if len(by_id) != len(units):
        raise ValueError("Native summon units have duplicate identities")
    born = {
        (unit["faction"], unit["sourceId"], unit["classId"])
        for unit in units
        if (unit["faction"], unit["sourceId"], unit["classId"]) in summoned
    }
    if born != summoned or len(units) != len(expected_sources) + 20:
        raise ValueError("Native summon units disagree with controlled family")
    for before in expected_sources:
        after = by_id.get(before["id"], {})
        caster = caster_by_id.get(before["id"])
        if caster and (
            caster["faction"] != before["faction"]
            or caster["beforeLevel"] != before["level"]
            or caster["afterLevel"] != 1
        ):
            raise ValueError("Native summon caster state disagrees with preparation")
        expected = dict(before)
        if caster:
            expected["level"] = 1
        if battle_id == "m0":
            visible = before["id"] not in (13, 14, 15)
            expected["visible"] = visible
            expected["flags"] = (before["flags"] & ~1) if visible else (before["flags"] | 1)
        for key in expected:
            if key not in ("x", "y") and expected[key] != after.get(key):
                raise ValueError("Native summon preparation changed deployment unexpectedly")
    return spawns


def validate_promotions(
    native: Path, records: list[dict], *, adaptive: bool = False, allow_empty_slots: bool = False
) -> list[dict]:
    """Prepared profiles retain the original deployment and exact original transition."""
    sources = json.loads((native / "promotion_sources.json").read_text())
    spawns = sample_spawns(records, sources, adaptive=adaptive, allow_empty_slots=allow_empty_slots)
    units = json.loads((native / "units.json").read_text())
    changes = json.loads((native / "promotion_units.json").read_text())
    rules = json.loads((native / "promotions.json").read_text())
    pairs = {row["fromClassId"]: row["toClassId"] for row in rules}
    expected = [
        {"id": u["id"], "fromClassId": u["classId"], "toClassId": pairs[u["classId"]]}
        for u in sources
        if u["faction"] == 0 and u["classId"] in pairs
    ]
    if changes != expected or len(units) != len(sources):
        raise ValueError("Prepared promotion declarations disagree with original units")
    by_id = {u["id"]: u for u in units}
    for before in sources:
        after = by_id.get(before["id"], {})
        target = (
            pairs.get(before["classId"], before["classId"])
            if before["faction"] == 0
            else before["classId"]
        )
        if after.get("classId") != target or any(
            after.get(key) != before.get(key)
            for key in ("id", "sourceId", "formal", "faction", "nativePolicy", "deploymentIndex")
        ):
            raise ValueError("Prepared promotion changed source identity or class unexpectedly")
    return spawns


def export_native(
    source: Path,
    output: Path,
    emulator: Path,
    deployment: dict,
    route: int,
    jdk: Path | None = None,
    reuse_chapter: Path | None = None,
    summon_class: int | None = None,
    promotion: bool = False,
    adaptive: bool = False,
    encounter_step: int | None = None,
) -> None:
    """Keep native threads, RNG and RMS in an isolated temporary working directory."""
    if output.exists():
        raise ValueError(f"Native output must be a new directory: {output}")
    if promotion and summon_class is not None:
        raise ValueError("Promotion and summon sampling cannot be combined")
    if hashlib.sha256(emulator.read_bytes()).hexdigest() != EMULATOR_SHA:
        raise ValueError("FreeJ2ME-Plus SHA-256 mismatch; use the documented pinned artifact")
    java = jdk / "java" if jdk else "java"
    javac = jdk / "javac" if jdk else "javac"
    with tempfile.TemporaryDirectory(prefix="emblem-native-") as temporary:
        work = Path(temporary)
        native = work / "generated"
        variants = work / "battle_variants.tsv"
        profiles = {}
        if reuse_chapter:
            profiles = json.loads((reuse_chapter / "generated/library/catalog.json").read_text())[
                "profiles"
            ]
        variants.write_text(variant_requests(deployment["units"], profiles, adaptive=adaptive))
        aliases = work / "sampling-identities.tsv"
        aliases.write_text(
            "".join(
                f"{index}\t{row['sourceId']}\t{row.get('id', row['sourceId'])}"
                f"\t{row['classId']}\t{row['faction']}"
                + (f"\t{adaptive_class(row)}" if adaptive else "")
                + "\n"
                for index, row in enumerate(deployment["units"])
                if "deploymentSlot" not in row
            )
        )
        try:
            run(
                javac,
                "-cp",
                emulator,
                "-d",
                work,
                *(JAVA / name for name in JAVA_SOURCES),
                cwd=work,
            )
            run(
                java,
                "-Djava.awt.headless=true",
                "-Dfile.encoding=ISO_8859_1",
                "-cp",
                f"{work}:{emulator}",
                "ImportChapter1",
                source,
                native,
                variants,
                deployment["battleId"][1:],
                str(route),
                "-",
                aliases,
                str(summon_class if summon_class is not None else -1),
                str(promotion).lower(),
                str(adaptive).lower(),
                str(encounter_step if encounter_step is not None else -1),
                cwd=work,
            )
            units = json.loads((native / "units.json").read_text())
            summon_file = native / "summons.json"
            summons = json.loads(summon_file.read_text()) if summon_file.exists() else []
            summoned_ids = {row["sourceId"] for row in summons}
            retained = [
                (index, row)
                for index, row in enumerate(deployment["units"])
                if "deploymentSlot" in row or row.get("id", row["sourceId"]) not in summoned_ids
            ]
            records = [row for _, row in retained]
            binding_units = (
                json.loads((native / "promotion_sources.json").read_text()) if promotion else units
            )
            if adaptive and summon_class is not None:
                spawns = validate_adaptive_summons(
                    native, deployment["units"], summon_class, battle_id=deployment["battleId"]
                )
            else:
                spawns = sample_spawns(
                    records,
                    [u for u in binding_units if u["id"] not in summoned_ids],
                    adaptive=adaptive,
                    deployment_indices=[index for index, _ in retained],
                    allow_empty_slots=deployment["battleId"] in ENCOUNTER_BATTLES,
                )
            if promotion:
                validate_promotions(
                    native,
                    records,
                    adaptive=adaptive,
                    allow_empty_slots=deployment["battleId"] in ENCOUNTER_BATTLES,
                )
            spawns.extend(
                {**row, "id": row["sourceId"], "formal": False, "policy": 0, "summoned": True}
                for row in summons
            )
            (native / "spawns.json").write_text(
                json.dumps(spawns, ensure_ascii=False, indent=2) + "\n"
            )
            provenance = json.loads((native / "provenance.json").read_text())
            provenance["emulatorSha256"] = EMULATOR_SHA
            if promotion:
                provenance["promotionPreparation"] = (
                    "original 76 action on current blue stage0 units, "
                    "fixed minimum level; not natural play"
                )
            if adaptive:
                provenance["adaptivePreparation"] = {
                    "maxInternalLevel": 9,
                    "averageInternalLevel": 9,
                    "description": "original loader with controlled cache; not natural play",
                }
            if summon_class is not None:
                provenance["summonClassId"] = summon_class
                provenance["summonPreparation"] = (
                    "controlled original b.b(caster,true), selected family; "
                    "both complete native identity pools, not natural play"
                )
            (native / "provenance.json").write_text(
                json.dumps(provenance, ensure_ascii=False, indent=2) + "\n"
            )
            shutil.copytree(native, output)
        except Exception as error:
            failures = ROOT / "temp/import-failures"
            failures.mkdir(parents=True, exist_ok=True)
            retained = Path(
                tempfile.mkdtemp(prefix=f"{deployment['battleId']}-route-{route}-", dir=failures)
            )
            if native.exists():
                shutil.copytree(native, retained / "native")
            shutil.copyfile(variants, retained / variants.name)
            shutil.copyfile(aliases, retained / aliases.name)
            (retained / "failure.txt").write_text(traceback.format_exc())
            raise RuntimeError(f"Native export failed; retained diagnostics: {retained}") from error
