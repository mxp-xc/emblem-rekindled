# 回合推进测试辅助器：通过 BattleSession 公开子服务将当前回合推进至下一个玩家阶段。
extends RefCounted


# 执行真实的阶段流转命令，将自动行动阵营的每个行动替换为空过待机。
static func advance(battle: RefCounted) -> Dictionary:
	var events: Array = []
	for _phase_step: int in range(3):
		while battle.turns.automatic_actor() >= 0:
			var waited: Dictionary = battle.support.wait_unit(battle.turns.automatic_actor())
			if not waited["ok"]:
				return waited
		var result: Dictionary = battle.turns.end_phase()
		if not result["ok"]:
			return result
		events.append_array(result["events"])
		if battle.phase == 0:
			return {"ok": true, "events": events}
	return {"ok": false, "error": "PHASE_DID_NOT_RETURN"}
