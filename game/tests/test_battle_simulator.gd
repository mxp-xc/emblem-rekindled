# 战斗舞台运行时模拟器与行动反馈规划器单元测试（纯运行时算法，零预烘焙 clip/deaths）。
extends SceneTree

const BattleStageBinder = preload("res://app/catalog/battle_stage_binder.gd")
const BattleSimulator = preload("res://features/battle/battle_simulator.gd")
const BattleSceneEffects = preload("res://features/battle/battle_scene_effects.gd")
const ActionFeedbackPlanner = preload("res://features/battle/action_feedback_planner.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_battle_simulator_hit_critical_and_procedural_death(t)
	_test_scene_effects_primitives(t)
	_test_action_feedback_planner_uses_chapter_rules(t)
	quit(t.finish("battle simulator and feedback planner"))


func _test_battle_simulator_hit_critical_and_procedural_death(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	t.expect_ok(opened, "打开 m0")
	var content: Dictionary = opened["content"]
	var battle: RefCounted = opened["battle"]
	var state: Dictionary = battle.snapshot()
	var enemy_id: int = -1
	for u: Dictionary in state["units"]:
		if int(u["faction"]) == 2 and u["visible"]:
			enemy_id = int(u["id"])
			break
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
	t.expect_ok(battle.restore_snapshot(state), "构造必杀对决")
	var res: Dictionary = battle.combat.attack(0, enemy_id)
	t.expect_ok(res, "执行致命打击")
	var reward_steps: Array[Dictionary] = ActionFeedbackPlanner.sequence(
		res, battle.units(), content["interface"], false, true, content["rules"]
	)
	t.expect(reward_steps.size() >= 2, "真实击杀升级结算生成成长汇总与首次升级教程步骤")
	var has_tutorial: bool = reward_steps.any(
		func(step: Dictionary) -> bool: return step.get("kind") == "tutorial"
	)
	t.expect(has_tutorial, "首次升级触发 rules.chapterRules.levelUpTutorialId 教程步骤")

	var binder: RefCounted = BattleStageBinder.new(content, battle.battle_map)
	var prepared: Dictionary = binder.prepare(res)
	t.expect_ok(prepared, "BattleStageBinder 生成演出包成功")
	prepared["visualSeed"] = 12345
	var sim: RefCounted = BattleSimulator.new(prepared)
	var ticks: int = 0
	var saw_death_layer: bool = false
	while not sim.finished and ticks < 300:
		sim.advance()
		ticks += 1
		for layer: Dictionary in sim.frame.get("layers", []):
			if str(layer.get("instanceId", "")).begins_with("death:"):
				saw_death_layer = true
				break
	t.expect(sim.finished, "战斗模拟器在合理 tick 数内自然完成 (ticks=%d)" % ticks)
	t.expect_eq(int(sim.hp.get(enemy_id, -1)), 0, "模拟结束时阵亡目标血量归零")
	t.expect(saw_death_layer, "击杀时运行时程序化生成 DeathBurst 爆炸烟雾图层")


func _test_scene_effects_primitives(t: RefCounted) -> void:
	var rects: Array[Array] = BattleSceneEffects.critical_sky_rectangles(176, 100, 4, Vector2i.ZERO)
	t.expect(not rects.is_empty(), "暴击天幕条带运行时计算非空")
	var cast_frames: Array = BattleSceneEffects.cast_ring_frames()
	t.expect_eq(cast_frames.size(), 3, "施法法阵三帧程序贴图生成有效")


func _test_action_feedback_planner_uses_chapter_rules(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0")
	var content: Dictionary = opened["content"]
	var actors: Array = opened["battle"].units()
	var gold_steps: Array[Dictionary] = ActionFeedbackPlanner.sequence(
		{"ok": true, "effect": "gold", "actor": 0, "creditedGold": 500},
		actors,
		content["interface"],
		true,
		true,
		content["rules"]
	)
	t.expect(not gold_steps.is_empty(), "金之袋行动生成有效反馈步骤")
	var timer: RefCounted = ActionFeedbackPlanner.new(gold_steps[0])
	var safety: int = 0
	while not timer.finished and safety < 100:
		timer.advance()
		safety += 1
	t.expect(timer.finished, "消息计时器按 LOGIC_UNITS 正常倒计时结束")
