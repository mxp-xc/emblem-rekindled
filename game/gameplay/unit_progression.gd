# 职业晋升与属性上限校验模块。
# 合并原 app/chapter_promotions 与 gameplay/unit_progression，消除跨层耦合；
# 纯领域计算，不感知纹理或动画资源。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")

var _promotions: Array
var _jobs: Dictionary = {}
var _caps: Dictionary
var _named_boss_ids: Dictionary = {}


# 依据 rules.json 初始化晋升表、职业定义与默认属性上限。
func _init(rules: Dictionary) -> void:
	_promotions = rules.get("promotions", [])
	_caps = rules["statCaps"]
	for job: Dictionary in rules["jobTemplates"]:
		_jobs[int(job["id"])] = job
	for boss_id: Variant in rules.get("chapterRules", {}).get("namedBossSourceIds", []):
		_named_boss_ids[int(boss_id)] = true


# 校验章节晋升规则与正式队伍基础职业映射，供部署绑定与读档验证使用。
static func promotion_context(rules: Dictionary, profiles: Dictionary) -> Dictionary:
	var pairs: Dictionary = {}
	var targets: Dictionary = {}
	var definitions: Variant = rules.get("promotions", [])
	if not definitions is Array:
		return SchemaChecks.failure("INVALID_PROMOTION_RULES")
	for value: Variant in definitions:
		if not value is Dictionary:
			return SchemaChecks.failure("INVALID_PROMOTION_RULES")
		var row: Dictionary = value
		if (
			not SchemaChecks.int_in(row.get("fromClassId"), 0, 40)
			or not SchemaChecks.int_in(row.get("toClassId"), 0, 40)
			or not SchemaChecks.int_in(row.get("minimumLevel"), 1, Constants.MAX_LEVEL)
			or int(row["fromClassId"]) % 4 != 0
			or int(row["toClassId"]) != int(row["fromClassId"]) + 1
			or pairs.has(int(row["fromClassId"]))
			or targets.has(int(row["toClassId"]))
			or not row.get("gains") is Dictionary
			or row["gains"].size() != Constants.STAT_ORDER.size()
		):
			return SchemaChecks.failure("INVALID_PROMOTION_RULES")
		for stat: String in Constants.STAT_ORDER:
			if not SchemaChecks.nonnegative_int(row["gains"].get(stat)):
				return SchemaChecks.failure("INVALID_PROMOTION_RULES")
		pairs[int(row["fromClassId"])] = int(row["toClassId"])
		targets[int(row["toClassId"])] = true
	var formal_ids: Dictionary = {}
	for source_id: Variant in rules.get("chapterRules", {}).get("formalSourceIds", []):
		formal_ids[int(source_id)] = true
	var bases: Dictionary = {}
	for value: Variant in profiles.values():
		if not value is Dictionary or not value.get("unit") is Dictionary:
			continue
		var unit: Dictionary = value["unit"]
		if (
			unit.get("formal") != true
			or int(unit.get("faction", -1)) != Enums.Faction.PLAYER
			or not SchemaChecks.is_int(unit.get("sourceId"))
			or not SchemaChecks.is_int(unit.get("classId"))
			or not pairs.has(int(unit["classId"]))
		):
			continue
		var source: int = int(unit["sourceId"])
		if not formal_ids.is_empty() and not formal_ids.has(source):
			continue
		var class_id: int = int(unit["classId"])
		if bases.has(source) and int(bases[source]) != class_id:
			return SchemaChecks.failure("AMBIGUOUS_PROMOTION_SOURCE")
		bases[source] = class_id
	return {"ok": true, "pairs": pairs, "bases": bases}


# 查询源职业 ID 对应的晋升规则；不可晋升时返回空字典。
func definition(class_id: int) -> Dictionary:
	for promotion: Dictionary in _promotions:
		if int(promotion["fromClassId"]) == class_id:
			return promotion
	return {}


# 判断单位当前是否满足转职条件（automatic=true 仅在刚好升至门槛等级时自动触发）。
func eligible(actor: Dictionary, automatic: bool = false) -> bool:
	var promotion: Dictionary = definition(int(actor["classId"]))
	return (
		int(actor["faction"]) == Enums.Faction.PLAYER
		and not promotion.is_empty()
		and (
			int(actor["level"]) == int(promotion["minimumLevel"])
			if automatic
			else int(actor["level"]) >= int(promotion["minimumLevel"])
		)
	)


# 计算单位在指定职业下的合法属性上限（考虑具名首领继承上限与已转职额外增益）。
func bounds(blueprint: Dictionary, class_id: int) -> Dictionary:
	var caps: Dictionary = _caps.duplicate(true)
	var unit_id: int = int(blueprint.get("id", -1))
	var source_id: int = int(blueprint.get("sourceId", unit_id))
	if (
		int(blueprint.get("faction", -1)) == Enums.Faction.ENEMY
		and (
			_named_boss_ids.has(unit_id)
			or _named_boss_ids.has(source_id)
			or blueprint.get("bossInheritedStats", false)
		)
	):
		for stat: String in Constants.CORE_ATTRIBUTES:
			caps[stat] = Constants.BOSS_STAT_CAP
		caps["maxHp"] = Constants.BOSS_STAT_CAP
		return caps
	if (
		int(blueprint.get("faction", -1)) != Enums.Faction.PLAYER
		or not blueprint.has("promotionBaseClassId")
	):
		return caps
	var promotion: Dictionary = definition(int(blueprint["promotionBaseClassId"]))
	if promotion.is_empty() or int(promotion["toClassId"]) != class_id:
		return caps
	for stat: String in promotion["gains"]:
		caps[stat] = int(caps[stat]) + int(promotion["gains"][stat])
	return caps


# 执行单位晋升：切换职业与装备掩码、叠加转职成长并清理不再兼容的当前装备。
func apply(actor: Dictionary, combat: RefCounted) -> Dictionary:
	if not eligible(actor):
		return SchemaChecks.failure("PROMOTION_NOT_ALLOWED")
	var promotion: Dictionary = definition(int(actor["classId"]))
	var next_class: int = int(promotion["toClassId"])
	if not _jobs.has(next_class):
		return SchemaChecks.failure("PROMOTION_CLASS_UNAVAILABLE")
	var before: Dictionary = actor.duplicate(true)
	var job: Dictionary = _jobs[next_class]
	actor["classId"] = next_class
	actor["classGroup"] = int(job["classGroup"])
	actor["equipMask"] = int(job["equipMask"])
	actor["className"] = job["name"]
	for stat: String in promotion["gains"]:
		if stat in ["maxHp", "move"]:
			actor[stat] = int(actor[stat]) + int(promotion["gains"][stat])
		else:
			actor["attributes"][stat] = (
				int(actor["attributes"][stat]) + int(promotion["gains"][stat])
			)
	for held: Dictionary in actor["inventory"]:
		if held["id"] == actor["equippedInstanceId"] and not combat.can_equip(actor, held):
			actor["equippedInstanceId"] = ""
	return {
		"ok": true,
		"unit": actor["id"],
		"classBefore": before["classId"],
		"classAfter": next_class,
		"equipMaskBefore": before["equipMask"],
		"equipMaskAfter": actor["equipMask"],
		"increments": promotion["gains"].duplicate(true),
		"before": _stats(before),
		"after": _stats(actor),
	}


func _stats(actor: Dictionary) -> Dictionary:
	var result: Dictionary = actor["attributes"].duplicate(true)
	result["maxHp"] = actor["maxHp"]
	result["move"] = actor["move"]
	return result
