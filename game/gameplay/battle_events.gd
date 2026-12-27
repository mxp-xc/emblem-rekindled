# 战局胜负判定、战斗对话事件、增援落点与 AI 阶段切换模块。
# 直接共享 BattleMap；按 clean-cut 移除已废止的 prepare_enemy_phase 与旧 beforeEnemyPhaseOfRound 键。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const BattleMap = preload("res://gameplay/battle_map.gd")

var _rules: Dictionary
var _turn_events: Array
var _ai_changes: Array
var _combat_events: Array
var _battle_map: RefCounted


# 绑定关卡故事规则字典与共享 BattleMap 实例。
func _init(story: Dictionary, battle_map: RefCounted) -> void:
	_rules = story["outcomeRules"]
	_turn_events = story["turnEvents"]
	_ai_changes = story["aiChanges"]
	_combat_events = story.get("combatEvents", [])
	_battle_map = battle_map


# 按声明顺序评估胜负条件，命中则返回 {kind, reason, ...}，否则返回空字典。
func outcome(units: Array, round_number: int = 1) -> Dictionary:
	var indexed: Dictionary = {}
	for unit: Dictionary in units:
		indexed[int(unit["id"])] = unit
	for check: Dictionary in _rules["checks"]:
		var result: Dictionary = _outcome_check(check, indexed, round_number)
		if not result.is_empty():
			return result
	return {}


# 计算单挑前后需要触发的首次接敌剧情、退场剧情与显形增援队列。
func combat_events(participants: Array, defeated: Array, completed: Dictionary) -> Dictionary:
	var before: Array[String] = []
	var retirements: Array[Dictionary] = []
	var markers: Array[String] = []
	var flags: Dictionary = {}
	var initial: Dictionary = {}
	for unit: Dictionary in participants:
		initial[int(unit["id"])] = unit
	var retiring: Dictionary = {}
	for unit: Dictionary in defeated:
		var id: int = int(unit["unitId"])
		var death_before: Array[String] = []
		var death_after: Array[String] = []
		var retirement: Dictionary = {
			"unitId": id,
			"beforeRetirement": death_before,
			"afterRetirement": death_after,
		}
		retiring[id] = retirement
		retirements.append(retirement)
	var enemy: Dictionary = {}
	if participants.size() >= 2:
		enemy = (
			participants[0]
			if int(participants[0]["faction"]) == Enums.Faction.ENEMY
			else participants[1]
		)
		if (int(enemy["flags"]) & Enums.UnitFlag.MET_IN_COMBAT) == 0:
			flags[int(enemy["id"])] = Enums.UnitFlag.MET_IN_COMBAT
	for event: Dictionary in _combat_events:
		var id: int = int(event["unitId"])
		if completed.get(event["id"], false):
			continue
		match event["trigger"]:
			"firstCombat":
				if not initial.has(id) or int(enemy.get("id", -1)) != id or not flags.has(id):
					continue
				before.append(event["sequence"])
			"unitDeath":
				if not retiring.has(id):
					continue
				for phase_key: String in ["beforeRetirement", "afterRetirement"]:
					if event.has(phase_key):
						retiring[id][phase_key].append(event[phase_key])
				if event.has("revealUnitIds"):
					retiring[id]["revealUnitIds"] = event["revealUnitIds"].duplicate()
		markers.append(event["id"])
	return {"before": before, "retirements": retirements, "completed": markers, "flags": flags}


# 将潜伏单位显形至原位或相邻空位，返回每个成功显形单位的起点与落点。
func reinforce(units: Array, unit_ids: Array) -> Array[Dictionary]:
	var arrivals: Array[Dictionary] = []
	for id: Variant in unit_ids:
		for unit: Dictionary in units:
			if int(unit["id"]) != int(id) or unit["visible"] or int(unit["hp"]) <= 0:
				continue
			var origin := Vector2i(int(unit["x"]), int(unit["y"]))
			var destination := origin
			if not BattleMap.unit_at(units, destination).is_empty():
				for offset: Vector2i in Constants.SPAWN_NEIGHBORS:
					var cell: Vector2i = origin + offset
					if _battle_map.inside(cell) and BattleMap.unit_at(units, cell).is_empty():
						destination = cell
						break
			if not BattleMap.unit_at(units, destination).is_empty():
				continue
			unit["visible"] = true
			unit["flags"] = int(unit["flags"]) & ~Enums.UnitFlag.HIDDEN
			unit["x"] = destination.x
			unit["y"] = destination.y
			unit["action"] = Enums.ActionState.READY
			arrivals.append({"unit": int(id), "from": origin, "to": destination})
	return arrivals


# 令指定单位按剧情撤离战场并隐藏。
func withdraw(units: Array, unit_id: int) -> Dictionary:
	for unit: Dictionary in units:
		if int(unit["id"]) != unit_id or not unit["visible"]:
			continue
		var before: Dictionary = unit.duplicate(true)
		unit["visible"] = false
		unit["flags"] = int(unit["flags"]) | Enums.UnitFlag.HIDDEN
		return before
	return {}


# 查询在指定回合敌军阶段结束后应触发的回合事件列表。
func turn_events_due(round_number: int) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for event: Dictionary in _turn_events:
		if int(event["afterEnemyPhaseOfRound"]) == round_number:
			result.append(event)
	return result


# 在友军或敌军自动行动阶段开始前，依据统一的 beforeAutomaticPhase 契约更新 AI 策略位。
func prepare_automatic_phase(round_number: int, faction: int, units: Array) -> void:
	for change: Dictionary in _ai_changes:
		var schedule: Dictionary = change["beforeAutomaticPhase"]
		if int(schedule["round"]) != round_number or int(schedule["faction"]) != faction:
			continue
		var flag_set: int = int(change["flagsSet"])
		var policy_clear: int = int(change["policyClear"])
		for id: Variant in change["unitIds"]:
			for unit: Dictionary in units:
				if (
					int(unit["id"]) == int(id)
					and int(unit["faction"]) == faction
					and (int(unit["flags"]) & flag_set) == 0
				):
					unit["flags"] = int(unit["flags"]) | flag_set
					unit["policy"] = int(unit["policy"]) & ~policy_clear


func _outcome_check(check: Dictionary, units: Dictionary, round_number: int) -> Dictionary:
	var reason: String = ""
	var fallen: int = -1
	match check["condition"]:
		"unitRetired":
			var target: Dictionary = units.get(int(check["unitId"]), {})
			if target.is_empty() or int(target["hp"]) <= 0 or not target["visible"]:
				reason = "boss_defeated"
		"allUnitsRetired":
			var retired: bool = true
			for id: Variant in check["unitIds"]:
				var target: Dictionary = units.get(int(id), {})
				if not target.is_empty() and int(target["hp"]) > 0 and target["visible"]:
					retired = false
					break
			if retired:
				reason = "boss_defeated"
		"allEnemiesDefeated", "noVisibleEnemies", "noVisibleFaction":
			var remaining: bool = false
			var check_alive: bool = check["condition"] == "allEnemiesDefeated"
			for unit: Dictionary in units.values():
				if (
					int(unit["faction"]) == int(check["faction"])
					and unit["visible"]
					and (not check_alive or int(unit["hp"]) > 0)
				):
					remaining = true
					break
			if not remaining:
				reason = (
					"no_visible_faction"
					if check["condition"] == "noVisibleFaction"
					else "all_enemies_defeated"
				)
		"requiredUnitFallen":
			for id: Variant in check["unitIds"]:
				var unit: Dictionary = units.get(int(id), {})
				if not unit.is_empty() and int(unit["hp"]) <= 0 and not unit["visible"]:
					reason = "required_unit_fallen"
					fallen = int(id)
					break
		"escaped":
			var actor: Dictionary = units.get(int(check["unitId"]), {})
			if (
				not actor.is_empty()
				and int(actor["y"]) >= int(check["row"])
				and int(actor["action"]) == Enums.ActionState.ACTED
			):
				reason = "escaped"
		"roundAfter":
			if round_number > int(check["round"]):
				reason = "survived"
	if reason.is_empty():
		return {}
	var result: Dictionary = {"kind": check["kind"], "reason": check.get("reason", reason)}
	if fallen >= 0:
		result["unit"] = fallen
	return result
