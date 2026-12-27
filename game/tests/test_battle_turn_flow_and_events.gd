# 回合流转、指挥官配置、胜利路线提交与事件触发黑盒测试。
extends SceneTree

const Enums = preload("res://core/domain_enums.gd")
const Harness = preload("res://tests/support/test_harness.gd")
const PhaseDriver = preload("res://tests/support/phase_driver.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_move_cancel_and_commander_config(t)
	_test_round_advance_and_victory_completion(t)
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
