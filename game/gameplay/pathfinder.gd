# 现代战术地图寻路与射程算法模块。
# 采用 O(V) Dial 桶队列替代原版 O(N^2) 扫描，并支持无 10 步截断的反向全图距离场，
# 彻底解决敌我 AI 在长城墙或绕行地形下“原地卡死”的历史缺陷。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const BattleMap = preload("res://gameplay/battle_map.gd")

const CONGESTION_PENALTY: int = 6


# 计算单位在当前移动力预算内可到达的所有格子、最短代价与前驱路径树。
# 返回 {cost: {Vector2i: int}, parent: {Vector2i: Vector2i}, remaining: {Vector2i: int}, budget: int}。
static func compute_reach(
	actor: Dictionary, battle_map: RefCounted, units: Array, alliances: Array
) -> Dictionary:
	var origin := Vector2i(int(actor["x"]), int(actor["y"]))
	var budget: int = maxi(0, int(actor["move"]))
	var class_group: int = int(actor["classGroup"])
	var actor_alliance: int = int(alliances[int(actor["faction"])])
	var hostile_cells: Dictionary = _hostile_occupancy(units, alliances, actor_alliance)
	var cost_by_cell: Dictionary = {origin: 0}
	var parent_by_cell: Dictionary = {origin: origin}
	var buckets: Array = []
	buckets.resize(budget + 1)
	for index: int in range(budget + 1):
		buckets[index] = []
	buckets[0].append(origin)
	for dist: int in range(budget + 1):
		var bucket: Array = buckets[dist]
		var cursor: int = 0
		while cursor < bucket.size():
			var cell: Vector2i = bucket[cursor]
			cursor += 1
			if dist > int(cost_by_cell[cell]):
				continue
			for direction: Vector2i in Constants.NEIGHBORS:
				var neighbor: Vector2i = cell + direction
				if not battle_map.inside(neighbor) or hostile_cells.has(neighbor):
					continue
				var step_cost: int = battle_map.movement_cost(class_group, neighbor)
				if step_cost >= BattleMap.IMPASSABLE_COST:
					continue
				var next_cost: int = dist + maxi(1, step_cost)
				if next_cost > budget:
					continue
				if not cost_by_cell.has(neighbor) or next_cost < int(cost_by_cell[neighbor]):
					cost_by_cell[neighbor] = next_cost
					parent_by_cell[neighbor] = cell
					buckets[next_cost].append(neighbor)
	var remaining: Dictionary = {}
	for cell: Vector2i in cost_by_cell:
		remaining[cell] = budget + 1 - int(cost_by_cell[cell])
	return {
		"cost": cost_by_cell,
		"parent": parent_by_cell,
		"remaining": remaining,
		"budget": budget,
	}


# 根据 compute_reach 返回的前驱树在 O(L) 内还原起点至终点的最短移动路径。
static func reconstruct_path(
	reach: Dictionary, origin: Vector2i, destination: Vector2i
) -> Array[Vector2i]:
	var parents: Dictionary = reach.get("parent", {})
	if not parents.has(destination):
		return []
	var reversed: Array[Vector2i] = []
	var current: Vector2i = destination
	var guard: int = parents.size() + 1
	while current != origin and guard > 0:
		reversed.append(current)
		if not parents.has(current):
			return []
		current = parents[current]
		guard -= 1
	if current != origin:
		return []
	reversed.append(origin)
	reversed.reverse()
	return reversed


# 计算从全图任意可行格抵达目标集合的最短移动代价距离场（反向 Dial 算法）。
# 动机：取代原版 10 步截断 BFS，使 AI 能沿真实地形绕过城墙、河流与隘口；
# 对敌方占位中间格附加轻微拥堵惩罚，促使单位在多路线时自动绕行而不堵死通道。
static func compute_distance_field(
	actor: Dictionary,
	battle_map: RefCounted,
	units: Array,
	alliances: Array,
	targets: Array[Vector2i],
	max_cost: int = 128
) -> Dictionary:
	if targets.is_empty():
		return {}
	var class_group: int = int(actor["classGroup"])
	var actor_cell := Vector2i(int(actor["x"]), int(actor["y"]))
	var actor_alliance: int = int(alliances[int(actor["faction"])])
	var hostile_cells: Dictionary = _hostile_occupancy(units, alliances, actor_alliance)
	var target_set: Dictionary = {}
	var dist_by_cell: Dictionary = {}
	var buckets: Array = []
	buckets.resize(max_cost + 1)
	for index: int in range(max_cost + 1):
		buckets[index] = []
	for target: Vector2i in targets:
		if battle_map.inside(target) and not dist_by_cell.has(target):
			target_set[target] = true
			dist_by_cell[target] = 0
			buckets[0].append(target)
	for dist: int in range(max_cost + 1):
		var bucket: Array = buckets[dist]
		var cursor: int = 0
		while cursor < bucket.size():
			var cell: Vector2i = bucket[cursor]
			cursor += 1
			if dist > int(dist_by_cell[cell]):
				continue
			var enter_cell_cost: int = battle_map.movement_cost(class_group, cell)
			if target_set.has(cell) and enter_cell_cost >= BattleMap.IMPASSABLE_COST:
				enter_cell_cost = 1
			elif enter_cell_cost >= BattleMap.IMPASSABLE_COST:
				continue
			var step_weight: int = maxi(1, enter_cell_cost)
			if not target_set.has(cell) and hostile_cells.has(cell):
				step_weight += CONGESTION_PENALTY
			var next_cost: int = dist + step_weight
			if next_cost > max_cost:
				continue
			for direction: Vector2i in Constants.NEIGHBORS:
				var neighbor: Vector2i = cell + direction
				if not battle_map.inside(neighbor):
					continue
				if neighbor != actor_cell:
					var neighbor_cost: int = battle_map.movement_cost(class_group, neighbor)
					if neighbor_cost >= BattleMap.IMPASSABLE_COST:
						continue
				if not dist_by_cell.has(neighbor) or next_cost < int(dist_by_cell[neighbor]):
					dist_by_cell[neighbor] = next_cost
					buckets[next_cost].append(neighbor)
	return dist_by_cell


# 按曼哈顿菱形增量生成射程格集合（O(r^2) 避免大地图全格扫描）。
static func manhattan_cells(
	origin: Vector2i, min_range: int, max_range: int, width: int, height: int
) -> Dictionary:
	var cells: Dictionary = {}
	if max_range < min_range or max_range < 0:
		return cells
	if max_range >= width + height:
		for y: int in range(height):
			for x: int in range(width):
				var distance: int = absi(x - origin.x) + absi(y - origin.y)
				if distance >= min_range and distance <= max_range:
					cells[Vector2i(x, y)] = 1
		return cells
	var min_y: int = maxi(0, origin.y - max_range)
	var max_y: int = mini(height - 1, origin.y + max_range)
	for y: int in range(min_y, max_y + 1):
		var dy: int = absi(y - origin.y)
		var rem: int = max_range - dy
		var min_x: int = maxi(0, origin.x - rem)
		var max_x: int = mini(width - 1, origin.x + rem)
		for x: int in range(min_x, max_x + 1):
			var distance: int = absi(x - origin.x) + dy
			if distance >= min_range:
				cells[Vector2i(x, y)] = 1
	return cells


static func _hostile_occupancy(units: Array, alliances: Array, actor_alliance: int) -> Dictionary:
	var blocked: Dictionary = {}
	for unit: Dictionary in units:
		if not unit["visible"] or int(unit["hp"]) <= 0:
			continue
		if int(alliances[int(unit["faction"])]) != actor_alliance:
			blocked[Vector2i(int(unit["x"]), int(unit["y"]))] = true
	return blocked
