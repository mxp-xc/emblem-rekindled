# 现代战术 AI 规划器。
# 共享战局唯一 BattleMap 实例（修复开箱后地形陈旧缺陷）；
# 使用 Pathfinder O(V) Dial 可达域与无 10 步截断反向距离场（消除长墙绕行卡死），
# 扫描单位全背包装备，零拷贝评估反击风险，并用 Array.sort_custom 排序行动队列。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const MapAttacks = preload("res://gameplay/map_attack_rules.gd")
const Pathfinder = preload("res://gameplay/pathfinder.gd")
const Summons = preload("res://gameplay/battle_summons.gd")

var _combat: RefCounted
var _battle_map: RefCounted
var _rules: Dictionary
var _alliances: Array
var _priorities: Array
var _friends: Array = []
var _enemies: Array = []
var _occupants: Dictionary = {}
var _powers: Dictionary = {}
var _commander: Dictionary = {}
var _strategic := Vector2i(-1, -1)
var _distance_field: Dictionary = {}


# 共享 BattleSession 的权威 BattleMap 与 CombatRules 实例，确保地形与战力评估完全同步。
func _init(rules: Dictionary, battle_map: RefCounted, combat: RefCounted) -> void:
	_rules = rules
	_battle_map = battle_map
	_combat = combat
	_alliances = _rules["alliances"]
	_priorities = _rules["aiClassOrder"]


# 为指定自动行动阵营计算本阶段行动顺序（按职业优先级与受损血量升序排列）。
func order(units: Array, phase: int) -> Array[int]:
	var ready: Array[Dictionary] = []
	for actor: Dictionary in units:
		if (
			actor["visible"]
			and int(actor["hp"]) > 0
			and int(actor["faction"]) == phase
			and int(actor.get("action", 0)) == Enums.ActionState.READY
		):
			ready.append(actor)
	ready.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			var prio_a: int = int(_priorities[int(a["classGroup"])])
			var prio_b: int = int(_priorities[int(b["classGroup"])])
			if prio_a != prio_b:
				return prio_a < prio_b
			var dmg_a: int = int(a["maxHp"]) - int(a["hp"])
			var dmg_b: int = int(b["maxHp"]) - int(b["hp"])
			if dmg_a != dmg_b:
				return dmg_a < dmg_b
			return int(a["id"]) < int(b["id"])
	)
	var ids: Array[int] = []
	for actor: Dictionary in ready:
		ids.append(int(actor["id"]))
	return ids


# 为单个 AI 单位规划本回合最佳落点、装备切换与行动目标（单挑/地图魔法/治疗/召唤/待机）。
func plan(
	actor: Dictionary,
	units: Array,
	commander: Dictionary,
	policy: int,
	round_number: int,
	assignments: Dictionary = {}
) -> Dictionary:
	_commander = commander
	_friends.clear()
	_enemies.clear()
	_occupants.clear()
	_powers.clear()
	for current: Dictionary in units:
		if not current["visible"] or int(current["hp"]) <= 0:
			continue
		_occupants[_cell(current)] = current
		_powers[int(current["id"])] = _combat.power(current, commander)
		if int(_alliances[int(current["faction"])]) == int(_alliances[int(actor["faction"])]):
			_friends.append(current)
		else:
			_enemies.append(current)
	var allocation: Dictionary = _choose_strategic(actor, policy, assignments)
	_distance_field = (
		{}
		if _strategic.x < 0
		else Pathfinder.compute_distance_field(actor, _battle_map, units, _alliances, [_strategic])
	)
	var reach: Dictionary = Pathfinder.compute_reach(actor, _battle_map, units, _alliances)
	var reachable_cells: Array[Vector2i] = _candidate_cells(actor, reach["cost"])
	var enemies: Array = _enemies.duplicate()
	var friends: Array = _friends.duplicate()
	enemies.sort_custom(_coordinate_order)
	friends.sort_custom(_coordinate_order)
	var defend: bool = (
		int(actor["faction"]) == Enums.Faction.ALLY
		and not commander.is_empty()
		and not Enums.is_monster_group(int(actor["classGroup"]))
		and (policy & Enums.CommandPolicy.DEFEND) != 0
	)
	var best: int = -100000
	var chosen_equip: String = ""
	var result: Dictionary = {
		"cell": _cell(actor),
		"strategic": _strategic,
		"attackTarget": -1,
		"healTarget": -1,
		"healItem": "",
		"summonItem": "",
		"equipItem": "",
		"actionMode": "",
		"mapItem": "",
		"mapPrimary": -1,
		"allocation": allocation,
	}
	var usable_slots: Array[Dictionary] = _usable_inventory_slots(actor, round_number)
	# 优先评估无需选点的全图敌对范围魔法（如地震）。
	for slot_info: Dictionary in usable_slots:
		var definition: Dictionary = slot_info["definition"]
		if (
			slot_info["mode"] == "map_attack"
			and definition["targetRule"]["selection"] == "none"
			and not MapAttacks.affected_targets(actor, definition, units, _alliances).is_empty()
		):
			result["cell"] = _cell(actor)
			result["actionMode"] = "map_attack"
			result["mapItem"] = slot_info["held"]["id"]
			result["equipItem"] = slot_info["held"]["id"]
			return result
	for slot_info: Dictionary in usable_slots:
		var held: Dictionary = slot_info["held"]
		var weapon: int = int(slot_info["templateId"])
		var definition: Dictionary = slot_info["definition"]
		var mode: String = slot_info["mode"]
		var staff_kind: String = str(definition.get("staffKind", ""))
		for cell: Vector2i in reachable_cells:
			if not defend and definition["damageKind"] in ["physical", "magic"] and weapon > 0:
				for target: Dictionary in enemies:
					if not _combat.in_range_cells(cell, _cell(target), weapon):
						continue
					var score: int = _score(actor, weapon, cell, target)
					if mode == "map_attack":
						var moved: Dictionary = {
							"x": cell.x, "y": cell.y, "faction": actor["faction"]
						}
						score += (
							150
							* (
								MapAttacks
								. affected_targets(
									moved, definition, units, _alliances, int(target["id"])
								)
								. size()
							)
						)
					if score > best:
						best = score
						chosen_equip = held["id"]
						result["cell"] = cell
						result["attackTarget"] = -1 if mode == "map_attack" else int(target["id"])
						result["healTarget"] = -1
						result["healItem"] = ""
						result["summonItem"] = ""
						result["actionMode"] = mode
						result["mapItem"] = held["id"] if mode == "map_attack" else ""
						result["mapPrimary"] = int(target["id"]) if mode == "map_attack" else -1
			if (
				staff_kind == "summon"
				and cell == _cell(actor)
				and Summons.placement(actor, units, _battle_map)["ok"]
			):
				var summon_score: int = (
					_score(actor, weapon, cell) + 600 + _combat.power(actor, commander)
				)
				if summon_score > best:
					best = summon_score
					chosen_equip = ""
					result["cell"] = cell
					result["attackTarget"] = -1
					result["healTarget"] = -1
					result["healItem"] = ""
					result["actionMode"] = "summon"
					result["summonItem"] = held["id"]
					result["mapItem"] = ""
					result["mapPrimary"] = -1
			if staff_kind == "heal":
				var is_remote: bool = int(definition["maxRange"]) >= 100
				for target: Dictionary in friends:
					if (
						int(target["id"]) == int(actor["id"])
						or int(target["hp"]) >= int(target["maxHp"])
						or (
							not is_remote
							and not _combat.in_range_cells(cell, _cell(target), weapon)
						)
					):
						continue
					var heal_score: int = _score(actor, weapon, cell, {}, target)
					if heal_score > best:
						best = heal_score
						chosen_equip = ""
						result["cell"] = cell
						result["attackTarget"] = -1
						result["healTarget"] = int(target["id"])
						result["healItem"] = held["id"]
						result["actionMode"] = ""
						result["summonItem"] = ""
						result["mapItem"] = ""
						result["mapPrimary"] = -1
			var wait_score: int = _score(actor, weapon, cell)
			if wait_score > best:
				best = wait_score
				chosen_equip = ""
				result["cell"] = cell
				result["attackTarget"] = -1
				result["healTarget"] = -1
				result["healItem"] = ""
				result["actionMode"] = ""
				result["summonItem"] = ""
				result["mapItem"] = ""
				result["mapPrimary"] = -1
	if (
		(int(actor.get("policy", 0)) & Enums.AiPolicy.HOLD_WHEN_IDLE) != 0
		and int(result["attackTarget"]) < 0
		and int(result["healTarget"]) < 0
		and result["actionMode"] != "map_attack"
		and result["actionMode"] != "summon"
	):
		result["cell"] = _cell(actor)
	result["equipItem"] = chosen_equip
	return result


# 收集全背包可用武器/法杖槽位（不再截断于前两格）；若无可用武器仍保留 1 条空手走位评估项。
func _usable_inventory_slots(actor: Dictionary, round_number: int) -> Array[Dictionary]:
	var slots: Array[Dictionary] = []
	for held: Dictionary in actor["inventory"]:
		if int(held["durability"]) <= 0:
			continue
		var template_id: int = int(held["templateId"])
		var definition: Dictionary = _combat.item_definition(template_id)
		if definition.is_empty():
			continue
		if (int(definition["categoryMask"]) & int(actor["equipMask"])) == 0:
			continue
		var mode: String = _combat.action_mode(template_id)
		if mode == "map_attack" and not _combat.map_attack_available(template_id, round_number):
			continue
		if definition["damageKind"] in ["physical", "magic", "healing"]:
			(
				slots
				. append(
					{
						"held": held,
						"templateId": template_id,
						"definition": definition,
						"mode": mode,
					}
				)
			)
	if slots.is_empty():
		(
			slots
			. append(
				{
					"held": {"id": ""},
					"templateId": 0,
					"definition": _combat.item_definition(0),
					"mode": "",
				}
			)
		)
	return slots


func _candidate_cells(actor: Dictionary, reachable: Dictionary) -> Array[Vector2i]:
	var origin: Vector2i = _cell(actor)
	if (int(actor.get("policy", 0)) & Enums.AiPolicy.HOLD_POSITION) != 0:
		return [origin]
	var cells: Array[Vector2i] = []
	for cell: Vector2i in reachable:
		var occupant: Dictionary = _occupants.get(cell, {})
		if occupant.is_empty() or int(occupant["id"]) == int(actor["id"]):
			cells.append(cell)
	cells.sort_custom(
		func(a: Vector2i, b: Vector2i) -> bool: return a.y < b.y or (a.y == b.y and a.x < b.x)
	)
	return cells


func _choose_strategic(actor: Dictionary, policy: int, assignments: Dictionary) -> Dictionary:
	_strategic = Vector2i(-1, -1)
	if (
		int(actor["faction"]) == Enums.Faction.ALLY
		and not _commander.is_empty()
		and not Enums.is_monster_group(int(actor["classGroup"]))
		and (policy & Enums.CommandPolicy.FOLLOW) != 0
	):
		_strategic = _cell(_commander)
		return {}
	var armed: bool = _combat.weapon_id(actor) != 0
	var rows: Array[Dictionary] = []
	var closest: int = 10000
	for target: Dictionary in _friends + _enemies:
		var allied: bool = (
			int(_alliances[int(target["faction"])]) == int(_alliances[int(actor["faction"])])
		)
		var row: Dictionary = {
			"unit": int(target["id"]),
			"cell": _cell(target),
			"score": 0,
			"distance": 0,
			"penalty": 0,
		}
		if not allied and not armed:
			row["cell"] = Vector2i.ZERO
			row["score"] = -6666
			rows.append(row)
			continue
		if allied:
			for enemy: Dictionary in _enemies:
				var distance: int = _distance(_cell(target), _cell(enemy))
				if distance >= 1 and distance <= 3:
					row["score"] += _power_at(enemy, _cell(enemy))
		else:
			row["score"] += 2 * _power_at(target, _cell(target))
		if int(row["score"]) > 0:
			row["penalty"] = (
				_power_at(target, _cell(target)) + int(assignments.get(int(target["id"]), 0))
			)
			row["distance"] = maxi(1, _distance(_cell(actor), _cell(target)))
			closest = mini(closest, int(row["distance"]))
		else:
			row["score"] = -6666
		rows.append(row)
	var best: int = -6666 if armed else 10000
	var chosen: Dictionary = {}
	for row: Dictionary in rows:
		var score: int = int(row["score"])
		if armed and score <= -6666:
			continue
		if score > 0:
			score = _quotient(
				score * (closest if armed else int(row["distance"]) - closest), int(row["distance"])
			)
		score -= int(row["penalty"])
		if (armed and score > best) or (not armed and score < best):
			best = score
			chosen = row
	if chosen.is_empty():
		return {}
	_strategic = chosen["cell"]
	return {"unit": chosen["unit"], "power": _power_at(actor, _cell(actor))}


func _score(
	actor: Dictionary, weapon: int, cell: Vector2i, attack: Dictionary = {}, heal: Dictionary = {}
) -> int:
	var score: int = 0
	var movement: int = maxi(1, int(actor["move"]))
	var origin: Vector2i = _cell(actor)
	var terrain: int = _battle_map.terrain_at(cell)
	if _strategic.x >= 0:
		if _distance_field.has(cell):
			var origin_dist: int = int(
				_distance_field.get(origin, int(_distance_field[cell]) + movement)
			)
			var progress: int = origin_dist - int(_distance_field[cell])
			score += 120 + _quotient(140 * progress, movement)
		else:
			var distance_gain: int = _distance(_strategic, origin) - _distance(_strategic, cell)
			score += _quotient(100 * distance_gain, movement)
			if int(_rules["baseMovementCosts"][terrain]) <= 1:
				score += 20
	if not attack.is_empty():
		if (int(actor.get("policy", 0)) & Enums.AiPolicy.AGGRESSIVE_NEAR) != 0:
			score += maxi(300 * (10 - _distance(origin, _cell(attack))), 0)
		if not _combat.can_counter_from(attack, actor, cell, weapon):
			score += _power_at(actor, cell) * 5
		else:
			score += _quotient(_power_at(actor, cell) * 9, 2) - _power_at(attack, cell)
		var item: Dictionary = _combat.item_definition(weapon)
		var break_mask: int = int(item.get("breakTargetCategoryMask", 0))
		if (
			break_mask != 0
			and (
				(
					int(_combat.item_definition(_combat.weapon_id(attack)).get("categoryMask", 0))
					& break_mask
				)
				!= 0
			)
		):
			score += 400
	if not heal.is_empty():
		if _combat.is_named_boss(heal):
			score += 500
		score += 200 + (int(heal["maxHp"]) - int(heal["hp"])) * 15
	score += int(_rules["terrainDefense"][terrain]) * 8 + int(_rules["terrainEvasion"][terrain])
	if int(actor["hp"]) < int(actor["maxHp"]) and terrain == 6:
		score += int(actor["maxHp"]) - int(actor["hp"])
	score += _quotient(20 * _distance(origin, cell), movement)
	return score


func _power_at(actor: Dictionary, cell: Vector2i) -> int:
	return int(_powers[int(actor["id"])]) + (15 if _battle_map.terrain_at(cell) == 6 else 0)


func _coordinate_order(first: Dictionary, second: Dictionary) -> bool:
	return (
		int(first["x"]) < int(second["x"])
		or (int(first["x"]) == int(second["x"]) and int(first["y"]) < int(second["y"]))
	)


func _cell(actor: Dictionary) -> Vector2i:
	return Vector2i(int(actor["x"]), int(actor["y"]))


func _distance(first: Vector2i, second: Vector2i) -> int:
	return absi(first.x - second.x) + absi(first.y - second.y)


func _quotient(value: int, divisor: int) -> int:
	return int(float(value) / float(divisor))
