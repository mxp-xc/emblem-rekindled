# 现代战术 AI 行为单元测试：验证行动排序、长墙绕行、全背包武器扫描与自动阶段步进。
extends SceneTree

const Enums = preload("res://core/domain_enums.gd")
const BattleMap = preload("res://gameplay/battle_map.gd")
const CombatRules = preload("res://gameplay/combat_rules.gd")
const TacticalAI = preload("res://gameplay/tactical_ai.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_ai_routes_around_long_wall_without_stalling(t)
	_test_ai_scans_full_inventory_and_selects_attack(t)
	_test_automatic_phase_step_flow(t)
	quit(t.finish("tactical ai"))


func _test_ai_routes_around_long_wall_without_stalling(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0")
	var rules: Dictionary = opened["content"]["rules"].duplicate(true)
	rules["tileTerrain"] = [0, 1]
	rules["baseMovementCosts"] = [1, 100]
	rules["movementRules"] = {"byClassGroup": {}}
	# 16 格宽城墙仅在 x=16 开口；敌军位于 (1,0)，玩家位于 (1,4)
	var grid: Array = []
	for y: int in range(5):
		var row: Array = []
		for x: int in range(18):
			row.append(1 if (y == 2 and x < 16) else 0)
		grid.append(row)
	var battle_map: RefCounted = BattleMap.new(
		{"width": 18, "height": 5, "tileSize": 24, "tiles": grid, "locations": []}, rules
	)
	var combat: RefCounted = CombatRules.new(rules, battle_map)
	var ai: RefCounted = TacticalAI.new(rules, battle_map, combat)
	var hero: Dictionary = opened["battle"].unit(0)
	hero["x"] = 1
	hero["y"] = 4
	var enemy: Dictionary = _first_enemy(opened["battle"])
	enemy["x"] = 1
	enemy["y"] = 0
	enemy["move"] = 5

	var plan: Dictionary = ai.plan(enemy, [hero, enemy], hero, 0, 1)
	var dest: Vector2i = plan["cell"]
	t.expect(dest.x > 1, "现代 AI 应朝右侧城墙缺口推进而非在墙前原地卡死，落点=%s" % str(dest))


func _test_ai_scans_full_inventory_and_selects_attack(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0")
	var rules: Dictionary = opened["content"]["rules"]
	var battle: RefCounted = opened["battle"]
	var combat: RefCounted = CombatRules.new(rules, battle.battle_map)
	var ai: RefCounted = TacticalAI.new(rules, battle.battle_map, combat)
	var hero: Dictionary = battle.unit(0)
	hero["x"] = 6
	hero["y"] = 6
	var enemy: Dictionary = _first_enemy(battle)
	enemy["x"] = 6
	enemy["y"] = 8
	enemy["move"] = 0
	# 背包 0 槽放非武器伤药，第 2 槽放可隔 2 格投掷武器或弓，检验全背包扫描
	var ranged_template: int = _find_ranged_weapon(rules, int(enemy["equipMask"]))
	if ranged_template >= 0:
		enemy["inventory"] = [
			{"id": "slot0_herb", "templateId": 60, "durability": 3},
			{"id": "slot1_herb", "templateId": 60, "durability": 3},
			{"id": "slot2_ranged", "templateId": ranged_template, "durability": 20},
		]
		enemy["equippedInstanceId"] = ""
		var plan: Dictionary = ai.plan(enemy, [hero, enemy], hero, 0, 1)
		t.expect_eq(int(plan["attackTarget"]), 0, "AI 扫描第 3 个背包槽位远程武器锁定 2 格外目标")
		t.expect_eq(str(plan["equipItem"]), "slot2_ranged", "AI 自动切换至可命中的远程武器")


func _test_automatic_phase_step_flow(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	var battle: RefCounted = opened["battle"]
	var ended: Dictionary = battle.turns.end_phase()
	t.expect_ok(ended, "玩家结束回合切入自动行动阶段")
	var steps: int = 0
	while battle.turns.automatic_actor() >= 0 and steps < 20:
		var stepped: Dictionary = battle.turns.step_automatic_action()
		t.expect_ok(stepped, "step_automatic_action 单步结算成功")
		t.expect(stepped.has("preMoveUnits") and stepped.has("actionResult"), "返回完整表现层载荷")
		steps += 1
	t.expect(steps > 0, "自动阶段至少执行了 1 名 AI 单位")


func _first_enemy(battle: RefCounted) -> Dictionary:
	for u: Dictionary in battle.units():
		if int(u["faction"]) == Enums.Faction.ENEMY and u["visible"] and int(u["hp"]) > 0:
			return u
	return {}


func _find_ranged_weapon(rules: Dictionary, mask: int) -> int:
	for item: Dictionary in rules["itemTemplates"]:
		var item_mask: int = int(item.get("equipMask", 0))
		if (
			item.get("actionMode", "") == "combat"
			and int(item.get("maxRange", 0)) >= 2
			and (mask & item_mask) != 0
		):
			return int(item["id"])
	return -1
