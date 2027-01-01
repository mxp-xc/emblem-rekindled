# 战局回合推进、自动行动步进、克隆波次与胜利结算子服务（挂接于 BattleSession.turns）。
# 新增单步完整的 step_automatic_action()，减少 UI/应用层编排样板。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Statistics = preload("res://gameplay/chapter_statistics.gd")

var _ctx: RefCounted
var _session: RefCounted


# 绑定共享 BattleContext 与外层 BattleSession（用于调用移动、战斗、法杖、待机子服务）。
func _init(ctx: RefCounted, session: RefCounted) -> void:
	_ctx = ctx
	_session = session


# 统计当前玩家回合编号与我方存活可见单位的行动就绪情况（供顶栏状态条与 Tab 切人复用）。
func readiness() -> Dictionary:
	var ready_ids: Array[int] = []
	var total: int = 0
	for uid: int in _ctx.deployment_order:
		var actor: Dictionary = _ctx.units.get(uid, {})
		if (
			actor.is_empty()
			or int(actor["faction"]) != Enums.Faction.PLAYER
			or not _ctx.alive(actor)
		):
			continue
		total += 1
		if int(actor.get("action", 0)) != Enums.ActionState.ACTED:
			ready_ids.append(uid)
	return {
		"round": _ctx.round_number,
		"ready": ready_ids.size(),
		"total": total,
		"readyIds": ready_ids,
	}


# 计算指定指挥官与友军在当前棋盘上的统率阵线联结坐标（供军令抽屉实时可视化）。
func commander_preview(commander_id: int, policy: int) -> Dictionary:
	var leader: Dictionary = _ctx.units.get(commander_id, {})
	if leader.is_empty() or not _ctx.alive(leader):
		return {}
	var allies: Array[Dictionary] = []
	for actor: Dictionary in _ctx.units.values():
		if (
			int(actor["faction"]) != Enums.Faction.ALLY
			or not _ctx.alive(actor)
			or Enums.is_monster_group(int(actor.get("classGroup", 0)))
		):
			continue
		allies.append(
			{"id": int(actor["id"]), "cell": Vector2i(int(actor["x"]), int(actor["y"]))}
		)
	return {
		"commanderId": commander_id,
		"commanderCell": Vector2i(int(leader["x"]), int(leader["y"])),
		"policy": policy,
		"allies": allies,
	}


# 结束当前阶段并推进至下一个存在行动单位的阶段，期间自动结算敌军回合后事件、克隆与回复戒。
func end_phase() -> Dictionary:
	if not _ctx.pending_move.is_empty():
		return SchemaChecks.failure("ACTION_PENDING")
	_ctx.check_outcome()
	if not _ctx.outcome.is_empty():
		return SchemaChecks.failure("BATTLE_ENDED")
	if _ctx.phase != Enums.Phase.PLAYER:
		for identity: int in _ctx.automatic_queue:
			if _ctx.can_act(identity):
				return SchemaChecks.failure("AUTOMATIC_ACTIONS_PENDING")
	var events: Array[Dictionary] = []
	for _iteration: int in range(3):
		if _ctx.phase == Enums.Phase.ENEMY:
			_run_turn_events(events)
			var cloned: Dictionary = _commit_clone_wave()
			if not cloned["ok"]:
				return cloned
			if not cloned["event"].is_empty():
				events.append(cloned["event"])
			_ctx.round_number += 1
			Statistics.increment(_ctx.chapter_stats, "rounds")
		_ctx.phase = (_ctx.phase + 1) % 3
		var phase_units: Array = _ctx.units.values()
		phase_units.reverse()
		for actor: Dictionary in phase_units:
			actor["action"] = Enums.ActionState.READY
			actor["flags"] = int(actor["flags"]) & ~Enums.UnitFlag.PHASE_TRIGGERED
			if _ctx.phase == Enums.Phase.PLAYER:
				actor["flags"] = (
					int(actor["flags"])
					& ~(Enums.UnitFlag.BUFF_STRENGTH | Enums.UnitFlag.BUFF_MAGIC)
				)
				_ctx.item_rules.apply_regen_ring(actor)
		_ctx.assignments.clear()
		_ctx.automatic_queue.clear()
		if _ctx.phase != Enums.Phase.PLAYER:
			_ctx.battle_events.prepare_automatic_phase(
				_ctx.round_number, _ctx.phase, _ctx.units.values()
			)
			_ctx.automatic_queue = _ctx.ai.order(_ctx.units.values(), _ctx.phase)
		if _ctx.phase == Enums.Phase.PLAYER or not _ctx.automatic_queue.is_empty():
			break
	_ctx.check_outcome()
	return {
		"ok": true,
		"kind": "phase",
		"phase": _ctx.phase,
		"round": _ctx.round_number,
		"events": events,
	}


# 返回当前自动行动阶段队首可执行行动的单位 ID；无可行动单位返回 -1。
func automatic_actor() -> int:
	if _ctx.phase == Enums.Phase.PLAYER or not _ctx.outcome.is_empty():
		return -1
	while not _ctx.automatic_queue.is_empty():
		var id: int = _ctx.automatic_queue[0]
		if _ctx.can_act(id):
			return id
		_ctx.automatic_queue.pop_front()
	return -1


# 仅执行自动行动前半段（AI 决策 + 换装 + 移动），便于表现层先播移动再结算后续动作。
func begin_automatic_action(id: int) -> Dictionary:
	if (
		_ctx.phase == Enums.Phase.PLAYER
		or id < 0
		or automatic_actor() != id
		or not _ctx.can_act(id)
	):
		return SchemaChecks.failure("INVALID_AUTOMATIC_ACTOR")
	if not _ctx.pending_move.is_empty():
		return SchemaChecks.failure("ACTION_PENDING")
	var plan: Dictionary = _ctx.ai.plan(
		_ctx.units[id],
		_ctx.units.values(),
		_ctx.commander(),
		_ctx.command_policy,
		_ctx.round_number,
		_ctx.assignments
	)
	var preview: Dictionary = _session.preview_move(id, plan["cell"])
	if not preview["ok"]:
		return preview
	var previous: Dictionary = _ctx.units[id].duplicate(true)
	if not plan["equipItem"].is_empty():
		var equipped: Dictionary = _ctx.item_rules.equip(_ctx.units[id], plan["equipItem"])
		if not equipped["ok"]:
			return equipped
	var moved: Dictionary = _session.move_unit(id, plan["cell"])
	if not moved["ok"]:
		_ctx.units[id] = previous
		return moved
	var allocation: Dictionary = plan["allocation"]
	if not allocation.is_empty():
		var target: int = int(allocation["unit"])
		_ctx.assignments[target] = int(_ctx.assignments.get(target, 0)) + int(allocation["power"])
	_ctx.automatic_queue.pop_front()
	return {
		"ok": true,
		"kind": "automatic_action",
		"actor": id,
		"plan": plan,
		"path": moved["path"],
	}


# 单步完成队首 AI 单位的完整决策、移动与行动结算，返回移动路径与动作结果。
func step_automatic_action() -> Dictionary:
	var id: int = automatic_actor()
	if id < 0:
		return SchemaChecks.failure("NO_AUTOMATIC_ACTOR")
	var pre_move_units: Array = _ctx.units_snapshot()
	var began: Dictionary = begin_automatic_action(id)
	if not began["ok"]:
		return began
	var plan: Dictionary = began["plan"]
	var action_result: Dictionary
	if plan["actionMode"] == "map_attack":
		action_result = _session.combat.cast_map(id, plan["mapItem"], int(plan["mapPrimary"]))
	elif plan["actionMode"] == "summon":
		action_result = _session.staff.summon(id, plan["summonItem"])
	elif int(plan["attackTarget"]) >= 0:
		action_result = _session.combat.attack(id, int(plan["attackTarget"]))
	elif int(plan["healTarget"]) >= 0:
		action_result = _session.staff.heal(id, int(plan["healTarget"]), plan["healItem"])
	else:
		action_result = _session.support.wait_unit(id)
	return {
		"ok": action_result["ok"],
		"error": action_result.get("error", ""),
		"kind": "automatic_step",
		"actor": id,
		"plan": plan,
		"path": began["path"],
		"preMoveUnits": pre_move_units,
		"actionResult": action_result,
	}


# 辅助菜单“恢复行动”命令：将当前玩家阶段所有存活且已待机的我方单位重置为可行动状态。
func restore_actions_with_assistance() -> Dictionary:
	if not _session.can_save():
		return SchemaChecks.failure("BATTLE_NOT_READY")
	var restored: Array[int] = []
	for actor: Dictionary in _ctx.units.values():
		if (
			_ctx.alive(actor)
			and int(actor["faction"]) == Enums.Faction.PLAYER
			and int(actor["action"]) == Enums.ActionState.ACTED
		):
			actor["action"] = Enums.ActionState.READY
			restored.append(int(actor["id"]))
	return {"ok": true, "kind": "restore_actions", "units": restored}


# 辅助菜单“本关必胜”快捷胜利命令（仅在玩家稳定态可用）。
func win_with_assistance() -> Dictionary:
	if not _session.can_save():
		return SchemaChecks.failure("BATTLE_NOT_READY")
	_ctx.outcome = {"kind": "victory", "reason": "assistance"}
	return {"ok": true, "kind": "assisted_victory"}


# 关卡胜利后按选定路线提交通关进度快照并恢复正式队伍满血状态。
func complete_victory(route: int) -> Dictionary:
	var terminal_route: bool = (
		(
			_ctx.record_content["story"].has("chapterEnd")
			or _ctx.record_content["story"].get("encounter", false) == true
		)
		and route == int(_ctx.campaign.get("route", -1))
	)
	if (not _ctx.routes.has(route) and not terminal_route) or _ctx.outcome.get("kind") != "victory":
		return SchemaChecks.failure("INVALID_COMPLETION")
	if not _ctx.completion.is_empty():
		if int(_ctx.completion["route"]) != route:
			return SchemaChecks.failure("ROUTE_ALREADY_CHOSEN")
		return {
			"ok": true,
			"alreadyComplete": true,
			"progress": _ctx.completion.duplicate(true),
		}
	var settled: Dictionary = _ctx.campaign_rules.complete(_session.snapshot(), route)
	if not settled["ok"]:
		return settled
	_ctx.completion = settled["progress"]
	_ctx.gold = int(_ctx.completion["gold"])
	_ctx.units = settled["party"]
	_ctx.phase = Enums.Phase.PLAYER
	_ctx.pending_move.clear()
	_ctx.automatic_queue.clear()
	_ctx.assignments.clear()
	_ctx.events["settled"] = true
	return {
		"ok": true,
		"alreadyComplete": false,
		"progress": _ctx.completion.duplicate(true),
	}


func _run_turn_events(events: Array[Dictionary]) -> void:
	for event: Dictionary in _ctx.battle_events.turn_events_due(_ctx.round_number):
		if _ctx.events.get(event["id"], false):
			continue
		if event.has("withdrawUnitId"):
			var before: Dictionary = _ctx.battle_events.withdraw(
				_ctx.units.values(), int(event["withdrawUnitId"])
			)
			_ctx.events[event["id"]] = true
			if not before.is_empty():
				(
					events
					. append(
						{
							"kind": "withdrawal",
							"unit": before,
							"sequence": event.get("sequence", ""),
						}
					)
				)
			continue
		var queue: Array[Dictionary] = []
		if event.get("arrivalMode") == "nativeQueue":
			for identity: Variant in event["unitIds"]:
				var actor: Dictionary = _ctx.units.get(int(identity), {})
				if actor.is_empty() or actor["visible"] or int(actor["hp"]) <= 0:
					continue
				queue.append(
					{"unit": int(identity), "from": Vector2i(int(actor["x"]), int(actor["y"]))}
				)
		var arrivals: Array[Dictionary] = _ctx.battle_events.reinforce(
			_ctx.units.values(), event["unitIds"]
		)
		_ctx.events[event["id"]] = true
		var emitted: Dictionary = {
			"kind": "reinforcements",
			"sequence": event.get("sequence", ""),
			"arrivals": arrivals,
		}
		if event.get("arrivalMode") == "nativeQueue":
			for arrival: Dictionary in queue:
				var actor: Dictionary = _ctx.units[int(arrival["unit"])]
				arrival["to"] = Vector2i(int(actor["x"]), int(actor["y"]))
				arrival["revealed"] = actor["visible"]
			emitted["arrivalMode"] = "nativeQueue"
			emitted["arrivalQueue"] = queue
		events.append(emitted)


func _commit_clone_wave() -> Dictionary:
	if _ctx.clone_policy == null:
		return {"ok": true, "event": {}}
	var planned: Dictionary = _ctx.clones.plan_wave(
		_ctx.round_number, _ctx.units, _ctx.warehouse, _ctx.clone_state, _ctx.events
	)
	if not planned["ok"]:
		return planned
	if planned["eventId"].is_empty():
		return {"ok": true, "event": {}}
	if planned.get("skipped", false):
		_ctx.events[planned["eventId"]] = true
		return {"ok": true, "event": {}}
	var next_units: Dictionary = planned["units"]
	var arrivals: Array = _ctx.battle_events.reinforce(next_units.values(), planned["birthIds"])
	var births: Array[Dictionary] = []
	for identity: int in planned["birthIds"]:
		var actor: Dictionary = next_units[identity]
		(
			births
			. append(
				{
					"unit": identity,
					"from": planned["origins"][identity],
					"to": Vector2i(int(actor["x"]), int(actor["y"])),
					"revealed": actor["visible"],
				}
			)
		)
		_ctx.definitions[identity] = actor.duplicate(true)
	_ctx.units = next_units
	_ctx.deployment_order.assign(_ctx.units.keys())
	_ctx.clone_state = planned["cloneState"]
	_session.refresh_records()
	_ctx.events[planned["eventId"]] = true
	return {"ok": true, "event": {"kind": "clones", "births": births, "arrivals": arrivals}}
