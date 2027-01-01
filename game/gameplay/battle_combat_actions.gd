# 战局单挑战斗与地图魔法命令子服务（挂接于 BattleSession.combat）。
# 返回结构化 ActionOutcome（包含 preCombatUnits / preRetirementUnits / finalUnits），
# 使表现层直接消费权威快照，无需自行逆推或修改战局状态。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Pathfinder = preload("res://gameplay/pathfinder.gd")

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


# 计算指定单位（默认全部存活可见敌军）的移动与可用武器射程合并危险区（{Vector2i: 1}）。
func danger_zone(unit_ids: Array = []) -> Dictionary:
	var result: Dictionary = {}
	var ids: Array = unit_ids
	if ids.is_empty():
		ids = []
		for actor: Dictionary in _ctx.units.values():
			if int(actor["faction"]) == Enums.Faction.ENEMY and _ctx.alive(actor):
				ids.append(int(actor["id"]))
	var occupied: Dictionary = {}
	for actor: Dictionary in _ctx.units.values():
		if _ctx.alive(actor):
			occupied[Vector2i(int(actor["x"]), int(actor["y"]))] = int(actor["id"])
	var map_w: int = int(_ctx.battle_map.width)
	var map_h: int = int(_ctx.battle_map.height)
	for raw_id: Variant in ids:
		var uid: int = int(raw_id)
		var actor: Dictionary = _ctx.units.get(uid, {})
		if actor.is_empty() or not _ctx.alive(actor):
			continue
		var ranges: Array[Vector2i] = _weapon_ranges_for(actor)
		if ranges.is_empty():
			continue
		var origin := Vector2i(int(actor["x"]), int(actor["y"]))
		var stand_cells: Array[Vector2i] = [origin]
		if (int(actor.get("policy", 0)) & Enums.AiPolicy.HOLD_POSITION) == 0:
			var reach: Dictionary = Pathfinder.compute_reach(
				actor, _ctx.battle_map, _ctx.units.values(), _ctx.alliances
			)["remaining"]
			for cell: Vector2i in reach:
				if cell != origin and (not occupied.has(cell) or int(occupied[cell]) == uid):
					stand_cells.append(cell)
		for stand: Vector2i in stand_cells:
			for r: Vector2i in ranges:
				for hit: Vector2i in Pathfinder.manhattan_cells(stand, r.x, r.y, map_w, map_h):
					result[hit] = 1
	return result


# 计算单位在给定移动范围内可停靠格展开后的额外攻击边界格（剔除 move_field 自身格）。
func attack_reach_cells(id: int, move_field: Dictionary) -> Dictionary:
	var result: Dictionary = {}
	if not _ctx.units.has(id) or not _ctx.alive(_ctx.units[id]) or move_field.is_empty():
		return result
	var actor: Dictionary = _ctx.units[id]
	var ranges: Array[Vector2i] = _weapon_ranges_for(actor)
	if ranges.is_empty():
		return result
	var occupied: Dictionary = {}
	for unit: Dictionary in _ctx.units.values():
		if _ctx.alive(unit):
			occupied[Vector2i(int(unit["x"]), int(unit["y"]))] = int(unit["id"])
	var map_w: int = int(_ctx.battle_map.width)
	var map_h: int = int(_ctx.battle_map.height)
	for stand: Vector2i in move_field:
		if occupied.has(stand) and int(occupied[stand]) != id:
			continue
		for r: Vector2i in ranges:
			for hit: Vector2i in Pathfinder.manhattan_cells(stand, r.x, r.y, map_w, map_h):
				if not move_field.has(hit):
					result[hit] = 1
	return result


# 为可行动单位计算直接攻击目标敌军的最优移动落点与武器（优先无反击 > 高回避与伤害 > 最近距离）。
func best_attack_stance(id: int, target_id: int) -> Dictionary:
	if (
		not _ctx.can_act(id)
		or not _ctx.units.has(target_id)
		or not _ctx.alive(_ctx.units[target_id])
	):
		return SchemaChecks.failure("INVALID_ATTACK_TARGET")
	var actor: Dictionary = _ctx.units[id]
	var target: Dictionary = _ctx.units[target_id]
	if (
		int(_ctx.alliances[int(actor["faction"])])
		== int(_ctx.alliances[int(target["faction"])])
	):
		return SchemaChecks.failure("INVALID_ATTACK_TARGET")
	var reach: Dictionary = Pathfinder.compute_reach(
		actor, _ctx.battle_map, _ctx.units.values(), _ctx.alliances
	)
	var occupied: Dictionary = {}
	for unit: Dictionary in _ctx.units.values():
		if _ctx.alive(unit):
			occupied[Vector2i(int(unit["x"]), int(unit["y"]))] = int(unit["id"])
	var target_cell := Vector2i(int(target["x"]), int(target["y"]))
	var usable_items: Array[Dictionary] = []
	for held: Dictionary in actor.get("inventory", []):
		if not _ctx.combat_rules.can_equip(actor, held):
			continue
		var tid: int = int(held["templateId"])
		if _ctx.combat_rules.action_mode(tid) != "combat":
			continue
		var def: Dictionary = _ctx.combat_rules.item_definition(tid)
		if def.is_empty() or int(def.get("maxRange", 0)) >= 100:
			continue
		usable_items.append(
			{"item": held, "minRange": int(def["minRange"]), "maxRange": int(def["maxRange"])}
		)
	if usable_items.is_empty():
		return SchemaChecks.failure("NO_USABLE_WEAPON")
	var best_cell := Vector2i(-1, -1)
	var best_item_id: String = ""
	var best_score: int = -1000000
	var commander: Dictionary = _ctx.commander()
	var equipped_id: String = str(actor.get("equippedInstanceId", ""))
	for stand: Vector2i in reach["cost"]:
		if occupied.has(stand) and int(occupied[stand]) != id:
			continue
		var dist_to_target: int = absi(stand.x - target_cell.x) + absi(stand.y - target_cell.y)
		var move_cost: int = int(reach["cost"][stand])
		for entry: Dictionary in usable_items:
			if dist_to_target < int(entry["minRange"]) or dist_to_target > int(entry["maxRange"]):
				continue
			var sim_actor: Dictionary = actor.duplicate(true)
			sim_actor["x"] = stand.x
			sim_actor["y"] = stand.y
			_ctx.item_rules.equip(sim_actor, str(entry["item"]["id"]))
			var fc: Dictionary = _ctx.combat_rules.forecast(sim_actor, target, commander)
			var info: Dictionary = _ctx.combat_rules.information(sim_actor, commander)
			var no_counter_bonus: int = 0 if bool(fc.get("canCounter", false)) else 500
			var current_bonus: int = 20 if str(entry["item"]["id"]) == equipped_id else 0
			var score: int = (
				no_counter_bonus
				+ int(info.get("avoid", 0))
				+ int(fc.get("damage", 0)) * 2
				+ current_bonus
				- move_cost * 3
			)
			if score > best_score:
				best_score = score
				best_cell = stand
				best_item_id = str(entry["item"]["id"])
	if best_cell.x < 0:
		return SchemaChecks.failure("OUT_OF_RANGE")
	return {"ok": true, "cell": best_cell, "itemId": best_item_id}


# 计算选中我方单位在可攻击范围内的全部敌军相克与特攻微标（供沙盘破阵标尺展示）。
func matchup_pins(id: int, move_field: Dictionary) -> Dictionary:
	var result: Dictionary = {}
	if not _ctx.can_act(id) or move_field.is_empty():
		return result
	var actor: Dictionary = _ctx.units[id]
	var reach_outline: Dictionary = attack_reach_cells(id, move_field)
	var commander: Dictionary = _ctx.commander()
	for target: Dictionary in _ctx.units.values():
		if not _ctx.alive(target):
			continue
		if int(_ctx.alliances[int(actor["faction"])]) == int(_ctx.alliances[int(target["faction"])]):
			continue
		var t_cell := Vector2i(int(target["x"]), int(target["y"]))
		if not move_field.has(t_cell) and not reach_outline.has(t_cell):
			continue
		var stance: Dictionary = best_attack_stance(id, int(target["id"]))
		if not stance.get("ok", false):
			continue
		var sim_actor: Dictionary = actor.duplicate(true)
		_ctx.item_rules.equip(sim_actor, str(stance["itemId"]))
		var w_id: int = _ctx.combat_rules.weapon_id(sim_actor)
		var eff_groups: Array = _ctx.combat_rules.item_definition(w_id).get("effectiveGroups", [])
		var fc: Dictionary = _ctx.combat_rules.forecast(sim_actor, target, commander)
		var adv: int = int(fc.get("advantage", 0))
		var eff: bool = false
		for group: Variant in eff_groups:
			if int(group) == int(target.get("classGroup", -1)):
				eff = true
				break
		if adv != 0 or eff:
			result[int(target["id"])] = {"cell": t_cell, "advantage": adv, "effective": eff}
	return result


func _weapon_ranges_for(actor: Dictionary) -> Array[Vector2i]:
	var seen: Dictionary = {}
	var ranges: Array[Vector2i] = []
	for held: Dictionary in actor.get("inventory", []):
		if not _ctx.combat_rules.can_equip(actor, held):
			continue
		var tid: int = int(held["templateId"])
		var def: Dictionary = _ctx.combat_rules.item_definition(tid)
		if def.is_empty():
			continue
		if (
			_ctx.combat_rules.action_mode(tid) == "map_attack"
			and not _ctx.combat_rules.map_attack_available(tid, _ctx.round_number)
		):
			continue
		var max_r: int = int(def.get("maxRange", 0))
		if max_r <= 0 or max_r >= 100:
			continue
		var min_r: int = maxi(1, int(def.get("minRange", 1)))
		var pair := Vector2i(min_r, max_r)
		if not seen.has(pair):
			seen[pair] = true
			ranges.append(pair)
	return ranges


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
