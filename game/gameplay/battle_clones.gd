# 周期性敌人克隆增援规则与存档状态代数校验模块。
# 统一复用 SchemaChecks 与 DomainConstants，按 chapterRules 校验临时槽位重叠边界。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")

var _definition: Dictionary
var _records: Array
var _combat: RefCounted
var _inventory: RefCounted
var _item_prefix: String
var _random_source: Callable
var _temp_bounds: Vector2i


# 绑定关卡克隆策略声明、规则对象与随机数源。
func _init(
	content: Dictionary,
	combat: RefCounted,
	inventory: RefCounted,
	random_source: Callable = Callable()
) -> void:
	_records = content.get("deployments", [])
	_temp_bounds = _temporary_bounds(content["rules"].get("chapterRules", {}))
	_definition = definition(content.get("story", {}).get("periodicClones"), _records, _temp_bounds)
	_combat = combat
	_inventory = inventory
	_random_source = random_source
	_item_prefix = "%s:%s:clone_" % [content["entry"]["id"], content["entry"]["battleId"]]


# 校验关卡故事中声明的 periodicClones 规则并索引模板部署记录。
static func definition(
	policy: Variant, records: Array, temp_bounds: Vector2i = Vector2i(95, 104)
) -> Dictionary:
	if policy == null:
		return {"ok": true, "enabled": false, "policy": {}, "templateIndices": {}}
	if (
		not policy is Dictionary
		or not SchemaChecks.non_empty_string(policy.get("id"))
		or not policy.get("pool") is Array
		or policy["pool"].size() != 2
		or not SchemaChecks.int_in(policy["pool"][0], 0, Constants.MAX_INT32)
		or not SchemaChecks.int_in(policy["pool"][1], int(policy["pool"][0]), Constants.MAX_INT32)
	):
		return SchemaChecks.failure("INVALID_CLONE_DEFINITION")
	var normalized: Dictionary = {
		"id": policy["id"],
		"pool": [int(policy["pool"][0]), int(policy["pool"][1])],
	}
	var parsed: Dictionary = _parse_schedule(policy, normalized)
	if not parsed["ok"]:
		return parsed
	var groups: Array = parsed["groups"]
	var templates: Dictionary = {}
	for group: Dictionary in groups:
		if not group.get("templateUnitIds") is Array or group["templateUnitIds"].is_empty():
			return SchemaChecks.failure("INVALID_CLONE_DEFINITION")
		var identities: Array[int] = []
		for identity: Variant in group["templateUnitIds"]:
			if (
				not SchemaChecks.int_in(identity, 0, Constants.MAX_INT32)
				or int(identity) in identities
				or (normalized.has("conditionalEvery") and templates.has(int(identity)))
			):
				return SchemaChecks.failure("INVALID_CLONE_DEFINITION")
			identities.append(int(identity))
			templates[int(identity)] = -1
		group["templateUnitIds"] = identities
	var seen: Dictionary = {}
	for index: int in range(records.size()):
		var record: Variant = records[index]
		if not record is Dictionary or not SchemaChecks.int_in(record.get("sourceId"), 0, 255):
			return SchemaChecks.failure("INVALID_CLONE_DEPLOYMENT")
		var identity: Variant = record.get("id", record["sourceId"])
		if not SchemaChecks.int_in(identity, 0, Constants.MAX_INT32) or seen.has(int(identity)):
			return SchemaChecks.failure("INVALID_CLONE_DEPLOYMENT")
		seen[int(identity)] = true
		var in_pool: bool = (
			int(identity) >= int(normalized["pool"][0])
			and int(identity) <= int(normalized["pool"][1])
		)
		if not templates.has(int(identity)):
			if (
				in_pool
				or (
					record.has("deploymentSlot")
					and _pool_overlaps_temporary(normalized, temp_bounds)
				)
			):
				return SchemaChecks.failure("INVALID_CLONE_POOL")
			continue
		if (
			record.get("formal", false) != false
			or int(record.get("faction", -1)) != Enums.Faction.ENEMY
			or record.has("deploymentSlot")
			or record.get("temporary", false) != false
			or not SchemaChecks.int_in(record.get("classId"), 0, 40)
		):
			return SchemaChecks.failure("INVALID_CLONE_TEMPLATE")
		templates[int(identity)] = index
	for index: int in templates.values():
		if index < 0:
			return SchemaChecks.failure("MISSING_CLONE_TEMPLATE")
	if not _validate_gates(normalized, seen):
		return SchemaChecks.failure("INVALID_CLONE_GATE")
	return {"ok": true, "enabled": true, "policy": normalized, "templateIndices": templates}


# 读档前拆离动态克隆单位并校验克隆事件历史与代数一致性。
static func saved_bindings(
	policy: Variant, records: Array, state: Dictionary, temp_bounds: Vector2i = Vector2i(95, 104)
) -> Dictionary:
	var declared: Dictionary = definition(policy, records, temp_bounds)
	if not declared["ok"]:
		return declared
	if not state.get("units") is Array:
		return SchemaChecks.failure("INVALID_CLONE_SAVE")
	if not declared["enabled"]:
		if state.has("cloneState") and state["cloneState"] != {}:
			return SchemaChecks.failure("UNDECLARED_CLONE_STATE")
		return {
			"ok": true,
			"staticUnits": state["units"].duplicate(true),
			"bindings": [],
			"nextGeneration": 1,
			"replacedIndices": [],
		}
	var normalized: Dictionary = declared["policy"]
	var random_mode: bool = normalized.has("randomEachRound")
	var conditional_mode: bool = normalized.has("conditionalEvery")
	if (
		not SchemaChecks.int_in(
			state.get("round"), 1, Constants.MAX_INT32 if random_mode or conditional_mode else 32767
		)
		or not SchemaChecks.int_in(state.get("phase"), 0, 0)
		or not state.get("events") is Dictionary
	):
		return SchemaChecks.failure("INVALID_CLONE_SAVE")
	if not _saved_gates_valid(normalized, state["units"]):
		return SchemaChecks.failure("INVALID_CLONE_GATE")
	var event_check: Dictionary = _validate_saved_events(normalized, state)
	if not event_check["ok"]:
		return event_check
	var current: Dictionary = current_bindings(
		policy, records, state["units"], state.get("cloneState"), temp_bounds
	)
	if current["ok"] and int(current["nextGeneration"]) > int(event_check["attempts"]) + 1:
		return SchemaChecks.failure("INVALID_CLONE_GENERATION")
	return current


# 关卡投影阶段使用的动态克隆单位拆离校验（不构造伪造回合事件历史）。
static func current_bindings(
	policy: Variant,
	records: Array,
	units: Array,
	clone_state: Variant,
	temp_bounds: Vector2i = Vector2i(95, 104)
) -> Dictionary:
	var declared: Dictionary = definition(policy, records, temp_bounds)
	if not declared["ok"]:
		return declared
	if not declared["enabled"]:
		if clone_state != null and clone_state != {}:
			return SchemaChecks.failure("UNDECLARED_CLONE_STATE")
		return {
			"ok": true,
			"staticUnits": units.duplicate(true),
			"bindings": [],
			"nextGeneration": 1,
			"replacedIndices": [],
		}
	var normalized: Dictionary = declared["policy"]
	var attempts: int = (
		Constants.MAX_INT32 - 1
		if normalized.has("randomEachRound") or normalized.has("conditionalEvery")
		else _attempts_through(normalized, int(normalized["throughRound"]))
	)
	return _saved_actors(declared, records, units, clone_state, attempts)


# 规划当前回合敌军阶段结束后的克隆波次，在统一显形前先构造所有隐藏克隆体。
func plan_wave(
	round_number: int,
	ordered_units: Dictionary,
	warehouse: Array,
	clone_state: Dictionary,
	completed_events: Dictionary
) -> Dictionary:
	if not _definition["ok"]:
		return _definition.duplicate(true)
	var units: Dictionary = ordered_units.duplicate(true)
	var next_state: Dictionary = clone_state.duplicate(true)
	var result: Dictionary = {
		"ok": true,
		"units": units,
		"cloneState": next_state,
		"birthIds": [],
		"origins": {},
		"eventId": "",
		"skipped": false,
	}
	if not _definition["enabled"]:
		return result
	var policy: Dictionary = _definition["policy"]
	var templates: Array = _templates_due(policy, round_number)
	var random_mode: bool = policy.has("randomEachRound")
	var conditional_mode: bool = policy.has("conditionalEvery")
	var count: int = templates.size()
	if random_mode and round_number >= int(policy["randomEachRound"]["fromRound"]):
		count = int(policy["randomEachRound"]["count"])
	var event_id: String = _event_id(policy, round_number)
	var skipped_id: String = _skipped_event_id(policy, round_number)
	var due_conditional: bool = (
		conditional_mode
		and round_number > 0
		and round_number % int(policy["conditionalEvery"]["period"]) == 0
	)
	if (
		(count == 0 and not due_conditional)
		or completed_events.get(event_id, false)
		or completed_events.get(skipped_id, false)
	):
		return result
	var attempts: int = _attempts_through(
		policy, round_number - 1 if random_mode or conditional_mode else int(policy["throughRound"])
	)
	var valid: Dictionary = _saved_actors(
		_definition, _records, units.values(), next_state, attempts
	)
	if not valid["ok"]:
		return valid
	if due_conditional:
		for group: Dictionary in policy["conditionalEvery"]["groups"]:
			var gate: int = int(group["whenUnitVisible"])
			if not units.has(gate) or not units[gate].get("visible") is bool:
				return SchemaChecks.failure("INVALID_CLONE_GATE")
			if units[gate]["visible"]:
				templates.append_array(group["templateUnitIds"])
		count = templates.size()
	if random_mode and policy["randomEachRound"].has("whenUnitHidden"):
		var gate: int = int(policy["randomEachRound"]["whenUnitHidden"])
		if not units.has(gate) or not units[gate].get("visible") is bool:
			return SchemaChecks.failure("INVALID_CLONE_GATE")
		if units[gate]["visible"]:
			result["eventId"] = skipped_id
			result["skipped"] = true
			return result
	if random_mode and not _random_source.is_valid():
		return SchemaChecks.failure("MISSING_CLONE_RANDOM_SOURCE")
	next_state["bindings"] = valid["bindings"]
	next_state["nextGeneration"] = valid["nextGeneration"]
	var held_ids: Dictionary = {}
	for actor: Dictionary in units.values():
		for held: Dictionary in actor["inventory"]:
			held_ids[held["id"]] = true
	for held: Dictionary in warehouse:
		held_ids[held["id"]] = true
	for index: int in range(count):
		var template_id: int
		if random_mode:
			var choices: Array = policy["randomEachRound"]["templateUnitIds"]
			template_id = int(choices[int(_random_source.call(choices.size()))])
		else:
			template_id = int(templates[index])
		var source: Dictionary = units[template_id].duplicate(true)
		var family: int = int(_definition["templateIndices"][template_id])
		for binding: Dictionary in next_state["bindings"]:
			if int(binding["unitId"]) == template_id:
				family = int(binding["templateDeploymentIndex"])
		var identity: int = _free_identity(policy, units)
		if identity < 0:
			continue
		var generation: int = int(next_state["nextGeneration"])
		if generation >= Constants.MAX_INT32:
			return SchemaChecks.failure("CLONE_GENERATION_EXHAUSTED")
		var born: Dictionary = _birth(source, identity, generation, held_ids)
		if not born["ok"]:
			return born
		units.erase(identity)
		units[identity] = born["unit"]
		next_state["bindings"] = next_state["bindings"].filter(
			func(binding: Dictionary) -> bool: return int(binding["unitId"]) != identity
		)
		next_state["bindings"].append(
			{"unitId": identity, "generation": generation, "templateDeploymentIndex": family}
		)
		next_state["nextGeneration"] = generation + 1
		result["birthIds"].append(identity)
		result["origins"][identity] = Vector2i(int(source["x"]), int(source["y"]))
	result["eventId"] = event_id
	return result


func _birth(source: Dictionary, identity: int, generation: int, held_ids: Dictionary) -> Dictionary:
	var actor: Dictionary = source.duplicate(true)
	for key: String in ["deploymentIndex", "deploymentSlot", "temporary"]:
		actor.erase(key)
	(
		actor
		. merge(
			{
				"id": identity,
				"faction": Enums.Faction.ENEMY,
				"formal": false,
				"visible": false,
				"flags": Enums.UnitFlag.HIDDEN,
				"hp": int(source["maxHp"]),
				"policy": 0,
				"action": Enums.ActionState.READY,
				"experience": 0,
				"proficiency": 0,
				"inventory": [],
				"equippedInstanceId": "",
			},
			true
		)
	)
	var item_templates: Array[int] = []
	var drop: int = int(source["dropTemplateId"])
	for held: Dictionary in source["inventory"]:
		if int(held["templateId"]) != drop:
			item_templates.append(int(held["templateId"]))
	if drop > 0:
		item_templates.append(drop)
	for template_id: int in item_templates:
		if actor["inventory"].size() >= Constants.BAG_CAPACITY:
			break
		var item: Dictionary = _combat.item_definition(template_id)
		if item.is_empty():
			return SchemaChecks.failure("INVALID_CLONE_ITEM")
		var candidate: String = (
			"%s%d:item_%d" % [_item_prefix, generation, actor["inventory"].size()]
		)
		var item_id: String = candidate
		var suffix: int = 1
		while held_ids.has(item_id):
			item_id = "%s:%d" % [candidate, suffix]
			suffix += 1
		held_ids[item_id] = true
		actor["inventory"].append(
			{"id": item_id, "templateId": template_id, "durability": int(item["defaultDurability"])}
		)
	_inventory.auto_equip(actor)
	return {"ok": true, "unit": actor}


static func _parse_schedule(policy: Dictionary, normalized: Dictionary) -> Dictionary:
	var groups: Array = []
	if policy.has("randomEachRound"):
		var schedule: Variant = policy["randomEachRound"]
		if (
			policy.size() != 3
			or not schedule is Dictionary
			or schedule.size() != (4 if schedule.has("whenUnitHidden") else 3)
			or not SchemaChecks.int_in(schedule.get("fromRound"), 1, Constants.MAX_INT32)
			or not SchemaChecks.int_in(schedule.get("count"), 1, 127)
			or (
				schedule.has("whenUnitHidden")
				and not SchemaChecks.int_in(schedule["whenUnitHidden"], 0, Constants.MAX_INT32)
			)
		):
			return SchemaChecks.failure("INVALID_CLONE_DEFINITION")
		normalized["randomEachRound"] = {
			"fromRound": int(schedule["fromRound"]),
			"count": int(schedule["count"]),
			"templateUnitIds": schedule.get("templateUnitIds"),
		}
		if schedule.has("whenUnitHidden"):
			normalized["randomEachRound"]["whenUnitHidden"] = int(schedule["whenUnitHidden"])
		groups.append(normalized["randomEachRound"])
	elif policy.has("conditionalEvery"):
		var schedule: Variant = policy["conditionalEvery"]
		if (
			policy.size() != 3
			or not schedule is Dictionary
			or schedule.size() != 3
			or not SchemaChecks.int_in(schedule.get("period"), 1, 32767)
			or not schedule.get("groups") is Array
			or schedule["groups"].is_empty()
			or not schedule.get("reservedUnitIds") is Array
		):
			return SchemaChecks.failure("INVALID_CLONE_DEFINITION")
		normalized["conditionalEvery"] = {"period": int(schedule["period"]), "groups": []}
		var gates: Array[int] = []
		for branch: Variant in schedule["groups"]:
			if (
				not branch is Dictionary
				or branch.size() != 2
				or not SchemaChecks.int_in(branch.get("whenUnitVisible"), 0, Constants.MAX_INT32)
				or int(branch["whenUnitVisible"]) in gates
			):
				return SchemaChecks.failure("INVALID_CLONE_DEFINITION")
			gates.append(int(branch["whenUnitVisible"]))
			var group: Dictionary = {
				"whenUnitVisible": int(branch["whenUnitVisible"]),
				"templateUnitIds": branch.get("templateUnitIds"),
			}
			normalized["conditionalEvery"]["groups"].append(group)
			groups.append(group)
		if not schedule["reservedUnitIds"].is_empty():
			var reserved: Dictionary = {"templateUnitIds": schedule["reservedUnitIds"]}
			groups.append(reserved)
			normalized["conditionalEvery"]["reservedUnitIds"] = reserved["templateUnitIds"]
	else:
		if (
			policy.size() != 4
			or not SchemaChecks.int_in(policy.get("throughRound"), 1, 32767)
			or not policy.get("branches") is Array
			or policy["branches"].is_empty()
		):
			return SchemaChecks.failure("INVALID_CLONE_DEFINITION")
		normalized["throughRound"] = int(policy["throughRound"])
		normalized["branches"] = []
		for branch: Variant in policy["branches"]:
			if (
				not branch is Dictionary
				or branch.size() != 2
				or not SchemaChecks.int_in(branch.get("period"), 1, 32767)
			):
				return SchemaChecks.failure("INVALID_CLONE_DEFINITION")
			var group: Dictionary = {
				"period": int(branch["period"]),
				"templateUnitIds": branch.get("templateUnitIds"),
			}
			normalized["branches"].append(group)
			groups.append(group)
	return {"ok": true, "groups": groups}


static func _validate_gates(normalized: Dictionary, seen: Dictionary) -> bool:
	var pool_lo: int = int(normalized["pool"][0])
	var pool_hi: int = int(normalized["pool"][1])
	if normalized.has("randomEachRound") and normalized["randomEachRound"].has("whenUnitHidden"):
		var gate: int = int(normalized["randomEachRound"]["whenUnitHidden"])
		if not seen.has(gate) or (gate >= pool_lo and gate <= pool_hi):
			return false
	if normalized.has("conditionalEvery"):
		for group: Dictionary in normalized["conditionalEvery"]["groups"]:
			var gate: int = int(group["whenUnitVisible"])
			if not seen.has(gate) or (gate >= pool_lo and gate <= pool_hi):
				return false
	return true


static func _saved_gates_valid(normalized: Dictionary, units: Array) -> bool:
	if normalized.has("randomEachRound") and normalized["randomEachRound"].has("whenUnitHidden"):
		var gate_id: int = int(normalized["randomEachRound"]["whenUnitHidden"])
		if not _has_gate_actor(units, gate_id):
			return false
	if normalized.has("conditionalEvery"):
		for group: Dictionary in normalized["conditionalEvery"]["groups"]:
			if not _has_gate_actor(units, int(group["whenUnitVisible"])):
				return false
	return true


static func _has_gate_actor(units: Array, gate_id: int) -> bool:
	for actor: Variant in units:
		if (
			actor is Dictionary
			and SchemaChecks.is_int(actor.get("id"))
			and int(actor["id"]) == gate_id
			and actor.get("visible") is bool
		):
			return true
	return false


static func _validate_saved_events(normalized: Dictionary, state: Dictionary) -> Dictionary:
	var random_mode: bool = normalized.has("randomEachRound")
	var conditional_mode: bool = normalized.has("conditionalEvery")
	var gated: bool = random_mode and normalized["randomEachRound"].has("whenUnitHidden")
	var state_round: int = int(state["round"])
	var expected: Dictionary = {}
	var attempts: int = 0
	if conditional_mode:
		attempts = _attempts_through(normalized, state_round - 1)
	elif not random_mode:
		for round_number: int in range(1, int(normalized["throughRound"]) + 1):
			var branch: Array = _templates_due(normalized, round_number)
			if branch.is_empty():
				continue
			var event_id: String = _event_id(normalized, round_number)
			var completed: bool = round_number < state_round
			expected[event_id] = completed
			if completed:
				attempts += branch.size()
	var marked_rounds: Dictionary = {}
	var active_rounds: int = 0
	for event_id: Variant in state["events"]:
		if not event_id is String or not state["events"][event_id] is bool:
			return SchemaChecks.failure("INVALID_CLONE_EVENTS")
		var prefix: String = normalized["id"] + ":round_"
		var skipped_prefix: String = normalized["id"] + ":skip_round_"
		var skipped: bool = event_id.begins_with(skipped_prefix)
		if not event_id.begins_with(prefix) and not skipped:
			continue
		if conditional_mode:
			if skipped:
				return SchemaChecks.failure("INVALID_CLONE_EVENTS")
			var suffix: String = event_id.trim_prefix(prefix)
			if not suffix.is_valid_int() or suffix != str(int(suffix)):
				return SchemaChecks.failure("INVALID_CLONE_EVENTS")
			var event_round: int = int(suffix)
			if (
				event_round < 1
				or event_round >= state_round
				or event_round % int(normalized["conditionalEvery"]["period"]) != 0
				or not state["events"][event_id]
			):
				return SchemaChecks.failure("INVALID_CLONE_EVENTS")
			marked_rounds[event_round] = true
		elif not random_mode:
			if not expected.has(event_id):
				return SchemaChecks.failure("INVALID_CLONE_EVENTS")
		else:
			if skipped and not gated:
				return SchemaChecks.failure("INVALID_CLONE_EVENTS")
			var suffix: String = event_id.trim_prefix(skipped_prefix if skipped else prefix)
			if not suffix.is_valid_int() or suffix != str(int(suffix)):
				return SchemaChecks.failure("INVALID_CLONE_EVENTS")
			var event_round: int = int(suffix)
			if (
				event_round < int(normalized["randomEachRound"]["fromRound"])
				or event_round >= state_round
				or not state["events"][event_id]
				or marked_rounds.has(event_round)
			):
				return SchemaChecks.failure("INVALID_CLONE_EVENTS")
			marked_rounds[event_round] = true
			if not skipped:
				active_rounds += 1
	if conditional_mode:
		var completed: int = int((state_round - 1) / int(normalized["conditionalEvery"]["period"]))
		if marked_rounds.size() != completed:
			return SchemaChecks.failure("INVALID_CLONE_EVENTS")
	elif random_mode:
		var completed_rounds: int = maxi(
			0, state_round - int(normalized["randomEachRound"]["fromRound"])
		)
		if marked_rounds.size() != completed_rounds:
			return SchemaChecks.failure("INVALID_CLONE_EVENTS")
		attempts = mini(
			Constants.MAX_INT32 - 1, active_rounds * int(normalized["randomEachRound"]["count"])
		)
	else:
		for event_id: String in expected:
			if state["events"].get(event_id, false) != expected[event_id]:
				return SchemaChecks.failure("INVALID_CLONE_EVENTS")
	return {"ok": true, "attempts": attempts}


static func _saved_actors(
	declared: Dictionary, records: Array, units: Array, clone_state: Variant, attempts: int
) -> Dictionary:
	if (
		not clone_state is Dictionary
		or clone_state.size() != 2
		or not SchemaChecks.int_in(clone_state.get("nextGeneration"), 1, attempts + 1)
		or not clone_state.get("bindings") is Array
	):
		return SchemaChecks.failure("INVALID_CLONE_STATE")
	var actors: Dictionary = {}
	for actor: Variant in units:
		if (
			not actor is Dictionary
			or not SchemaChecks.int_in(actor.get("id"), 0, Constants.MAX_INT32)
			or actors.has(int(actor["id"]))
		):
			return SchemaChecks.failure("INVALID_CLONE_ACTOR")
		actors[int(actor["id"])] = actor
	for identity: int in declared["templateIndices"]:
		if not actors.has(identity):
			return SchemaChecks.failure("MISSING_CLONE_TEMPLATE")
	var bindings: Array[Dictionary] = []
	var dynamic: Dictionary = {}
	var generations: Dictionary = {}
	var highest: int = 0
	var policy: Dictionary = declared["policy"]
	for value: Variant in clone_state["bindings"]:
		if (
			not value is Dictionary
			or value.size() != 3
			or not SchemaChecks.int_in(
				value.get("unitId"), int(policy["pool"][0]), int(policy["pool"][1])
			)
			or not SchemaChecks.int_in(value.get("generation"), 1, attempts)
			or not SchemaChecks.int_in(value.get("templateDeploymentIndex"), 0, records.size() - 1)
			or int(value["templateDeploymentIndex"]) not in declared["templateIndices"].values()
		):
			return SchemaChecks.failure("INVALID_CLONE_BINDING")
		var identity: int = int(value["unitId"])
		var generation: int = int(value["generation"])
		var family: int = int(value["templateDeploymentIndex"])
		if dynamic.has(identity) or generations.has(generation) or not actors.has(identity):
			return SchemaChecks.failure("INVALID_CLONE_BINDING")
		var actor: Dictionary = actors[identity]
		if (
			int(actor.get("sourceId", -1)) != int(records[family]["sourceId"])
			or not _allowed_family_class(records[family], actor.get("classId"))
			or int(actor.get("faction", -1)) != Enums.Faction.ENEMY
			or actor.get("formal") != false
			or actor.has("deploymentIndex")
			or actor.has("deploymentSlot")
			or actor.has("temporary")
		):
			return SchemaChecks.failure("INVALID_CLONE_ACTOR")
		var root_id: int = int(records[family].get("id", records[family]["sourceId"]))
		if actors.has(root_id):
			var root: Dictionary = actors[root_id]
			if (
				int(root.get("deploymentIndex", -1)) == family
				and int(root.get("classId", -1)) != int(actor["classId"])
			):
				return SchemaChecks.failure("INVALID_CLONE_ACTOR")
		dynamic[identity] = true
		generations[generation] = true
		highest = maxi(highest, generation)
		bindings.append(
			{"unitId": identity, "generation": generation, "templateDeploymentIndex": family}
		)
	if int(clone_state["nextGeneration"]) != highest + 1:
		return SchemaChecks.failure("INVALID_CLONE_GENERATION")
	bindings.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			return int(a["generation"]) < int(b["generation"])
	)
	var static_units: Array[Dictionary] = []
	for actor: Dictionary in units:
		var identity: int = int(actor["id"])
		if not dynamic.has(identity):
			if identity >= int(policy["pool"][0]) and identity <= int(policy["pool"][1]):
				if not declared["templateIndices"].has(identity):
					return SchemaChecks.failure("INVALID_CLONE_ACTOR")
				var original: Dictionary = records[int(declared["templateIndices"][identity])]
				if (
					int(actor.get("sourceId", -1)) != int(original["sourceId"])
					or not _allowed_family_class(original, actor.get("classId"))
					or int(actor.get("faction", -1)) != Enums.Faction.ENEMY
					or actor.get("formal") != false
				):
					return SchemaChecks.failure("INVALID_CLONE_ACTOR")
			static_units.append(actor.duplicate(true))
	var replaced: Array[int] = []
	for index: int in range(records.size()):
		if dynamic.has(int(records[index].get("id", records[index]["sourceId"]))):
			replaced.append(index)
	return {
		"ok": true,
		"staticUnits": static_units,
		"bindings": bindings,
		"nextGeneration": highest + 1,
		"replacedIndices": replaced,
	}


static func _allowed_family_class(record: Dictionary, value: Variant) -> bool:
	if not SchemaChecks.int_in(value, 0, 40):
		return false
	var base: int = int(record["classId"])
	return (
		int(value) == base
		or (
			int(record.get("kind", -1)) == 1
			and int(record["faction"]) != Enums.Faction.PLAYER
			and base % 4 == 0
			and int(value) == base + 1
		)
	)


static func _free_identity(policy: Dictionary, units: Dictionary) -> int:
	for identity: int in range(int(policy["pool"][0]), int(policy["pool"][1]) + 1):
		if (
			not units.has(identity)
			or (not units[identity]["visible"] and int(units[identity]["hp"]) <= 0)
		):
			return identity
	return -1


static func _templates_due(policy: Dictionary, round_number: int) -> Array:
	if policy.has("randomEachRound") or policy.has("conditionalEvery"):
		return []
	if round_number < 1 or round_number > int(policy["throughRound"]):
		return []
	for branch: Dictionary in policy["branches"]:
		if round_number % int(branch["period"]) == 0:
			return branch["templateUnitIds"]
	return []


static func _attempts_through(policy: Dictionary, last_round: int) -> int:
	if policy.has("conditionalEvery"):
		var schedule: Dictionary = policy["conditionalEvery"]
		var per_round: int = 0
		for group: Dictionary in schedule["groups"]:
			per_round += group["templateUnitIds"].size()
		return mini(
			Constants.MAX_INT32 - 1, int(maxi(0, last_round) / int(schedule["period"])) * per_round
		)
	if policy.has("randomEachRound"):
		var schedule: Dictionary = policy["randomEachRound"]
		return mini(
			Constants.MAX_INT32 - 1,
			maxi(0, last_round - int(schedule["fromRound"]) + 1) * int(schedule["count"])
		)
	var attempts: int = 0
	for round_number: int in range(1, mini(last_round, int(policy["throughRound"])) + 1):
		attempts += _templates_due(policy, round_number).size()
	return attempts


static func _event_id(policy: Dictionary, round_number: int) -> String:
	return "%s:round_%d" % [policy["id"], round_number]


static func _skipped_event_id(policy: Dictionary, round_number: int) -> String:
	return "%s:skip_round_%d" % [policy["id"], round_number]


static func _pool_overlaps_temporary(policy: Dictionary, temp_bounds: Vector2i) -> bool:
	return int(policy["pool"][0]) <= temp_bounds.y and int(policy["pool"][1]) >= temp_bounds.x


static func _temporary_bounds(chapter_rules: Dictionary) -> Vector2i:
	var pool: Array = chapter_rules.get("temporarySourcePool", [])
	if pool.is_empty():
		return Vector2i(95, 104)
	return Vector2i(int(pool[0]), int(pool[-1]))
