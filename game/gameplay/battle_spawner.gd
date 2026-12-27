# 战局初始单位生成器。
# 依据关卡 spawns 蓝图生成首回合在场与潜伏单位；对继承自上一关的正式队员直接复用成长与背包，
# 跳过无意义的随机装备空抽，临时槽位编号由 rules.json["chapterRules"] 提供。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")

const INITIAL_NOISE: Array[int] = [3, 2, 2, 2, 2, 5, 2, 0]

var _content: Dictionary
var _combat: RefCounted
var _inventory: RefCounted
var _random_source: Callable
var _definitions: Dictionary = {}
var _base_stats: Dictionary = {}
var _growth_rates: Dictionary = {}
var _map_width: int
var _map_height: int
var _stat_caps: Dictionary
var _chapter_id: String
var _battle_id: String
var _temp_start: int
var _initialization_context: Variant


# 绑定关卡投影内容、规则对象与可选的首领战力继承上下文。
func _init(
	content: Dictionary,
	combat: RefCounted,
	inventory: RefCounted,
	roll: Callable,
	initialization_context: Variant = null
) -> void:
	_content = content
	_combat = combat
	_inventory = inventory
	_random_source = roll
	_initialization_context = initialization_context
	_map_width = int(content["map"]["width"])
	_map_height = int(content["map"]["height"])
	_stat_caps = content["rules"]["statCaps"]
	_chapter_id = content["entry"]["id"]
	_battle_id = content["entry"]["battleId"]
	var temp_pool: Array = content["rules"].get("chapterRules", {}).get("temporarySourcePool", [])
	_temp_start = int(temp_pool[0]) if not temp_pool.is_empty() else 95
	for definition: Dictionary in content["units"]:
		_definitions[int(definition["id"])] = definition
	for row: Dictionary in content["rules"]["baseStats"]:
		_base_stats[int(row["id"])] = row
	for row: Dictionary in content["rules"]["growthRates"]:
		_growth_rates[int(row["id"])] = row


# 生成初始单位映射、基础定义快照、必选单位 ID 列表与部署索引映射。
func create() -> Dictionary:
	var units: Dictionary = {}
	var bindings: Dictionary = {}
	var occupied: Dictionary = {}
	var initialized: Dictionary = {}
	var required: Array[int] = []
	var next_temporary: int = _temp_start
	var inherited: Dictionary = {}
	for member: Dictionary in _content.get("inheritedParty", []):
		inherited[int(member["id"])] = member
	for index: int in range(_content["spawns"].size()):
		var spawn: Dictionary = _content["spawns"][index]
		var current: Dictionary = _definitions[int(spawn["id"])].duplicate(true)
		_normalize_int_fields(current)
		var deployment_index: int = int(spawn.get("deploymentIndex", index))
		bindings[deployment_index] = -1
		var inherited_member: Dictionary = (
			inherited.get(int(current["id"]), {}) if spawn["formal"] else {}
		)
		var point: Vector2i = _pick_spawn_cell(spawn, occupied)
		if point.x < 0:
			continue
		if spawn.get("temporary", false):
			current["id"] = next_temporary
			next_temporary += 1
		if spawn.has("deploymentIndex"):
			current["deploymentIndex"] = deployment_index
			current["temporary"] = spawn.get("temporary", false)
		current["action"] = Enums.ActionState.READY
		# 动机：继承的正式队员直接套用上一关成长与背包，不再执行被覆盖掉的随机装备抽取。
		var choices: Array = []
		if inherited_member.is_empty():
			choices = spawn["itemChoices"].duplicate()
			if spawn["randomEquipment"] and not choices.is_empty():
				var selected: int = int(_random_source.call(choices.size()))
				for choice: int in range(choices.size()):
					if choice != selected:
						choices[choice] = 0
		_initialize_unit(current, spawn, choices, point, inherited_member)
		var identity: int = int(current["id"])
		bindings[deployment_index] = identity
		units[identity] = current
		initialized[identity] = current.duplicate(true)
		if not spawn.has("deploymentRegions"):
			required.append(identity)
		occupied[point] = true
	return {
		"units": units,
		"definitions": initialized,
		"requiredIds": required,
		"bindings": bindings,
	}


func _pick_spawn_cell(spawn: Dictionary, occupied: Dictionary) -> Vector2i:
	if not spawn.has("deploymentRegions"):
		return Vector2i(int(spawn["position"][0]), int(spawn["position"][1]))
	var candidates: Array[Vector2i] = []
	for x: int in range(_map_width):
		for y: int in range(_map_height):
			var cell := Vector2i(x, y)
			if occupied.has(cell):
				continue
			for region: Array in spawn["deploymentRegions"]:
				if (
					x >= int(region[0])
					and x <= int(region[2])
					and y >= int(region[1])
					and y <= int(region[3])
				):
					candidates.append(cell)
					break
	if candidates.is_empty():
		return Vector2i(-1, -1)
	return candidates[int(_random_source.call(candidates.size()))]


func _initialize_unit(
	current: Dictionary,
	spawn: Dictionary,
	choices: Array,
	position: Vector2i,
	inherited: Dictionary = {}
) -> void:
	current["sourceId"] = int(spawn["sourceId"])
	current["formal"] = spawn["formal"]
	current["flags"] = int(spawn["flags"])
	current["policy"] = int(spawn["policy"])
	current["visible"] = spawn["visible"]
	current["level"] = int(spawn["level"])
	current["growthTemplateId"] = int(spawn["growthTemplateId"])
	current["experience"] = 0
	current["proficiency"] = 0
	current["x"] = position.x
	current["y"] = position.y
	current["inventory"] = []
	current["equippedInstanceId"] = ""
	if not inherited.is_empty():
		for field: String in [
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
			if inherited.has(field):
				current[field] = (
					inherited[field].duplicate(true)
					if inherited[field] is Dictionary or inherited[field] is Array
					else inherited[field]
				)
		return
	for template_id: Variant in choices:
		_add_initial_item(current, int(template_id))
	_add_initial_item(current, int(spawn["dropTemplateId"]))
	var values: Dictionary = _compute_initial_stats(current, spawn)
	current["attributes"] = {}
	for stat: String in Constants.STAT_ORDER:
		if stat in ["maxHp", "move"]:
			current[stat] = int(values[stat])
		else:
			current["attributes"][stat] = int(values[stat])
	current["hp"] = current["maxHp"]
	if _combat.is_named_boss(current):
		_apply_boss_scaling(current)
	_inventory.auto_equip(current)


func _compute_initial_stats(current: Dictionary, spawn: Dictionary) -> Dictionary:
	if spawn.has("explicitStats"):
		return spawn["explicitStats"].duplicate(true)
	var values: Dictionary = {}
	var base: Dictionary = _base_stats[int(spawn["baseTemplateId"])]
	var growth: Dictionary = _growth_rates[int(spawn["initialGrowthTemplateId"])]
	var initial_weapon: Dictionary = _combat.item_definition(int(spawn.get("initialWeaponId", 0)))
	for index: int in range(Constants.STAT_ORDER.size()):
		var stat: String = Constants.STAT_ORDER[index]
		var value: int = int(base[stat]) + int(float(growth[stat]) * int(current["level"]) / 100.0)
		if int(current["faction"]) != Enums.Faction.PLAYER:
			var noise: int = INITIAL_NOISE[index]
			if (
				stat == "strength"
				and int(initial_weapon.get("categoryMask", 0)) == Enums.WeaponCategory.MAGIC
			):
				noise = 0
			value += int(_random_source.call(noise + 1))
		if stat == "maxHp" and _combat.is_named_boss(current):
			value += 20
		if value < 0 or value > int(_stat_caps[stat]):
			value = int(_stat_caps[stat])
		values[stat] = value
	return values


func _apply_boss_scaling(current: Dictionary) -> void:
	for stat: String in Constants.STAT_ORDER:
		if stat == "move":
			continue
		if stat == "maxHp":
			var target: int = (
				int(_initialization_context["maxHp"])
				if _initialization_context != null
				else int(current[stat])
			)
			current[stat] = mini(
				Constants.BOSS_STAT_CAP,
				int(current[stat]) + (maxi(0, target - int(current[stat])) >> 1)
			)
		else:
			var value: int = int(current["attributes"][stat])
			var target: int = (
				int(_initialization_context["attributes"][stat])
				if _initialization_context != null
				else value
			)
			current["attributes"][stat] = mini(
				Constants.BOSS_STAT_CAP, value + (maxi(0, target - value) >> 1)
			)
	var proficiency: int = int(current["proficiency"])
	var difference: int = (
		maxi(0, int(_initialization_context["maxProficiency"]) - int(proficiency / 10))
		if _initialization_context != null
		else 0
	)
	current["proficiency"] = mini(Constants.MAX_PROFICIENCY, proficiency + (difference >> 1) * 10)


func _add_initial_item(current: Dictionary, template_id: int) -> void:
	if template_id <= 0:
		return
	(
		current["inventory"]
		. append(
			{
				"id":
				(
					"%s:%s:unit_%d:item_%d"
					% [_chapter_id, _battle_id, current["id"], current["inventory"].size()]
				),
				"templateId": template_id,
				"durability": int(_combat.item_definition(template_id)["defaultDurability"]),
			}
		)
	)


func _normalize_int_fields(current: Dictionary) -> void:
	for field: String in [
		"id",
		"faction",
		"x",
		"y",
		"classId",
		"classGroup",
		"move",
		"hp",
		"maxHp",
		"level",
		"flags",
		"equipMask",
		"sourceId",
		"dropTemplateId",
		"proficiency",
		"experience",
	]:
		current[field] = int(current[field])
