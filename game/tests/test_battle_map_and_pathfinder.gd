# 规则化地图与现代寻路单元测试：验证 BattleMap、开箱地形热更新及无 10 步截断反向距离场。
extends SceneTree

const BattleMap = preload("res://gameplay/battle_map.gd")
const Pathfinder = preload("res://gameplay/pathfinder.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_rule_based_movement_costs_and_chest_mutation(t)
	_test_dial_reach_and_path_reconstruction(t)
	_test_unbounded_distance_field_routes_around_long_wall(t)
	quit(t.finish("battle map and pathfinder"))


func _test_rule_based_movement_costs_and_chest_mutation(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0")
	t.expect_ok(opened, "打开第一章 m0 获取真实 rules")
	var rules: Dictionary = opened["content"]["rules"]
	var battle_map: RefCounted = opened["battle"].battle_map
	t.expect(battle_map.width > 0 and battle_map.height > 0, "m0 地图尺寸有效")
	t.expect_eq(battle_map.tile_at(Vector2i(-1, 0)), -1, "越界瓦片返回 -1")
	t.expect_eq(
		battle_map.movement_cost(0, Vector2i(-1, 0)), BattleMap.IMPASSABLE_COST, "越界移动代价不可通行"
	)

	# 构造带宝箱的合成地图，验证 open_chest 与 reset_tiles 原地生效
	var tiles: Array = [[0, 87, 0], [0, 0, 0], [0, 0, 0]]
	var chest_loc: Dictionary = {
		"id": "chest_a",
		"kind": "chest",
		"position": [1, 0],
		"openedTileId": 88,
	}
	var synthetic: RefCounted = BattleMap.new(
		{"width": 3, "height": 3, "tileSize": 24, "tiles": tiles, "locations": [chest_loc]}, rules
	)
	t.expect_eq(synthetic.tile_at(Vector2i(1, 0)), 87, "开箱前瓦片为未开宝箱 87")
	synthetic.open_chest(chest_loc)
	t.expect_eq(synthetic.tile_at(Vector2i(1, 0)), 88, "开箱后瓦片原地切换为已开宝箱 88")
	synthetic.reset_tiles()
	t.expect_eq(synthetic.tile_at(Vector2i(1, 0)), 87, "reset_tiles 恢复关卡初始瓦片")


func _test_dial_reach_and_path_reconstruction(t: RefCounted) -> void:
	# 0 = 平原(cost 1), 1 = 森林(cost 2), 2 = 城墙(impassable 100)
	var rules: Dictionary = _simple_rules()
	var grid: Array = [
		[0, 0, 0, 0, 0],
		[0, 2, 2, 2, 0],
		[0, 0, 1, 0, 0],
		[0, 0, 0, 0, 0],
	]
	var battle_map: RefCounted = BattleMap.new(
		{"width": 5, "height": 4, "tileSize": 24, "tiles": grid, "locations": []}, rules
	)
	var actor: Dictionary = {
		"id": 0, "faction": 0, "classGroup": 0, "x": 2, "y": 3, "move": 4, "hp": 20, "visible": true
	}
	var enemy: Dictionary = {
		"id": 1, "faction": 2, "classGroup": 0, "x": 2, "y": 2, "move": 4, "hp": 20, "visible": true
	}
	var ally: Dictionary = {
		"id": 2, "faction": 1, "classGroup": 0, "x": 1, "y": 3, "move": 4, "hp": 20, "visible": true
	}
	var units: Array = [actor, enemy, ally]
	var alliances: Array = [0, 0, 1]

	var reach: Dictionary = Pathfinder.compute_reach(actor, battle_map, units, alliances)
	t.expect(not reach["cost"].has(Vector2i(2, 2)), "敌方占位格不可穿过")
	t.expect(reach["cost"].has(Vector2i(0, 3)), "可穿过友军占据的 (1,3) 到达 (0,3)")
	t.expect(not reach["cost"].has(Vector2i(2, 1)), "城墙格不可到达")
	var path: Array[Vector2i] = Pathfinder.reconstruct_path(reach, Vector2i(2, 3), Vector2i(0, 3))
	t.expect_eq(path.size(), 3, "最短路径长度为 3 个格子节点")
	t.expect_eq(path[0], Vector2i(2, 3), "路径起点正确")
	t.expect_eq(path[-1], Vector2i(0, 3), "路径终点正确")


func _test_unbounded_distance_field_routes_around_long_wall(t: RefCounted) -> void:
	# 回归测试：16 格宽城墙仅在最右端 x=16 留一个缺口，绕行步数远超原版 J2ME 10 步截断。
	var rules: Dictionary = _simple_rules()
	var grid: Array = []
	for y: int in range(5):
		var row: Array = []
		for x: int in range(18):
			row.append(2 if (y == 2 and x < 16) else 0)
		grid.append(row)
	var battle_map: RefCounted = BattleMap.new(
		{"width": 18, "height": 5, "tileSize": 24, "tiles": grid, "locations": []}, rules
	)
	var actor: Dictionary = {
		"id": 10,
		"faction": 2,
		"classGroup": 0,
		"x": 1,
		"y": 0,
		"move": 5,
		"hp": 20,
		"visible": true
	}
	var target_cell := Vector2i(1, 4)
	var field: Dictionary = Pathfinder.compute_distance_field(
		actor, battle_map, [actor], [0, 0, 1], [target_cell]
	)
	t.expect(field.has(Vector2i(1, 0)), "长墙另一侧起点必须出现在反向距离场中（无 10 步截断）")
	t.expect(field.has(Vector2i(6, 0)), "朝墙体缺口方向行进的格子有效")
	t.expect(
		int(field[Vector2i(6, 0)]) < int(field[Vector2i(1, 0)]), "朝右侧缺口移动应单调减小距离场代价，引导 AI 绕过 16 格城墙"
	)


func _simple_rules() -> Dictionary:
	return {
		"openedChestTileId": 0,
		"tileTerrain": [0, 1, 2],
		"baseMovementCosts": [1, 2, 100],
		"movementRules":
		{
			"byClassGroup": {},
		},
	}
