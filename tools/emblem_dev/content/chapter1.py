"""Update configured chapter-1 maps and the shared presentation bank offline.

Normal Godot runs use the committed chapter snapshot. The pinned original JAR and
FreeJ2ME are only needed here; authored narrative is never generated or replaced.
"""

import json
import shutil
import tempfile
import time
import traceback
from itertools import combinations
from pathlib import Path

from emblem_dev.content.configuration import (
    ENCOUNTER_BATTLES,
    apply_recruit_bindings,
    format_changed_json,
    import_promotion_rules,
    normalize_deployment,
    prepare_map,
    publish_chapter,
    recruit_binding_plan,
    recruit_contexts,
)
from emblem_dev.content.definitions import SOURCE_SHA, read_deployment
from emblem_dev.content.library import import_presentation
from emblem_dev.content.native_sampler import (
    EMULATOR_SHA,
    JAVA_SOURCES,
    export_native,
    preserve_native_sample,
    run,
    sample_spawns,
    validate_adaptive_summons,
    validate_promotions,
    variant_requests,
)
from emblem_dev.content.native_sampler import (
    adaptive_class as _adaptive_class,
)
from emblem_dev.content.native_sampler import (
    enemy_weapon_choices as _enemy_weapon_choices,
)
from emblem_dev.paths import ROOT

SUMMON_CLASSES = (28, 29, 32, 33, 36, 37)

__all__ = [
    "EMULATOR_SHA",
    "JAVA_SOURCES",
    "SUMMON_CLASSES",
    "bind_adaptive_profiles",
    "candidate_key",
    "canonicalize_prepared_contexts",
    "export_deployment",
    "export_native",
    "preserve_native_sample",
    "run",
    "run_import_workflow",
    "sample_spawns",
    "summon_requests",
    "update_chapter",
    "validate_adaptive_summons",
    "validate_promotions",
    "variant_requests",
]


def summon_requests(class_id: int) -> set[str]:
    """Native families after all ten identities pass full presentation comparison."""
    return {f"summon_job_{class_id}_faction_{faction}" for faction in (1, 2)}


def candidate_key(candidate: dict) -> tuple:
    return (
        candidate["battle"],
        candidate["context"]["route"],
        candidate.get("summonClass"),
        candidate.get("promotion", False),
        candidate.get("adaptive", False),
        candidate["context"].get("worldStep") if candidate["battle"] in ENCOUNTER_BATTLES else None,
    )


def canonicalize_prepared_contexts(provided: dict, candidates: list[dict]) -> dict:
    """Match encounter samples to the planned representative of the same roster."""
    aliases = {}
    for candidate in candidates:
        if candidate["battle"] not in ENCOUNTER_BATTLES:
            continue
        canonical = candidate_key(candidate)
        for context in candidate["context"]["equivalentContexts"]:
            alias = candidate_key({**candidate, "context": context})
            if alias in aliases and aliases[alias] != canonical:
                raise ValueError(f"Ambiguous encounter context: {alias}")
            aliases[alias] = canonical
    result = {}
    for key, path in provided.items():
        if key[0] in ENCOUNTER_BATTLES:
            if key not in aliases:
                raise ValueError(f"Unsupported prepared encounter context: {key}")
            key = aliases[key]
        if key in result:
            raise ValueError(f"Duplicate equivalent prepared native context: {key}")
        result[key] = path
    return result


def _same_json_value(left, right) -> bool:
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        return left.keys() == right.keys() and all(
            _same_json_value(left[k], right[k]) for k in left
        )
    if isinstance(left, list):
        return len(left) == len(right) and all(
            _same_json_value(a, b) for a, b in zip(left, right, strict=True)
        )
    return left == right


def bind_adaptive_profiles(
    records: list[dict], bindings: dict, recipes: dict, profiles: dict
) -> dict:
    """Bind only automatically selected native classes to their verified profiles."""
    result = dict(bindings)
    for row in records:
        target = _adaptive_class(row)
        if target == row["classId"]:
            continue
        recipe = f"source_{row['sourceId']}_job_{target}_faction_{row['faction']}"
        identity = recipes.get(recipe)
        profile = profiles.get(identity, {})
        unit = profile.get("unit", {})
        if any(
            type(unit.get(key)) is not int or unit[key] != value
            for key, value in (
                ("sourceId", row["sourceId"]),
                ("classId", target),
                ("faction", row["faction"]),
            )
        ):
            raise ValueError(f"Missing or invalid adaptive profile: {recipe}")
        if recipe in result and result[recipe] != identity:
            raise ValueError(f"Conflicting adaptive profile binding: {recipe}")
        result[recipe] = identity
    return result


def _adaptive_bindings_ready(chapter: Path, battle: str) -> bool:
    entry_path = chapter / "chapter.json"
    if not entry_path.is_file():
        return False
    entry = json.loads(entry_path.read_text())
    if not isinstance(entry, dict) or not isinstance(entry.get("battles"), dict):
        return False
    definition_ref = entry["battles"].get(battle)
    library_ref = entry.get("library")
    if not all(
        isinstance(ref, str) and ref.startswith("res://") for ref in (definition_ref, library_ref)
    ):
        return False
    game = chapter.parents[1]
    definition_path, library_path = (
        (game / ref[6:]).resolve() for ref in (definition_ref, library_ref)
    )
    if not all(
        path.is_relative_to(chapter) and path.is_file() for path in (definition_path, library_path)
    ):
        return False
    definition = json.loads(definition_path.read_text())
    catalog = json.loads(library_path.read_text())
    if not isinstance(definition, dict) or not isinstance(catalog, dict):
        return False
    records_ref = definition.get("deployments")
    if not isinstance(records_ref, str) or not records_ref.startswith("res://"):
        return False
    records_path = (game / records_ref[6:]).resolve()
    if not records_path.is_relative_to(chapter) or not records_path.is_file():
        return False
    records = json.loads(records_path.read_text())
    bindings, profiles = definition.get("profiles"), catalog.get("profiles")
    if (
        not isinstance(records, list)
        or not isinstance(bindings, dict)
        or not isinstance(profiles, dict)
    ):
        return False
    if not battle.startswith("m") or not battle[1:].isdigit() or int(battle[1:]) > 16:
        return False
    authoritative = normalize_deployment(
        chapter, read_deployment(ROOT / "reference/original-jars/chapter-1.jar", int(battle[1:]))
    )["units"]
    if not _same_json_value(records, authoritative):
        return False
    for row in records:
        if not isinstance(row, dict) or any(
            key not in row for key in ("kind", "classId", "faction", "sourceId")
        ):
            return False
        target = _adaptive_class(row)
        if target == row["classId"]:
            continue
        recipe = f"source_{row['sourceId']}_job_{target}_faction_{row['faction']}"
        profile = profiles.get(bindings.get(recipe), {})
        unit = profile.get("unit", {}) if isinstance(profile, dict) else {}
        if any(
            type(unit.get(key)) is not int or unit[key] != value
            for key, value in (
                ("sourceId", row["sourceId"]),
                ("classId", target),
                ("faction", row["faction"]),
            )
        ):
            return False
    return True


def _context_requests(
    records: list[dict],
    context: dict,
    members: set[int],
    classes: dict[int, int],
    promotion: bool = False,
    adaptive: bool = False,
    allow_empty_slots: bool = False,
) -> set[str]:
    requests = set()
    party = context["party"]
    for row in records:
        if "deploymentSlot" in row:
            slot = row["deploymentSlot"]
            formal = slot < len(party)
            if not formal and allow_empty_slots:
                continue
            source_id = party[slot] if formal else slot
            class_id = classes[source_id] if formal else row["classId"]
            if promotion and class_id in range(0, 21, 4):
                class_id += 1
            requests.add(f"{'source' if formal else 'slot'}_{source_id}_job_{class_id}_faction_0")
        elif row["faction"] == 0 and row["sourceId"] in members:
            class_id = classes[row["sourceId"]]
            if promotion and class_id in range(0, 21, 4):
                class_id += 1
            requests.add(f"source_{row['sourceId']}_job_{class_id}_faction_0")
        else:
            target = _adaptive_class(row) if adaptive else row["classId"]
            requests.add(f"source_{row['sourceId']}_job_{target}_faction_{row['faction']}")
    return requests


def _profile_request(identity: str, profile: dict) -> str:
    unit = profile["unit"]
    if unit["formal"]:
        return f"source_{unit['sourceId']}_job_{unit['classId']}_faction_{unit['faction']}"
    if identity.startswith("summon_job_"):
        return f"summon_job_{unit['classId']}_faction_{unit['faction']}"
    origin = "slot" if identity.startswith("slot_") else "source"
    return f"{origin}_{unit['sourceId']}_job_{unit['classId']}_faction_{unit['faction']}"


def _available_groups(
    bank: dict, stage: str, records: list[dict], requests: set[str]
) -> tuple[set, set]:
    attacks, defenses = set(), set()
    for identity, profile in bank["profiles"].items():
        if _profile_request(identity, profile) not in requests:
            continue
        unit = profile["unit"]
        allowed = set(range(52))
        if unit["faction"] == 2:
            # Shared recipes may acquire a declared weapon on another map. Native
            # resampling requests that same registered union when closing old stages.
            allowed = _enemy_weapon_choices(unit, {identity: profile})
            if unit.get("baseTemplateId") == 10 + unit["classId"]:
                allowed.update(
                    [29]
                    if unit["classGroup"] == 7
                    else [30]
                    if unit["classGroup"] == 8
                    else range(40, 46)
                )
            for row in records:
                if all(row[field] == unit[field] for field in ("sourceId", "classId", "faction")):
                    allowed.update(_enemy_weapon_choices(row, {identity: profile}))
        for weapon, motion in profile["motion"].get(stage, {}).items():
            if int(weapon) not in allowed:
                continue
            defenses.add(motion["defenseGroup"])
            if motion["canAttack"]:
                attacks.add(motion["actionGroup"])
    return attacks, defenses


def update_chapter(
    chapter: Path,
    battle_id: str,
    emulator: Path,
    route: int | None,
    jdk: Path | None,
    native_inputs: list[Path],
    *,
    refresh_motion: bool = False,
    evidence_output: Path | None = None,
) -> dict:
    """Prepare the smallest useful native context cover, then publish one closed chapter."""
    chapter = chapter.resolve()
    if evidence_output is not None:
        if evidence_output.exists() or evidence_output.is_symlink():
            raise FileExistsError(evidence_output)
        evidence_output = evidence_output.resolve()
        if evidence_output.is_relative_to(chapter) or chapter.is_relative_to(evidence_output):
            raise ValueError("Native evidence directory overlaps the chapter")
        evidence_output.mkdir(parents=True)
    source = ROOT / "reference/original-jars/chapter-1.jar"
    before = {
        path.relative_to(chapter): path.read_bytes()
        for path in chapter.rglob("*")
        if path.is_file()
    }
    provided = {}
    for path in native_inputs:
        path = path.resolve()
        provenance = json.loads((path / "provenance.json").read_text())
        if (
            provenance["sourceSha256"] != SOURCE_SHA
            or provenance["emulatorSha256"] != EMULATOR_SHA
            or provenance["preparationSeed"] != 0
        ):
            raise ValueError(f"Prepared native input has an unexpected source contract: {path}")
        adaptive_preparation = provenance.get("adaptivePreparation")
        if adaptive_preparation is not None and (
            not isinstance(adaptive_preparation, dict)
            or adaptive_preparation.get("maxInternalLevel") != 9
            or adaptive_preparation.get("averageInternalLevel") != 9
        ):
            raise ValueError(f"Prepared native input has an invalid adaptive context: {path}")
        battle = provenance["map"].rsplit(":", 1)[-1]
        step = provenance.get("worldStep")
        if battle in ENCOUNTER_BATTLES and (type(step) is not int or step < 6):
            raise ValueError(f"Prepared encounter input lacks a valid world step: {path}")
        key = candidate_key(
            {
                "battle": battle,
                "context": {"route": provenance["route"], "worldStep": step},
                "summonClass": provenance.get("summonClassId"),
                "promotion": bool(provenance.get("promotionPreparation")),
                "adaptive": bool(provenance.get("adaptivePreparation")),
            }
        )
        if key in provided:
            raise ValueError(f"Duplicate prepared native context: {key}")
        provided[key] = path
    combined_battles = {key[0] for key in provided if key[4] and (key[2] is not None or key[3])}
    base_battles = {key[0] for key in provided if key[4] and key[2] is None and not key[3]}
    for battle in combined_battles - base_battles:
        if not _adaptive_bindings_ready(chapter, battle):
            raise ValueError(f"Prepared combined sample requires an adaptive base: {battle}")
    reports, sampled, raw = [], set(), {}
    with tempfile.TemporaryDirectory(prefix="emblem-update-") as temporary:
        work = Path(temporary)
        staged = work / "game/content" / chapter.name
        shutil.copytree(chapter, staged)
        try:
            entry = json.loads((staged / "chapter.json").read_text())
            members = set(entry["initialParty"]) | set(entry["recruitByNode"].values())
            bank = json.loads((staged / "generated/library/catalog.json").read_text())
            classes = {}
            for profile in bank["profiles"].values():
                unit = profile["unit"]
                if unit["formal"] and unit["faction"] == 0 and unit["classId"] in range(0, 21, 4):
                    source_id = unit["sourceId"]
                    if source_id in classes and classes[source_id] != unit["classId"]:
                        raise ValueError("Conflicting original formal class")
                    classes[source_id] = unit["classId"]
            candidates = []
            for battle in dict.fromkeys([battle_id, *entry["battles"]]):
                raw[battle] = normalize_deployment(staged, read_deployment(source, int(battle[1:])))
                for context in recruit_contexts(staged, battle):
                    candidates.append(
                        {
                            "battle": battle,
                            "context": context,
                            "requests": _context_requests(
                                raw[battle]["units"],
                                context,
                                members,
                                classes,
                                allow_empty_slots=battle in ENCOUNTER_BATTLES,
                            ),
                        }
                    )
                    if battle != "m0":
                        candidates.append(
                            {
                                "battle": battle,
                                "context": context,
                                "promotion": True,
                                "requests": _context_requests(
                                    raw[battle]["units"],
                                    context,
                                    members,
                                    classes,
                                    True,
                                    allow_empty_slots=battle in ENCOUNTER_BATTLES,
                                ),
                            }
                        )
                    for promoted in [False, True] if battle != "m0" else [False]:
                        candidates.append(
                            {
                                "battle": battle,
                                "context": context,
                                "adaptive": True,
                                "promotion": promoted,
                                "requests": _context_requests(
                                    raw[battle]["units"],
                                    context,
                                    members,
                                    classes,
                                    promotion=promoted,
                                    adaptive=True,
                                    allow_empty_slots=battle in ENCOUNTER_BATTLES,
                                ),
                            }
                        )
                first_context = recruit_contexts(staged, battle)[0]
                for class_id in SUMMON_CLASSES:
                    candidates.append(
                        {
                            "battle": battle,
                            "context": first_context,
                            "summonClass": class_id,
                            "requests": _context_requests(
                                raw[battle]["units"],
                                first_context,
                                members,
                                classes,
                                allow_empty_slots=battle in ENCOUNTER_BATTLES,
                            )
                            | summon_requests(class_id),
                        }
                    )
                    for context in recruit_contexts(staged, battle):
                        candidates.append(
                            {
                                "battle": battle,
                                "context": context,
                                "summonClass": class_id,
                                "adaptive": True,
                                "requests": _context_requests(
                                    raw[battle]["units"],
                                    context,
                                    members,
                                    classes,
                                    adaptive=True,
                                    allow_empty_slots=battle in ENCOUNTER_BATTLES,
                                )
                                | summon_requests(class_id),
                            }
                        )

            provided = canonicalize_prepared_contexts(provided, candidates)
            candidate_keys = {candidate_key(candidate) for candidate in candidates}
            unsupported = [key for key in provided if key[4] and key not in candidate_keys]
            if unsupported:
                raise ValueError(f"Unsupported prepared adaptive contexts: {unsupported}")

            def sample(candidate):
                started = time.monotonic()
                battle, context = candidate["battle"], candidate["context"]
                key = candidate_key(candidate)
                summon_class = candidate.get("summonClass")
                promotion = candidate.get("promotion", False)
                adaptive = candidate.get("adaptive", False)
                native = provided.get(key)
                prepared = native is not None
                if native is None:
                    suffix = (
                        f"-summon-{summon_class}"
                        if summon_class is not None
                        else "-promotion"
                        if promotion
                        else ""
                    )
                    if adaptive:
                        suffix += "-adaptive"
                    if battle in ENCOUNTER_BATTLES:
                        suffix += f"-step-{context['worldStep']}"
                    native = work / "native" / f"{battle}-route-{context['route']}{suffix}"
                    export_native(
                        source,
                        native,
                        emulator,
                        raw[battle],
                        context["route"],
                        jdk,
                        None if refresh_motion else staged,
                        summon_class,
                        promotion,
                        adaptive,
                        context["worldStep"] if battle in ENCOUNTER_BATTLES else None,
                    )
                evidence_path = None
                if evidence_output is not None and not prepared:
                    evidence_path = evidence_output / native.name
                    preserve_native_sample(native, evidence_path)
                units = json.loads((native / "units.json").read_text())
                expected_formal = set(context["party"]) | {
                    row["sourceId"]
                    for row in raw[battle]["units"]
                    if row["faction"] == 0
                    and "deploymentSlot" not in row
                    and row["sourceId"] in members
                }
                if {unit["id"] for unit in units if unit["formal"]} != expected_formal:
                    raise ValueError(
                        f"Prepared native roster disagrees with route prefix: "
                        f"{battle} route {context['route']}"
                    )
                import_promotion_rules(staged, native)
                if promotion:
                    if json.loads((native / "spawns.json").read_text()) != validate_promotions(
                        native,
                        raw[battle]["units"],
                        adaptive=adaptive,
                        allow_empty_slots=battle in ENCOUNTER_BATTLES,
                    ):
                        raise ValueError(
                            f"Prepared promotion deployment binding is stale: {native}"
                        )
                    result = {"presentation": import_presentation(staged, native)}
                elif summon_class is None:
                    if json.loads((native / "spawns.json").read_text()) != sample_spawns(
                        raw[battle]["units"],
                        units,
                        adaptive=adaptive,
                        allow_empty_slots=battle in ENCOUNTER_BATTLES,
                    ):
                        raise ValueError(f"Prepared native deployment binding is stale: {native}")
                    if adaptive:
                        result = {"presentation": import_presentation(staged, native)}
                        definition_path = staged / "generated/battles" / battle / "battle.json"
                        definition = json.loads(definition_path.read_text())
                        if (
                            definition["stage"] != result["presentation"]["stage"]
                            or definition["scene"] != result["presentation"]["scene"]
                        ):
                            raise ValueError("Adaptive sample stage or scene disagrees with map")
                        profiles = json.loads(
                            (staged / "generated/library/catalog.json").read_text()
                        )["profiles"]
                        definition["profiles"] = bind_adaptive_profiles(
                            raw[battle]["units"],
                            definition["profiles"],
                            result["presentation"]["recipes"],
                            profiles,
                        )
                        definition_path.write_text(
                            json.dumps(definition, ensure_ascii=False, indent=2) + "\n"
                        )
                    else:
                        result = prepare_map(staged, native, raw[battle])
                else:
                    expected = {
                        (faction, identity, summon_class)
                        for faction, first in ((1, 20), (2, 70))
                        for identity in range(first, first + 10)
                    }
                    declared = json.loads((native / "summons.json").read_text())
                    actual = {(row["faction"], row["sourceId"], row["classId"]) for row in declared}
                    summoned_ids = {row["sourceId"] for row in declared}
                    sampled_actors = {
                        (unit["faction"], unit["sourceId"], unit["classId"])
                        for unit in units
                        if unit["id"] in summoned_ids and unit["id"] == unit["sourceId"]
                    }
                    if actual != expected or len(declared) != 20 or sampled_actors != expected:
                        raise ValueError(f"Prepared summon declaration is stale: {native}")
                    if adaptive:
                        originals = validate_adaptive_summons(
                            native, raw[battle]["units"], summon_class, battle_id=battle
                        )
                        expected_spawns = originals + [
                            {
                                **row,
                                "id": row["sourceId"],
                                "formal": False,
                                "policy": 0,
                                "summoned": True,
                            }
                            for row in declared
                        ]
                        if json.loads((native / "spawns.json").read_text()) != expected_spawns:
                            raise ValueError(
                                f"Prepared adaptive summon bindings are stale: {native}"
                            )
                    result = {"presentation": import_presentation(staged, native)}
                reports.append(
                    {
                        "battleId": battle,
                        **context,
                        "preparedInput": prepared,
                        "summonClassId": summon_class,
                        "promotionPreparation": promotion,
                        "adaptivePreparation": adaptive,
                        **({"nativeEvidence": str(evidence_path)} if evidence_path else {}),
                        "preparationSeconds": round(time.monotonic() - started, 3),
                        **result,
                    }
                )
                sampled.add(key)

            first = next(
                (
                    candidate
                    for candidate in candidates
                    if candidate["battle"] == battle_id
                    and "summonClass" not in candidate
                    and not candidate.get("promotion")
                    and not candidate.get("adaptive")
                    and (route is None or route in candidate["context"]["equivalentRoutes"])
                ),
                None,
            )
            if first is None:
                raise ValueError(
                    f"Route does not reach configured battle: {battle_id} route {route}"
                )
            selected_cover = [first]
            if route is None:
                catalog = json.loads((staged / "generated/library/catalog.json").read_text())
                known = {
                    _profile_request(identity, profile)
                    for identity, profile in catalog["profiles"].items()
                }
                targets = [
                    candidate
                    for candidate in candidates
                    if candidate["battle"] == battle_id
                    and "summonClass" not in candidate
                    and not candidate.get("promotion")
                    and not candidate.get("adaptive")
                ]
                required = set().union(*(candidate["requests"] for candidate in targets)) - known
                for count in range(1, len(targets) + 1):
                    cover = next(
                        (
                            subset
                            for subset in combinations(targets, count)
                            if required
                            <= set().union(*(candidate["requests"] for candidate in subset))
                        ),
                        None,
                    )
                    if cover is not None:
                        selected_cover = list(cover)
                        break
            for candidate in selected_cover:
                sample(candidate)
            for candidate in candidates:
                if candidate.get("adaptive") and candidate_key(candidate) in provided:
                    sample(candidate)
            adaptive_battles = {key[0] for key in provided if key[4]}
            # Explicit promotion samples must still prove equivalence when a
            # target recipe already exists from an initially advanced blue slot.
            for candidate in candidates:
                if (
                    candidate.get("promotion")
                    and not candidate.get("adaptive")
                    and candidate_key(candidate) in provided
                ):
                    sample(candidate)
            catalog = json.loads((staged / "generated/library/catalog.json").read_text())
            for class_id in SUMMON_CLASSES:
                complete = True
                for faction, first_identity in ((1, 20), (2, 70)):
                    family = catalog.get("summons", {}).get(str(faction), {}).get(str(class_id), {})
                    complete = (
                        complete
                        and set(family)
                        == {
                            str(identity) for identity in range(first_identity, first_identity + 10)
                        }
                        and all(profile in catalog["profiles"] for profile in family.values())
                    )
                if not complete:
                    sample(
                        next(
                            candidate
                            for candidate in candidates
                            if candidate["battle"] == battle_id
                            and candidate.get("summonClass") == class_id
                        )
                    )
            while True:
                catalog = json.loads((staged / "generated/library/catalog.json").read_text())
                known = {
                    _profile_request(identity, profile)
                    for identity, profile in catalog["profiles"].items()
                }
                promoted = [
                    candidate
                    for candidate in candidates
                    if candidate.get("promotion") and not candidate.get("adaptive")
                ]
                needed_promotions = (
                    set().union(*(candidate["requests"] for candidate in promoted)) - known
                )
                if needed_promotions:
                    scored_promotions = [
                        (len(candidate["requests"] & needed_promotions), candidate)
                        for candidate in promoted
                        if candidate_key(candidate) not in sampled
                    ]
                    if not scored_promotions or max(score for score, _ in scored_promotions) == 0:
                        raise ValueError("No native context can provide finite promotion profiles")
                    sample(max(scored_promotions, key=lambda item: item[0])[1])
                    continue
                bindings = recruit_binding_plan(staged)
                pending = [
                    candidate
                    for candidate in candidates
                    if candidate_key(candidate) not in sampled
                    and (not candidate.get("adaptive") or candidate["battle"] in adaptive_battles)
                ]
                if bindings["missingProfiles"]:
                    needed = {
                        f"source_{row['member']}_job_{classes[row['member']]}_faction_0"
                        if "member" in row
                        else row["recipe"]
                        for row in bindings["missingProfiles"]
                    }
                    scored = [
                        (len(candidate["requests"] & needed), candidate) for candidate in pending
                    ]
                else:
                    apply_recruit_bindings(staged)
                    break
                if not scored or max(score for score, _ in scored) == 0:
                    raise ValueError(
                        "No native context can complete the declared chapter; "
                        "inspect missing profiles: "
                        + json.dumps(
                            {"bindings": bindings},
                            ensure_ascii=False,
                        )
                    )
                sample(max(scored, key=lambda item: item[0])[1])
            formatted = format_changed_json(staged, before)
            publication = publish_chapter(chapter, staged, before)
            publication["formattedFiles"] = formatted
        except Exception as error:
            failures = ROOT / "temp/import-failures"
            failures.mkdir(parents=True, exist_ok=True)
            retained = Path(tempfile.mkdtemp(prefix=f"chapter-{battle_id}-", dir=failures))
            shutil.copytree(staged, retained / "game/content" / chapter.name)
            (retained / "failure.txt").write_text(traceback.format_exc())
            (retained / "contexts.json").write_text(
                json.dumps(reports, ensure_ascii=False, indent=2) + "\n"
            )
            raise RuntimeError(f"Chapter import failed; retained staging: {retained}") from error
    return {
        "chapter": str(chapter),
        "contexts": reports,
        "requestedContextCover": [candidate["context"]["route"] for candidate in selected_cover],
        **publication,
    }


def run_import_workflow(
    *,
    emulator: Path | None = None,
    battle: str | None = None,
    route: int | None = None,
    chapter: Path = ROOT / "game/content/chapter_1",
    native_input: list[Path] | tuple[Path, ...] | None = None,
    report: Path | None = None,
    jdk: Path | None = None,
    native_output: Path | None = None,
    plan: bool = False,
    refresh_motion: bool = False,
    adaptive: bool = False,
    evidence_output: Path | None = None,
    encounter_step: int | None = None,
) -> dict:
    """Validate chapter-1 import options and run plan, native sampling, or chapter publish."""
    native_input = native_input or ()
    chapter = chapter.resolve()
    if plan:
        requirements: dict = {
            "missingProfiles": recruit_binding_plan(chapter)["missingProfiles"],
        }
        if battle in ENCOUNTER_BATTLES:
            requirements["encounterContexts"] = recruit_contexts(chapter, battle)
        return requirements
    if not battle or not emulator:
        raise ValueError("--battle and --emulator are required when not using --plan")
    extra_sampling = battle in ENCOUNTER_BATTLES and native_output is not None
    if battle not in tuple(f"m{index}" for index in range(20)):
        raise ValueError(f"Unverified chapter-1 battle: {battle}")
    if extra_sampling and route is None:
        raise ValueError("Encounter sampling requires an explicit route")
    if encounter_step is not None and not extra_sampling:
        raise ValueError("--encounter-step requires isolated encounter sampling")
    if extra_sampling and adaptive and battle != "m19":
        raise ValueError("Encounter adaptive sampling is not verified")
    if route is not None and route not in range(8):
        raise ValueError(f"Unverified chapter-1 route: {route}")
    if extra_sampling and encounter_step is not None:
        entry = json.loads((chapter / "chapter.json").read_text())
        bank = json.loads((chapter.parents[1] / entry["library"][6:]).read_text())
        route_length = len(bank["storyCommon"]["world"]["routes"][route])
        if not 6 <= encounter_step <= route_length:
            raise ValueError(f"Invalid encounter world step: {encounter_step}")
    if native_output and native_input:
        raise ValueError("--native-output and --native-input are separate workflows")
    if native_input and refresh_motion:
        raise ValueError("--refresh-motion requires fresh native sampling, not prepared inputs")
    if adaptive and (not native_output or native_input or refresh_motion):
        raise ValueError("--adaptive requires isolated --native-output")
    if evidence_output and native_output:
        raise ValueError("--evidence-output requires a chapter update")
    reuse_chapter = None if refresh_motion else chapter
    source = ROOT / "reference/original-jars/chapter-1.jar"
    if native_output:
        deployment = normalize_deployment(chapter, read_deployment(source, int(battle[1:])))
        selected_route = (
            route if route is not None else recruit_contexts(chapter, battle)[0]["route"]
        )
        export_native(
            source,
            native_output.resolve(),
            emulator.resolve(),
            deployment,
            selected_route,
            jdk,
            reuse_chapter,
            adaptive=adaptive,
            encounter_step=encounter_step,
        )
        return {"nativeOutput": str(native_output)}
    authored = chapter / "authored/battles" / f"{battle}.json"
    if not authored.is_file():
        raise ValueError(f"Create and verify the authored configuration first: {authored}")
    result = update_chapter(
        chapter,
        battle,
        emulator.resolve(),
        route,
        jdk,
        native_input,
        refresh_motion=refresh_motion,
        evidence_output=evidence_output,
    )
    if report:
        report.parent.mkdir(parents=True, exist_ok=True)
        report.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    summary = {key: value for key, value in result.items() if key != "contexts"}
    summary["contexts"] = [
        {
            "battleId": context["battleId"],
            "route": context["route"],
            "preparedInput": context["preparedInput"],
            **{
                key: value
                for key, value in context["presentation"].items()
                if key not in ("bindings", "recipes")
            },
        }
        for context in result["contexts"]
    ]
    return summary


def export_deployment(source: Path, output: Path, battle: int) -> dict:
    """Export deployment units JSON for a battle definition and return the full deployment."""
    deployment = read_deployment(source, battle)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(deployment["units"], ensure_ascii=False, indent=2) + "\n")
    return deployment
