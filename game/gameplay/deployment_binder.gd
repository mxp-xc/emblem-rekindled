# 关卡部署蓝图绑定与读档部署反推模块。
# 由原 app/chapter_deployment 下沉至 gameplay 层，彻底消除 gameplay -> app 反向依赖；
# 正式队伍来源 ID 与临时槽位池均由 rules.json["chapterRules"] 驱动，去除初章范围硬编码。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const DeploymentContext = preload("res://gameplay/deployment_context.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")

const DEFAULT_TEMP_START: int = 95
const DEFAULT_TEMP_END: int = 104
const DEFAULT_FORMAL_MAX: int = 9


# 按当前世界路线、招募映射与推进步数，计算正式队伍应有的确定性招募顺序。
static func recruit_order(
	route: Array, recruits: Dictionary, world_step: int, initial_party: Array = [0]
) -> Array[int]:
	if world_step < 0 or world_step > route.size():
		return []
	var result: Array[int] = []
	for identity: Variant in initial_party:
		if not SchemaChecks.int_in(identity, 0, Constants.MAX_INT32) or int(identity) in result:
			return []
		result.append(int(identity))
	for index: int in range(world_step):
		if not SchemaChecks.int_in(route[index], 0, 127):
			return []
		var member: Variant = recruits.get(str(int(route[index])), -1)
		if not SchemaChecks.int_in(member, -1, Constants.MAX_INT32):
			return []
		if int(member) >= 0 and int(member) not in result:
			result.append(int(member))
	return result


# 在不消耗任何随机数的情况下，解析部署记录对应的角色身份、外观 profile 与 spawn 蓝图。
static func bind(
	records: Array,
	profiles: Dictionary,
	recipes: Dictionary,
	party: Array,
	options: Dictionary = {}
) -> Dictionary:
	var resolved: Dictionary = _resolve(records, party, options, recipes)
	if not resolved["ok"]:
		return resolved
	var units: Array[Dictionary] = []
	var spawns: Array[Dictionary] = []
	var bindings: Dictionary = {}
	var optional: Array[int] = []
	for descriptor: Dictionary in resolved["records"]:
		var index: int = descriptor["deploymentIndex"]
		var record: Dictionary = records[index]
		var identity: int = descriptor["id"]
		if identity < 0:
			continue
		var request: String = descriptor["recipe"]
		var profile_id: Variant = recipes.get(request)
		if not profile_id is String or not profiles.get(profile_id) is Dictionary:
			return SchemaChecks.failure(
				"MISSING_PRESENTATION_PROFILE", {"record": index, "profile": request}
			)
		var profile: Dictionary = profiles[profile_id]
		if (
			not profile.get("unit") is Dictionary
			or int(profile["unit"].get("classId", -1)) != int(descriptor["classId"])
		):
			return SchemaChecks.failure("INVALID_PRESENTATION_PROFILE", {"record": index})
		var spawn: Dictionary = _spawn(record, descriptor, options.get("chapterRules", {}))
		if record.has("deploymentRegions"):
			optional.append(identity)
		bindings[identity] = profile_id
		units.append(_prototype(profile["unit"], spawn))
		spawns.append(spawn)
	return {
		"ok": true,
		"units": units,
		"spawns": spawns,
		"slots": resolved["slots"],
		"profiles": bindings,
		"optionalIds": optional,
		"referenceIds": resolved["referenceIds"],
	}


# 从存档中的静态单位列表反推每个部署记录对应的运行时身份与当前职业（允许单位移出初始区域）。
static func infer_bindings(
	records: Array, party: Array, saved_units: Array, options: Dictionary = {}
) -> Dictionary:
	var base_options: Dictionary = {
		"promotions": options.get("promotions", {}),
		"allowEmptySlots": options.get("allowEmptySlots", false),
		"chapterRules": options.get("chapterRules", {}),
	}
	var resolved: Dictionary = _resolve(records, party, base_options)
	if not resolved["ok"]:
		return resolved
	var replaced_indices: Array = options.get("replacedIndices", [])
	var promotions: Dictionary = options.get("promotions", {})
	var temp_bounds: Vector2i = _temporary_bounds(options.get("chapterRules", {}))
	var bindings: Dictionary = {}
	var classes: Dictionary = {}
	var identities: Dictionary = {}
	for index: int in range(records.size()):
		bindings[index] = -1
	for value: Variant in saved_units:
		if not value is Dictionary or not _saved_identity_valid(value):
			return SchemaChecks.failure("INVALID_SAVED_DEPLOYMENT", {"record": -1})
		var saved: Dictionary = value
		var identity: int = int(saved["id"])
		if identities.has(identity):
			return SchemaChecks.failure("DUPLICATE_DEPLOYMENT_IDENTITY", {"record": -1})
		var candidates: Array[int] = []
		for descriptor: Dictionary in resolved["records"]:
			if (
				descriptor["deploymentIndex"] not in replaced_indices
				and _matches_saved(descriptor, saved, promotions, temp_bounds)
			):
				candidates.append(int(descriptor["deploymentIndex"]))
		if candidates.size() != 1:
			return SchemaChecks.failure("INVALID_SAVED_DEPLOYMENT", {"record": -1})
		var index: int = candidates[0]
		if bindings[index] >= 0:
			return SchemaChecks.failure("DUPLICATE_SAVED_DEPLOYMENT", {"record": index})
		if saved.has("deploymentIndex") and int(saved["deploymentIndex"]) != index:
			return SchemaChecks.failure("INVALID_SAVED_DEPLOYMENT_INDEX", {"record": index})
		bindings[index] = identity
		identities[identity] = true
		if saved["formal"] or int(saved["classId"]) != int(resolved["records"][index]["classId"]):
			classes[index] = int(saved["classId"])
	var verify_options: Dictionary = base_options.duplicate()
	verify_options["identityBindings"] = bindings
	verify_options["classBindings"] = classes
	verify_options["replacedIndices"] = replaced_indices
	var verified: Dictionary = _resolve(records, party, verify_options)
	if not verified["ok"]:
		return verified
	return {"ok": true, "bindings": bindings, "classes": classes}


static func _resolve(
	records: Array, party: Array, options: Dictionary, recipes: Dictionary = {}
) -> Dictionary:
	var identity_bindings: Dictionary = options.get("identityBindings", {})
	var class_bindings: Dictionary = options.get("classBindings", {})
	var replaced_indices: Array = options.get("replacedIndices", [])
	var promotions: Dictionary = options.get("promotions", {})
	var init_context: Variant = options.get("initializationContext", null)
	var allow_empty_slots: bool = bool(options.get("allowEmptySlots", false))
	var chapter_rules: Dictionary = options.get("chapterRules", {})
	var temp_bounds: Vector2i = _temporary_bounds(chapter_rules)
	var formal_set: Dictionary = _formal_source_set(chapter_rules)
	var boss_set: Dictionary = _boss_source_set(chapter_rules)
	var promo_counts: Dictionary = {}

	if records.is_empty() or not _party_valid(party):
		return SchemaChecks.failure("INVALID_DEPLOYMENT_PARTY", {"record": -1})
	if not DeploymentContext.is_valid(init_context):
		return SchemaChecks.failure("INVALID_DEPLOYMENT_CONTEXT", {"record": -1})
	if not identity_bindings.is_empty() and not _index_map_valid(identity_bindings, records.size()):
		return SchemaChecks.failure("INVALID_DEPLOYMENT_BINDINGS", {"record": -1})
	if not _index_map_valid(class_bindings, records.size(), false):
		return SchemaChecks.failure("INVALID_DEPLOYMENT_CLASSES", {"record": -1})
	var result: Array[Dictionary] = []
	var identities: Dictionary = {}
	var slots: Dictionary = {}
	var references: Array[int] = []
	var fixed_formal: Dictionary = {}
	var next_temporary: int = temp_bounds.x
	for index: int in range(records.size()):
		if not _record_valid(records[index], formal_set):
			return SchemaChecks.failure("INVALID_DEPLOYMENT_RECORD", {"record": index})
		var record: Dictionary = records[index]
		var descriptor: Dictionary = _identity(record, party, allow_empty_slots, formal_set)
		var is_boss: bool = _is_named_boss(record, descriptor, boss_set)
		var effective_level: int = _apply_adaptive_level(
			descriptor, record, party, init_context, is_boss
		)
		_apply_auto_promotion(
			descriptor,
			record,
			effective_level,
			init_context,
			is_boss,
			recipes,
			promo_counts,
			not identity_bindings.is_empty()
		)
		var promo_error: Dictionary = _attach_promotion_base(descriptor, record, promotions, index)
		if not promo_error.is_empty():
			return promo_error
		var slot: int = descriptor["slot"]
		if slot >= 0 and slots.has(slot):
			return SchemaChecks.failure("INVALID_DEPLOYMENT_SLOT", {"record": index})
		if slot < 0:
			references.append(int(descriptor["id"]))
			if descriptor["formal"]:
				fixed_formal[int(descriptor["id"])] = true
		var identity: int = next_temporary if descriptor["temporary"] else int(descriptor["id"])
		if not identity_bindings.is_empty():
			var supplied: Variant = _index_value(identity_bindings, index)
			if not SchemaChecks.int_in(supplied, -1, Constants.MAX_INT32):
				return SchemaChecks.failure("INVALID_DEPLOYMENT_BINDINGS", {"record": index})
			if int(supplied) == -1:
				if (
					identity != -1
					and not record.has("deploymentRegions")
					and index not in replaced_indices
				):
					return SchemaChecks.failure("MISSING_FIXED_DEPLOYMENT", {"record": index})
				identity = -1
			elif int(supplied) != identity:
				return SchemaChecks.failure("INVALID_DEPLOYMENT_BINDINGS", {"record": index})
		if identity >= 0:
			if identities.has(identity):
				return SchemaChecks.failure("DUPLICATE_DEPLOYMENT_IDENTITY", {"record": index})
			identities[identity] = true
			if descriptor["temporary"]:
				if identity > temp_bounds.y:
					return SchemaChecks.failure("TEMPORARY_DEPLOYMENT_EXHAUSTED", {"record": index})
				next_temporary += 1
		if slot >= 0:
			slots[slot] = identity
		if class_bindings.has(index) or class_bindings.has(str(index)):
			var current_class: Variant = _index_value(class_bindings, index)
			if (
				not SchemaChecks.int_in(current_class, 0, 40)
				or not _class_allowed(descriptor, int(current_class), promotions)
				or (
					descriptor["formal"]
					and slot >= 0
					and promotions.get("pairs", {}).is_empty()
					and int(current_class) != int(descriptor["classId"])
				)
			):
				return SchemaChecks.failure("INVALID_DEPLOYMENT_CLASSES", {"record": index})
			descriptor["classId"] = int(current_class)
			if descriptor["temporary"] and int(descriptor["classId"]) != int(record["classId"]):
				descriptor.erase("promotionBaseClassId")
		descriptor["id"] = identity
		descriptor["deploymentIndex"] = index
		descriptor["recipe"] = _recipe_key(
			descriptor["temporary"],
			int(descriptor["sourceId"]),
			int(descriptor["classId"]),
			int(record["faction"])
		)
		result.append(descriptor)
	for index: int in range(party.size()):
		if not slots.has(index) and fixed_formal.has(int(party[index]["id"])):
			slots[index] = int(party[index]["id"])
	if party.size() > slots.size():
		return SchemaChecks.failure("DEPLOYMENT_PARTY_EXCEEDS_SLOTS", {"record": -1})
	for slot: int in range(party.size()):
		if not slots.has(slot):
			return SchemaChecks.failure("INVALID_DEPLOYMENT_SLOT", {"record": -1})
	for slot: int in slots.keys():
		if int(slots[slot]) < 0:
			slots.erase(slot)
	return {"ok": true, "records": result, "slots": slots, "referenceIds": references}


static func _apply_adaptive_level(
	descriptor: Dictionary, record: Dictionary, party: Array, init_context: Variant, is_boss: bool
) -> int:
	var effective_level: int = int(record["level"])
	if init_context == null:
		return effective_level
	var faction: int = int(record["faction"])
	# 随机遭遇战（如 m17/m18）的 kind==0 敌军作为替补追赶本，按 clamp(L_avg - 1, 6, 16) 动态生成且不自动转职。
	if (
		int(record["kind"]) == 0
		and faction == Enums.Faction.ENEMY
		and bool(init_context.get("randomEncounter", false))
	):
		var encounter_level: int = clampi(
			int(init_context["averageLevel"]) - 1,
			DeploymentContext.ENCOUNTER_MIN_LEVEL,
			DeploymentContext.ENCOUNTER_MAX_LEVEL
		)
		descriptor["initialLevel"] = encounter_level
		descriptor["useTemplateStats"] = true
		return encounter_level
	if int(record["kind"]) != 1:
		return effective_level
	# 已在正式队伍中的继承队员保留上一关等级，不覆盖其蓝图等级。
	if descriptor["formal"] and _in_party(party, int(descriptor["id"])):
		return effective_level
	var base_class: int = int(record["classId"])
	var average_level: int = int(init_context["averageLevel"])
	var stage_level: int = int(init_context["stageLevel"])
	var enemy_level: int = clampi(
		int((average_level + stage_level) / 2), maxi(1, stage_level - 1), Constants.MAX_LEVEL
	)
	var target_level: int = average_level
	if is_boss:
		target_level = mini(Constants.MAX_LEVEL, maxi(average_level, enemy_level) + 2)
	elif faction == Enums.Faction.ENEMY:
		target_level = (
			mini(Constants.MAX_LEVEL, enemy_level + 1) if base_class % 4 != 0 else enemy_level
		)
	elif faction == Enums.Faction.ALLY:
		target_level = enemy_level
	elif descriptor["temporary"]:
		target_level = maxi(1, enemy_level - 1)
	effective_level = maxi(effective_level, target_level)
	descriptor["initialLevel"] = effective_level
	return effective_level


static func _apply_auto_promotion(
	descriptor: Dictionary,
	record: Dictionary,
	effective_level: int,
	init_context: Variant,
	is_boss: bool,
	recipes: Dictionary,
	promo_counts: Dictionary,
	restoring_snapshot: bool = false
) -> void:
	# 我方正式成员绝不自动转职，仅通过正常升级/纹章转职。
	if descriptor["formal"] or int(record["kind"]) != 1:
		return
	var faction: int = int(record["faction"])
	var base_class: int = int(record["classId"])
	var allow_auto_base: bool = (
		(
			faction != Enums.Faction.PLAYER
			or descriptor["temporary"]
			or record.get("autoPromote", false) == true
		)
		and record.get("autoPromote", true) != false
	)
	if allow_auto_base and base_class % 4 == 0 and base_class < 40:
		descriptor["automaticClassBase"] = base_class
	# 战中读档重建（identity_bindings 非空）完全由 class_bindings 还原存档职业，不重新触发开局自动转职。
	if restoring_snapshot or base_class % 4 != 0 or base_class >= 40:
		return
	# infer_bindings 战中读档反推不传 recipes（为空），此处必须严格判定 recipes.has 避免漏记转职 classes。
	var promoted_recipe: String = _recipe_key(
		descriptor["temporary"], int(descriptor["sourceId"]), base_class + 1, faction
	)
	var can_promote: bool = recipes.has(promoted_recipe)
	# 自动转职优先级：1. 显式 autoPromote；2. 具名 Boss 默认必转；3. 空槽位临时部队 / 路人敌友军三档混编。
	if record.has("autoPromote"):
		if bool(record["autoPromote"]) and can_promote:
			descriptor["classId"] = base_class + 1
		return
	if not can_promote:
		return
	if is_boss:
		descriptor["classId"] = base_class + 1
		return
	if init_context == null:
		return
	if descriptor["temporary"]:
		if effective_level >= 12:
			descriptor["classId"] = base_class + 1
		return
	if faction == Enums.Faction.PLAYER:
		return
	var candidate_index: int = int(promo_counts.get(faction, 0))
	promo_counts[faction] = candidate_index + 1
	if _should_promote_generic(effective_level, candidate_index):
		descriptor["classId"] = base_class + 1


# 路人敌友军确定性三档混编转职：<=10 不转，11~12 每 3 转 1，13~14 每 2 转 1，>=15 每 3 转 2。
static func _should_promote_generic(level: int, candidate_index: int) -> bool:
	if level <= 10:
		return false
	if level <= 12:
		return candidate_index % 3 == 2
	if level <= 14:
		return candidate_index % 2 == 1
	return candidate_index % 3 != 0


static func _recipe_key(temporary: bool, source_id: int, class_id: int, faction: int) -> String:
	return (
		"%s_%d_job_%d_faction_%d"
		% ["slot" if temporary else "source", source_id, class_id, faction]
	)


static func _in_party(party: Array, identity: int) -> bool:
	for member: Dictionary in party:
		if int(member["id"]) == identity:
			return true
	return false


static func _is_named_boss(
	record: Dictionary, descriptor: Dictionary, boss_set: Dictionary
) -> bool:
	if int(record["faction"]) != Enums.Faction.ENEMY:
		return false
	if record.get("isBoss", false) == true:
		return true
	return boss_set.has(int(descriptor["sourceId"])) or boss_set.has(int(descriptor["id"]))


static func _attach_promotion_base(
	descriptor: Dictionary, record: Dictionary, promotions: Dictionary, index: int
) -> Dictionary:
	var pairs: Dictionary = promotions.get("pairs", {})
	var bases: Dictionary = promotions.get("bases", {})
	if descriptor["formal"] and not pairs.is_empty():
		if (
			(descriptor["slot"] >= 0 and descriptor["sourceId"] != descriptor["id"])
			or not bases.has(int(descriptor["sourceId"]))
		):
			return SchemaChecks.failure("INVALID_PROMOTION_SOURCE", {"record": index})
		descriptor["promotionBaseClassId"] = bases[int(descriptor["sourceId"])]
	elif (
		descriptor["temporary"]
		and int(descriptor["classId"]) == int(record["classId"])
		and pairs.has(int(record["classId"]))
	):
		descriptor["promotionBaseClassId"] = int(record["classId"])
	if not _class_allowed(descriptor, int(descriptor["classId"]), promotions):
		return SchemaChecks.failure("INVALID_DEPLOYMENT_CLASSES", {"record": index})
	return {}


static func _identity(
	record: Dictionary, party: Array, allow_empty_slots: bool, formal_set: Dictionary
) -> Dictionary:
	var source: int = int(record["sourceId"])
	var identity: int = int(record.get("id", source))
	var class_id: int = int(record["classId"])
	var slot: int = int(record.get("deploymentSlot", -1))
	var temporary: bool = slot >= party.size() and slot >= 0
	if temporary and allow_empty_slots:
		identity = -1
		temporary = false
	elif slot >= 0 and not temporary:
		identity = int(party[slot]["id"])
		source = int(party[slot].get("sourceId", identity))
		class_id = int(party[slot]["classId"])
	elif slot < 0 and int(record["faction"]) == Enums.Faction.PLAYER:
		for member: Dictionary in party:
			if int(member["id"]) == identity:
				class_id = int(member["classId"])
				break
	var is_formal_source: bool = (
		formal_set.has(source) if not formal_set.is_empty() else source <= DEFAULT_FORMAL_MAX
	)
	var default_formal: bool = (
		int(record["faction"]) == Enums.Faction.PLAYER and not temporary and is_formal_source
	)
	return {
		"id": identity,
		"sourceId": source,
		"classId": class_id,
		"faction": int(record["faction"]),
		"slot": slot,
		"temporary": temporary,
		"formal":
		(
			false
			if identity < 0
			else (
				true if slot >= 0 and not temporary else bool(record.get("formal", default_formal))
			)
		),
	}


static func _spawn(
	record: Dictionary, descriptor: Dictionary, chapter_rules: Dictionary
) -> Dictionary:
	var spawn: Dictionary = record.duplicate(true)
	spawn.erase("kind")
	for key: String in ["id", "sourceId", "classId", "formal", "temporary", "deploymentIndex"]:
		spawn[key] = descriptor[key]
	if descriptor.has("initialLevel"):
		spawn["level"] = descriptor["initialLevel"]
	if descriptor.has("promotionBaseClassId"):
		spawn["promotionBaseClassId"] = descriptor["promotionBaseClassId"]
	spawn["visible"] = (int(record["flags"]) & Enums.UnitFlag.HIDDEN) == 0
	spawn["policy"] = 0 if int(record["faction"]) == Enums.Faction.PLAYER else int(record["policy"])
	var class_id: int = int(descriptor["classId"])
	var source_id: int = int(descriptor["sourceId"])
	var formal_set: Dictionary = _formal_source_set(chapter_rules)
	var is_formal_source: bool = (
		formal_set.has(source_id) if not formal_set.is_empty() else source_id <= DEFAULT_FORMAL_MAX
	)
	spawn["growthTemplateId"] = int(
		record.get(
			"growthTemplateId", source_id if descriptor["formal"] else 10 + int(class_id / 4)
		)
	)
	if (
		int(record["kind"]) == 1
		or descriptor.get("useTemplateStats", false)
		or (descriptor["slot"] >= 0 and not descriptor["temporary"])
	):
		spawn.erase("explicitStats")
		# 自动转职后的空槽位临时部队改用高阶职业模板（10 + class_id），避免沿用初阶角色基础属性与移动力。
		var use_formal_base: bool = (
			is_formal_source
			and not descriptor.get("useTemplateStats", false)
			and not (descriptor["temporary"] and class_id != int(record["classId"]))
		)
		spawn["baseTemplateId"] = int(
			record.get("baseTemplateId", source_id if use_formal_base else 10 + class_id)
		)
		spawn["initialGrowthTemplateId"] = int(
			record.get(
				"initialGrowthTemplateId", source_id if use_formal_base else 10 + int(class_id / 4)
			)
		)
	if record.has("deploymentRegions"):
		spawn["position"] = [record["deploymentRegions"][0][0], record["deploymentRegions"][0][1]]
	return spawn


static func _prototype(profile: Dictionary, spawn: Dictionary) -> Dictionary:
	var unit: Dictionary = profile.duplicate(true)
	unit.merge(spawn, true)
	for key: String in [
		"itemChoices", "randomEquipment", "position", "deploymentRegions", "explicitStats"
	]:
		unit.erase(key)
	(
		unit
		. merge(
			{
				"visible": spawn["visible"] and not spawn.has("deploymentRegions"),
				"x": int(spawn["position"][0]),
				"y": int(spawn["position"][1]),
				"hp": 1,
				"maxHp": 1,
				"move": 0,
				"experience": 0,
				"proficiency": 0,
				"action": Enums.ActionState.READY,
				"attributes":
				{"strength": 0, "skill": 0, "speed": 0, "defense": 0, "magic": 0, "luck": 0},
				"inventory": [],
				"equippedInstanceId": "",
			},
			true
		)
	)
	if spawn.has("explicitStats"):
		unit["attributes"] = spawn["explicitStats"].duplicate(true)
		for field: String in ["maxHp", "move"]:
			unit[field] = int(unit["attributes"][field])
			unit["attributes"].erase(field)
		unit["hp"] = unit["maxHp"]
	return unit


static func _record_valid(value: Variant, formal_set: Dictionary) -> bool:
	if not value is Dictionary:
		return false
	var record: Dictionary = value
	if (
		not SchemaChecks.int_in(record.get("kind"), 0, 1)
		or not SchemaChecks.int_in(record.get("sourceId"), 0, 255)
		or not SchemaChecks.int_in(record.get("classId"), 0, 40)
		or not SchemaChecks.int_in(record.get("faction"), 0, 2)
		or not SchemaChecks.int_in(record.get("level"), 1, Constants.MAX_LEVEL)
		or not SchemaChecks.int_in(record.get("flags"), 0, 255)
		or not SchemaChecks.int_in(record.get("policy"), 0, 255)
		or not record.get("randomEquipment") is bool
		or not SchemaChecks.int_in(record.get("dropTemplateId"), 0, Constants.MAX_INT32)
		or not record.get("itemChoices") is Array
		or record["itemChoices"].size() != 3
	):
		return false
	for field: String in ["id", "growthTemplateId", "baseTemplateId", "initialGrowthTemplateId"]:
		if record.has(field) and not SchemaChecks.int_in(record[field], 0, Constants.MAX_INT32):
			return false
	if (
		record.has("formal")
		and (
			not record["formal"] is bool
			or (record["formal"] and int(record["faction"]) != Enums.Faction.PLAYER)
		)
	):
		return false
	if record.has("autoPromote") and not record["autoPromote"] is bool:
		return false
	if record.has("isBoss") and not record["isBoss"] is bool:
		return false
	for item: Variant in record["itemChoices"]:
		if not SchemaChecks.int_in(item, 0, Constants.MAX_INT32):
			return false
	var max_slot: int = maxi(DEFAULT_FORMAL_MAX, formal_set.size() - 1)
	if record.has("deploymentSlot"):
		if (
			not SchemaChecks.int_in(record["deploymentSlot"], 0, max_slot)
			or int(record["faction"]) != Enums.Faction.PLAYER
			or int(record["deploymentSlot"]) != int(record["sourceId"])
			or (int(record["policy"]) & Enums.AiPolicy.AGGRESSIVE_NEAR) == 0
			or record.get("formal", false)
		):
			return false
	elif (
		int(record["faction"]) == Enums.Faction.PLAYER
		and (int(record["policy"]) & Enums.AiPolicy.AGGRESSIVE_NEAR) != 0
	):
		return false
	if int(record["kind"]) == 0:
		if not record.get("explicitStats") is Dictionary:
			return false
		for field: String in Constants.STAT_ORDER:
			if not SchemaChecks.int_in(record["explicitStats"].get(field), 0, 32767):
				return false
		if int(record["explicitStats"]["maxHp"]) < 1:
			return false
	if record.has("deploymentRegions"):
		if record.has("position") or not record["deploymentRegions"] is Array:
			return false
		if record["deploymentRegions"].is_empty():
			return false
		for region: Variant in record["deploymentRegions"]:
			if not region is Array or region.size() != 4:
				return false
			for coordinate: Variant in region:
				if not SchemaChecks.int_in(coordinate, 0, 32767):
					return false
			if int(region[0]) > int(region[2]) or int(region[1]) > int(region[3]):
				return false
		return true
	var point: Variant = record.get("position")
	return (
		point is Array
		and point.size() == 2
		and SchemaChecks.int_in(point[0], 0, 32767)
		and SchemaChecks.int_in(point[1], 0, 32767)
	)


static func _party_valid(party: Array) -> bool:
	var identities: Dictionary = {}
	for member: Variant in party:
		if (
			not member is Dictionary
			or not SchemaChecks.int_in(member.get("id"), 0, Constants.MAX_INT32)
			or not SchemaChecks.int_in(member.get("classId"), 0, 40)
			or not SchemaChecks.int_in(member.get("sourceId", member.get("id")), 0, 255)
			or (member.has("formal") and member["formal"] != true)
			or (member.has("faction") and int(member["faction"]) != Enums.Faction.PLAYER)
			or identities.has(int(member["id"]))
		):
			return false
		identities[int(member["id"])] = true
	return true


static func _saved_identity_valid(saved: Dictionary) -> bool:
	return (
		SchemaChecks.int_in(saved.get("id"), 0, Constants.MAX_INT32)
		and SchemaChecks.int_in(saved.get("sourceId"), 0, 255)
		and SchemaChecks.int_in(saved.get("classId"), 0, 40)
		and SchemaChecks.int_in(saved.get("faction"), 0, 2)
		and saved.get("formal") is bool
		and (not saved.has("temporary") or saved["temporary"] is bool)
		and (not saved.has("deploymentSlot") or SchemaChecks.int_in(saved["deploymentSlot"], 0, 31))
		and (
			not saved.has("deploymentIndex")
			or SchemaChecks.int_in(saved["deploymentIndex"], 0, 32767)
		)
	)


static func _matches_saved(
	descriptor: Dictionary, saved: Dictionary, promotions: Dictionary, temp_bounds: Vector2i
) -> bool:
	var identity_matches: bool = (
		SchemaChecks.int_in(saved["id"], temp_bounds.x, temp_bounds.y)
		if descriptor["temporary"]
		else int(descriptor["id"]) == int(saved["id"])
	)
	return (
		identity_matches
		and int(descriptor["sourceId"]) == int(saved["sourceId"])
		and int(descriptor["faction"]) == int(saved["faction"])
		and descriptor["formal"] == saved["formal"]
		and _class_allowed(descriptor, int(saved["classId"]), promotions)
		and (not saved.has("temporary") or saved["temporary"] == descriptor["temporary"])
		and (not saved.has("deploymentSlot") or int(saved["deploymentSlot"]) == descriptor["slot"])
	)


static func _class_allowed(descriptor: Dictionary, current: int, promotions: Dictionary) -> bool:
	if descriptor.has("automaticClassBase"):
		var automatic_base: int = int(descriptor["automaticClassBase"])
		return (
			current == automatic_base or (automatic_base % 4 == 0 and current == automatic_base + 1)
		)
	if descriptor.has("promotionBaseClassId"):
		var base: int = int(descriptor["promotionBaseClassId"])
		return current == base or current == int(promotions.get("pairs", {}).get(base, -1))
	return (
		(descriptor["formal"] and promotions.get("pairs", {}).is_empty())
		or current == int(descriptor["classId"])
	)


# 从章级 rules.json 解析临时部署槽位身份上下界（默认 [95, 104]）。
static func temporary_pool_bounds(rules: Dictionary) -> Vector2i:
	return _temporary_bounds(rules.get("chapterRules", {}))


static func _temporary_bounds(chapter_rules: Dictionary) -> Vector2i:
	var pool: Array = chapter_rules.get("temporarySourcePool", [])
	if pool.is_empty():
		return Vector2i(DEFAULT_TEMP_START, DEFAULT_TEMP_END)
	return Vector2i(int(pool[0]), int(pool[-1]))


static func _formal_source_set(chapter_rules: Dictionary) -> Dictionary:
	var result: Dictionary = {}
	for value: Variant in chapter_rules.get("formalSourceIds", []):
		result[int(value)] = true
	return result


static func _boss_source_set(chapter_rules: Dictionary) -> Dictionary:
	var result: Dictionary = {}
	for value: Variant in chapter_rules.get("namedBossSourceIds", []):
		result[int(value)] = true
	return result


static func _index_map_valid(values: Dictionary, size: int, complete: bool = true) -> bool:
	var indices: Dictionary = {}
	for key: Variant in values:
		var index: int = -1
		if key is String and key.is_valid_int():
			index = key.to_int()
		elif SchemaChecks.int_in(key, 0, size - 1):
			index = int(key)
		if index < 0 or index >= size or indices.has(index):
			return false
		indices[index] = true
	return not complete or values.size() == size


static func _index_value(values: Dictionary, index: int) -> Variant:
	return values.get(index, values.get(str(index)))
