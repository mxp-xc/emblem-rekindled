# 战局快照编解码与存档水合模块（内部接缝，供 BattleSession 委托）。
# 集中维护存档恢复时的单位占位、仓库、统计、克隆/召唤代数与宝箱地形重放不变量。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Clones = preload("res://gameplay/battle_clones.gd")
const BattleContext = preload("res://gameplay/battle_context.gd")
const Deployment = preload("res://gameplay/deployment_binder.gd")
const Statistics = preload("res://gameplay/chapter_statistics.gd")
const Summons = preload("res://gameplay/battle_summons.gd")


# 导出可持久化的完整战局快照字典。
static func encode(ctx: BattleContext) -> Dictionary:
	var state: Dictionary = {
		"phase": ctx.phase,
		"round": ctx.round_number,
		"commander": ctx.commander_id,
		"commandPolicy": ctx.command_policy,
		"chapterStats": ctx.chapter_stats.duplicate(true),
		"gold": ctx.gold,
		"outcome": ctx.outcome.duplicate(true),
		"nextActionId": ctx.next_action_id,
		"warehouse": ctx.warehouse.duplicate(true),
		"events": ctx.events.duplicate(true),
		"units": ctx.units.values().duplicate(true),
		"pending_move": ctx.pending_move.duplicate(true),
	}
	if not ctx.campaign.is_empty():
		state["campaign"] = ctx.campaign.duplicate(true)
	if ctx.clone_policy != null:
		state["cloneState"] = ctx.clone_state.duplicate(true)
	if not ctx.summon_state.is_empty():
		state["summonState"] = ctx.summon_state.duplicate(true)
	return state


# 严格校验并从战局快照恢复完整战场状态（原地重置共享 BattleMap 并重放已开宝箱）。
static func restore(ctx: BattleContext, state: Dictionary) -> Dictionary:
	if state.has("chapterStats") and not state["chapterStats"] is Dictionary:
		return SchemaChecks.failure("INVALID_CHAPTER_STATS")
	var statistics: Dictionary = Statistics.decode(state.get("chapterStats"))
	if not statistics["ok"]:
		return statistics
	if not ctx.campaign_rules.valid_context(state.get("campaign", {})):
		return SchemaChecks.failure("INVALID_SAVE_CAMPAIGN")
	var summon_registry: Dictionary = ctx.record_content.get("summonCatalog", {}).get(
		"registry", {}
	)
	var summons_check: Dictionary = Summons.saved_bindings(
		summon_registry, ctx.clone_records, state
	)
	if not summons_check["ok"]:
		return summons_check
	var clones_check: Dictionary = {}
	if ctx.clone_policy != null or state.has("cloneState"):
		var temp_bounds: Vector2i = Deployment.temporary_pool_bounds(ctx.record_content["rules"])
		clones_check = Clones.saved_bindings(
			ctx.clone_policy, ctx.clone_records, state, temp_bounds
		)
		if not clones_check["ok"]:
			return clones_check
	if not _events_valid(ctx, state.get("events")):
		return SchemaChecks.failure("INVALID_SAVE_EVENTS")
	if (
		not SchemaChecks.int_in(state.get("phase"), 0, 0)
		or not SchemaChecks.int_in(state.get("round"), 1, Constants.MAX_INT32)
		or not (
			SchemaChecks.int_in(state.get("commander"), -1, -1)
			or _declared_unit_id(ctx, state.get("commander"))
		)
		or not SchemaChecks.int_in(state.get("nextActionId"), 1, Constants.MAX_INT32)
	):
		return SchemaChecks.failure("INVALID_SAVE_FLOW")
	if (
		not state.get("pending_move") is Dictionary
		or not state["pending_move"].is_empty()
		or not state.get("units") is Array
		or state["units"].size() > ctx.definitions.size()
		or not state.get("warehouse") is Array
		or state["warehouse"].size() > Constants.WAREHOUSE_CAPACITY
	):
		return SchemaChecks.failure("INVALID_SAVE_STATE")
	if not state.get("outcome", {}) is Dictionary or not state.get("outcome", {}).is_empty():
		return SchemaChecks.failure("INVALID_SAVE_OUTCOME")
	if not SchemaChecks.int_in(state.get("gold", ctx.initial_gold), 0, Constants.MAX_GOLD):
		return SchemaChecks.failure("INVALID_SAVE_GOLD")
	var candidate: Dictionary = {}
	var occupied: Dictionary = {}
	var held_ids: Dictionary = {}
	for value: Variant in state["units"]:
		if not value is Dictionary or not _declared_unit_id(ctx, value.get("id")):
			return SchemaChecks.failure("INVALID_SAVE_UNIT")
		var id: int = int(value["id"])
		if not ctx.definitions.has(id) or candidate.has(id):
			return SchemaChecks.failure("INVALID_SAVE_IDENTITY")
		var decoded: Dictionary = ctx.unit_records.decode(value, held_ids)
		if not decoded["ok"]:
			return decoded
		var current: Dictionary = decoded["unit"]
		var cell := Vector2i(int(current["x"]), int(current["y"]))
		if ctx.alive(current):
			if occupied.has(cell):
				return SchemaChecks.failure("INVALID_SAVE_OCCUPANCY")
			occupied[cell] = id
		candidate[id] = current
	for identity: int in ctx.required_ids:
		if not candidate.has(identity):
			return SchemaChecks.failure("INVALID_SAVE_IDENTITY")
	var campaign_data: Dictionary = state.get("campaign", {})
	if campaign_data.has("chapterResult"):
		var party: Array = []
		for actor: Dictionary in candidate.values():
			if actor["formal"]:
				party.append(actor)
		var result: Dictionary = Statistics.validate_result(
			campaign_data["chapterResult"], party, statistics["stats"], true
		)
		if not result["ok"]:
			return result
	var warehouse: Array = state["warehouse"].duplicate(true)
	if not ctx.unit_records.validate_inventory(warehouse, held_ids):
		return SchemaChecks.failure("INVALID_SAVE_WAREHOUSE")
	if (
		not SchemaChecks.is_int(state.get("commandPolicy", 0))
		or not Enums.is_valid_command_policy(int(state.get("commandPolicy", 0)))
	):
		return SchemaChecks.failure("INVALID_SAVE_COMMAND")
	var commander: int = int(state["commander"])
	if (
		commander >= 0
		and (
			not candidate.has(commander)
			or not candidate[commander]["formal"]
			or int(candidate[commander]["faction"]) != Enums.Faction.PLAYER
		)
	):
		return SchemaChecks.failure("INVALID_SAVE_COMMANDER")
	if not ctx.battle_events.outcome(candidate.values(), int(state["round"])).is_empty():
		return SchemaChecks.failure("SAVE_NOT_STABLE")
	ctx.outcome.clear()
	ctx.completion.clear()
	ctx.automatic_queue.clear()
	ctx.assignments.clear()
	ctx.units = candidate
	ctx.reorder_units()
	if ctx.clone_policy != null:
		ctx.clone_state = {
			"nextGeneration": clones_check["nextGeneration"],
			"bindings": clones_check["bindings"],
		}
	ctx.summon_state = (
		{
			"nextGeneration": summons_check["nextGeneration"],
			"bindings": summons_check["bindings"],
		}
		if state.has("summonState")
		else {}
	)
	ctx.campaign = campaign_data.duplicate(true)
	for field: String in ["route", "worldStep"]:
		if ctx.campaign.has(field):
			ctx.campaign[field] = int(ctx.campaign[field])
	ctx.events = state["events"].duplicate(true)
	ctx.battle_map.reset_tiles()
	for location: Dictionary in ctx.battle_map.locations:
		if (
			location["kind"] == "chest"
			and bool(ctx.events.get("location:" + location["id"], false))
		):
			ctx.battle_map.open_chest(location)
	ctx.warehouse = warehouse
	ctx.phase = int(state["phase"])
	ctx.round_number = int(state["round"])
	ctx.commander_id = commander
	ctx.gold = int(state.get("gold", ctx.initial_gold))
	ctx.command_policy = int(state.get("commandPolicy", 0))
	ctx.chapter_stats = statistics["stats"]
	ctx.next_action_id = int(state["nextActionId"])
	ctx.pending_move.clear()
	return {"ok": true}


static func _events_valid(ctx: RefCounted, value: Variant) -> bool:
	if not value is Dictionary:
		return false
	for event_id: Variant in value:
		if not event_id is String or not value[event_id] is bool:
			return false
		if event_id.begins_with("location:") and not ctx.battle_map.has_location_event(event_id):
			return false
	return true


static func _declared_unit_id(ctx: RefCounted, value: Variant) -> bool:
	return SchemaChecks.nonnegative_int(value) and ctx.definitions.has(int(value))
