# 战斗与地图魔法打击结算器。
# 依据 CombatRules 预报与 rules.json 语义特性执行命中、必杀、吸血、保底残血、武器破坏与盾牌消耗。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")

var _combat: RefCounted
var _inventory: RefCounted
var _roll: Callable


# 注入战斗规则、物品规则与可替换的随机数源 Callable(limit: int) -> int。
func _init(combat: RefCounted, inventory: RefCounted, random_source: Callable) -> void:
	_combat = combat
	_inventory = inventory
	_roll = random_source


# 结算完整单挑回合（先攻、反击、速度差 >= 5 追击），返回战前参与者快照与逐击记录。
func resolve(actor: Dictionary, target: Dictionary, commander: Dictionary) -> Dictionary:
	var participants: Array = [actor.duplicate(true), target.duplicate(true)]
	var attack_count: int = (
		2 if _combat.item_definition(_combat.weapon_id(actor))["doubleStrike"] else 1
	)
	var counter_count: int = (
		2 if _combat.item_definition(_combat.weapon_id(target))["doubleStrike"] else 1
	)
	var counter_allowed: bool = _combat.can_counter(target, actor)
	var strikes: Array[Dictionary] = []
	_perform_strikes(actor, target, attack_count, false, strikes, commander)
	if counter_allowed:
		_perform_strikes(target, actor, counter_count, true, strikes, commander)
	if int(actor["hp"]) > 0 and int(target["hp"]) > 0:
		var speed_difference: int = (
			_combat.effective_speed(actor, commander) - _combat.effective_speed(target, commander)
		)
		if speed_difference >= 5:
			_perform_strikes(actor, target, attack_count, false, strikes, commander)
		elif counter_allowed and speed_difference <= -5:
			_perform_strikes(target, actor, counter_count, true, strikes, commander)
	return {"participants": participants, "strikes": strikes}


# 结算范围地图魔法对全部受影响目标的独立命中与伤害，无论是否命中均消耗 1 点法书耐久。
func resolve_map_attack(actor: Dictionary, targets: Array, commander: Dictionary) -> Dictionary:
	var participants: Array = [actor.duplicate(true)]
	for target: Dictionary in targets:
		participants.append(target.duplicate(true))
	var weapon: int = _combat.weapon_id(actor)
	var hits: Array[Dictionary] = []
	var any_kill: bool = false
	for target: Dictionary in targets:
		var forecast: Dictionary = _combat.map_attack_forecast(actor, target, commander)
		var hit: bool = int(_roll.call(100)) < int(forecast["hit"])
		var before: int = int(target["hp"])
		var damage: int = mini(int(forecast["damage"]), before) if hit else 0
		target["hp"] = before - damage
		if hit:
			_inventory.consume_passive_trait(target, "magic_shield")
		any_kill = any_kill or int(target["hp"]) <= 0
		(
			hits
			. append(
				{
					"attacker": actor["id"],
					"defender": target["id"],
					"target": target["id"],
					"weapon": weapon,
					"hit": hit,
					"hpBefore": before,
					"hpAfter": target["hp"],
					"damage": damage,
				}
			)
		)
	_inventory.consume_weapon(actor)
	return {"participants": participants, "hits": hits, "anyKill": any_kill}


func _perform_strikes(
	actor: Dictionary,
	target: Dictionary,
	count: int,
	counter: bool,
	strikes: Array[Dictionary],
	commander: Dictionary
) -> void:
	for _index: int in range(count):
		if int(actor["hp"]) <= 0 or int(target["hp"]) <= 0:
			return
		var weapon: int = _combat.weapon_id(actor)
		if weapon == 0:
			return
		var item: Dictionary = _combat.item_definition(weapon)
		var forecast: Dictionary = _combat.forecast(actor, target, commander)
		var hit: bool = int(_roll.call(100)) < int(forecast["hit"])
		var critical: bool = false
		var damage: int = 0
		var healed: int = 0
		var hp_before: int = int(target["hp"])
		if hit:
			var critical_rate: int = int(forecast["critical"])
			if int(actor["classGroup"]) == Enums.ClassGroup.ELEMENTAL and critical_rate != 0:
				critical_rate = 100
			if int(actor["faction"]) == Enums.Faction.ENEMY and critical_rate <= 10:
				critical_rate = 0
			critical = int(_roll.call(100)) < critical_rate
			damage = mini(
				int(forecast["criticalDamage"] if critical else forecast["damage"]),
				int(target["hp"])
			)
			var mercy_floor: int = int(item.get("mercyFloorHp", 0))
			if mercy_floor > 0 and not _combat.is_named_boss(target):
				damage = maxi(0, int(target["hp"]) - mercy_floor)
			target["hp"] = hp_before - damage
			if item["drainsHp"]:
				healed = mini(damage, int(actor["maxHp"]) - int(actor["hp"]))
				actor["hp"] = int(actor["hp"]) + healed
			_try_break_target_weapon(item, target)
			_inventory.consume_weapon(actor)
			var current_kind: String = item["damageKind"]
			if current_kind in ["physical", "none"]:
				_inventory.consume_passive_trait(target, "physical_shield")
			else:
				_inventory.consume_passive_trait(target, "magic_shield")
		(
			strikes
			. append(
				{
					"attacker": actor["id"],
					"defender": target["id"],
					"weapon": weapon,
					"counter": counter,
					"hit": hit,
					"critical": critical,
					"hpBefore": hp_before,
					"hpAfter": target["hp"],
					"damage": damage,
					"heal": healed,
				}
			)
		)


func _try_break_target_weapon(attacker_item: Dictionary, target: Dictionary) -> void:
	var break_mask: int = int(attacker_item.get("breakTargetCategoryMask", 0))
	var break_chance: int = int(attacker_item.get("breakChance", 0))
	if break_mask == 0 or break_chance <= 0 or _combat.is_named_boss(target):
		return
	var target_weapon: Dictionary = _combat.item_definition(_combat.weapon_id(target))
	if (
		(int(target_weapon.get("categoryMask", 0)) & break_mask) != 0
		and int(_roll.call(100)) < break_chance
	):
		for held: Dictionary in target["inventory"]:
			if held["id"] == target["equippedInstanceId"]:
				held["durability"] = -10
				target["equippedInstanceId"] = ""
				return
