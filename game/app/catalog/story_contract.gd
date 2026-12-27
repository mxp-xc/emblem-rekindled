# 关卡剧情序列、对话说话人、胜负规则与世界节点契约校验模块。
# 由原 882 行 chapter_story_contract.gd 拆分精简而来；零 features/ 依赖，零纹理同步 load()，
# 移除已废止的 beforeEnemyPhaseOfRound 兼容分支，返回带诊断路径的结构化结果。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Clones = preload("res://gameplay/battle_clones.gd")


# 校验单个关卡合并并解析文本后的完整 story 结构与资源存在性。
static func validate(
	story: Dictionary,
	rules: Dictionary,
	ids: Dictionary,
	width: int,
	height: int,
	records: Array = []
) -> Dictionary:
	var temp_pool: Array = rules.get("chapterRules", {}).get("temporarySourcePool", [])
	var temp_bounds := (
		Vector2i(int(temp_pool[0]), int(temp_pool[-1]))
		if not temp_pool.is_empty()
		else Vector2i(95, 104)
	)
	var clone_check: Dictionary = Clones.definition(
		story.get("periodicClones"), records, temp_bounds
	)
	if not clone_check["ok"]:
		return clone_check
	var tut_check: Dictionary = _validate_tutorials_and_sequences(story, rules, ids, width, height)
	if not tut_check["ok"]:
		return tut_check
	var events_check: Dictionary = _validate_events(story, ids, height)
	if not events_check["ok"]:
		return events_check
	var media_check: Dictionary = _validate_images_and_speakers(story)
	if not media_check["ok"]:
		return media_check
	return _validate_world_and_routes(story, ids, width, height)


static func _validate_tutorials_and_sequences(
	story: Dictionary, rules: Dictionary, ids: Dictionary, width: int, height: int
) -> Dictionary:
	if not story.get("tutorials") is Array:
		return SchemaChecks.failure("INVALID_TUTORIALS", {"path": "story.tutorials"})
	var tutorials: Dictionary = {}
	for tutorial: Variant in story["tutorials"]:
		if (
			not tutorial is Dictionary
			or not SchemaChecks.is_int(tutorial.get("id"))
			or tutorials.has(int(tutorial["id"]))
		):
			return SchemaChecks.failure("INVALID_TUTORIAL", {"path": "story.tutorials"})
		tutorials[int(tutorial["id"])] = tutorial
	var level_tut_id: int = int(rules.get("chapterRules", {}).get("levelUpTutorialId", 6))
	if (
		not tutorials.has(level_tut_id)
		or not SchemaChecks.non_empty_string(tutorials[level_tut_id].get("text"))
	):
		return SchemaChecks.failure("MISSING_LEVEL_UP_TUTORIAL", {"path": "story.tutorials"})
	for sequence_key: String in ["boot", "newGame", "opening", "victory", "defeat"]:
		if (
			not story["sequences"].get(sequence_key) is Array
			or story["sequences"][sequence_key].is_empty()
		):
			return SchemaChecks.failure(
				"MISSING_REQUIRED_SEQUENCE", {"path": "story.sequences." + sequence_key}
			)
	var terminal: bool = story.has("chapterEnd")
	var ending_seq: String = (
		str(story["chapterEnd"].get("sequence", ""))
		if terminal and story["chapterEnd"] is Dictionary
		else ""
	)
	for sequence_name: Variant in story["sequences"]:
		var sequence: Variant = story["sequences"][sequence_name]
		if not sequence_name is String or not sequence is Array:
			return SchemaChecks.failure("INVALID_SEQUENCE", {"path": "story.sequences"})
		for step: Variant in sequence:
			var local_ending: bool = terminal and sequence_name == ending_seq
			if (
				not step is Dictionary
				or not _story_step_valid(step, ids, width, height, local_ending)
			):
				return SchemaChecks.failure(
					"INVALID_STORY_STEP", {"path": "story.sequences." + sequence_name}
				)
			if step["kind"] == "tutorial" and not tutorials.has(int(step["tutorialId"])):
				return SchemaChecks.failure(
					"MISSING_TUTORIAL_REF", {"path": "story.sequences." + sequence_name}
				)
			if (
				step["kind"] in ["chapterParty", "chapterSummary", "chapterRating"]
				and not local_ending
			):
				return SchemaChecks.failure(
					"ENDING_STEP_OUTSIDE_ENDING", {"path": "story.sequences." + sequence_name}
				)
			if terminal and step["kind"] == "routeChoice":
				return SchemaChecks.failure(
					"ROUTE_CHOICE_IN_ENDING", {"path": "story.sequences." + sequence_name}
				)
	var commander_setups: int = 0
	for step: Dictionary in story["sequences"]["opening"]:
		if step["kind"] == "commanderSetup":
			commander_setups += 1
	if story.get("commanderMode", "selection") not in ["selection", "none"]:
		return SchemaChecks.failure("INVALID_COMMANDER_MODE", {"path": "story.commanderMode"})
	if commander_setups != (0 if story.get("commanderMode") == "none" else 1):
		return SchemaChecks.failure(
			"COMMANDER_SETUP_COUNT_MISMATCH", {"path": "story.sequences.opening"}
		)
	var boot: Array = story["sequences"]["boot"]
	if boot.size() != 1 or boot[0]["kind"] != "prologue" or boot[0].get("image") != "intro0":
		return SchemaChecks.failure("INVALID_BOOT_SEQUENCE", {"path": "story.sequences.boot"})
	return {"ok": true}


static func _validate_events(story: Dictionary, ids: Dictionary, height: int) -> Dictionary:
	if (
		not story.get("outcomeRules") is Dictionary
		or not story.get("turnEvents") is Array
		or not story.get("aiChanges") is Array
		or not story.get("locationEvents", []) is Array
		or not story.get("combatEvents", []) is Array
	):
		return SchemaChecks.failure("INVALID_STORY_EVENTS", {"path": "story"})
	var checks: Variant = story["outcomeRules"].get("checks")
	if not checks is Array or checks.is_empty():
		return SchemaChecks.failure("EMPTY_OUTCOME_CHECKS", {"path": "story.outcomeRules"})
	for check: Variant in checks:
		if not check is Dictionary or not _outcome_check_valid(check, ids, height):
			return SchemaChecks.failure("INVALID_OUTCOME_CHECK", {"path": "story.outcomeRules"})
	var loc_ids: Dictionary = {}
	for event: Variant in story.get("locationEvents", []):
		if (
			not event is Dictionary
			or not SchemaChecks.non_empty_string(event.get("locationId"))
			or loc_ids.has(event["locationId"])
			or not event.get("unitIds") is Array
			or event["unitIds"].is_empty()
			or not event.get("sequence", "") is String
		):
			return SchemaChecks.failure("INVALID_LOCATION_EVENT", {"path": "story.locationEvents"})
		loc_ids[event["locationId"]] = true
		var group_ids: Dictionary = {}
		for id: Variant in event["unitIds"]:
			if not SchemaChecks.is_int(id) or not ids.has(int(id)) or group_ids.has(int(id)):
				return SchemaChecks.failure(
					"INVALID_LOCATION_EVENT_UNIT", {"path": "story.locationEvents"}
				)
			group_ids[int(id)] = true
		if not _optional_sequence_exists(story, str(event.get("sequence", ""))):
			return SchemaChecks.failure(
				"MISSING_LOCATION_EVENT_SEQ", {"path": "story.locationEvents"}
			)
	var event_ids: Dictionary = {}
	for event: Variant in story["turnEvents"]:
		if (
			not event is Dictionary
			or not SchemaChecks.non_empty_string(event.get("id"))
			or event_ids.has(event["id"])
			or not SchemaChecks.positive_int(event.get("afterEnemyPhaseOfRound"))
			or not event.get("sequence", "") is String
			or not event.get("unitIds") is Array
		):
			return SchemaChecks.failure("INVALID_TURN_EVENT", {"path": "story.turnEvents"})
		if event.has("withdrawUnitId"):
			if (
				not SchemaChecks.is_int(event["withdrawUnitId"])
				or not ids.has(int(event["withdrawUnitId"]))
				or not event["unitIds"].is_empty()
				or event.has("arrivalMode")
				or str(event.get("sequence", "")).is_empty()
			):
				return SchemaChecks.failure("INVALID_WITHDRAW_EVENT", {"path": "story.turnEvents"})
		if not _optional_sequence_exists(story, str(event.get("sequence", ""))):
			return SchemaChecks.failure("MISSING_TURN_EVENT_SEQ", {"path": "story.turnEvents"})
		if event.has("arrivalMode"):
			if event["arrivalMode"] != "nativeQueue" or event["unitIds"].is_empty():
				return SchemaChecks.failure("INVALID_ARRIVAL_MODE", {"path": "story.turnEvents"})
		event_ids[event["id"]] = true
		var queued: Dictionary = {}
		for id: Variant in event["unitIds"]:
			if not SchemaChecks.is_int(id) or not ids.has(int(id)):
				return SchemaChecks.failure("INVALID_TURN_EVENT_UNIT", {"path": "story.turnEvents"})
			if event.has("arrivalMode") and queued.has(int(id)):
				return SchemaChecks.failure(
					"DUPLICATE_TURN_EVENT_UNIT", {"path": "story.turnEvents"}
				)
			queued[int(id)] = true
	for change: Variant in story["aiChanges"]:
		if not change is Dictionary or not _ai_change_valid(change, ids):
			return SchemaChecks.failure("INVALID_AI_CHANGE", {"path": "story.aiChanges"})
	var combat_ids: Dictionary = {}
	for event: Variant in story.get("combatEvents", []):
		if not event is Dictionary or not _combat_event_valid(event, story, ids, combat_ids):
			return SchemaChecks.failure("INVALID_COMBAT_EVENT", {"path": "story.combatEvents"})
		combat_ids[event["id"]] = true
	return {"ok": true}


static func _validate_images_and_speakers(story: Dictionary) -> Dictionary:
	if (
		not story.get("images") is Dictionary
		or not story.get("world") is Dictionary
		or not story.get("speakers") is Dictionary
		or not story.get("battleName") is Dictionary
		or not _story_text_valid(story["battleName"])
		or not story.get("labels") is Dictionary
		or not story["labels"].get("newGame") is Dictionary
		or not _story_text_valid(story["labels"]["newGame"])
	):
		return SchemaChecks.failure("INVALID_STORY_METADATA", {"path": "story"})
	for image_id: String in [
		"splash",
		"intro0",
		"scene0",
		"scene1",
		"scene2",
		"title_00",
		"title_01",
		"b0",
		"b1",
		"portraits_00",
		"portraits_09",
	]:
		if not story["images"].has(image_id):
			return SchemaChecks.failure("MISSING_STORY_IMAGE", {"path": "story.images." + image_id})
	var images: Array = story["images"].values()
	images.append(story["world"])
	for image: Variant in images:
		if (
			not image is Dictionary
			or not image.get("texture") is String
			or not ResourceLoader.exists(image["texture"])
		):
			return SchemaChecks.failure("MISSING_STORY_TEXTURE", {"path": "story.images"})
	for id: Variant in story["speakers"]:
		var speaker: Variant = story["speakers"][id]
		if (
			not id is String
			or not id.is_valid_int()
			or not speaker is Dictionary
			or not speaker.get("name") is String
		):
			return SchemaChecks.failure("INVALID_SPEAKER", {"path": "story.speakers." + str(id)})
		var portrait_id: Variant = speaker.get("portraitId")
		if (
			portrait_id != null
			and (
				not SchemaChecks.is_int(portrait_id)
				or not story["images"].has("portraits_%02d" % int(portrait_id))
			)
		):
			return SchemaChecks.failure(
				"MISSING_SPEAKER_PORTRAIT", {"path": "story.speakers." + str(id)}
			)
	var terminal: bool = story.has("chapterEnd")
	var ending_seq: String = (
		str(story["chapterEnd"].get("sequence", ""))
		if terminal and story["chapterEnd"] is Dictionary
		else ""
	)
	for seq_name: String in story["sequences"]:
		for step: Dictionary in story["sequences"][seq_name]:
			if step.has("text") and step["text"].get("speakerId") != null:
				if not story["speakers"].has(str(int(step["text"]["speakerId"]))):
					return SchemaChecks.failure(
						"UNKNOWN_SPEAKER_REF", {"path": "story.sequences." + seq_name}
					)
			var portrait_id: Variant = step.get("text", {}).get("portraitId")
			if (
				portrait_id != null
				and (
					not SchemaChecks.is_int(portrait_id)
					or not story["images"].has("portraits_%02d" % int(portrait_id))
				)
			):
				return SchemaChecks.failure(
					"UNKNOWN_PORTRAIT_REF", {"path": "story.sequences." + seq_name}
				)
			if step["kind"] == "prologue":
				if not step.has("image"):
					if not terminal or seq_name != ending_seq:
						return SchemaChecks.failure(
							"MISSING_PROLOGUE_IMAGE", {"path": "story.sequences." + seq_name}
						)
				elif not step["image"] is String or not story["images"].has(step["image"]):
					return SchemaChecks.failure(
						"UNKNOWN_PROLOGUE_IMAGE", {"path": "story.sequences." + seq_name}
					)
	return {"ok": true}


static func _validate_world_and_routes(
	story: Dictionary, ids: Dictionary, width: int, height: int
) -> Dictionary:
	var terminal: bool = story.has("chapterEnd")
	if story.has("encounter") and not story["encounter"] is bool:
		return SchemaChecks.failure("INVALID_ENCOUNTER_FLAG", {"path": "story.encounter"})
	var encounter: bool = bool(story.get("encounter", false))
	if terminal and encounter:
		return SchemaChecks.failure("TERMINAL_AND_ENCOUNTER", {"path": "story"})
	if terminal:
		var ending: Variant = story["chapterEnd"]
		if (
			not ending is Dictionary
			or ending.size() not in [2, 3]
			or not SchemaChecks.non_empty_string(ending.get("id"))
			or not SchemaChecks.non_empty_string(ending.get("sequence"))
			or not story["sequences"].get(ending["sequence"]) is Array
			or story["sequences"][ending["sequence"]].is_empty()
		):
			return SchemaChecks.failure("INVALID_CHAPTER_END", {"path": "story.chapterEnd"})
		if ending.size() == 3 and not ending.has("itemReward"):
			return SchemaChecks.failure("INVALID_CHAPTER_END", {"path": "story.chapterEnd"})
		if ending.has("itemReward"):
			var reward: Variant = ending["itemReward"]
			if (
				not reward is Dictionary
				or reward.size() != 2
				or not SchemaChecks.is_int(reward.get("unitId"))
				or not ids.has(int(reward["unitId"]))
				or ids[int(reward["unitId"])].get("formal") != true
				or int(ids[int(reward["unitId"])].get("faction", -1)) != Enums.Faction.PLAYER
				or not SchemaChecks.positive_int(reward.get("templateId"))
			):
				return SchemaChecks.failure(
					"INVALID_CHAPTER_END_REWARD", {"path": "story.chapterEnd.itemReward"}
				)
	var initial: Variant = story.get("initialBattlePresentation")
	if (
		not initial is Dictionary
		or not initial.get("hiddenUnitIds") is Array
		or not initial.get("hiddenFactions") is Array
		or not initial.get("unitPositionOverrides") is Dictionary
	):
		return SchemaChecks.failure("INVALID_INITIAL_PRESENTATION", {"path": "story"})
	for id: Variant in initial["hiddenUnitIds"]:
		if not SchemaChecks.is_int(id) or not ids.has(int(id)):
			return SchemaChecks.failure("INVALID_HIDDEN_UNIT", {"path": "story"})
	for faction: Variant in initial["hiddenFactions"]:
		if not SchemaChecks.int_in(faction, 0, 2):
			return SchemaChecks.failure("INVALID_HIDDEN_FACTION", {"path": "story"})
	for id: Variant in initial["unitPositionOverrides"]:
		if (
			not id is String
			or not id.is_valid_int()
			or not ids.has(int(id))
			or not _story_cell_valid(initial["unitPositionOverrides"][id], width, height)
		):
			return SchemaChecks.failure("INVALID_UNIT_OVERRIDE", {"path": "story"})
	var world: Dictionary = story["world"]
	if (
		not SchemaChecks.positive_int(world.get("width"))
		or not SchemaChecks.positive_int(world.get("height"))
		or not SchemaChecks.is_int(world.get("tileSize"))
		or int(world["tileSize"]) != Constants.TILE_PIXELS
		or not world.get("nodes") is Array
		or world["nodes"].is_empty()
		or not world.get("routes") is Array
		or world["routes"].is_empty()
		or not SchemaChecks.int_in(story.get("worldNode"), 0, world["nodes"].size() - 1)
		or not SchemaChecks.positive_int(story.get("battleNumber"))
	):
		return SchemaChecks.failure("INVALID_WORLD_DEFINITION", {"path": "story.world"})
	for index: int in range(world["nodes"].size()):
		var node: Variant = world["nodes"][index]
		if (
			not node is Dictionary
			or not SchemaChecks.is_int(node.get("id"))
			or int(node["id"]) != index
			or not SchemaChecks.non_empty_string(node.get("name"))
			or not node.get("entryNarration") is Dictionary
			or not _story_text_valid(node["entryNarration"])
			or not SchemaChecks.int_in(node.get("markerId"), -1, 1)
			or not _story_cell_valid(
				node.get("position"), int(world["width"]), int(world["height"])
			)
		):
			return SchemaChecks.failure(
				"INVALID_WORLD_NODE", {"path": "story.world.nodes[%d]" % index}
			)
	for path: Variant in world["routes"]:
		if not path is Array or path.size() < 2 or int(path[0]) != 0:
			return SchemaChecks.failure("INVALID_WORLD_ROUTE", {"path": "story.world.routes"})
		for node: Variant in path:
			if not SchemaChecks.int_in(node, 0, world["nodes"].size() - 1):
				return SchemaChecks.failure("INVALID_WORLD_ROUTE", {"path": "story.world.routes"})
	if (
		not story.get("routeChoices") is Array
		or (not terminal and not encounter and story["routeChoices"].is_empty())
		or ((terminal or encounter) and not story["routeChoices"].is_empty())
	):
		return SchemaChecks.failure("INVALID_ROUTE_CHOICES", {"path": "story.routeChoices"})
	var routes_seen: Dictionary = {}
	var interactive_routes: bool = false
	for step: Dictionary in story["sequences"]["victory"]:
		if step.get("kind") == "routeChoice":
			interactive_routes = true
	for route: Variant in story["routeChoices"]:
		if (
			not route is Dictionary
			or not SchemaChecks.int_in(route.get("routeIndex"), 0, world["routes"].size() - 1)
			or routes_seen.has(int(route["routeIndex"]))
			or not route.get("label") is String
			or not SchemaChecks.int_in(route.get("nodeId"), 1, world["nodes"].size() - 1)
		):
			return SchemaChecks.failure("INVALID_ROUTE_CHOICE", {"path": "story.routeChoices"})
		if interactive_routes or route.has("portraitId"):
			if (
				not SchemaChecks.is_int(route.get("portraitId"))
				or not story["images"].has("portraits_%02d" % int(route["portraitId"]))
			):
				return SchemaChecks.failure(
					"MISSING_ROUTE_PORTRAIT", {"path": "story.routeChoices"}
				)
		var path: Array = world["routes"][int(route["routeIndex"])]
		var current: int = _find_node(path, int(story["worldNode"]))
		if (
			current < 0
			or current + 1 >= path.size()
			or int(path[current + 1]) != int(route["nodeId"])
		):
			return SchemaChecks.failure("ROUTE_CHOICE_MISMATCH", {"path": "story.routeChoices"})
		routes_seen[int(route["routeIndex"])] = true
	return {"ok": true}


static func _find_node(path: Array, target: int) -> int:
	for index: int in range(path.size()):
		if int(path[index]) == target:
			return index
	return -1


static func _ai_change_valid(change: Dictionary, ids: Dictionary) -> bool:
	var timing: Variant = change.get("beforeAutomaticPhase")
	if (
		not timing is Dictionary
		or timing.size() != 2
		or not SchemaChecks.positive_int(timing.get("round"))
		or not SchemaChecks.int_in(timing.get("faction"), 1, 2)
		or not change.get("unitIds") is Array
		or not SchemaChecks.int_in(change.get("flagsSet"), 0, 255)
		or not SchemaChecks.int_in(change.get("policyClear"), 0, 255)
	):
		return false
	for id: Variant in change["unitIds"]:
		if not SchemaChecks.is_int(id) or not ids.has(int(id)):
			return false
	return true


static func _combat_event_valid(
	event: Dictionary, story: Dictionary, ids: Dictionary, seen: Dictionary
) -> bool:
	if (
		not SchemaChecks.non_empty_string(event.get("id"))
		or seen.has(event["id"])
		or event.get("trigger") not in ["firstCombat", "unitDeath"]
		or not SchemaChecks.is_int(event.get("unitId"))
		or not ids.has(int(event["unitId"]))
	):
		return false
	var sequence_keys: Array[String] = ["sequence"]
	if event["trigger"] == "unitDeath":
		if (
			event.has("sequence")
			or (
				not event.has("beforeRetirement")
				and not event.has("afterRetirement")
				and not event.has("revealUnitIds")
			)
		):
			return false
		sequence_keys = []
		for phase_key: String in ["beforeRetirement", "afterRetirement"]:
			if event.has(phase_key):
				sequence_keys.append(phase_key)
	elif (
		event.has("beforeRetirement") or event.has("afterRetirement") or event.has("revealUnitIds")
	):
		return false
	for key: String in sequence_keys:
		if not _required_sequence_exists(story, event.get(key)):
			return false
	if event.has("revealUnitIds"):
		if not event["revealUnitIds"] is Array or event["revealUnitIds"].is_empty():
			return false
		var declared: Array[int] = []
		for id: Variant in event["revealUnitIds"]:
			if (
				not SchemaChecks.is_int(id)
				or not ids.has(int(id))
				or int(id) in declared
				or int(id) == int(event["unitId"])
			):
				return false
			declared.append(int(id))
	return true


static func _outcome_check_valid(check: Dictionary, ids: Dictionary, height: int) -> bool:
	if check.has("reason") and not SchemaChecks.non_empty_string(check["reason"]):
		return false
	if check.get("condition") == "requiredUnitFallen":
		if (
			check.get("kind") != "defeat"
			or not check.get("unitIds") is Array
			or check["unitIds"].is_empty()
		):
			return false
		for id: Variant in check["unitIds"]:
			if not SchemaChecks.is_int(id) or not ids.has(int(id)):
				return false
		return true
	if (
		check.get("kind") != "victory"
		and not (
			check.get("kind") == "defeat"
			and check.get("condition") in ["allUnitsRetired", "noVisibleFaction"]
		)
	):
		return false
	match check.get("condition"):
		"unitRetired":
			return SchemaChecks.is_int(check.get("unitId")) and ids.has(int(check["unitId"]))
		"allUnitsRetired":
			if not check.get("unitIds") is Array or check["unitIds"].is_empty():
				return false
			var selected: Dictionary = {}
			for id: Variant in check["unitIds"]:
				if not SchemaChecks.is_int(id) or not ids.has(int(id)) or selected.has(int(id)):
					return false
				selected[int(id)] = true
			return true
		"allEnemiesDefeated", "noVisibleEnemies", "noVisibleFaction":
			return SchemaChecks.int_in(check.get("faction"), 0, 2)
		"escaped":
			return (
				SchemaChecks.is_int(check.get("unitId"))
				and ids.has(int(check["unitId"]))
				and SchemaChecks.int_in(check.get("row"), 0, height - 1)
			)
		"roundAfter":
			return SchemaChecks.positive_int(check.get("round"))
	return false


static func _story_step_valid(
	step: Dictionary, ids: Dictionary, width: int, height: int, local_ending: bool = false
) -> bool:
	for timing: String in [
		"sourceWaitTicks", "sourceWaitTicksAfter", "sourceHoldTicksAfter", "holdTicksAfter"
	]:
		if step.has(timing) and not SchemaChecks.nonnegative_int(step[timing]):
			return false
	if step.has("instant") and not step["instant"] is bool:
		return false
	if step.has("sourceMaxFocusPixels"):
		if (
			step.get("kind") != "focus"
			or not SchemaChecks.positive_int(step["sourceMaxFocusPixels"])
		):
			return false
	if (
		step.get("kind")
		in [
			"prologue",
			"worldNarration",
			"dialogue",
			"objective",
			"instruction",
			"missionComplete",
			"gameOver",
			"battleTitle",
		]
	):
		return (
			step.get("text") is Dictionary
			and _story_text_valid(step["text"], local_ending and step["kind"] == "instruction")
			and (
				step.get("kind") != "missionComplete"
				or SchemaChecks.nonnegative_int(step.get("goldReward"))
			)
			and (
				step["kind"] != "battleTitle"
				or SchemaChecks.positive_int(step.get("sourceDurationUnits"))
			)
		)
	match step.get("kind"):
		"chapterParty", "chapterSummary", "chapterRating":
			return step.size() == 1
		"focus":
			return (
				SchemaChecks.is_int(step.get("unitId")) and ids.has(int(step["unitId"]))
				if step.has("unitId")
				else _story_cell_valid(step.get("cell"), width, height)
			)
		"unitEntrance":
			return (
				SchemaChecks.is_int(step.get("unitId"))
				and ids.has(int(step["unitId"]))
				and _story_cell_valid(step.get("from"), width, height, true)
				and _story_cell_valid(step.get("to"), width, height)
			)
		"parallelEntrances":
			if (
				not _story_cell_valid(step.get("focus"), width, height)
				or not step.get("units") is Array
				or step["units"].is_empty()
			):
				return false
			for entrance: Variant in step["units"]:
				if (
					not entrance is Dictionary
					or entrance.get("kind") != "unitEntrance"
					or not _story_step_valid(entrance, ids, width, height)
				):
					return false
			return true
		"revealUnits":
			if step.size() != 2 or not step.get("unitIds") is Array or step["unitIds"].is_empty():
				return false
			var revealed: Dictionary = {}
			for id: Variant in step["unitIds"]:
				if not SchemaChecks.is_int(id) or revealed.has(int(id)) or not ids.has(int(id)):
					return false
				revealed[int(id)] = true
			return true
		"revealFaction":
			return SchemaChecks.int_in(step.get("faction"), 0, 2)
		"commanderSetup":
			if (
				step.has("candidateSource")
				or not step.get("candidates") is Array
				or step["candidates"].is_empty()
				or not SchemaChecks.is_int(step.get("defaultCommanderId"))
			):
				return false
			var candidates: Dictionary = {}
			for id: Variant in step["candidates"]:
				if not SchemaChecks.is_int(id) or candidates.has(int(id)) or not ids.has(int(id)):
					return false
				var candidate: Dictionary = ids[int(id)]
				if (
					candidate.get("formal") != true
					or int(candidate.get("faction", -1)) != Enums.Faction.PLAYER
				):
					return false
				candidates[int(id)] = true
			return candidates.has(int(step["defaultCommanderId"]))
		"tutorial":
			return SchemaChecks.nonnegative_int(step.get("tutorialId"))
		"worldMarker":
			return SchemaChecks.nonnegative_int(step.get("nodeId"))
		"enterBattle":
			return SchemaChecks.non_empty_string(step.get("battleId"))
		"routeChoice":
			if not step.get("options") is Array or step["options"].is_empty():
				return false
			for route: Variant in step["options"]:
				if (
					not route is Dictionary
					or not route.get("label") is String
					or not SchemaChecks.is_int(route.get("routeIndex"))
				):
					return false
			return true
	return false


static func _optional_sequence_exists(story: Dictionary, seq_name: String) -> bool:
	if seq_name.is_empty():
		return true
	return _required_sequence_exists(story, seq_name)


static func _required_sequence_exists(story: Dictionary, seq_name: Variant) -> bool:
	return (
		SchemaChecks.non_empty_string(seq_name)
		and story["sequences"].get(seq_name) is Array
		and not story["sequences"][seq_name].is_empty()
	)


static func _story_cell_valid(
	cell: Variant, width: int, height: int, offscreen: bool = false
) -> bool:
	return (
		cell is Array
		and cell.size() == 2
		and SchemaChecks.is_int(cell[0])
		and SchemaChecks.is_int(cell[1])
		and (
			offscreen
			or (
				int(cell[0]) >= 0
				and int(cell[0]) < width
				and int(cell[1]) >= 0
				and int(cell[1]) < height
			)
		)
	)


static func _story_text_valid(line: Dictionary, allow_local: bool = false) -> bool:
	return (
		SchemaChecks.non_empty_string(line.get("text"))
		and (
			SchemaChecks.is_int(line.get("sourceTextIndex"))
			or (allow_local and not line.has("sourceTextIndex"))
		)
		and (line.get("speakerId") == null or SchemaChecks.is_int(line["speakerId"]))
	)
