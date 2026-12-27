# 规范单位记录校验与解码器。
# 供战局读档与通关世界进度读档共享，保证静态名字/贴图始终由章节内容提供而非信任存档。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Progression = preload("res://gameplay/unit_progression.gd")

var _blueprints: Dictionary = {}
var _jobs: Dictionary = {}
var _growth_rates: Dictionary = {}
var _combat: RefCounted
var _bounds: Rect2i
var _progression: RefCounted


# 根据当前关卡的单位蓝图与章节规则初始化校验器。
func _init(content: Dictionary, combat: RefCounted) -> void:
	_combat = combat
	_progression = Progression.new(content["rules"])
	_bounds = Rect2i(0, 0, int(content["map"]["width"]), int(content["map"]["height"]))
	for unit: Dictionary in content["units"]:
		_blueprints[int(unit["id"])] = unit
	for job: Dictionary in content["rules"]["jobTemplates"]:
		_jobs[int(job["id"])] = job
	for growth: Dictionary in content["rules"]["growthRates"]:
		_growth_rates[int(growth["id"])] = growth


# 校验并合并单条存档单位记录，返回 {ok: true, unit: Dictionary} 或结构化失败码。
func decode(value: Dictionary, held_ids: Dictionary) -> Dictionary:
	if not SchemaChecks.nonnegative_int(value.get("id")) or not _blueprints.has(int(value["id"])):
		return SchemaChecks.failure("INVALID_SAVE_IDENTITY")
	var id: int = int(value["id"])
	var current: Dictionary = _blueprints[id].duplicate(true)
	for key: String in [
		"id",
		"sourceId",
		"faction",
		"classId",
		"classGroup",
		"flags",
		"equipMask",
		"dropTemplateId",
		"policy",
		"growthTemplateId",
		"formal",
		"visible",
		"level",
		"hp",
		"maxHp",
		"move",
		"experience",
		"proficiency",
		"action",
		"x",
		"y",
		"attributes",
		"inventory",
		"equippedInstanceId",
	]:
		if not value.has(key):
			return SchemaChecks.failure("INVALID_SAVE_UNIT_FIELD")
		current[key] = (
			value[key].duplicate(true)
			if value[key] is Dictionary or value[key] is Array
			else value[key]
		)
	current["id"] = id
	for key: String in [
		"sourceId",
		"faction",
		"classId",
		"classGroup",
		"flags",
		"equipMask",
		"policy",
		"growthTemplateId",
	]:
		if not SchemaChecks.int_in(current.get(key), 0, 255):
			return SchemaChecks.failure("INVALID_SAVE_UNIT_FIELD")
		current[key] = int(current[key])
	if not SchemaChecks.nonnegative_int(current.get("dropTemplateId")):
		return SchemaChecks.failure("INVALID_SAVE_DROP")
	var drop_id: int = int(current["dropTemplateId"])
	if drop_id != 0 and _combat.item_definition(drop_id).is_empty():
		return SchemaChecks.failure("INVALID_SAVE_DROP")
	current["dropTemplateId"] = drop_id
	if int(current["faction"]) == Enums.Faction.PLAYER:
		current["policy"] = 0
	if (
		int(current["sourceId"]) != int(_blueprints[id]["sourceId"])
		or int(current["faction"]) != int(_blueprints[id]["faction"])
		or not current.get("formal") is bool
		or current["formal"] != _blueprints[id]["formal"]
		or not current.get("visible") is bool
	):
		return SchemaChecks.failure("INVALID_SAVE_IDENTITY")
	var unused_element_growth: bool = (
		int(current["faction"]) == Enums.Faction.ENEMY
		and int(current["classGroup"]) == Enums.ClassGroup.ELEMENTAL
		and int(current.get("level", 0)) == Constants.MAX_LEVEL
		and int(current["growthTemplateId"]) == 20
		and int(_blueprints[id].get("growthTemplateId", -1)) == 20
		and int(_blueprints[id].get("classId", -1)) == int(current["classId"])
		and int(_blueprints[id].get("level", -1)) == Constants.MAX_LEVEL
	)
	if (
		not _jobs.has(current["classId"])
		or int(current["classGroup"]) != int(_jobs[current["classId"]]["classGroup"])
		or int(current["equipMask"]) != int(_jobs[current["classId"]]["equipMask"])
		or (not _growth_rates.has(current["growthTemplateId"]) and not unused_element_growth)
	):
		return SchemaChecks.failure("INVALID_SAVE_CLASS")
	for key: String in [
		"level", "hp", "maxHp", "move", "experience", "proficiency", "action", "x", "y"
	]:
		if not SchemaChecks.int_in(current.get(key), 0, 32767):
			return SchemaChecks.failure("INVALID_SAVE_UNIT_FIELD")
		current[key] = int(current[key])
	if _blueprints[id].has("promotionBaseClassId"):
		var base: int = int(_blueprints[id]["promotionBaseClassId"])
		var promotion: Dictionary = _progression.definition(base)
		if (
			int(current["classId"]) != base
			and (
				promotion.is_empty()
				or int(current["classId"]) != int(promotion["toClassId"])
				or int(current["level"]) < int(promotion["minimumLevel"])
			)
		):
			return SchemaChecks.failure("INVALID_SAVE_CLASS")
	var bounds: Dictionary = _progression.bounds(_blueprints[id], int(current["classId"]))
	var max_level: int = (
		Constants.MAX_SUMMON_LEVEL
		if _blueprints[id].get("summoned", false)
		else Constants.MAX_LEVEL
	)
	if (
		int(current["level"]) < 1
		or int(current["level"]) > max_level
		or int(current["maxHp"]) < 1
		or int(current["maxHp"]) > int(bounds["maxHp"])
		or int(current["hp"]) > int(current["maxHp"])
		or (int(current["hp"]) == 0 and current["visible"])
		or int(current["move"]) > int(bounds["move"])
		or int(current["experience"]) > 99
		or int(current["action"]) not in [Enums.ActionState.READY, Enums.ActionState.ACTED]
		or not _bounds.has_point(Vector2i(current["x"], current["y"]))
	):
		return SchemaChecks.failure("INVALID_SAVE_UNIT_STATE")
	if not current.get("attributes") is Dictionary:
		return SchemaChecks.failure("INVALID_SAVE_ATTRIBUTES")
	for stat: String in Constants.CORE_ATTRIBUTES:
		if not SchemaChecks.int_in(current["attributes"].get(stat), 0, int(bounds[stat])):
			return SchemaChecks.failure("INVALID_SAVE_ATTRIBUTES")
		current["attributes"][stat] = int(current["attributes"][stat])
	if (
		not current.get("inventory") is Array
		or current["inventory"].size() > Constants.BAG_CAPACITY
		or not validate_inventory(current["inventory"], held_ids)
		or not current.get("equippedInstanceId") is String
	):
		return SchemaChecks.failure("INVALID_SAVE_INVENTORY")
	var equipped_valid: bool = current["equippedInstanceId"].is_empty()
	for item: Dictionary in current["inventory"]:
		if item["id"] == current["equippedInstanceId"]:
			equipped_valid = _combat.can_equip(current, item)
	if not equipped_valid:
		return SchemaChecks.failure("INVALID_SAVE_EQUIPMENT")
	return {"ok": true, "unit": current}


# 校验物品数组内所有条目字段合法且全局 instanceId 无重复。
func validate_inventory(inventory: Array, ids: Dictionary) -> bool:
	for value: Variant in inventory:
		if (
			not value is Dictionary
			or not SchemaChecks.non_empty_string(value.get("id"))
			or ids.has(value["id"])
			or not SchemaChecks.positive_int(value.get("templateId"))
			or not SchemaChecks.int_in(value.get("durability"), 0, 127)
		):
			return false
		value["templateId"] = int(value["templateId"])
		value["durability"] = int(value["durability"])
		if _combat.item_definition(value["templateId"]).is_empty():
			return false
		ids[value["id"]] = true
	return true
