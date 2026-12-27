# 战局待机、访村/开箱、物品操作与相邻交易子服务（挂接于 BattleSession.support）。
# 开箱通过共享 BattleMap.open_chest 原地更新瓦片，自动同步地形防避、寻路与 AI 视野。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")

var _ctx: RefCounted


# 绑定共享 BattleContext。
func _init(ctx: RefCounted) -> void:
	_ctx = ctx


# 结束指定单位的本回合行动；若站在 waitPickup 隐藏拾取点则自动触发拾取。
func wait_unit(id: int) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	var result: Dictionary = {"ok": true, "kind": "wait", "unit": id}
	if _ctx.phase == Enums.Phase.PLAYER:
		var location: Dictionary = _location_at(id, "waitPickup")
		if not location.is_empty():
			var selected: Dictionary = _resolve_location_reward(location.get("reward"))
			if not selected["ok"]:
				return selected
			var reward: Dictionary = selected["reward"]
			if reward["kind"] == "empty":
				_ctx.events["location:" + location["id"]] = true
				result["location"] = {
					"ok": true,
					"actor": id,
					"locationId": location["id"],
					"claimed": true,
					"reward": reward,
				}
			else:
				result["location"] = _claim_location_item(id, location, reward)
	_ctx.units[id]["action"] = Enums.ActionState.ACTED
	_ctx.pending_move.clear()
	_ctx.check_outcome()
	return result


# 访问单位脚下的村庄/据点，发放固定道具或随机金钱奖励。
func visit_location(id: int) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	var location: Dictionary = _location_at(id, "visit")
	if _ctx.phase != Enums.Phase.PLAYER or location.is_empty():
		return SchemaChecks.failure("NO_VISIT_LOCATION")
	var selected: Dictionary = _resolve_location_reward(location.get("reward"))
	if not selected["ok"]:
		return selected
	var actor: Dictionary = _ctx.units[id]
	var reward: Dictionary = selected["reward"]
	var result: Dictionary = {"ok": true, "kind": "visit", "actor": id, "claimed": true}
	match reward["kind"]:
		"item":
			result = _claim_location_item(id, location, reward)
			result["kind"] = "visit"
		"gold":
			var previous: int = _ctx.gold
			_ctx.gold = mini(Constants.MAX_GOLD, _ctx.gold + int(reward["amount"]))
			result["reward"] = {"kind": "gold", "amount": _ctx.gold - previous}
		"empty":
			result["reward"] = {"kind": "empty"}
	if result["claimed"]:
		_ctx.events["location:" + location["id"]] = true
	actor["action"] = Enums.ActionState.ACTED
	_ctx.pending_move.clear()
	_ctx.check_outcome()
	return result


# 开启单位脚下的宝箱，更新共享 BattleMap 瓦片并触发关联的开箱伏兵/剧情事件。
func open_chest(id: int) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	var location: Dictionary = _location_at(id, "chest")
	if _ctx.phase != Enums.Phase.PLAYER or location.is_empty():
		return SchemaChecks.failure("NO_CHEST")
	var parsed: Dictionary = _parse_chest_reward(location)
	if not parsed["ok"]:
		return parsed
	var fixed_template_id: int = int(parsed["templateId"])
	var gold_reward: int = int(parsed["gold"])
	var empty_reward: bool = bool(parsed["empty"])
	var actor: Dictionary = _ctx.units[id]
	var result: Dictionary = {"ok": true, "kind": "open_chest", "actor": id, "claimed": false}
	var destination: String = (
		"inventory" if actor["inventory"].size() < Constants.BAG_CAPACITY else "warehouse"
	)
	if (
		not empty_reward
		and gold_reward < 0
		and destination == "warehouse"
		and _ctx.warehouse.size() >= Constants.WAREHOUSE_CAPACITY
	):
		result["reason"] = "WAREHOUSE_FULL"
	else:
		var template_id: int = fixed_template_id
		if template_id < 0 and not empty_reward and gold_reward < 0:
			var total: int = 0
			for choice: Dictionary in location["weightedChoices"]:
				total += int(choice["weight"])
			var draw: int = _ctx.roll(total)
			for choice: Dictionary in location["weightedChoices"]:
				draw -= int(choice["weight"])
				if draw < 0:
					template_id = int(choice["templateId"])
					break
		var held: Dictionary = (
			{}
			if empty_reward or gold_reward >= 0
			else {
				"id": "%s:%s:location:%s" % [_ctx.chapter_id, _ctx.battle_id, location["id"]],
				"templateId": template_id,
				"durability":
				int(_ctx.combat_rules.item_definition(template_id)["defaultDurability"]),
			}
		)
		if gold_reward >= 0:
			var previous_gold: int = _ctx.gold
			_ctx.gold = mini(Constants.MAX_GOLD, _ctx.gold + gold_reward)
			result["reward"] = {"kind": "gold", "amount": _ctx.gold - previous_gold}
		elif not empty_reward and destination == "inventory":
			actor["inventory"].append(held)
		elif not empty_reward:
			_ctx.warehouse.append(held)
		_ctx.events["location:" + location["id"]] = true
		_ctx.battle_map.open_chest(location)
		result["claimed"] = true
		if not empty_reward and gold_reward < 0:
			result["rewards"] = {
				"loot": [{"unit": id, "item": held.duplicate(true), "destination": destination}]
			}
		for event: Dictionary in _ctx.location_events:
			if event["locationId"] != location["id"]:
				continue
			var leader: Dictionary = _ctx.units.get(int(event["unitIds"][0]), {})
			if not leader.is_empty() and int(leader["hp"]) > 0 and not leader["visible"]:
				var focus := Vector2i(int(leader["x"]), int(leader["y"]))
				var arrivals: Array = _ctx.battle_events.reinforce(
					_ctx.units.values(), event["unitIds"]
				)
				result["locationEvent"] = {
					"focus": focus,
					"arrivals": arrivals,
					"sequence": event.get("sequence", ""),
				}
			break
	actor["action"] = Enums.ActionState.ACTED
	_ctx.pending_move.clear()
	_ctx.check_outcome()
	return result


# 列出单位当前可执行的物品子操作（use / equip / discard）及其候选项。
func item_options(id: int) -> Dictionary:
	if not _ctx.action_error(id).is_empty():
		return {}
	var options: Dictionary = {}
	for operation: String in ["use", "equip", "discard"]:
		var candidates: Array[Dictionary] = _ctx.item_rules.candidates(_ctx.units[id], operation)
		if not candidates.is_empty():
			options[operation] = candidates
	return options


# 切换单位当前装备的武器（不结束本回合行动）。
func equip_unit(id: int, instance_id: String) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	return _ctx.item_rules.equip(_ctx.units[id], instance_id)


# 丢弃单位背包中的指定可丢弃物品。
func discard_item(id: int, instance_id: String) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	return _ctx.item_rules.discard(_ctx.units[id], instance_id)


# 在战局中使用消耗品（回复道具、圣武器自愈、金之袋、属性果实、晋升纹章）。
func use_item(id: int, instance_id: String) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	var actor: Dictionary = _ctx.units[id]
	var held: Dictionary = _ctx.item_rules.held_item(actor, instance_id)
	if held.is_empty() or not _ctx.item_rules.can_use(actor, held):
		return SchemaChecks.failure("ITEM_NOT_USABLE")
	var template_id: int = int(held["templateId"])
	var item_def: Dictionary = _ctx.combat_rules.item_definition(template_id)
	var result: Dictionary
	if item_def.get("consumableKind", "") == "promotion":
		var checked: Dictionary = _ctx.rewards.promotion_preflight(id)
		if not checked["ok"]:
			return checked
		result = {
			"ok": true,
			"kind": "use_item",
			"effect": "promotion",
			"actor": id,
			"item": instance_id,
			"templateId": template_id,
			"promotion": _ctx.rewards.promote_unit(actor, instance_id),
			"consumed": true,
			"expiredItem": {},
		}
	else:
		result = _ctx.item_rules.apply_consumable(actor, instance_id, _ctx.gold)
		if result["ok"] and result.get("effect", "") == "gold":
			_ctx.gold = int(result["goldAfter"])
	if result["ok"]:
		actor["action"] = Enums.ActionState.ACTED
		_ctx.pending_move.clear()
		_ctx.check_outcome()
	return result


# 列出与指定单位相邻的同阵营可交易目标 ID。
func trade_targets(id: int) -> Array[int]:
	var result: Array[int] = []
	if not _ctx.units.has(id):
		return result
	var actor: Dictionary = _ctx.units[id]
	for candidate: Dictionary in _ctx.units.values():
		var distance: int = (
			absi(int(actor["x"]) - int(candidate["x"]))
			+ absi(int(actor["y"]) - int(candidate["y"]))
		)
		if (
			_ctx.alive(candidate)
			and int(candidate["faction"]) == int(actor["faction"])
			and distance == 1
		):
			result.append(int(candidate["id"]))
	return result


# 返回相邻交易的四邻域高亮格集合。
func trade_field(id: int) -> Dictionary:
	var cells: Dictionary = {}
	if not _ctx.units.has(id):
		return cells
	var actor: Dictionary = _ctx.units[id]
	for direction: Vector2i in Constants.NEIGHBORS:
		var cell := Vector2i(int(actor["x"]), int(actor["y"])) + direction
		if _ctx.battle_map.inside(cell):
			cells[cell] = 1
	return cells


# 进入交易界面并锁定行动者当前位置（防止交易后悔步）。
func begin_trade(id: int, target_id: int) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	if target_id not in trade_targets(id):
		return SchemaChecks.failure("INVALID_TRADE_TARGET")
	_ctx.commit_position(id)
	return {"ok": true, "kind": "begin_trade", "unit": id, "target": target_id}


# 在两单位之间转移或互换一件物品，并自动整理双方当前装备。
func trade_item(
	id: int, target_id: int, instance_id: String, exchange_id: String = ""
) -> Dictionary:
	var error: String = _ctx.action_error(id)
	if not error.is_empty():
		return SchemaChecks.failure(error)
	if target_id not in trade_targets(id):
		return SchemaChecks.failure("INVALID_TRADE_TARGET")
	var source: Dictionary = _ctx.units[id]
	var destination: Dictionary = _ctx.units[target_id]
	if _ctx.item_rules.held_item(source, instance_id).is_empty():
		source = _ctx.units[target_id]
		destination = _ctx.units[id]
	var result: Dictionary = _ctx.item_rules.trade(source, destination, instance_id, exchange_id)
	if result["ok"]:
		_ctx.item_rules.auto_equip(source)
		_ctx.item_rules.auto_equip(destination)
		_ctx.commit_position(id)
	return result


func _location_at(id: int, kind: String) -> Dictionary:
	if not _ctx.units.has(id):
		return {}
	var actor: Dictionary = _ctx.units[id]
	return _ctx.battle_map.pending_location_at(
		Vector2i(int(actor["x"]), int(actor["y"])), kind, _ctx.events
	)


func _claim_location_item(id: int, location: Dictionary, reward: Dictionary) -> Dictionary:
	var actor: Dictionary = _ctx.units[id]
	var result: Dictionary = {
		"ok": true,
		"actor": id,
		"locationId": location["id"],
		"claimed": true,
	}
	var destination: String = (
		"inventory" if actor["inventory"].size() < Constants.BAG_CAPACITY else "warehouse"
	)
	if destination == "warehouse" and _ctx.warehouse.size() >= Constants.WAREHOUSE_CAPACITY:
		result["claimed"] = false
		result["reason"] = "WAREHOUSE_FULL"
		return result
	var template_id: int = int(reward["templateId"])
	var held: Dictionary = {
		"id": "%s:%s:location:%s" % [_ctx.chapter_id, _ctx.battle_id, location["id"]],
		"templateId": template_id,
		"durability": int(_ctx.combat_rules.item_definition(template_id)["defaultDurability"]),
	}
	if destination == "inventory":
		actor["inventory"].append(held)
	else:
		_ctx.warehouse.append(held)
	result["rewards"] = {
		"loot": [{"unit": id, "item": held.duplicate(true), "destination": destination}]
	}
	result["reward"] = reward.duplicate(true)
	_ctx.events["location:" + location["id"]] = true
	return result


func _parse_chest_reward(location: Dictionary) -> Dictionary:
	var fixed_template_id: int = -1
	var gold_reward: int = -1
	var empty_reward: bool = false
	if location.has("reward"):
		var fixed: Variant = location["reward"]
		if (
			location.has("weightedChoices")
			or location.has("emptyWeight")
			or not fixed is Dictionary
			or fixed.get("kind") not in ["item", "goldRange"]
		):
			return SchemaChecks.failure("INVALID_CHEST_REWARD")
		var selected: Dictionary = _resolve_location_reward(fixed)
		if not selected["ok"]:
			return (
				selected
				if fixed.get("kind") == "goldRange"
				else SchemaChecks.failure("INVALID_CHEST_REWARD")
			)
		if selected["reward"]["kind"] == "gold":
			gold_reward = int(selected["reward"]["amount"])
		else:
			fixed_template_id = int(selected["reward"]["templateId"])
	if location.has("emptyWeight"):
		var choices: Variant = location.get("weightedChoices")
		if not SchemaChecks.int_in(location["emptyWeight"], 1, 99) or not choices is Array:
			return SchemaChecks.failure("INVALID_CHEST_REWARD")
		var total: int = int(location["emptyWeight"])
		for choice: Variant in choices:
			if not choice is Dictionary or not SchemaChecks.int_in(choice.get("weight"), 1, 100):
				return SchemaChecks.failure("INVALID_CHEST_REWARD")
			total += int(choice["weight"])
		if total != 100:
			return SchemaChecks.failure("INVALID_CHEST_REWARD")
		var selected: Dictionary = _resolve_location_reward(
			{"kind": "weightedItem", "weightedChoices": choices}
		)
		if not selected["ok"]:
			return selected
		empty_reward = selected["reward"]["kind"] == "empty"
		if not empty_reward:
			fixed_template_id = int(selected["reward"]["templateId"])
	return {
		"ok": true,
		"templateId": fixed_template_id,
		"gold": gold_reward,
		"empty": empty_reward,
	}


func _resolve_location_reward(value: Variant) -> Dictionary:
	if not value is Dictionary:
		return SchemaChecks.failure("INVALID_VISIT_REWARD")
	var template_id: int = -1
	var limit: int = 0
	match value.get("kind"):
		"item":
			if (
				value.size() != 2
				or not SchemaChecks.int_in(value.get("templateId"), 1, Constants.MAX_INT32)
			):
				return SchemaChecks.failure("INVALID_VISIT_REWARD")
			template_id = int(value["templateId"])
		"gold":
			if (
				value.size() != 2
				or not SchemaChecks.int_in(value.get("amount"), 1, Constants.MAX_GOLD)
			):
				return SchemaChecks.failure("INVALID_VISIT_REWARD")
			return {"ok": true, "reward": {"kind": "gold", "amount": int(value["amount"])}}
		"weightedItem":
			if (
				value.size() != 2
				or not value.get("weightedChoices") is Array
				or value["weightedChoices"].is_empty()
			):
				return SchemaChecks.failure("INVALID_VISIT_REWARD")
			var total: int = 0
			for choice: Variant in value["weightedChoices"]:
				if (
					not choice is Dictionary
					or choice.size() != 2
					or not SchemaChecks.int_in(choice.get("weight"), 1, 100)
					or not SchemaChecks.int_in(choice.get("templateId"), 1, Constants.MAX_INT32)
					or _ctx.combat_rules.item_definition(int(choice["templateId"])).is_empty()
				):
					return SchemaChecks.failure("INVALID_VISIT_REWARD")
				total += int(choice["weight"])
			if total > 100:
				return SchemaChecks.failure("INVALID_VISIT_REWARD")
			limit = 100
		"goldRange":
			if (
				value.size() != 3
				or not SchemaChecks.int_in(value.get("minimum"), 1, Constants.MAX_GOLD)
				or not SchemaChecks.int_in(value.get("maximum"), 1, Constants.MAX_GOLD)
				or int(value["minimum"]) > int(value["maximum"])
			):
				return SchemaChecks.failure("INVALID_VISIT_REWARD")
			limit = int(value["maximum"]) - int(value["minimum"]) + 1
		_:
			return SchemaChecks.failure("INVALID_VISIT_REWARD")
	if template_id >= 0:
		if _ctx.combat_rules.item_definition(template_id).is_empty():
			return SchemaChecks.failure("INVALID_VISIT_REWARD")
		return {"ok": true, "reward": {"kind": "item", "templateId": template_id}}
	var draw: Variant = _ctx.raw_random_draw(limit)
	if not SchemaChecks.int_in(draw, 0, limit - 1):
		return SchemaChecks.failure("INVALID_RANDOM_RESULT")
	if value["kind"] == "goldRange":
		return {"ok": true, "reward": {"kind": "gold", "amount": int(draw) + int(value["minimum"])}}
	var remaining: int = int(draw)
	for choice: Dictionary in value["weightedChoices"]:
		remaining -= int(choice["weight"])
		if remaining < 0:
			return {"ok": true, "reward": {"kind": "item", "templateId": int(choice["templateId"])}}
	return {"ok": true, "reward": {"kind": "empty"}}
