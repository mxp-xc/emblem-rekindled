# 回合流转、指挥官配置、胜利路线提交与事件触发黑盒测试。
extends SceneTree

const Enums = preload("res://core/domain_enums.gd")
const Harness = preload("res://tests/support/test_harness.gd")
const PhaseDriver = preload("res://tests/support/phase_driver.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_move_cancel_and_commander_config(t)
	_test_round_advance_and_victory_completion(t)
	_test_restore_actions_and_infinite_action(t)
	quit(t.finish("battle turn flow and events"))


func _test_move_cancel_and_commander_config(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	t.expect_ok(opened, "打开 m0")
	var battle: RefCounted = opened["battle"]
	var hero: Dictionary = battle.unit(0)
	var origin := Vector2i(int(hero["x"]), int(hero["y"]))

	# 寻找一个可移动的非原地格子并验证暂存移动与悔步撤销
	var field: Dictionary = battle.movement_field(0)
	var dest := origin
	for cell: Vector2i in field:
		if cell != origin and battle.preview_move(0, cell)["ok"]:
			dest = cell
			break
	t.expect(dest != origin, "存在可移动落点")
	t.expect_ok(battle.move_unit(0, dest), "暂存移动至目标格")
	t.expect(not battle.can_save(), "存在未提交暂存移动时禁止存档")
	t.expect("cancel_move" in battle.actions_for(0), "暂存移动后菜单提供 cancel_move")
	t.expect_ok(battle.cancel_move(), "撤销暂存移动")
	t.expect_eq(Vector2i(int(battle.unit(0)["x"]), int(battle.unit(0)["y"])), origin, "悔步退回出发格")
	t.expect(battle.can_save(), "撤销后恢复稳定可存档态")

	# 指挥官配置校验
	var cfg: Dictionary = battle.command_configuration()
	t.expect(not cfg["candidates"].is_empty(), "存在正式指挥官候选人")
	t.expect_ok(battle.configure_commander(int(cfg["candidates"][0]["id"]), true, true), "配置跟随+防守")
	t.expect_eq(battle.command_policy, Enums.CommandPolicy.FOLLOW_AND_DEFEND, "指挥方针位掩码生效")
	t.expect_fail(
		battle.configure_commander(9999, false, false), "非法指挥官 ID 被拒", "INVALID_COMMANDER"
	)


func _test_round_advance_and_victory_completion(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	var battle: RefCounted = opened["battle"]
	var round_before: int = battle.round_number
	t.expect_ok(PhaseDriver.advance(battle), "推进一整回合回到玩家阶段")
	t.expect_eq(battle.round_number, round_before + 1, "回合数递增 +1")
	t.expect_eq(battle.phase, Enums.Phase.PLAYER, "回归玩家操作阶段")

	t.expect_ok(battle.turns.win_with_assistance(), "触发辅助胜利")
	t.expect_eq(battle.outcome.get("kind"), "victory", "战局结果置为 victory")
	var first: Dictionary = battle.turns.complete_victory(0)
	t.expect_ok(first, "首次提交路线 0 通关结算")
	t.expect(not first.get("alreadyComplete", true), "首次提交 alreadyComplete 为 false")
	var again: Dictionary = battle.turns.complete_victory(0)
	t.expect_ok(again, "重复提交同路线保持幂等")
	t.expect(bool(again.get("alreadyComplete", false)), "重复提交返回 alreadyComplete = true")
	t.expect_fail(battle.turns.complete_victory(1), "m0 不存在路线 1 时返回非法提交错误", "INVALID_COMPLETION")


func _test_restore_actions_and_infinite_action(t: RefCounted) -> void:
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	var battle: RefCounted = opened["battle"]
	var player_ids: Array[int] = []
	for u: Dictionary in battle.units():
		if int(u["faction"]) == Enums.Faction.PLAYER and bool(u["visible"]):
			player_ids.append(int(u["id"]))
	t.expect(player_ids.size() >= 2, "m0 至少存在两名我方单位")
	var first_id: int = player_ids[0]
	var second_id: int = player_ids[1]

	# 无待机单位时恢复行动返回空列表
	var empty_restore: Dictionary = battle.turns.restore_actions_with_assistance()
	t.expect_ok(empty_restore, "无待机单位时恢复行动成功返回")
	t.expect_eq(empty_restore["units"].size(), 0, "无待机单位时恢复数量为 0")

	# 正常待机后进入 ACTED，调用恢复行动可让所有待机我方角色恢复 READY
	t.expect_ok(battle.support.wait_unit(first_id), "首位我方单位待机")
	t.expect_ok(battle.support.wait_unit(second_id), "次位我方单位待机")
	t.expect_eq(int(battle.unit(first_id)["action"]), Enums.ActionState.ACTED, "待机后进入 ACTED")
	t.expect_eq(int(battle.unit(second_id)["action"]), Enums.ActionState.ACTED, "次位单位进入 ACTED")

	var restored: Dictionary = battle.turns.restore_actions_with_assistance()
	t.expect_ok(restored, "恢复行动命令成功")
	t.expect_eq(restored["units"].size(), 2, "恢复两名待机我方单位")
	t.expect_eq(int(battle.unit(first_id)["action"]), Enums.ActionState.READY, "首位单位恢复可行动")
	t.expect_eq(int(battle.unit(second_id)["action"]), Enums.ActionState.READY, "次位单位恢复可行动")

	# 存在未提交暂存移动时拒绝恢复行动
	var origin := Vector2i(int(battle.unit(first_id)["x"]), int(battle.unit(first_id)["y"]))
	var move_dest := origin
	for cell: Vector2i in battle.movement_field(first_id):
		if cell != origin and battle.preview_move(first_id, cell)["ok"]:
			move_dest = cell
			break
	t.expect_ok(battle.move_unit(first_id, move_dest), "暂存移动")
	t.expect_fail(
		battle.turns.restore_actions_with_assistance(), "暂存移动未提交时拒绝恢复行动", "BATTLE_NOT_READY"
	)
	t.expect_ok(battle.cancel_move(), "撤销暂存移动")

	# 开启无限行动时，已待机的我方单位应立即恢复可行动；后续待机也不进入待机状态
	t.expect_ok(battle.support.wait_unit(second_id), "开启无限行动前先让次位单位待机")
	t.expect_eq(int(battle.unit(second_id)["action"]), Enums.ActionState.ACTED, "开启前次位单位处于 ACTED")
	battle.infinite_action = true
	t.expect_eq(
		int(battle.unit(second_id)["action"]), Enums.ActionState.READY, "开启无限行动后已待机单位立即恢复 READY"
	)
	t.expect_ok(battle.support.wait_unit(first_id), "无限行动下执行待机")
	t.expect_eq(int(battle.unit(first_id)["action"]), Enums.ActionState.READY, "无限行动下待机后仍为 READY")
	t.expect_ok(battle.support.wait_unit(first_id), "无限行动下可立即再次行动")
	t.expect_ok(PhaseDriver.advance(battle), "开启无限行动时友敌自动阶段仍可正常推进")
	t.expect_eq(battle.phase, Enums.Phase.PLAYER, "推进回合后回到玩家阶段")

	# 无限行动下撤离类胜利条件（m0 主角抵达第 24 行待机）仍正常触发
	var state: Dictionary = battle.snapshot()
	for u: Dictionary in state["units"]:
		if int(u["id"]) == 0:
			u["y"] = 24
			u["action"] = Enums.ActionState.READY
	t.expect_ok(battle.restore_snapshot(state), "将主角置入撤离行")
	t.expect_ok(battle.support.wait_unit(0), "无限行动下在撤离行执行待机")
	t.expect_eq(battle.outcome.get("kind"), "victory", "无限行动不阻断撤离胜利判定")
