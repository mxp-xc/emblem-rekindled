# 战役关卡承接、通关结算与世界进度校验规则。
# 统一使用同层 DeploymentBinder（彻底消除原 gameplay -> app 反向依赖），
# 并承载原散落在 persistence/battle_store.gd 中的世界进度领域校验逻辑。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Combat = preload("res://gameplay/combat_rules.gd")
const Deployment = preload("res://gameplay/deployment_binder.gd")
const Statistics = preload("res://gameplay/chapter_statistics.gd")
const UnitRecord = preload("res://gameplay/unit_record.gd")

var _chapter_id: String
var _battle_id: String
var _gold_reward: int
var _inherited_ids: Array[int] = []
var _world_node: int
var _world_routes: Array
var _node_battles: Dictionary
var _min_encounter_step: int
var _recruit_by_node: Dictionary
var _initial_party: Array
var _records: RefCounted
var _gold_limit: int
var _chapter_end: Dictionary
var _commander_mode: String
var _combat: RefCounted
var _encounter: bool


# 根据关卡投影内容、单位记录校验器与战斗规则构建战役衔接校验器。
func _init(
	content: Dictionary, records: RefCounted, gold_limit: int, combat: RefCounted = null
) -> void:
	_chapter_id = content["entry"]["id"]
	_battle_id = content["entry"]["battleId"]
	_encounter = content["story"].get("encounter", false) == true
	_gold_reward = int(content["story"]["sequences"]["victory"][-1]["goldReward"])
	_world_node = int(content["story"]["worldNode"])
	_world_routes = content["story"]["world"]["routes"]
	var world_rules: Dictionary = content["rules"].get("chapterRules", {}).get("worldRules", {})
	_node_battles = world_rules.get("nodeBattles", {})
	_min_encounter_step = int(world_rules.get("encounters", {}).get("minWorldStep", 6))
	_recruit_by_node = content["entry"]["recruitByNode"]
	_initial_party = content["entry"]["initialParty"]
	_records = records
	_gold_limit = gold_limit
	_chapter_end = content["story"].get("chapterEnd", {}).duplicate(true)
	_commander_mode = content["story"].get("commanderMode", "selection")
	_combat = combat if combat != null else Combat.new(content["rules"])
	var inherited: Dictionary = {}
	for member: Dictionary in content.get("inheritedParty", []):
		inherited[int(member["id"])] = true
	for spawn: Dictionary in content["spawns"]:
		if spawn["formal"] and (spawn.has("deploymentSlot") or inherited.has(int(spawn["id"]))):
			_inherited_ids.append(int(spawn["id"]))


# 按世界进度初始化后续关卡或遭遇战的继承队伍、仓库、金钱与战役上下文。
func prepare(progress: Dictionary, definitions: Dictionary) -> Dictionary:
	if progress.get("chapterCompleted", false) and not _encounter:
		return SchemaChecks.failure("CHAPTER_ALREADY_COMPLETED")
	if progress.has("chapterStats") and not progress["chapterStats"] is Dictionary:
		return SchemaChecks.failure("INVALID_CHAPTER_STATS")
	var statistics: Dictionary = Statistics.decode(progress.get("chapterStats"))
	if not statistics["ok"]:
		return statistics
	var units: Dictionary = definitions.duplicate(true)
	var campaign: Dictionary = {
		"route": progress.get("route"),
		"worldStep": progress.get("worldStep", 1),
	}
	if _encounter:
		campaign["encounterLocation"] = progress.get("worldLocation", progress.get("worldNode"))
		if not progress.get("party") is Array:
			return SchemaChecks.failure("INVALID_CAMPAIGN_ENTRY")
		var positions: Array = []
		for member: Variant in progress["party"]:
			if not member is Dictionary:
				return SchemaChecks.failure("INVALID_CAMPAIGN_ENTRY")
			positions.append({"id": member.get("id"), "x": member.get("x"), "y": member.get("y")})
		campaign["encounterPositions"] = positions
		if progress.has("chapterCompleted") and not progress["chapterCompleted"] is bool:
			return SchemaChecks.failure("INVALID_CAMPAIGN_ENTRY")
		if progress.get("chapterCompleted", false):
			if (
				progress.has("chapterResultHistorical")
				and not progress["chapterResultHistorical"] is bool
			):
				return SchemaChecks.failure("INVALID_CHAPTER_RESULT")
			campaign["chapterResult"] = progress.get("chapterResult")
	var max_route: int = _world_routes.size() - 1
	if (
		_inherited_ids.is_empty()
		or progress.get("chapterId") != _chapter_id
		or not progress.get("party") is Array
		or progress["party"].size() != _inherited_ids.size()
		or not progress.get("warehouse") is Array
		or progress["warehouse"].size() > Constants.WAREHOUSE_CAPACITY
		or not SchemaChecks.int_in(progress.get("gold"), 0, _gold_limit)
		or not SchemaChecks.int_in(progress.get("route"), 0, max_route)
		or not SchemaChecks.int_in(progress.get("worldStep", 1), 1, _max_route_length())
		or not valid_context(campaign)
		or (progress.has("levelTutorialSeen") and not progress["levelTutorialSeen"] is bool)
	):
		return SchemaChecks.failure("INVALID_CAMPAIGN_ENTRY")
	var previous_node: int = int(
		_world_routes[int(campaign["route"])][int(campaign["worldStep"]) - 1]
	)
	var expected_battle: String = _battle_for_node(previous_node)
	if (
		int(progress.get("worldNode", -1)) != previous_node
		or progress.get("completedBattle") != expected_battle
	):
		return SchemaChecks.failure("INVALID_CAMPAIGN_ENTRY")
	var inherited: Dictionary = {}
	var held_ids: Dictionary = {}
	for saved: Variant in progress["party"]:
		if (
			not saved is Dictionary
			or not SchemaChecks.int_in(saved.get("id"), 0, Constants.MAX_INT32)
		):
			return SchemaChecks.failure("INVALID_CAMPAIGN_PARTY")
		var id: int = int(saved["id"])
		if id not in _inherited_ids or inherited.has(id):
			return SchemaChecks.failure("INVALID_CAMPAIGN_PARTY")
		var current: Dictionary = units[id].duplicate(true)
		for key: String in [
			"classId",
			"classGroup",
			"equipMask",
			"level",
			"hp",
			"maxHp",
			"move",
			"growthTemplateId",
			"experience",
			"proficiency",
			"attributes",
			"inventory",
			"equippedInstanceId",
		]:
			if not saved.has(key):
				return SchemaChecks.failure("INVALID_CAMPAIGN_PARTY")
			current[key] = (
				saved[key].duplicate(true)
				if saved[key] is Array or saved[key] is Dictionary
				else saved[key]
			)
		var decoded: Dictionary = _records.decode(current, held_ids)
		if not decoded["ok"]:
			return decoded
		inherited[id] = decoded["unit"]
	for id: int in units:
		if (
			not inherited.has(id)
			and not _records.validate_inventory(units[id]["inventory"], held_ids)
		):
			return SchemaChecks.failure("INVALID_CAMPAIGN_INVENTORY")
	var warehouse: Array = progress["warehouse"].duplicate(true)
	if not _records.validate_inventory(warehouse, held_ids):
		return SchemaChecks.failure("INVALID_CAMPAIGN_INVENTORY")
	for id: int in inherited:
		units[id] = inherited[id]
	if _encounter and progress.get("chapterCompleted", false):
		var checked: Dictionary = Statistics.validate_result(
			progress.get("chapterResult"),
			progress["party"],
			statistics["stats"],
			progress.get("chapterResultHistorical", false)
		)
		if not checked["ok"]:
			return checked
	if _commander_mode == "none":
		if (
			not SchemaChecks.int_in(progress.get("commander"), -1, Constants.MAX_INT32)
			or not SchemaChecks.is_int(progress.get("commandPolicy", 0))
			or not Enums.is_valid_command_policy(int(progress.get("commandPolicy", 0)))
			or (int(progress["commander"]) >= 0 and not inherited.has(int(progress["commander"])))
		):
			return SchemaChecks.failure("INVALID_CAMPAIGN_COMMANDER")
	campaign["route"] = int(campaign["route"])
	campaign["worldStep"] = int(campaign["worldStep"])
	if _encounter:
		campaign["encounterLocation"] = int(campaign["encounterLocation"])
	var prepared: Dictionary = {
		"ok": true,
		"units": units,
		"warehouse": warehouse,
		"gold": int(progress["gold"]),
		"events": {"level_tutorial": true} if progress.get("levelTutorialSeen", false) else {},
		"campaign": campaign,
		"chapterStats": statistics["stats"],
	}
	if _commander_mode == "none":
		prepared["commander"] = int(progress["commander"]) if _encounter else -1
		prepared["commandPolicy"] = int(progress.get("commandPolicy", 0))
	return prepared


# 校验当前战局携带的战役上下文是否与所处关卡及世界路线一致。
func valid_context(value: Variant) -> bool:
	if not value is Dictionary:
		return false
	if _inherited_ids.is_empty():
		return value.is_empty()
	if not SchemaChecks.int_in(value.get("route"), 0, _world_routes.size() - 1):
		return false
	var route: Array = _world_routes[int(value["route"])]
	if _encounter:
		if (
			not SchemaChecks.int_in(value.get("worldStep"), _min_encounter_step, route.size())
			or int(route[int(value["worldStep"]) - 1]) != _world_node
			or not SchemaChecks.int_in(value.get("encounterLocation"), 0, _max_node_id())
			or not route.slice(0, int(value["worldStep"])).any(
				func(node: Variant) -> bool: return int(node) == int(value["encounterLocation"])
			)
		):
			return false
		if value.has("chapterResult") != (int(value["worldStep"]) == route.size()):
			return false
		if value.has("chapterResult") and not value["chapterResult"] is Dictionary:
			return false
		var positions: Variant = value.get("encounterPositions")
		if not positions is Array or positions.size() != _inherited_ids.size():
			return false
		var seen: Dictionary = {}
		for point: Variant in positions:
			if (
				not point is Dictionary
				or not SchemaChecks.int_in(point.get("id"), 0, Constants.MAX_INT32)
				or int(point["id"]) not in _inherited_ids
				or seen.has(int(point["id"]))
				or not SchemaChecks.int_in(point.get("x"), 0, 32767)
				or not SchemaChecks.int_in(point.get("y"), 0, 32767)
			):
				return false
			seen[int(point["id"])] = true
		return true
	return (
		SchemaChecks.int_in(value.get("worldStep"), 1, route.size() - 1)
		and int(route[int(value["worldStep"])]) == _world_node
	)


# 关卡胜利后结算正式队伍恢复状态、通关赏金、路线推进及章终评分快照。
func complete(state: Dictionary, route: int) -> Dictionary:
	if state.has("chapterStats") and not state["chapterStats"] is Dictionary:
		return SchemaChecks.failure("INVALID_CHAPTER_STATS")
	var statistics: Dictionary = Statistics.decode(state.get("chapterStats"))
	if not statistics["ok"]:
		return statistics
	var campaign: Dictionary = state.get("campaign", {})
	var world_step: int = int(campaign.get("worldStep", 0)) + (0 if _encounter else 1)
	if not valid_context(campaign) or route < 0 or route >= _world_routes.size():
		return SchemaChecks.failure("INVALID_COMPLETION_ROUTE")
	if _encounter and route != int(campaign["route"]):
		return SchemaChecks.failure("INVALID_COMPLETION_ROUTE")
	var terminal: bool = not _chapter_end.is_empty()
	if (
		terminal
		and (
			world_step != _world_routes[route].size()
			or int(_world_routes[route][-1]) != _world_node
			or _chapter_end.get("id") != _chapter_id
		)
	):
		return SchemaChecks.failure("INVALID_COMPLETION_ROUTE")
	if not campaign.is_empty():
		var chosen: Array = _world_routes[route]
		var previous: Array = _world_routes[int(campaign["route"])]
		for index: int in range(world_step):
			if index >= chosen.size() or int(chosen[index]) != int(previous[index]):
				return SchemaChecks.failure("INVALID_COMPLETION_ROUTE")
	var party: Dictionary = {}
	for unit: Dictionary in state["units"]:
		if not unit["formal"]:
			continue
		var actor: Dictionary = unit.duplicate(true)
		actor["hp"] = actor["maxHp"]
		actor["flags"] = 0
		actor["action"] = Enums.ActionState.READY
		actor["visible"] = true
		party[int(actor["id"])] = actor
	var ordered_party: Dictionary = {}
	for id: int in Deployment.recruit_order(
		_world_routes[route], _recruit_by_node, world_step, _initial_party
	):
		if not party.has(id):
			return SchemaChecks.failure("INVALID_COMPLETION_PARTY")
		ordered_party[id] = party[id]
	if ordered_party.size() != party.size():
		return SchemaChecks.failure("INVALID_COMPLETION_PARTY")
	party = ordered_party
	if _encounter:
		for position: Dictionary in campaign["encounterPositions"]:
			var actor: Dictionary = party[int(position["id"])]
			actor["x"] = int(position["x"])
			actor["y"] = int(position["y"])
	if terminal and _chapter_end.has("itemReward"):
		var reward: Dictionary = _chapter_end["itemReward"]
		var recipient: int = int(reward.get("unitId", -1))
		var template_id: int = int(reward.get("templateId", -1))
		var template: Dictionary = _combat.item_definition(template_id)
		if not party.has(recipient) or template_id <= 0 or template.is_empty():
			return SchemaChecks.failure("INVALID_COMPLETION_REWARD")
		if party[recipient]["inventory"].size() < Constants.BAG_CAPACITY:
			(
				party[recipient]["inventory"]
				. append(
					{
						"id": "%s:chapter_end:%s:unit_%d" % [_chapter_id, _battle_id, recipient],
						"templateId": template_id,
						"durability": int(template["defaultDurability"]),
					}
				)
			)
	var progress: Dictionary = {
		"chapterId": _chapter_id,
		"completedBattle": _battle_for_node(_world_node) if _encounter else _battle_id,
		"worldNode": _world_node,
		"worldStep": world_step,
		"route": route,
		"gold": mini(_gold_limit, int(state["gold"]) + _gold_reward),
		"commander": state["commander"],
		"commandPolicy": state["commandPolicy"],
		"party": party.values().duplicate(true),
		"warehouse": state["warehouse"].duplicate(true),
		"chapterStats": statistics["stats"],
	}
	if _encounter:
		progress["worldLocation"] = int(campaign["encounterLocation"])
		if campaign.has("chapterResult"):
			progress["chapterCompleted"] = true
			progress["chapterResult"] = campaign["chapterResult"].duplicate(true)
			progress["chapterResultHistorical"] = true
	if terminal:
		var commander: Dictionary = {}
		for actor: Dictionary in state["units"]:
			if (
				int(actor["id"]) == int(state["commander"])
				and actor["visible"]
				and int(actor["hp"]) > 0
			):
				commander = party.get(int(actor["id"]), {})
				break
		var results: Array = []
		var total_power: int = 0
		var ids: Array = party.keys()
		ids.sort()
		for id: int in ids:
			var power_val: int = _combat.power(party[id], commander)
			results.append({"id": id, "level": int(party[id]["level"]), "power": power_val})
			total_power += power_val
		var result: Dictionary = {
			"party": results,
			"gold": progress["gold"],
			"totalPower": total_power,
			"chapterStats": statistics["stats"].duplicate(true),
		}
		var checked: Dictionary = Statistics.validate_result(
			result, progress["party"], statistics["stats"]
		)
		if not checked["ok"]:
			return checked
		progress["chapterCompleted"] = true
		progress["chapterResult"] = checked["result"]
	if state["events"].get("level_tutorial", false):
		progress["levelTutorialSeen"] = true
	return {"ok": true, "party": party, "progress": progress}


# 校验并规范化世界存档 progress 字典（供 app 层读档水合调用，无文件 IO 依赖）。
static func validate_progress(value: Dictionary, content: Dictionary) -> Dictionary:
	var chapter_id: String = content["entry"]["id"]
	if (
		value.has("elapsedMinutes")
		and not SchemaChecks.int_in(value["elapsedMinutes"], 0, Constants.MAX_INT32)
	):
		return SchemaChecks.failure("INVALID_SAVE_TIME")
	if value.has("levelTutorialSeen") and not value["levelTutorialSeen"] is bool:
		return SchemaChecks.failure("INVALID_SAVE_TUTORIAL_STATE")
	if (
		value.get("chapterId") != chapter_id
		or not SchemaChecks.is_int(value.get("worldNode"))
		or int(value["worldNode"]) != int(content["story"].get("worldNode", 0))
	):
		return SchemaChecks.failure("SAVE_PROGRESS_CONTENT_MISMATCH")
	if (
		not SchemaChecks.int_in(value.get("gold"), 0, Constants.MAX_GOLD)
		or not SchemaChecks.is_int(value.get("route"))
		or not SchemaChecks.is_int(value.get("commander"))
		or not SchemaChecks.is_int(value.get("commandPolicy"))
		or not Enums.is_valid_command_policy(int(value["commandPolicy"]))
	):
		return SchemaChecks.failure("INVALID_SAVE_PROGRESS")
	var chapter_completed: bool = bool(value.get("chapterCompleted", false))
	var route_valid: bool = chapter_completed
	if not chapter_completed:
		for choice: Dictionary in content["story"]["routeChoices"]:
			if int(choice["routeIndex"]) == int(value["route"]):
				route_valid = true
	if (
		not route_valid
		or not value.get("party") is Array
		or not value.get("warehouse") is Array
		or value["warehouse"].size() > Constants.WAREHOUSE_CAPACITY
	):
		return SchemaChecks.failure("INVALID_SAVE_PROGRESS")
	var world_step: Variant = value.get(
		"worldStep", 1 if value.get("completedBattle") == content["entry"]["firstBattle"] else null
	)
	var routes: Array = content["story"]["world"]["routes"]
	if (
		not SchemaChecks.positive_int(world_step)
		or int(value["route"]) < 0
		or int(value["route"]) >= routes.size()
	):
		return SchemaChecks.failure("INVALID_SAVE_WORLD_STEP")
	var route: Array = routes[int(value["route"])]
	if (
		int(world_step) > route.size()
		or (not chapter_completed and int(world_step) == route.size())
		or int(route[int(world_step) - 1]) != int(value["worldNode"])
	):
		return SchemaChecks.failure("INVALID_SAVE_WORLD_STEP")
	if value.has("worldLocation"):
		if not SchemaChecks.is_int(value["worldLocation"]):
			return SchemaChecks.failure("INVALID_SAVE_WORLD_LOCATION")
		var visited: Array = route.slice(0, int(world_step))
		if not visited.any(
			func(id: Variant) -> bool: return int(id) == int(value["worldLocation"])
		):
			return SchemaChecks.failure("INVALID_SAVE_WORLD_LOCATION")
	var expected: Dictionary = {}
	for unit: Dictionary in content["units"]:
		if unit["formal"]:
			expected[int(unit["id"])] = true
	var no_commander: bool = (
		content["story"].get("commanderMode", "selection") == "none"
		and int(value["commander"]) == -1
	)
	if (
		value["party"].size() != expected.size()
		or (not no_commander and not expected.has(int(value["commander"])))
	):
		return SchemaChecks.failure("INVALID_SAVE_PARTY")
	var combat: RefCounted = Combat.new(content["rules"])
	var decoder: RefCounted = UnitRecord.new(content, combat)
	var held_ids: Dictionary = {}
	var party_by_id: Dictionary = {}
	for raw: Variant in value["party"]:
		if not raw is Dictionary:
			return SchemaChecks.failure("INVALID_SAVE_PARTY")
		var decoded: Dictionary = decoder.decode(raw, held_ids)
		if not decoded["ok"]:
			return decoded
		var unit: Dictionary = decoded["unit"]
		if (
			not expected.has(int(unit["id"]))
			or not unit["formal"]
			or not unit["visible"]
			or int(unit["hp"]) != int(unit["maxHp"])
			or int(unit["flags"]) != 0
			or int(unit["action"]) != Enums.ActionState.READY
		):
			return SchemaChecks.failure("INVALID_SAVE_PARTY")
		expected.erase(int(unit["id"]))
		party_by_id[int(unit["id"])] = unit
	var warehouse: Array = value["warehouse"].duplicate(true)
	if not decoder.validate_inventory(warehouse, held_ids):
		return SchemaChecks.failure("INVALID_SAVE_WAREHOUSE")
	var party: Array[Dictionary] = []
	for id: int in Deployment.recruit_order(
		route, content["entry"]["recruitByNode"], int(world_step), content["entry"]["initialParty"]
	):
		if not party_by_id.has(id):
			return SchemaChecks.failure("INVALID_SAVE_PARTY")
		party.append(party_by_id[id])
	if value.has("chapterStats") and value["chapterStats"] == null:
		return SchemaChecks.failure("INVALID_CHAPTER_STATS")
	var statistics: Dictionary = Statistics.decode(value.get("chapterStats"))
	if not statistics["ok"]:
		return statistics
	if value.has("chapterResult") != chapter_completed:
		return SchemaChecks.failure("INVALID_CHAPTER_RESULT")
	if (
		value.has("chapterResultHistorical")
		and (not value["chapterResultHistorical"] is bool or not chapter_completed)
	):
		return SchemaChecks.failure("INVALID_CHAPTER_RESULT")
	var result: Dictionary = {}
	if value.has("chapterResult"):
		result = Statistics.validate_result(
			value["chapterResult"],
			party,
			statistics["stats"],
			bool(value.get("chapterResultHistorical", false))
		)
		if not result["ok"]:
			return result
	var progress: Dictionary = {
		"chapterId": chapter_id,
		"completedBattle": value["completedBattle"],
		"worldNode": int(value["worldNode"]),
		"worldStep": int(world_step),
		"route": int(value["route"]),
		"gold": int(value["gold"]),
		"commander": int(value["commander"]),
		"commandPolicy": int(value["commandPolicy"]),
		"party": party,
		"warehouse": warehouse,
		"chapterStats": statistics["stats"],
	}
	if value.has("chapterCompleted"):
		progress["chapterCompleted"] = chapter_completed
	if value.has("chapterResult"):
		progress["chapterResult"] = result["result"]
	if value.get("chapterResultHistorical", false):
		progress["chapterResultHistorical"] = true
	if value.has("elapsedMinutes"):
		progress["elapsedMinutes"] = int(value["elapsedMinutes"])
	if value.has("worldLocation"):
		progress["worldLocation"] = int(value["worldLocation"])
	if value.has("levelTutorialSeen"):
		progress["levelTutorialSeen"] = value["levelTutorialSeen"]
	return {"ok": true, "progress": progress}


func _battle_for_node(node_id: int) -> String:
	return str(_node_battles.get(str(node_id), "m%d" % node_id))


func _max_route_length() -> int:
	var longest: int = 1
	for route: Array in _world_routes:
		longest = maxi(longest, route.size())
	return longest


func _max_node_id() -> int:
	var highest: int = 0
	for route: Array in _world_routes:
		for node: Variant in route:
			highest = maxi(highest, int(node))
	return highest
