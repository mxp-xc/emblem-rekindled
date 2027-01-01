# 无状态动态等级上下文。
# 每次开战直接从当前存档进度（progress["party"] 与 worldStep）实时推导平均等级与本关标准等级，
# 不保留会话内存峰值，确保连续推图与读档重开结果完全一致。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")

const ENCOUNTER_MIN_LEVEL: int = 6
const ENCOUNTER_MAX_LEVEL: int = 16


# 校验可选初始化上下文结构（允许 null 表示新游戏首关或无自适应缩放）。
# 必填字段：averageLevel / stageLevel（均为 1..MAX_LEVEL 整数）；
# 可选字段：randomEncounter（bool，省略时下游默认按 false 处理）。
static func is_valid(value: Variant) -> bool:
	if value == null:
		return true
	if not value is Dictionary:
		return false
	if value.has("randomEncounter") and not value["randomEncounter"] is bool:
		return false
	return (
		SchemaChecks.int_in(value.get("averageLevel"), 1, Constants.MAX_LEVEL)
		and SchemaChecks.int_in(value.get("stageLevel"), 1, Constants.MAX_LEVEL)
	)


# 从当前存档进度与章节规则实时推导自适应部署上下文（纯函数，不读写外部状态）。
# 返回 `{"averageLevel": int, "stageLevel": int, "randomEncounter": bool}`；
# 当 progress["party"] 不含有效玩家单位时返回 null。
# stageLevel 优先级：
# chapterRules.battleStageLevels[battle_id] > chapterRules.stageLevels[worldStep]
# > clamp(1 + worldStep, 1, MAX_LEVEL)。
# randomEncounter 为 true 当且仅当 battle_id 属于 chapterRules.worldRules.encounters.routes。
static func from_progress(
	progress: Dictionary, chapter_rules: Dictionary = {}, battle_id: String = ""
) -> Variant:
	var party: Variant = progress.get("party", [])
	if not party is Array:
		return null
	var total_level: int = 0
	var count: int = 0
	for unit: Variant in party:
		if not unit is Dictionary:
			continue
		if (
			int(unit.get("faction", Enums.Faction.PLAYER)) != Enums.Faction.PLAYER
			or not bool(unit.get("formal", true))
		):
			continue
		count += 1
		total_level += int(unit.get("level", 1))
	if count == 0:
		return null
	var average_level: int = clampi(
		int(round(float(total_level) / float(count))), 1, Constants.MAX_LEVEL
	)
	var world_step: int = maxi(0, int(progress.get("worldStep", 1)))
	var stage_level: int = _resolve_stage_level(chapter_rules, battle_id, world_step)
	return {
		"averageLevel": average_level,
		"stageLevel": stage_level,
		"randomEncounter": _is_random_encounter(chapter_rules, battle_id),
	}


static func _is_random_encounter(chapter_rules: Dictionary, battle_id: String) -> bool:
	if battle_id.is_empty():
		return false
	var world_rules: Variant = chapter_rules.get("worldRules", {})
	if not world_rules is Dictionary:
		return false
	var encounters: Variant = world_rules.get("encounters", {})
	if not encounters is Dictionary:
		return false
	var routes: Variant = encounters.get("routes", [])
	if not routes is Array:
		return false
	for route: Variant in routes:
		if route is Dictionary and str(route.get("battleId", "")) == battle_id:
			return true
	return false


static func _resolve_stage_level(
	chapter_rules: Dictionary, battle_id: String, world_step: int
) -> int:
	var battle_levels: Variant = chapter_rules.get("battleStageLevels", {})
	if not battle_id.is_empty() and battle_levels is Dictionary and battle_levels.has(battle_id):
		return clampi(int(battle_levels[battle_id]), 1, Constants.MAX_LEVEL)
	var stage_levels: Variant = chapter_rules.get("stageLevels", [])
	if stage_levels is Array and world_step < stage_levels.size():
		return clampi(int(stage_levels[world_step]), 1, Constants.MAX_LEVEL)
	return clampi(1 + world_step, 1, Constants.MAX_LEVEL)
