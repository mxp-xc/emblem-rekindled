# 动态等级与首领战力继承上下文。
# 汇总当前玩家队伍的最高属性、等级与熟练度，用于自适应关卡的敌友军生成。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")


# 校验可选初始化上下文结构（允许 null 表示无继承）。
static func is_valid(value: Variant) -> bool:
	if value == null:
		return true
	if not value is Dictionary or not value.get("attributes") is Dictionary:
		return false
	for stat: String in Constants.CORE_ATTRIBUTES:
		if not SchemaChecks.int_in(value["attributes"].get(stat), 0, 127):
			return false
	if not SchemaChecks.int_in(value.get("maxHp"), 0, 127):
		return false
	for field: String in ["maxInternalLevel", "averageInternalLevel"]:
		if not SchemaChecks.int_in(value.get(field), 0, 19):
			return false
	return SchemaChecks.int_in(value.get("maxProficiency"), 0, 99)


# 从当前玩家单位快照累积出更新后的自适应部署上下文。
static func accumulate(previous: Variant, units: Array) -> Variant:
	var result: Dictionary = (
		previous.duplicate(true)
		if previous != null
		else {
			"attributes":
			{"strength": 0, "skill": 0, "speed": 0, "defense": 0, "magic": 0, "luck": 0},
			"maxHp": 0,
			"maxInternalLevel": 0,
			"averageInternalLevel": 0,
			"maxProficiency": 0,
		}
	)
	var total_level: int = 0
	var count: int = 0
	for unit: Dictionary in units:
		if int(unit["faction"]) != Enums.Faction.PLAYER:
			continue
		count += 1
		var level: int = int(unit["level"]) - 1
		total_level += level
		result["maxInternalLevel"] = maxi(int(result["maxInternalLevel"]), level)
		result["maxHp"] = maxi(int(result["maxHp"]), int(unit["maxHp"]))
		result["maxProficiency"] = maxi(
			int(result["maxProficiency"]), mini(99, int(int(unit["proficiency"]) / 10))
		)
		for stat: String in result["attributes"]:
			result["attributes"][stat] = maxi(
				int(result["attributes"][stat]), int(unit["attributes"][stat])
			)
	if count == 0:
		return previous
	result["averageInternalLevel"] = int(total_level / count)
	return result
