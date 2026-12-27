# 范围地图魔法的射程、形状与受影响目标几何规则。
# 统一复用 SchemaChecks 与 Pathfinder.manhattan_cells，无重复校验样板。
extends RefCounted

const SchemaChecks = preload("res://core/schema_checks.gd")
const Pathfinder = preload("res://gameplay/pathfinder.gd")


# 校验物品定义是否为结构完整的 map_attack 范围魔法。
static func valid_definition(item: Dictionary) -> bool:
	if item.get("actionMode", "") != "map_attack":
		return false
	if not item.get("targetRule") is Dictionary or not item.get("roundRule") is Dictionary:
		return false
	var rule: Dictionary = item["targetRule"]
	var rounds: Dictionary = item["roundRule"]
	if (
		not SchemaChecks.non_empty_string(item.get("mapEffect"))
		or not SchemaChecks.int_in(rounds.get("period"), 1, 3)
		or not SchemaChecks.int_in(rounds.get("remainder"), 0, 0)
		or not SchemaChecks.int_in(item.get("minRange"), 0, 100)
		or not SchemaChecks.int_in(item.get("maxRange"), int(item.get("minRange", 0)), 100)
	):
		return false
	if rule.get("shape", "") == "all_hostile":
		return (
			rule.get("selection") == "none"
			and rule.get("range") == "map"
			and not rule.has("radius")
		)
	return (
		rule.get("shape", "") in ["square", "cross"]
		and rule.get("selection") == "hostile_unit"
		and rule.get("range") == "item"
		and SchemaChecks.int_in(rule.get("radius"), 1, 1)
	)


# 校验当前回合是否满足该范围魔法的冷却周期（round % period == 0）。
static func round_available(item: Dictionary, round_number: int) -> bool:
	if not valid_definition(item) or round_number < 1:
		return false
	return round_number % int(item["roundRule"]["period"]) == 0


# 列出处于射程内可被选为中心目标的敌对单位 ID。
static func primary_targets(
	actor: Dictionary, item: Dictionary, units: Array, alliances: Array
) -> Array[int]:
	var targets: Array[int] = []
	if not valid_definition(item) or item["targetRule"]["selection"] == "none":
		return targets
	for candidate: Dictionary in units:
		if not _hostile(actor, candidate, alliances):
			continue
		var distance: int = _distance(actor, candidate)
		if distance >= int(item["minRange"]) and distance <= int(item["maxRange"]):
			targets.append(int(candidate["id"]))
	return targets


# 按原始部署顺序收集本次范围魔法实际命中的所有目标单位 ID。
static func affected_targets(
	actor: Dictionary, item: Dictionary, units: Array, alliances: Array, primary_id: int = -1
) -> Array[int]:
	var targets: Array[int] = []
	if not valid_definition(item):
		return targets
	var rule: Dictionary = item["targetRule"]
	if rule["shape"] == "all_hostile":
		if primary_id != -1:
			return targets
		for candidate: Dictionary in units:
			if _hostile(actor, candidate, alliances):
				targets.append(int(candidate["id"]))
		return targets
	if primary_id not in primary_targets(actor, item, units, alliances):
		return targets
	var primary: Dictionary = {}
	for candidate: Dictionary in units:
		if int(candidate["id"]) == primary_id:
			primary = candidate
			break
	for candidate: Dictionary in units:
		if (
			_live(candidate)
			and int(alliances[int(candidate["faction"])]) == int(alliances[int(primary["faction"])])
			and _inside_shape(candidate, primary, rule["shape"])
		):
			targets.append(int(candidate["id"]))
	return targets


# 生成指定武器或地图魔法在棋盘上的射程高亮格集合。
static func range_cells(actor: Dictionary, item: Dictionary, size: Vector2i) -> Dictionary:
	var origin := Vector2i(int(actor["x"]), int(actor["y"]))
	if item.get("targetRule", {}).get("range", "") == "map":
		return Pathfinder.manhattan_cells(origin, 0, size.x + size.y, size.x, size.y)
	return Pathfinder.manhattan_cells(
		origin, int(item["minRange"]), int(item["maxRange"]), size.x, size.y
	)


# 生成范围魔法生效区域（全图 / 九宫格 / 十字）对应的棋盘格子集合。
static func affected_cells(item: Dictionary, primary: Dictionary, size: Vector2i) -> Dictionary:
	var cells: Dictionary = {}
	if not valid_definition(item):
		return cells
	var shape: String = item["targetRule"]["shape"]
	if shape == "all_hostile":
		return Pathfinder.manhattan_cells(Vector2i.ZERO, 0, size.x + size.y, size.x, size.y)
	var center := Vector2i(int(primary["x"]), int(primary["y"]))
	for dy: int in range(-1, 2):
		for dx: int in range(-1, 2):
			if shape == "cross" and absi(dx) + absi(dy) > 1:
				continue
			var cell := Vector2i(center.x + dx, center.y + dy)
			if cell.x >= 0 and cell.y >= 0 and cell.x < size.x and cell.y < size.y:
				cells[cell] = 1
	return cells


static func _inside_shape(candidate: Dictionary, primary: Dictionary, shape: String) -> bool:
	var dx: int = absi(int(candidate["x"]) - int(primary["x"]))
	var dy: int = absi(int(candidate["y"]) - int(primary["y"]))
	return maxi(dx, dy) <= 1 if shape == "square" else dx + dy <= 1


static func _distance(first: Dictionary, second: Dictionary) -> int:
	return absi(int(first["x"]) - int(second["x"])) + absi(int(first["y"]) - int(second["y"]))


static func _hostile(actor: Dictionary, candidate: Dictionary, alliances: Array) -> bool:
	return (
		_live(candidate)
		and int(alliances[int(actor["faction"])]) != int(alliances[int(candidate["faction"])])
	)


static func _live(unit: Dictionary) -> bool:
	return unit["visible"] and int(unit["hp"]) > 0
