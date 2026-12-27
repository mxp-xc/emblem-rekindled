# 道具、法杖、相邻交易与开箱地形热同步黑盒测试。
extends SceneTree

const Enums = preload("res://core/domain_enums.gd")
const Harness = preload("res://tests/support/test_harness.gd")
const PhaseDriver = preload("res://tests/support/phase_driver.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_item_equip_use_trade_and_discard(t)
	_test_heal_and_repair_staves(t)
	_test_open_chest_updates_shared_battle_map(t)
	quit(t.finish("items staves and support"))


func _test_item_equip_use_trade_and_discard(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	t.expect_ok(opened, "打开 m0")
	var battle: RefCounted = opened["battle"]
	var state: Dictionary = battle.snapshot()
	var partner_id: int = -1
	for u: Dictionary in state["units"]:
		if int(u["faction"]) == Enums.Faction.PLAYER and int(u["id"]) != 0 and u["visible"]:
			partner_id = int(u["id"])
			break
	t.expect(partner_id >= 0, "m0 存在其他我方单位")
	var partner_inv_before: int = 0
	for u: Dictionary in state["units"]:
		if int(u["id"]) == 0:
			u["x"] = 5
			u["y"] = 5
			u["hp"] = 5
			u["inventory"] = [
				{"id": "sw1", "templateId": 1, "durability": 30},
				{"id": "herb1", "templateId": 60, "durability": 3},
			]
			u["equippedInstanceId"] = "sw1"
		elif int(u["id"]) == partner_id:
			u["x"] = 5
			u["y"] = 6
			partner_inv_before = u["inventory"].size()
	t.expect_ok(battle.restore_snapshot(state), "恢复道具与交易测试快照")

	# 相邻交易：将药草交给队友后再取回
	t.expect(partner_id in battle.support.trade_targets(0), "相邻队友位于 trade_targets")
	t.expect_ok(battle.support.begin_trade(0, partner_id), "开始相邻交易")
	t.expect_ok(battle.support.trade_item(0, partner_id, "herb1"), "将药草转移给队友")
	t.expect_eq(battle.unit(partner_id)["inventory"].size(), partner_inv_before + 1, "队友背包增加 1 件")
	t.expect_ok(battle.support.trade_item(0, partner_id, "herb1"), "从队友取回药草")
	t.expect_eq(battle.unit(0)["inventory"].size(), 2, "英雄取回药草")

	# 使用伤药恢复生命并消耗 1 点耐久
	var used: Dictionary = battle.support.use_item(0, "herb1")
	t.expect_ok(used, "使用伤药成功")
	t.expect(int(battle.unit(0)["hp"]) > 5, "伤药生效提升当前 HP")
	t.expect_eq(int(battle.unit(0)["action"]), Enums.ActionState.ACTED, "使用消耗品后进入已行动状态")


func _test_heal_and_repair_staves(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	var rules: Dictionary = opened["content"]["rules"]
	var battle: RefCounted = opened["battle"]
	var heal_tid: int = _find_staff(rules, "heal")
	var repair_tid: int = _find_staff(rules, "repair")
	t.expect(heal_tid >= 0, "rules 包含治疗杖模板")
	var state: Dictionary = battle.snapshot()
	var healer_id: int = 9
	for u: Dictionary in state["units"]:
		if int(u["id"]) == 0:
			u["x"] = 5
			u["y"] = 5
			u["hp"] = 8
			u["maxHp"] = 25
			u["inventory"] = [{"id": "worn_sword", "templateId": 1, "durability": 2}]
			u["equippedInstanceId"] = "worn_sword"
		elif int(u["id"]) == healer_id:
			u["x"] = 5
			u["y"] = 6
			u["visible"] = true
			var inv: Array = [{"id": "heal_staff", "templateId": heal_tid, "durability": 15}]
			if repair_tid >= 0:
				inv.append({"id": "repair_staff", "templateId": repair_tid, "durability": 5})
			u["inventory"] = inv
			u["equippedInstanceId"] = ""
	t.expect_ok(battle.restore_snapshot(state), "恢复法杖测试快照")

	t.expect_eq(battle.staff.mode(healer_id, "heal_staff"), "heal", "治疗杖模式识别为 heal")
	t.expect(0 in battle.staff.targets(healer_id, "heal_staff"), "受伤主角在治疗杖目标内")
	var healed: Dictionary = battle.staff.heal(healer_id, 0, "heal_staff")
	t.expect_ok(healed, "治疗杖施放成功")
	t.expect(int(battle.unit(0)["hp"]) > 8, "治疗杖恢复主角生命")

	t.expect_ok(PhaseDriver.advance(battle), "推进至下一玩家回合")
	if repair_tid >= 0:
		t.expect_eq(battle.staff.mode(healer_id, "repair_staff"), "repair", "修理杖模式识别为 repair")
		t.expect(0 in battle.staff.targets(healer_id, "repair_staff"), "相邻主角在修理杖目标内")
		var repaired: Dictionary = battle.staff.repair(healer_id, 0, "repair_staff", "worn_sword")
		t.expect_ok(repaired, "修理之杖施放成功")
		var after_dur: int = int(battle.unit(0)["inventory"][0]["durability"])
		t.expect(after_dur > 2, "修理之杖恢复磨损武器耐久")


func _test_open_chest_updates_shared_battle_map(t: RefCounted) -> void:
	# 回归测试：完成 m0 后通过真实进度进入含宝箱的 m1，验证开箱原地更新共享 BattleMap 瓦片
	var opened_m0: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	t.expect_ok(opened_m0, "打开 m0")
	var m0_battle: RefCounted = opened_m0["battle"]
	t.expect_ok(m0_battle.turns.win_with_assistance(), "完成 m0 胜利结算")
	var settled: Dictionary = m0_battle.turns.complete_victory(0)
	t.expect_ok(settled, "提交 m0 路线 0 进度")
	var chest_open: Dictionary = t.open_chapter_battle(
		"m1", {"progress": settled["progress"]}, Harness.fixed_rng([0])
	)
	t.expect_ok(chest_open, "以合法通关进度进入含宝箱的 m1")
	var battle: RefCounted = chest_open["battle"]
	var chest_loc: Dictionary = {}
	for loc: Dictionary in battle.battle_map.locations:
		if loc.get("kind") == "chest":
			chest_loc = loc
			break
	t.expect(not chest_loc.is_empty(), "m1 存在宝箱交互点")
	var pos: Array = chest_loc["position"]
	var chest_cell := Vector2i(int(pos[0]), int(pos[1]))
	var before_tile: int = battle.battle_map.tile_at(chest_cell)
	var state: Dictionary = battle.snapshot()
	for u: Dictionary in state["units"]:
		if int(u["id"]) == 0:
			u["x"] = chest_cell.x
			u["y"] = chest_cell.y
			u["visible"] = true
			u["hp"] = int(u["maxHp"])
			u["action"] = Enums.ActionState.READY
		elif int(u["x"]) == chest_cell.x and int(u["y"]) == chest_cell.y:
			u["x"] = maxi(0, chest_cell.x - 1)
	t.expect_ok(battle.restore_snapshot(state), "将主角移至宝箱格上方")
	t.expect("open_chest" in battle.actions_for(0), "站在未开宝箱格提供 open_chest 指令")
	var res: Dictionary = battle.support.open_chest(0)
	t.expect_ok(res, "开启宝箱成功")
	var after_tile: int = battle.battle_map.tile_at(chest_cell)
	t.expect(after_tile != before_tile, "开箱后共享 BattleMap 瓦片原地更新，AI 与地形立即同步")
	t.expect_eq(
		int(battle.map_state()["map"]["tiles"][chest_cell.y][chest_cell.x]),
		after_tile,
		"map_state 导出的渲染瓦片同步反映开箱变化"
	)


func _find_staff(rules: Dictionary, staff_kind: String) -> int:
	for item: Dictionary in rules["itemTemplates"]:
		if item.get("staffKind", "") == staff_kind:
			return int(item["id"])
	return -1
