# 战局法杖命令子服务（挂接于 BattleSession.staff）。
# 统一处理治疗、力/魔强化、修理、传送与魔物召唤，完全数据驱动自 rules.json["staffKind"]。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Pathfinder = preload("res://gameplay/pathfinder.gd")
const Summons = preload("res://gameplay/battle_summons.gd")

var _ctx: RefCounted


# 绑定共享 BattleContext。
func _init(ctx: RefCounted) -> void:
	_ctx = ctx


# 查询单位持有的指定法杖对应的操作模式（"heal" / "repair" / "teleport" / "summon" / ""）。
func mode(id: int, instance_id: String) -> String:
	if not _ctx.units.has(id):
		return ""
	var actor: Dictionary = _ctx.units[id]
	return _ctx.item_rules.staff_mode(actor, _ctx.item_rules.held_item(actor, instance_id))


# 生成治疗、修理或传送法杖在棋盘上的作用范围格集合。
func field(id: int, instance_id: String) -> Dictionary:
	if mode(id, instance_id) not in ["heal", "repair", "teleport"]:
		return {}
	var actor: Dictionary = _ctx.units[id]
	var held: Dictionary = _ctx.item_rules.held_item(actor, instance_id)
	var template_id: int = int(held["templateId"])
	var item: Dictionary = _ctx.combat_rules.item_definition(template_id)
	if int(item["maxRange"]) >= 100:
		return {}
	return Pathfinder.manhattan_cells(
		Vector2i(int(actor["x"]), int(actor["y"])),
		int(item["minRange"]),
		int(item["maxRange"]),
		_ctx.battle_map.width,
		_ctx.battle_map.height
	)


# 列出指定法杖当前可生效的同盟目标单位 ID 列表。
func targets(id: int, instance_id: String) -> Array[int]:
	var staff_kind: String = mode(id, instance_id)
	var result: Array[int] = []
	if staff_kind.is_empty():
		return result
	var actor: Dictionary = _ctx.units[id]
	if staff_kind == "heal":
		for candidate: Dictionary in _ctx.units.values():
			if (
				_ctx.alive(candidate)
				and (
					int(_ctx.alliances[int(actor["faction"])])
					== int(_ctx.alliances[int(candidate["faction"])])
				)
				and _ctx.item_rules.can_heal(actor, candidate, instance_id)
			):
				result.append(int(candidate["id"]))
		return result
	if staff_kind not in ["repair", "teleport"]:
		return result
	for candidate: Dictionary in _ctx.units.values():
		if (
			candidate["visible"]
			and int(candidate["id"]) != id
			and (
				int(_ctx.alliances[int(candidate["faction"])])
				== int(_ctx.alliances[int(actor["faction"])])
			)
			and (
				(
					absi(int(candidate["x"]) - int(actor["x"]))
					+ absi(int(candidate["y"]) - int(actor["y"]))
				)
				== 1
			)
		):
			result.append(int(candidate["id"]))
	return result


# 施放治疗之杖、远愈之杖、力之杖或魔之杖。
func heal(id: int, target_id: int, instance_id: String) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	if mode(id, instance_id) != "heal" or target_id not in targets(id, instance_id):
		return SchemaChecks.failure("INVALID_HEAL_TARGET")
	var promo_check: Dictionary = _ctx.rewards.promotion_preflight()
	if not promo_check["ok"]:
		return promo_check
	var actor: Dictionary = _ctx.units[id]
	var result: Dictionary = _ctx.item_rules.apply_heal_staff(
		actor, _ctx.units[target_id], instance_id
	)
	if not result["ok"]:
		return result
	_finish_staff(actor, result)
	return result


# 列出修理之杖选中目标身上可修复的持有物品快照。
func repair_options(id: int, target_id: int, instance_id: String) -> Array[Dictionary]:
	var items: Array[Dictionary] = []
	if mode(id, instance_id) == "repair" and target_id in targets(id, instance_id):
		for held: Dictionary in _ctx.units[target_id]["inventory"]:
			items.append(held.duplicate(true))
	return items


# 施放修理之杖，将目标指定物品耐久恢复至默认上限。
func repair(id: int, target_id: int, instance_id: String, repaired_id: String) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	if mode(id, instance_id) != "repair" or target_id not in targets(id, instance_id):
		return SchemaChecks.failure("INVALID_REPAIR_TARGET")
	var repaired: Dictionary = _ctx.item_rules.held_item(_ctx.units[target_id], repaired_id)
	if repaired.is_empty():
		return SchemaChecks.failure("ITEM_NOT_OWNED")
	var checked: Dictionary = _ctx.rewards.promotion_preflight()
	if not checked["ok"]:
		return checked
	var before: int = int(repaired["durability"])
	repaired["durability"] = int(
		_ctx.combat_rules.item_definition(int(repaired["templateId"]))["defaultDurability"]
	)
	var actor: Dictionary = _ctx.units[id]
	var result: Dictionary = {
		"ok": true,
		"kind": "repair",
		"actor": id,
		"target": target_id,
		"item": instance_id,
		"repairedItem": repaired.duplicate(true),
		"durabilityBefore": before,
		"durabilityAfter": repaired["durability"],
		"expiredItem": _ctx.item_rules.consume_held(actor, instance_id),
	}
	_finish_staff(actor, result)
	return result


# 计算传送之杖可将目标传送到的全图合法空位集合。
func teleport_field(id: int, target_id: int, instance_id: String) -> Dictionary:
	var cells: Dictionary = {}
	if mode(id, instance_id) != "teleport" or target_id not in targets(id, instance_id):
		return cells
	var occupied: Dictionary = {}
	for unit: Dictionary in _ctx.units.values():
		if unit["visible"]:
			occupied[Vector2i(int(unit["x"]), int(unit["y"]))] = true
	for y: int in range(_ctx.battle_map.height):
		for x: int in range(_ctx.battle_map.width):
			var cell := Vector2i(x, y)
			if not occupied.has(cell) and _ctx.battle_map.base_passable(cell):
				cells[cell] = 1
	return cells


# 施放传送之杖将相邻友军传送至指定落点。
func teleport(id: int, target_id: int, instance_id: String, destination: Vector2i) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	if not teleport_field(id, target_id, instance_id).has(destination):
		return SchemaChecks.failure("INVALID_TELEPORT_DESTINATION")
	var checked: Dictionary = _ctx.rewards.promotion_preflight()
	if not checked["ok"]:
		return checked
	var target: Dictionary = _ctx.units[target_id]
	var origin := Vector2i(int(target["x"]), int(target["y"]))
	target["x"] = destination.x
	target["y"] = destination.y
	var actor: Dictionary = _ctx.units[id]
	var result: Dictionary = {
		"ok": true,
		"kind": "teleport",
		"actor": id,
		"target": target_id,
		"item": instance_id,
		"from": origin,
		"to": destination,
		"expiredItem": _ctx.item_rules.consume_held(actor, instance_id),
	}
	_finish_staff(actor, result)
	return result


# 检查单位是否具备使用召唤之杖且周围有可用落点的条件。
func can_summon(id: int, instance_id: String) -> bool:
	if not _ctx.units.has(id) or mode(id, instance_id) != "summon":
		return false
	return Summons.placement(_ctx.units[id], _ctx.units.values(), _ctx.battle_map)["ok"]


# 施放召唤之杖在相邻空位生成新魔物单位并更新召唤绑定记录。
func summon(id: int, instance_id: String) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	if not can_summon(id, instance_id):
		return SchemaChecks.failure("SUMMON_NOT_AVAILABLE")
	var promo_check: Dictionary = _ctx.rewards.promotion_preflight()
	if not promo_check["ok"]:
		return promo_check
	var born: Dictionary = _ctx.summons.birth(
		_ctx.units[id],
		_ctx.units.values(),
		_ctx.warehouse,
		_ctx.summon_state,
		int(_ctx.clone_state.get("nextGeneration", 1)) - 1
	)
	if not born["ok"]:
		return born
	var identity: int = int(born["unit"]["id"])
	_ctx.units.erase(identity)
	_ctx.units[identity] = born["unit"]
	_ctx.definitions[identity] = born["unit"].duplicate(true)
	if identity not in _ctx.required_ids:
		_ctx.required_ids.append(identity)
	_ctx.deployment_order.erase(identity)
	_ctx.deployment_order.append(identity)
	var bindings: Array = _ctx.summon_state.get("bindings", []).filter(
		func(binding: Dictionary) -> bool: return int(binding["unitId"]) != identity
	)
	bindings.append(born["binding"])
	_ctx.summon_state = {
		"nextGeneration": int(born["binding"]["generation"]) + 1,
		"bindings": bindings,
	}
	_ctx.record_content["units"] = _ctx.definitions.values()
	var actor: Dictionary = _ctx.units[id]
	var result: Dictionary = {
		"ok": true,
		"kind": "summon",
		"actor": id,
		"item": instance_id,
		"expiredItem": _ctx.item_rules.consume_held(actor, instance_id),
		"births": [{"unit": identity, "from": born["from"], "to": born["to"], "revealed": true}],
	}
	_finish_staff(actor, result)
	return result


func _finish_staff(actor: Dictionary, result: Dictionary) -> void:
	result["rewards"] = {
		"experience":
		(
			_ctx.rewards.award_experience(actor, {}, false, true, false)
			if int(actor["faction"]) == Enums.Faction.PLAYER
			else {}
		),
		"loot": [],
	}
	actor["action"] = Enums.ActionState.ACTED
	_ctx.pending_move.clear()
	_ctx.check_outcome()
