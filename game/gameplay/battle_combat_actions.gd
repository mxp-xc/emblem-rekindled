# 战局单挑战斗与地图魔法命令子服务（挂接于 BattleSession.combat）。
# 返回结构化 ActionOutcome（包含 preCombatUnits / preRetirementUnits / finalUnits），
# 使表现层直接消费权威快照，无需自行逆推或修改战局状态。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")

var _ctx: RefCounted


# 绑定共享 BattleContext。
func _init(ctx: RefCounted) -> void:
	_ctx = ctx


# 列出单位当前可用于发起攻击或地图魔法的武器列表及预报数据。
func weapons(id: int) -> Array[Dictionary]:
	if not _ctx.action_error(id).is_empty():
		return []
	return _ctx.map_attack.weapons(
		_ctx.units[id], _ctx.units.values(), _ctx.round_number, _ctx.commander()
	)


# 查询单件武器的攻击模式、可用性、主目标列表与射程格集合。
func options(id: int, instance_id: String) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	return _ctx.map_attack.options(
		_ctx.units[id], instance_id, _ctx.units.values(), _ctx.round_number
	)


# 列出指定武器（或当前装备武器）覆盖到的有效目标单位 ID。
func targets(id: int, instance_id: String = "") -> Array[int]:
	var result: Array[int] = []
	if not _ctx.units.has(id):
		return result
	var actor: Dictionary = _ctx.units[id].duplicate(true)
	if not instance_id.is_empty() and not _ctx.item_rules.equip(actor, instance_id)["ok"]:
		return result
	return _ctx.map_attack.targets(actor, _ctx.units.values(), _ctx.round_number)


# 生成指定武器（或当前装备武器）的棋盘射程格集合。
func field(id: int, instance_id: String = "") -> Dictionary:
	if not _ctx.units.has(id):
		return {}
	var actor: Dictionary = _ctx.units[id].duplicate(true)
	if not instance_id.is_empty() and not _ctx.item_rules.equip(actor, instance_id)["ok"]:
		return {}
	return _ctx.map_attack.field(actor, _ctx.combat_rules.weapon_id(actor))


# 计算单挑预报数据。
func forecast(id: int, target_id: int) -> Dictionary:
	if (
		not _ctx.units.has(id)
		or not _ctx.units.has(target_id)
		or not _ctx.map_attack.target_valid(_ctx.units[id], _ctx.units[target_id])
	):
		return SchemaChecks.failure("INVALID_ATTACK_TARGET")
	var result: Dictionary = _ctx.combat_rules.forecast(
		_ctx.units[id], _ctx.units[target_id], _ctx.commander()
	)
	result["ok"] = true
	return result


# 生成攻守双方的完整战斗预报预览（用于确认面板与战前 HUD）。
func preview(id: int, target_id: int) -> Dictionary:
	var attack_fc: Dictionary = forecast(id, target_id)
	if not attack_fc["ok"]:
		return attack_fc
	var actor: Dictionary = _ctx.units[id]
	var target: Dictionary = _ctx.units[target_id]
	var counter_fc: Dictionary = _ctx.combat_rules.forecast(target, actor, _ctx.commander())
	attack_fc["canAttack"] = true
	counter_fc["canAttack"] = attack_fc["canCounter"]
	return {
		"ok": true,
		"participants": [actor.duplicate(true), target.duplicate(true)],
		"forecasts": {str(id): attack_fc, str(target_id): counter_fc},
	}


# 执行常规单挑攻击并结算经验、掉落、复活、退场、剧情事件与胜负判定。
func attack(id: int, target_id: int) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	if _ctx.combat_rules.action_mode(_ctx.combat_rules.weapon_id(_ctx.units[id])) != "combat":
		return SchemaChecks.failure("INVALID_ACTION_MODE")
	if (
		not _ctx.units.has(target_id)
		or not _ctx.map_attack.target_valid(_ctx.units[id], _ctx.units[target_id])
	):
		return SchemaChecks.failure("INVALID_ATTACK_TARGET")
	var promo_check: Dictionary = _ctx.rewards.promotion_preflight()
	if not promo_check["ok"]:
		return promo_check
	promo_check = _ctx.rewards.promotion_drop_preflight(id, target_id)
	if not promo_check["ok"]:
		return promo_check
	var pre_combat_units: Array = _ctx.units_snapshot()
	var actor: Dictionary = _ctx.units[id]
	var target: Dictionary = _ctx.units[target_id]
	var attack_view: Dictionary = preview(id, target_id)
	var resolved: Dictionary = _ctx.resolution.resolve(actor, target, _ctx.commander())
	var resolved_weapons: Dictionary = {
		str(id): _ctx.combat_rules.weapon_id(actor),
		str(target_id): _ctx.combat_rules.weapon_id(target),
	}
	var broken_items: Array[Dictionary] = _ctx.item_rules.broken_items(
		resolved["participants"], _ctx.units
	)
	var strikes: Array[Dictionary] = resolved["strikes"]
	actor["action"] = Enums.ActionState.ACTED
	_ctx.pending_move.clear()
	for unit_state: Dictionary in [actor, target]:
		_ctx.item_rules.cleanup_combat(unit_state)
	var rewards: Dictionary = _ctx.rewards.settle_combat(actor, target, strikes)
	var defeats: Dictionary = _ctx.rewards.finish_defeats([id, target_id])
	var story_events: Dictionary = _ctx.battle_events.combat_events(
		resolved["participants"], defeats["retirements"], _ctx.events
	)
	for retirement: Dictionary in story_events["retirements"]:
		if not retirement.has("revealUnitIds"):
			continue
		var queue: Array[Dictionary] = []
		for identity: Variant in retirement["revealUnitIds"]:
			var unit: Dictionary = _ctx.units.get(int(identity), {})
			if not unit.is_empty() and not unit["visible"] and int(unit["hp"]) > 0:
				queue.append(
					{"unit": int(identity), "from": Vector2i(int(unit["x"]), int(unit["y"]))}
				)
		_ctx.battle_events.reinforce(_ctx.units.values(), retirement["revealUnitIds"])
		for arrival: Dictionary in queue:
			var unit: Dictionary = _ctx.units[int(arrival["unit"])]
			arrival["to"] = Vector2i(int(unit["x"]), int(unit["y"]))
			arrival["revealed"] = unit["visible"]
		retirement.erase("revealUnitIds")
		retirement["arrivalQueue"] = queue
	for event_id: String in story_events["completed"]:
		_ctx.events[event_id] = true
	for identity: int in story_events["flags"]:
		_ctx.units[identity]["flags"] = (
			int(_ctx.units[identity]["flags"]) | int(story_events["flags"][identity])
		)
	_ctx.check_outcome()
	if _ctx.outcome.is_empty() and _ctx.alive(actor):
		actor["action"] = _ctx.acted_state_for(actor)
	return {
		"ok": true,
		"kind": "combat",
		"id": _ctx.take_action_id(),
		"actor": id,
		"target": target_id,
		"participants": resolved["participants"],
		"forecasts": attack_view["forecasts"],
		"resolvedWeapons": resolved_weapons,
		"brokenItems": broken_items,
		"strikes": strikes,
		"rewards": rewards,
		"storyBefore": story_events["before"],
		"retirements": story_events["retirements"],
		"revivals": defeats["revivals"],
		"preCombatUnits": pre_combat_units,
		"preRetirementUnits": defeats["preRetirementUnits"],
		"finalUnits": _ctx.units_snapshot(),
	}


# 预计算范围地图魔法的受影响目标、伤害命中预报与影响格。
func map_preview(id: int, instance_id: String, primary_id: int = -1) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	return _ctx.map_attack.prepare(
		_ctx.units[id],
		instance_id,
		_ctx.units.values(),
		_ctx.round_number,
		_ctx.commander(),
		primary_id
	)


# 施放范围地图魔法并结算经验、退场、复活与阶段快照。
func cast_map(id: int, instance_id: String, primary_id: int = -1) -> Dictionary:
	var prepared: Dictionary = map_preview(id, instance_id, primary_id)
	if not prepared["ok"]:
		return prepared
	var promo_check: Dictionary = _ctx.rewards.promotion_preflight()
	if not promo_check["ok"]:
		return promo_check
	var pre_combat_units: Array = _ctx.units_snapshot()
	var result: Dictionary = _ctx.map_attack.resolve(prepared, _ctx.commander())
	for current: Dictionary in result["changes"]:
		_ctx.units[int(current["id"])] = current
	result.erase("changes")
	_ctx.pending_move.clear()
	var actor: Dictionary = _ctx.units[id]
	var last: Dictionary = _ctx.units[int(result["targetIds"][-1])]
	result["rewards"] = {"experience": {}, "loot": []}
	if int(actor["faction"]) != Enums.Faction.ENEMY:
		var prior_defeats: Array = []
		for target_id: Variant in result["targetIds"].slice(0, -1):
			if int(_ctx.units[int(target_id)]["hp"]) <= 0:
				prior_defeats.append(int(target_id))
		result["rewards"]["experience"] = _ctx.rewards.award_experience(
			actor,
			last,
			_ctx.rewards.experience_kill(last, result["anyKill"], prior_defeats),
			true,
			false
		)
	var defeats: Dictionary = _ctx.rewards.finish_defeats(result["targetIds"])
	result.merge(defeats, true)
	result["id"] = _ctx.take_action_id()
	result["preCombatUnits"] = pre_combat_units
	_ctx.check_outcome()
	if _ctx.outcome.is_empty() and _ctx.alive(actor):
		actor["action"] = _ctx.acted_state_for(actor)
	result["finalUnits"] = _ctx.units_snapshot()
	return result
