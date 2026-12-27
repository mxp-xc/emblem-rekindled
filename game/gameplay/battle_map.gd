# 战局可变地图模型与规则化地形/移动代价查询。
# 作为单一权威地图实例供寻路、战斗规则、战术 AI、事件系统与地图渲染共同引用，
# 彻底消除开箱后各子系统地形与移动代价脱节的问题，并去除逐格穷举预烘焙表。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")

const IMPASSABLE_COST: int = 100
const CLASS_GROUP_COUNT: int = 11

var width: int = 0
var height: int = 0
var tile_size: int = Constants.TILE_PIXELS
var palette: int = 0
var tiles: Array = []
var locations: Array = []

var _initial_tiles: Array = []
var _tile_terrain: Array[int] = []
var _base_movement_costs: Array[int] = []
var _cost_table: Array = []
var _opened_chest_tile_id: int = 88


# 根据关卡 map.json 数据与章节 rules.json 构建权威地图实例，并预索引职业组×瓦片移动代价表。
func _init(map_data: Dictionary, rules: Dictionary) -> void:
	width = int(map_data["width"])
	height = int(map_data["height"])
	tile_size = int(map_data.get("tileSize", Constants.TILE_PIXELS))
	palette = int(map_data.get("palette", 0))
	tiles = map_data["tiles"].duplicate(true)
	_initial_tiles = map_data["tiles"].duplicate(true)
	locations = map_data.get("locations", []).duplicate(true)
	_opened_chest_tile_id = int(rules.get("openedChestTileId", 88))
	_build_rule_tables(rules)


# 判断格子坐标是否位于当前地图有效边界内。
func inside(cell: Vector2i) -> bool:
	return cell.x >= 0 and cell.y >= 0 and cell.x < width and cell.y < height


# 读取指定格子的当前瓦片 ID；越界返回 -1。
func tile_at(cell: Vector2i) -> int:
	if not inside(cell):
		return -1
	return int(tiles[cell.y][cell.x])


# 根据瓦片 ID 运行时映射地形编号（0..10）。
func terrain_at(cell: Vector2i) -> int:
	var tile_id: int = tile_at(cell)
	if tile_id < 0 or tile_id >= _tile_terrain.size():
		return 0
	return _tile_terrain[tile_id]


# O(1) 查询指定职业族群进入目标格子所需的移动力代价（>= 100 表示不可通行）。
func movement_cost(class_group: int, cell: Vector2i) -> int:
	var tile_id: int = tile_at(cell)
	if tile_id < 0 or class_group < 0 or class_group >= _cost_table.size():
		return IMPASSABLE_COST
	var group_costs: PackedInt32Array = _cost_table[class_group]
	if tile_id >= group_costs.size():
		return IMPASSABLE_COST
	return group_costs[tile_id]


# 判断格子按基础移动规则是否可站立（用于传送落点等不区分飞行/步行的通用校验）。
func base_passable(cell: Vector2i) -> bool:
	var terrain: int = terrain_at(cell)
	if terrain < 0 or terrain >= _base_movement_costs.size():
		return false
	return _base_movement_costs[terrain] < IMPASSABLE_COST


# 开启宝箱后原地替换瓦片 ID，所有共享本实例的规则/AI/渲染立即同步生效。
func open_chest(location: Dictionary) -> void:
	var pos: Array = location["position"]
	var cell := Vector2i(int(pos[0]), int(pos[1]))
	if not inside(cell):
		return
	tiles[cell.y][cell.x] = int(location.get("openedTileId", _opened_chest_tile_id))


# 读档恢复时将瓦片网格原地重置为关卡初始状态，避免替换数组引用导致外部脱钩。
func reset_tiles() -> void:
	tiles.assign(_initial_tiles.duplicate(true))


# 导出当前地图网格与点位副本，供表现层渲染或只读诊断快照使用。
func export_state() -> Dictionary:
	return {
		"width": width,
		"height": height,
		"tileSize": tile_size,
		"palette": palette,
		"tiles": tiles.duplicate(true),
		"locations": locations.duplicate(true),
	}


# 查询指定类型、位于单位脚下且尚未触发的地图交互点（chest / visit / waitPickup）。
func pending_location_at(cell: Vector2i, kind: String, completed_events: Dictionary) -> Dictionary:
	for location: Dictionary in locations:
		if (
			location["kind"] == kind
			and int(location["position"][0]) == cell.x
			and int(location["position"][1]) == cell.y
			and not completed_events.get("location:" + str(location["id"]), false)
		):
			return location
	return {}


# 返回所有已知的地图事件键集合，用于存档 events 完整性校验。
func has_location_event(event_id: String) -> bool:
	for location: Dictionary in locations:
		if event_id == "location:" + str(location["id"]):
			return true
	return false


# 在单位列表中查找占据目标格子的存活可见单位；无人占据返回空字典。
static func unit_at(units: Array, cell: Vector2i) -> Dictionary:
	for unit: Dictionary in units:
		if (
			unit["visible"]
			and int(unit["hp"]) > 0
			and int(unit["x"]) == cell.x
			and int(unit["y"]) == cell.y
		):
			return unit
	return {}


# 依据 rules.json 的 tileTerrain / baseMovementCosts / movementRules 预构建 11×N 查找表。
# 动机：既消除 20 份 map.json 中 11×H×W 穷举表，又保持运行时 O(1) 零分配查询速度。
func _build_rule_tables(rules: Dictionary) -> void:
	_tile_terrain.clear()
	for value: Variant in rules["tileTerrain"]:
		_tile_terrain.append(int(value))
	_base_movement_costs.clear()
	for value: Variant in rules["baseMovementCosts"]:
		_base_movement_costs.append(int(value))
	var tile_count: int = _tile_terrain.size()
	var override_by_group: Dictionary = {}
	var movement_rules: Dictionary = rules.get("movementRules", {})
	for row: Variant in movement_rules.get("overrides", []):
		if row is Dictionary:
			var group: int = int(row["classGroup"])
			if not override_by_group.has(group):
				override_by_group[group] = {}
			override_by_group[group][int(row["terrain"])] = int(row["cost"])
	var exception_by_group: Dictionary = {}
	for row: Variant in movement_rules.get("tileExceptions", []):
		if row is Dictionary:
			var group: int = int(row["classGroup"])
			if not exception_by_group.has(group):
				exception_by_group[group] = {}
			var cost: int = int(row["cost"])
			for tile_id: Variant in row.get("tileIds", []):
				exception_by_group[group][int(tile_id)] = cost
	_cost_table.clear()
	for group: int in range(CLASS_GROUP_COUNT):
		var table := PackedInt32Array()
		table.resize(tile_count)
		var group_overrides: Dictionary = override_by_group.get(group, {})
		var group_exceptions: Dictionary = exception_by_group.get(group, {})
		for tile_id: int in range(tile_count):
			if group_exceptions.has(tile_id):
				table[tile_id] = int(group_exceptions[tile_id])
			else:
				var terrain: int = _tile_terrain[tile_id]
				if group_overrides.has(terrain):
					table[tile_id] = int(group_overrides[terrain])
				else:
					table[tile_id] = _base_movement_costs[terrain]
		_cost_table.append(table)
