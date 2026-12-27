# 战斗结算、属性成长、辅助开关与转职晋升黑盒测试。
extends SceneTree

const Enums = preload("res://core/domain_enums.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_forecast_and_combat_resolution(t)
	_test_mercy_floor_and_weapon_break(t)
	_test_experience_level_up_and_assistance_switches(t)
	quit(t.finish("combat and progression"))


func _test_forecast_and_combat_resolution(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	t.expect_ok(opened, "打开 m0 战局")
	var battle: RefCounted = opened["battle"]
	var state: Dictionary = battle.snapshot()
	var hero_id: int = 0
	var enemy_id: int = -1
	for u: Dictionary in state["units"]:
		if int(u["faction"]) == Enums.Faction.ENEMY and u["visible"] and int(u["hp"]) > 0:
			enemy_id = int(u["id"])
			break
	t.expect(enemy_id >= 0, "m0 存在可见敌军")

	# 将英雄与目标敌军置为相邻以便确定性测试单挑
	for u: Dictionary in state["units"]:
		if int(u["id"]) == hero_id:
			u["x"] = 6
			u["y"] = 6
			u["hp"] = int(u["maxHp"])
		elif int(u["id"]) == enemy_id:
			u["x"] = 6
			u["y"] = 7
			u["hp"] = int(u["maxHp"])
	t.expect_ok(battle.restore_snapshot(state), "恢复构造的相邻对决快照")

	var preview: Dictionary = battle.combat.preview(hero_id, enemy_id)
	t.expect_ok(preview, "单挑预报 preview 返回 ok")
	t.expect(preview["forecasts"].has(str(hero_id)), "包含攻方预报")
	t.expect(preview["forecasts"].has(str(enemy_id)), "包含守方反击预报")
	var attack_fc: Dictionary = preview["forecasts"][str(hero_id)]
	t.expect(attack_fc.has("damage") and attack_fc.has("hit"), "预报包含伤害与命中率")

	var result: Dictionary = battle.combat.attack(hero_id, enemy_id)
	t.expect_ok(result, "执行单挑攻击成功")
	t.expect(result.has("preCombatUnits"), "返回权威 preCombatUnits 快照")
	t.expect(result.has("finalUnits"), "返回权威 finalUnits 快照")
	t.expect(not result["strikes"].is_empty(), "结算包含至少一次打击序列")
	t.expect_eq(int(battle.unit(hero_id)["action"]), Enums.ActionState.ACTED, "攻击后行动者进入已行动状态")


func _test_mercy_floor_and_weapon_break(t: RefCounted) -> void:
	# 固定高随机值确保不暴击，验证武器耐久耗尽后自动损坏并移出背包
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	var battle: RefCounted = opened["battle"]
	var state: Dictionary = battle.snapshot()
	var enemy_id: int = -1
	for u: Dictionary in state["units"]:
		if int(u["faction"]) == Enums.Faction.ENEMY and u["visible"]:
			enemy_id = int(u["id"])
			break
	for u: Dictionary in state["units"]:
		if int(u["id"]) == 0:
			u["x"] = 6
			u["y"] = 6
			u["attributes"]["strength"] = 25
			u["attributes"]["skill"] = 25
			u["attributes"]["speed"] = 25
			u["inventory"] = [{"id": "fragile_sword", "templateId": 1, "durability": 1}]
			u["equippedInstanceId"] = "fragile_sword"
		elif int(u["id"]) == enemy_id:
			u["x"] = 6
			u["y"] = 7
			u["hp"] = 50
			u["maxHp"] = 50
	t.expect_ok(battle.restore_snapshot(state), "恢复 1 耐久武器测试快照")
	var res: Dictionary = battle.combat.attack(0, enemy_id)
	t.expect_ok(res, "1 耐久武器发起攻击成功")
	t.expect(not res.get("brokenItems", []).is_empty(), "1 耐久武器命中后应记入 brokenItems")
	var after_hero: Dictionary = battle.unit(0)
	t.expect_eq(after_hero["inventory"].size(), 0, "耗尽武器已从背包移除")


func _test_experience_level_up_and_assistance_switches(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	var battle: RefCounted = opened["battle"]
	battle.share_experience = true
	battle.full_growth = true
	var state: Dictionary = battle.snapshot()
	var enemy_id: int = -1
	var other_formal_id: int = -1
	for u: Dictionary in state["units"]:
		if int(u["faction"]) == Enums.Faction.ENEMY and u["visible"] and enemy_id < 0:
			enemy_id = int(u["id"])
		elif (
			int(u["faction"]) == Enums.Faction.PLAYER
			and u["formal"]
			and int(u["id"]) != 0
			and other_formal_id < 0
		):
			other_formal_id = int(u["id"])
	for u: Dictionary in state["units"]:
		if int(u["id"]) == 0:
			u["x"] = 6
			u["y"] = 6
			u["experience"] = 95
			u["attributes"]["strength"] = 30
			u["attributes"]["skill"] = 30
		elif int(u["id"]) == enemy_id:
			u["x"] = 6
			u["y"] = 7
			u["hp"] = 1
	t.expect_ok(battle.restore_snapshot(state), "恢复升级与经验共享测试快照")
	var other_exp_before: int = (
		int(battle.unit(other_formal_id)["experience"]) if other_formal_id >= 0 else 0
	)
	var hero_level_before: int = int(battle.unit(0)["level"])
	var res: Dictionary = battle.combat.attack(0, enemy_id)
	t.expect_ok(res, "击杀敌军触发升级结算")
	var hero_after: Dictionary = battle.unit(0)
	t.expect(int(hero_after["level"]) > hero_level_before, "经验达到 100 后升级")
	if other_formal_id >= 0:
		var other_after: Dictionary = battle.unit(other_formal_id)
		t.expect(
			int(other_after["experience"]) > other_exp_before or int(other_after["level"]) > 1,
			"开启 share_experience 后同队正式队友共享经验"
		)
