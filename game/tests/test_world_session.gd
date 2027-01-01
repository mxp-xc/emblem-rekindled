# 世界大地图规则单元测试：商店买卖、仓库存取、相邻整备交易、金钱福利、特典关卡与遭遇刷新。
extends SceneTree

const WorldSession = preload("res://gameplay/world_session.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	t.expect_ok(opened, "打开 m0 获取规则与初始通关世界进度")
	var rules: Dictionary = opened["content"]["rules"]
	var battle: RefCounted = opened["battle"]
	t.expect_ok(battle.turns.win_with_assistance(), "完成 m0")
	var settled: Dictionary = battle.turns.complete_victory(0)
	t.expect_ok(settled, "获取合法世界进度")
	var world: RefCounted = WorldSession.new(rules)
	_test_shop_warehouse_and_trade(t, world, settled["progress"])
	_test_benefits_bonus_and_encounters(t, world, settled["progress"])
	quit(t.finish("world session"))


func _test_shop_warehouse_and_trade(
	t: RefCounted, world: RefCounted, base_progress: Dictionary
) -> void:
	var progress: Dictionary = base_progress.duplicate(true)
	progress["gold"] = 5000
	var stock: Array[Dictionary] = world.shop_stock(progress, false)
	t.expect(not stock.is_empty(), "当前据点商店有可售商品")

	var first_item: Dictionary = stock[0]
	var bought: Dictionary = world.apply_inventory(
		progress, "buy", {"unit": 0, "template": int(first_item["templateId"]), "special": false}
	)
	t.expect_ok(bought, "购买商品成功")
	progress = bought["progress"]
	t.expect_eq(int(progress["gold"]), 5000 - int(first_item["price"]), "购买后扣除对应金币")

	# 存入仓库再取出
	var hero: Dictionary = world.actor(progress, 0)
	var item_id: String = str(hero["inventory"][-1]["id"])
	var deposited: Dictionary = world.apply_inventory(
		progress, "deposit", {"unit": 0, "item": item_id}
	)
	t.expect_ok(deposited, "将物品存入仓库")
	progress = deposited["progress"]
	t.expect(progress["warehouse"].size() >= 1, "仓库中新增该物品")
	var taken: Dictionary = world.apply_inventory(progress, "take", {"unit": 0, "item": item_id})
	t.expect_ok(taken, "从仓库取回物品")
	progress = taken["progress"]

	# 出售物品返还折旧金
	var gold_before_sell: int = int(progress["gold"])
	var sold: Dictionary = world.apply_inventory(progress, "sell", {"unit": 0, "item": item_id})
	t.expect_ok(sold, "出售物品成功")
	progress = sold["progress"]
	t.expect(int(progress["gold"]) > gold_before_sell, "出售后金币增加")

	# 整备完成自动装配
	var finished: Dictionary = world.apply_inventory(progress, "finish", {"unit": 0})
	t.expect_ok(finished, "finish 自动装配返回 ok")


func _test_benefits_bonus_and_encounters(
	t: RefCounted, world: RefCounted, base_progress: Dictionary
) -> void:
	var credited: Dictionary = world.grant_gold_benefit(base_progress)
	t.expect_ok(credited, "领取金钱福利成功")
	t.expect_eq(int(credited["credited"]), 10000, "金钱福利每次增加 10000 金币")

	# 特典关卡按 worldStep 与已用标记门控
	var early_bonus: Dictionary = world.bonus_battle_status(base_progress, false)
	t.expect(not bool(early_bonus["available"]), "进度不足时不开放特典关卡")
	var late_progress: Dictionary = base_progress.duplicate(true)
	late_progress["worldStep"] = 8
	var ready_bonus: Dictionary = world.bonus_battle_status(late_progress, false)
	t.expect(bool(ready_bonus["available"]), "进度达到阈值后开放特典关卡")
	t.expect(not str(ready_bonus["battleId"]).is_empty(), "特典关卡返回非空 battleId")
	var used_bonus: Dictionary = world.bonus_battle_status(late_progress, true)
	t.expect(not bool(used_bonus["available"]), "已开启过的特典关卡不再重复开放")

	# 路线移动与遭遇战刷新
	var nodes: Variant = WorldSession.travel_nodes([0, 1, 2, 3], 0, 3)
	t.expect_eq(nodes, [1, 2, 3], "travel_nodes 生成有序路径")
	var enc_state: Dictionary = {"lastCheckMs": 0, "marker": null}
	var refreshed: Dictionary = world.advance_encounter(
		enc_state, 8, false, 15000, [0, 1, 2], 2, Harness.fixed_rng([10, 0, 10])
	)
	t.expect_ok(refreshed, "推进定时遭遇刷新成功")
	var marker: Variant = refreshed["state"]["marker"]
	t.expect(marker is Dictionary, "命中遭遇概率后生成世界遭遇标记")
	if marker is Dictionary:
		t.expect(
			not world.encounter_battle_id(int(marker["classId"])).is_empty(),
			"遭遇职业映射至有效遭遇战 battleId"
		)
