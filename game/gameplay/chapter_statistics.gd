# 章节通关统计、指挥评价与通关结算校验模块。
# 使用 SchemaChecks 与正式队伍成员集合校验，不硬编码初章角色 ID 上界。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")

const KEYS: Array[String] = ["rounds", "playerRetirements", "allyRetirements"]


# 返回新开章节的初始统计计数器。
static func fresh() -> Dictionary:
	return {"rounds": 1, "playerRetirements": 0, "allyRetirements": 0}


# 返回兼容缺省统计字段的未知占位结构。
static func unknown() -> Dictionary:
	return {"rounds": null, "playerRetirements": null, "allyRetirements": null}


# 解码并校验统计字段；传入 null 视作未记录统计的兼容占位。
static func decode(value: Variant) -> Dictionary:
	if value == null:
		return {"ok": true, "stats": unknown()}
	if not value is Dictionary or value.size() != KEYS.size():
		return SchemaChecks.failure("INVALID_CHAPTER_STATS")
	var stats: Dictionary = {}
	for key: String in KEYS:
		if not value.has(key):
			return SchemaChecks.failure("INVALID_CHAPTER_STATS")
		var counter: Variant = value[key]
		if (
			counter != null
			and not SchemaChecks.int_in(counter, 1 if key == "rounds" else 0, Constants.MAX_INT32)
		):
			return SchemaChecks.failure("INVALID_CHAPTER_STATS")
		stats[key] = null if counter == null else int(counter)
	return {"ok": true, "stats": stats}


# 安全递增指定统计项并钳位在 32 位上限内。
static func increment(stats: Dictionary, key: String) -> void:
	if key in KEYS and stats.get(key) != null:
		stats[key] = mini(Constants.MAX_INT32, int(stats[key]) + 1)


# 计算章终指挥能力分值（按友军退场人数扣减）。
static func command_ability(stats: Dictionary) -> Variant:
	if stats.get("allyRetirements") == null:
		return null
	return maxi(0, 9999 - 153 * int(stats["allyRetirements"]))


# 综合总战力、退场数与回合数评定章终等级（SSS / S / A / B / C）。
static func rating(stats: Dictionary, total_power: int) -> String:
	if total_power > 4000:
		return "SSS"
	for key: String in KEYS:
		if stats.get(key) == null:
			return ""
	var player: int = int(stats["playerRetirements"])
	var ally: int = int(stats["allyRetirements"])
	var rounds: int = int(stats["rounds"])
	if player == 0 and ally < 4 and rounds <= 200:
		return "SSS"
	if (player < 3 and ally < 8 and rounds <= 220) or total_power > 3000:
		return "S"
	if player < 6 and ally < 12 and rounds <= 240:
		return "A"
	if player < 9 and ally < 16 and rounds <= 300:
		return "B"
	return "C"


# 校验章终通关结果与正式队伍快照的一致性（不限制成员 ID 必须 <= 9）。
static func validate_result(
	value: Variant, party: Array, stats: Dictionary, historical: bool = false
) -> Dictionary:
	if (
		not value is Dictionary
		or value.size() != 4
		or not value.get("party") is Array
		or value["party"].size() != party.size()
		or not SchemaChecks.int_in(value.get("gold"), 0, Constants.MAX_GOLD)
		or not SchemaChecks.int_in(value.get("totalPower"), 0, Constants.MAX_INT32)
		or not value.get("chapterStats") is Dictionary
	):
		return SchemaChecks.failure("INVALID_CHAPTER_RESULT")
	var decoded: Dictionary = decode(value["chapterStats"])
	if not decoded["ok"] or (not historical and decoded["stats"] != stats):
		return SchemaChecks.failure("INVALID_CHAPTER_RESULT")
	var identities: Dictionary = {}
	for actor: Dictionary in party:
		identities[int(actor["id"])] = int(actor["level"])
	var previous: int = -1
	var total: int = 0
	var entries: Array = []
	for entry: Variant in value["party"]:
		if (
			not entry is Dictionary
			or entry.size() != 3
			or not SchemaChecks.int_in(entry.get("id"), 0, Constants.MAX_INT32)
			or not SchemaChecks.int_in(entry.get("level"), 1, Constants.MAX_LEVEL)
			or not SchemaChecks.int_in(entry.get("power"), 0, Constants.MAX_INT32)
		):
			return SchemaChecks.failure("INVALID_CHAPTER_RESULT")
		var id: int = int(entry["id"])
		if (
			id <= previous
			or not identities.has(id)
			or (not historical and int(entry["level"]) != int(identities[id]))
		):
			return SchemaChecks.failure("INVALID_CHAPTER_RESULT")
		previous = id
		total += int(entry["power"])
		entries.append({"id": id, "level": int(entry["level"]), "power": int(entry["power"])})
	if total != int(value["totalPower"]):
		return SchemaChecks.failure("INVALID_CHAPTER_RESULT")
	return {
		"ok": true,
		"result":
		{
			"party": entries,
			"gold": int(value["gold"]),
			"totalPower": total,
			"chapterStats": decoded["stats"],
		},
	}
