# 召唤之杖魔物召唤生成与存档绑定校验模块。
# 使用纯领域契约 content["summonCatalog"]（不再窥探 _library 或 _textureOverrides 私有字段）。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Spawner = preload("res://gameplay/battle_spawner.gd")

const CLASS_POOL: Array[int] = [28, 28, 28, 29, 32, 32, 32, 33, 36, 36, 36, 37]

var _content: Dictionary
var _battle_map: RefCounted
var _combat: RefCounted
var _inventory: RefCounted
var _roll: Callable


# 绑定关卡投影内容、共享 BattleMap、规则服务与随机源。
func _init(
	content: Dictionary,
	battle_map: RefCounted,
	combat: RefCounted,
	inventory: RefCounted,
	roll: Callable
) -> void:
	_content = content
	_battle_map = battle_map
	_combat = combat
	_inventory = inventory
	_roll = roll


# 纯查询：检查施法者阵营召唤池是否未满，以及相邻四格是否存在可用落点。
static func placement(actor: Dictionary, units: Array, battle_map: RefCounted) -> Dictionary:
	var first: int = 70 if int(actor["faction"]) == Enums.Faction.ENEMY else 20
	var identity: int = -1
	var by_id: Dictionary = {}
	var occupied: Dictionary = {}
	for current: Dictionary in units:
		by_id[int(current["id"])] = current
		if current["visible"]:
			occupied[Vector2i(int(current["x"]), int(current["y"]))] = true
	for candidate: int in range(first, first + 10):
		if (
			not by_id.has(candidate)
			or (not by_id[candidate]["visible"] and int(by_id[candidate]["hp"]) <= 0)
		):
			identity = candidate
			break
	if identity < 0:
		return SchemaChecks.failure("SUMMON_POOL_FULL")
	var origin := Vector2i(int(actor["x"]), int(actor["y"]))
	for offset: Vector2i in Constants.SPAWN_NEIGHBORS:
		var cell: Vector2i = origin + offset
		if battle_map.inside(cell) and not occupied.has(cell):
			return {"ok": true, "unitId": identity, "from": origin, "to": cell}
	return SchemaChecks.failure("NO_SUMMON_SPACE")


# 在相邻空位生成新的魔物召唤单位，并分配唯一物品实例 ID 与召唤绑定元数据。
func birth(
	actor: Dictionary,
	units: Array,
	warehouse: Array,
	summon_state: Dictionary,
	after_clone_generation: int = 0
) -> Dictionary:
	var chosen: Dictionary = placement(actor, units, _battle_map)
	if not chosen["ok"]:
		return chosen
	var generation: int = int(summon_state.get("nextGeneration", 1))
	var level: int = maxi(1, int(actor["level"]) - 2 + int(_roll.call(5)))
	var job: int = CLASS_POOL[int(_roll.call(CLASS_POOL.size()))]
	if level >= 10:
		job = int(job / 4) * 4 + 1
	var faction: int = (
		Enums.Faction.ALLY
		if int(actor["faction"]) == Enums.Faction.PLAYER
		else int(actor["faction"])
	)
	var binding: Dictionary = {
		"unitId": chosen["unitId"],
		"generation": generation,
		"classId": job,
		"faction": faction,
		"afterCloneGeneration": after_clone_generation,
	}
	var summon_catalog: Dictionary = _content.get("summonCatalog", {})
	var family: Dictionary = blueprint(
		summon_catalog.get("registry", {}), summon_catalog.get("profiles", {}), binding
	)
	if not family["ok"]:
		return family
	var group: int = int(job / 4)
	var weapon: int = (
		29
		if group == Enums.ClassGroup.GOLEM
		else (30 if group == Enums.ClassGroup.GARGOYLE else 40 + int(_roll.call(6)))
	)
	var unit: Dictionary = family["unit"]
	var spawn: Dictionary = {
		"id": chosen["unitId"],
		"sourceId": chosen["unitId"],
		"classId": job,
		"faction": faction,
		"formal": false,
		"flags": 0,
		"policy": 0,
		"visible": true,
		"level": level,
		"growthTemplateId": 10 + group,
		"baseTemplateId": 10 + job,
		"initialGrowthTemplateId": 10 + group,
		"initialWeaponId": weapon,
		"randomEquipment": false,
		"itemChoices": [weapon],
		"dropTemplateId": 0,
		"position": [chosen["to"].x, chosen["to"].y],
	}
	var spawn_content: Dictionary = _content.duplicate()
	spawn_content["units"] = [unit]
	spawn_content["spawns"] = [spawn]
	var initialized: Dictionary = Spawner.new(spawn_content, _combat, _inventory, _roll).create()
	unit = initialized["units"][int(chosen["unitId"])]
	var held_ids: Dictionary = {}
	for current: Dictionary in units:
		for held: Dictionary in current["inventory"]:
			held_ids[held["id"]] = true
	for held: Dictionary in warehouse:
		held_ids[held["id"]] = true
	for index: int in range(unit["inventory"].size()):
		var held: Dictionary = unit["inventory"][index]
		var previous: String = held["id"]
		var candidate: String = (
			"%s:%s:summon_%d:item_%d"
			% [_content["entry"]["id"], _content["entry"]["battleId"], generation, index]
		)
		var fresh: String = candidate
		var suffix: int = 1
		while held_ids.has(fresh):
			fresh = "%s:%d" % [candidate, suffix]
			suffix += 1
		held["id"] = fresh
		if unit["equippedInstanceId"] == previous:
			unit["equippedInstanceId"] = fresh
		held_ids[fresh] = true
	return {
		"ok": true,
		"unit": unit,
		"binding": binding,
		"from": chosen["from"],
		"to": chosen["to"],
	}


# 根据召唤外观注册表与 profiles 构造指定召唤绑定的单位原型。
static func blueprint(
	registry: Dictionary, profiles: Dictionary, binding: Dictionary
) -> Dictionary:
	var identity: int = int(binding.get("unitId", -1))
	var faction: int = int(binding.get("faction", -1))
	var job: int = int(binding.get("classId", -1))
	var key: String = _profile_key(registry, faction, job, identity)
	if key.is_empty() or not profiles.get(key) is Dictionary:
		return SchemaChecks.failure("MISSING_SUMMON_PROFILE")
	var source: Variant = profiles[key].get("unit")
	if (
		not source is Dictionary
		or int(source.get("classId", -1)) != job
		or int(source.get("faction", -1)) != faction
	):
		return SchemaChecks.failure("INVALID_SUMMON_PROFILE")
	var actor: Dictionary = source.duplicate(true)
	for field: String in ["deploymentIndex", "deploymentSlot", "temporary"]:
		actor.erase(field)
	(
		actor
		. merge(
			{
				"id": identity,
				"sourceId": identity,
				"faction": faction,
				"formal": false,
				"summoned": true,
				"flags": 0,
				"policy": 0,
				"dropTemplateId": 0,
				"visible": false,
				"growthTemplateId": int(source.get("growthTemplateId", 10 + int(job / 4))),
				"level": 1,
				"hp": 1,
				"maxHp": 1,
				"move": 0,
				"experience": 0,
				"proficiency": 0,
				"action": Enums.ActionState.READY,
				"x": 0,
				"y": 0,
				"attributes":
				{"strength": 0, "skill": 0, "speed": 0, "defense": 0, "magic": 0, "luck": 0},
				"inventory": [],
				"equippedInstanceId": "",
			},
			true
		)
	)
	return {"ok": true, "unit": actor, "profile": key}


# 校验存档中的 summonState 与 cloneState 锚点顺序一致性。
static func saved_bindings(registry: Dictionary, records: Array, state: Dictionary) -> Dictionary:
	if not state.get("units") is Array:
		return SchemaChecks.failure("INVALID_SUMMON_SAVE")
	var current: Dictionary = current_bindings(
		registry, records, state["units"], state.get("summonState", {})
	)
	if not current["ok"] or current["bindings"].is_empty():
		return current
	var clones: Variant = state.get("cloneState", {})
	if (
		not clones is Dictionary
		or not SchemaChecks.int_in(clones.get("nextGeneration", 1), 1, Constants.MAX_INT32)
	):
		return SchemaChecks.failure("INVALID_SUMMON_ANCHOR")
	for binding: Dictionary in current["bindings"]:
		if int(binding["afterCloneGeneration"]) >= int(clones.get("nextGeneration", 1)):
			return SchemaChecks.failure("INVALID_SUMMON_ANCHOR")
	return current


# 从单位列表中拆离动态召唤体，返回静态单位集、有序召唤绑定及被替换的部署索引。
static func current_bindings(
	registry: Dictionary, records: Array, units: Array, summon_state: Variant
) -> Dictionary:
	var result: Dictionary = {
		"ok": true,
		"staticUnits": units.duplicate(true),
		"bindings": [],
		"nextGeneration": 1,
		"replacedIndices": [],
	}
	if summon_state == null or summon_state == {}:
		for actor: Variant in units:
			if actor is Dictionary and actor.get("summoned", false) == true:
				return SchemaChecks.failure("UNDECLARED_SUMMON_ACTOR")
		return result
	if (
		not summon_state is Dictionary
		or summon_state.size() != 2
		or not SchemaChecks.int_in(summon_state.get("nextGeneration"), 1, Constants.MAX_INT32)
		or not summon_state.get("bindings") is Array
	):
		return SchemaChecks.failure("INVALID_SUMMON_STATE")
	var actors: Dictionary = {}
	for value: Variant in units:
		if (
			not value is Dictionary
			or not SchemaChecks.int_in(value.get("id"), 0, Constants.MAX_INT32)
		):
			return SchemaChecks.failure("INVALID_SUMMON_ACTOR")
		var identity: int = int(value["id"])
		if actors.has(identity):
			return SchemaChecks.failure("INVALID_SUMMON_ACTOR")
		actors[identity] = value
	var dynamic: Dictionary = {}
	var generations: Dictionary = {}
	var bindings: Array[Dictionary] = []
	var highest: int = 0
	for value: Variant in summon_state["bindings"]:
		if (
			not value is Dictionary
			or value.size() != 5
			or not SchemaChecks.int_in(value.get("unitId"), 20, 79)
			or not SchemaChecks.int_in(value.get("generation"), 1, Constants.MAX_INT32 - 1)
			or not SchemaChecks.int_in(
				value.get("afterCloneGeneration"), 0, Constants.MAX_INT32 - 1
			)
			or not SchemaChecks.int_in(value.get("classId"), 0, 40)
			or not SchemaChecks.int_in(value.get("faction"), 1, 2)
		):
			return SchemaChecks.failure("INVALID_SUMMON_BINDING")
		var identity: int = int(value["unitId"])
		var generation: int = int(value["generation"])
		var job: int = int(value["classId"])
		var faction: int = int(value["faction"])
		var first: int = 70 if faction == Enums.Faction.ENEMY else 20
		if identity < first or identity > first + 9:
			return SchemaChecks.failure("INVALID_SUMMON_BINDING")
		var key: String = _profile_key(registry, faction, job, identity)
		if key.is_empty():
			return SchemaChecks.failure("MISSING_SUMMON_PROFILE")
		if dynamic.has(identity) or generations.has(generation) or not actors.has(identity):
			return SchemaChecks.failure("INVALID_SUMMON_BINDING")
		var actor: Dictionary = actors[identity]
		if (
			int(actor.get("sourceId", -1)) != identity
			or int(actor.get("classId", -1)) != job
			or int(actor.get("faction", -1)) != faction
			or actor.get("formal") != false
			or int(actor.get("dropTemplateId", -1)) != 0
			or int(actor.get("policy", -1)) != 0
			or actor.has("deploymentIndex")
			or actor.has("deploymentSlot")
			or actor.has("temporary")
		):
			return SchemaChecks.failure("INVALID_SUMMON_ACTOR")
		dynamic[identity] = true
		generations[generation] = true
		highest = maxi(highest, generation)
		(
			bindings
			. append(
				{
					"unitId": identity,
					"generation": generation,
					"classId": job,
					"faction": faction,
					"afterCloneGeneration": int(value["afterCloneGeneration"]),
				}
			)
		)
	if int(summon_state["nextGeneration"]) != highest + 1:
		return SchemaChecks.failure("INVALID_SUMMON_GENERATION")
	bindings.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			return int(a["generation"]) < int(b["generation"])
	)
	var previous_anchor: int = 0
	for binding: Dictionary in bindings:
		if int(binding["afterCloneGeneration"]) < previous_anchor:
			return SchemaChecks.failure("INVALID_SUMMON_ANCHOR")
		previous_anchor = int(binding["afterCloneGeneration"])
	var static_units: Array[Dictionary] = []
	for actor: Dictionary in units:
		if not dynamic.has(int(actor["id"])):
			if actor.get("summoned", false) == true:
				return SchemaChecks.failure("UNDECLARED_SUMMON_ACTOR")
			static_units.append(actor.duplicate(true))
	var replaced: Array[int] = []
	for index: int in range(records.size()):
		var record: Dictionary = records[index]
		if (
			not record.has("deploymentSlot")
			and dynamic.has(int(record.get("id", record["sourceId"])))
		):
			replaced.append(index)
	return {
		"ok": true,
		"staticUnits": static_units,
		"bindings": bindings,
		"nextGeneration": highest + 1,
		"replacedIndices": replaced,
	}


static func _profile_key(registry: Dictionary, faction: int, job: int, identity: int) -> String:
	var side: Variant = registry.get(str(faction))
	if not side is Dictionary:
		return ""
	var family: Variant = side.get(str(job))
	if not family is Dictionary:
		return ""
	var key: Variant = family.get(str(identity))
	return key if key is String else ""
