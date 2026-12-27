# 战斗数值、克制三角、反击判定、战力评估与经验公式模块。
# 所有特殊武器、盾牌、戒指与首领特性均数据驱动自 rules.json 语义标签，
# 消除硬编码物品 ID 与首领编号区间；直接共享 BattleMap 确保地形加成实时同步。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const MapAttacks = preload("res://gameplay/map_attack_rules.gd")

const LEVEL_HIT_EXP: Array[int] = [12, 11, 11, 10, 10, 9, 9, 8, 8, 7, 7, 6, 6, 5, 4, 3, 2, 2, 1, 1]

var _items: Dictionary = {}
var _battle_map: RefCounted
var _defense: Array
var _evasion: Array
var _named_boss_ids: Dictionary = {}


# 绑定章节规则表与共享 BattleMap 实例（允许传入 null 用于世界菜单纯属性评估）。
func _init(definitions: Dictionary, battle_map: RefCounted = null) -> void:
	for item: Dictionary in definitions["itemTemplates"]:
		_items[int(item["id"])] = item
	_battle_map = battle_map
	_defense = definitions["terrainDefense"]
	_evasion = definitions["terrainEvasion"]
	var chapter_rules: Dictionary = definitions.get("chapterRules", {})
	for boss_id: Variant in chapter_rules.get("namedBossSourceIds", []):
		_named_boss_ids[int(boss_id)] = true


# 按物品模板 ID 查询静态规则定义；不存在时返回空字典。
func item_definition(id: int) -> Dictionary:
	return _items.get(id, {})


# 返回武器或道具的行动模式（"combat" / "map_attack" / ""）。
func action_mode(template_id: int) -> String:
	var mode: Variant = item_definition(template_id).get("actionMode", "")
	return mode if mode is String else ""


# 校验范围地图魔法在指定回合数是否允许施放。
func map_attack_available(template_id: int, round_number: int) -> bool:
	return MapAttacks.round_available(item_definition(template_id), round_number)


# 计算范围地图魔法对单个目标的战斗预报。
func map_attack_forecast(
	actor: Dictionary, target: Dictionary, commander: Dictionary = {}
) -> Dictionary:
	var weapon: int = weapon_id(actor)
	var damage: int = _damage(actor, weapon, target, false, commander)
	return {
		"weapon": weapon,
		"damage": damage,
		"criticalDamage": damage,
		"hit": _hit(actor, weapon, target, commander),
		"critical": 0,
		"double": false,
		"canCounter": false,
	}


# 判断单位是否满足持有物品的装备职业掩码与耐久条件。
func can_equip(actor: Dictionary, held: Dictionary) -> bool:
	var definition: Dictionary = item_definition(int(held["templateId"]))
	return (
		not definition.is_empty()
		and int(held["durability"]) > 0
		and definition["damageKind"] in ["physical", "magic"]
		and (int(definition["categoryMask"]) & int(actor["equipMask"])) != 0
	)


# 判断单位是否为具名首领（驱动首领血量/战力继承与经验加成规则）。
func is_named_boss(actor: Dictionary) -> bool:
	if int(actor.get("faction", -1)) != Enums.Faction.ENEMY:
		return false
	if actor.get("isBoss", false):
		return true
	var source_id: int = int(actor.get("sourceId", actor.get("id", -1)))
	var unit_id: int = int(actor.get("id", -1))
	return _named_boss_ids.has(source_id) or _named_boss_ids.has(unit_id)


# 返回单位当前已装备且耐久 > 0 的武器模板 ID；未装备时返回 0。
func weapon_id(unit: Dictionary) -> int:
	for item: Dictionary in unit["inventory"]:
		if item["id"] == unit["equippedInstanceId"] and int(item["durability"]) > 0:
			return int(item["templateId"])
	return 0


# 计算单挑战斗预报（伤害、必杀伤害、命中、必杀率、攻速、追击、反击与武器克制）。
func forecast(actor: Dictionary, target: Dictionary, commander: Dictionary = {}) -> Dictionary:
	var weapon: int = weapon_id(actor)
	return {
		"weapon": weapon,
		"damage": _damage(actor, weapon, target, false, commander),
		"criticalDamage": _damage(actor, weapon, target, true, commander),
		"hit": _hit(actor, weapon, target, commander),
		"critical": _critical(actor, weapon, target, commander),
		"speed": effective_speed(actor, commander),
		"double": effective_speed(actor, commander) - effective_speed(target, commander) >= 5,
		"canCounter": can_counter(target, actor),
		"advantage": _advantage(actor, target),
	}


# 判断两个格子坐标之间的曼哈顿距离是否落在指定物品射程范围内。
func in_range_cells(origin: Vector2i, target_cell: Vector2i, template_id: int) -> bool:
	var item: Dictionary = _items.get(template_id, {})
	if item.is_empty():
		return false
	var distance: int = absi(origin.x - target_cell.x) + absi(origin.y - target_cell.y)
	return distance >= int(item["minRange"]) and distance <= int(item["maxRange"])


# 判断行动者当前位置能否以指定物品覆盖目标单位。
func in_range(actor: Dictionary, target: Dictionary, template_id: int) -> bool:
	return in_range_cells(
		Vector2i(int(actor["x"]), int(actor["y"])),
		Vector2i(int(target["x"]), int(target["y"])),
		template_id
	)


# 零拷贝判断 defender 面对处于 attacker_cell 的攻击者能否反击（供 AI 高频评估）。
func can_counter_from(
	defender: Dictionary, attacker: Dictionary, attacker_cell: Vector2i, candidate_weapon: int = -1
) -> bool:
	var defender_weapon: int = weapon_id(defender)
	var attacker_weapon: int = weapon_id(attacker) if candidate_weapon < 0 else candidate_weapon
	if (
		defender_weapon == 0
		or action_mode(defender_weapon) == "map_attack"
		or action_mode(attacker_weapon) == "map_attack"
	):
		return false
	return in_range_cells(
		Vector2i(int(defender["x"]), int(defender["y"])), attacker_cell, defender_weapon
	)


# 判断守方在当前站位下能否对攻方反击。
func can_counter(defender: Dictionary, attacker: Dictionary, candidate_weapon: int = -1) -> bool:
	return can_counter_from(
		defender, attacker, Vector2i(int(attacker["x"]), int(attacker["y"])), candidate_weapon
	)


# 计算单位有效攻速（速度 + 指挥官加成 - 装备重量）。
func effective_speed(unit: Dictionary, commander: Dictionary = {}) -> int:
	return (
		int(unit["attributes"]["speed"])
		+ _bonus(unit, "speed", commander)
		- int(_items[weapon_id(unit)]["weight"])
	)


# 计算治疗法杖的基础回复量。
func healing_amount(unit: Dictionary, staff: int) -> int:
	return _damage(unit, staff, {}, false, {})


# 生成角色属性详情页与武器预览卡片所需的结构化战斗面板数据。
func information(unit: Dictionary, commander: Dictionary = {}) -> Dictionary:
	var basic: Dictionary = {}
	for stat: String in unit["attributes"]:
		basic[stat] = int(unit["attributes"][stat]) + _bonus(unit, stat, commander)
	basic["move"] = int(unit["move"])
	if _receives_command(unit, commander):
		basic["move"] += maxi(int(commander["move"]) - int(unit["move"]), 0) >> 2
	var weapon: int = weapon_id(unit)
	if weapon <= 0:
		return {
			"basic": basic,
			"attack": "--",
			"critical": "--",
			"hit": "--",
			"avoid": "--",
			"range": "--",
		}
	var item: Dictionary = _items[weapon]
	var minimum: int = int(item["minRange"])
	var maximum: int = int(item["maxRange"])
	var reach: String = str(minimum) if minimum == maximum else "%d–%d" % [minimum, maximum]
	return {
		"basic": basic,
		"attack": str(_damage(unit, weapon, {}, false, commander)),
		"critical": str(_critical(unit, weapon, {}, commander)),
		"hit": str(_hit(unit, weapon, {}, commander)),
		"avoid": str(_avoid(unit, commander)),
		"range": "--" if maximum == 100 else reach,
	}


# 综合评估单位当前战斗力分值，用于 AI 战术估值、击杀经验差值与章终评分。
func power(unit: Dictionary, commander: Dictionary = {}) -> int:
	var weapon: int = weapon_id(unit)
	var item: Dictionary = _items[weapon]
	var speed: int = effective_speed(unit, commander)
	var evasion: int = _avoid(unit, commander)
	var attack_score: int = 0
	if item["damageKind"] != "healing":
		attack_score = (
			_damage(unit, weapon, {}, false, commander)
			* 3
			* (_quotient(_hit(unit, weapon, {}, commander), 2) + 50)
		)
		attack_score = _quotient(attack_score, 100)
		attack_score = _quotient(attack_score * (speed + 100), 100)
		if item["damageKind"] == "magic":
			attack_score = _quotient(attack_score * 12, 10)
		if item.get("holyPowerWeight", false):
			attack_score = _quotient(attack_score * 15, 10)
		if item["doubleStrike"]:
			attack_score = _quotient(attack_score * 13, 10)
		attack_score = _quotient(attack_score * (_critical(unit, weapon, {}, commander) + 100), 100)
	var physical_score: int = _physical_defense(unit, commander) * 3
	physical_score = _quotient(physical_score * (_quotient(evasion, 2) + 100), 100)
	physical_score = _quotient(physical_score * (speed + 100), 100)
	var magic_score: int = _magic_defense(unit, commander) * 3
	magic_score = _quotient(magic_score * (_quotient(evasion, 2) + 100), 100)
	magic_score = _quotient(magic_score * (speed + 100), 100)
	return (
		int(unit["maxHp"])
		+ attack_score
		+ physical_score
		+ magic_score
		+ int(unit["move"])
		+ (1000 if int(unit["classGroup"]) == Enums.ClassGroup.ELEMENTAL else 0)
	)


# 计算战斗、施法或治疗行动获得的经验值。
func experience_gain(
	actor: Dictionary,
	target: Dictionary,
	killed: bool,
	hit: bool,
	borrowed: bool,
	commander: Dictionary = {}
) -> int:
	if int(actor["level"]) >= 20 or Enums.is_monster_group(int(actor["classGroup"])):
		return 0
	if not hit:
		return 1
	var amount: int = LEVEL_HIT_EXP[int(actor["level"]) - 1]
	if killed and not target.is_empty():
		var named_boss: bool = is_named_boss(target)
		var difference: int = _quotient(power(target, commander) - power(actor, commander), 3)
		amount = maxi((40 if named_boss else 30) + difference, 30 if named_boss else 10)
		var divisor: int = int(actor["level"]) - int(target["level"]) - 1
		if not named_boss and divisor > 0:
			amount = _quotient(amount, divisor)
		amount = mini(amount, 100)
		if borrowed:
			amount = _quotient(amount, 2)
	var multiplier: int = int(item_definition(weapon_id(actor)).get("expMultiplier", 1))
	return amount * multiplier


# 判断单位背包中是否持有指定语义被动词条（如 halves_incoming_damage / prevents_critical）。
func has_passive_trait(unit: Dictionary, trait_name: String) -> bool:
	for held: Dictionary in unit["inventory"]:
		var item: Dictionary = _items.get(int(held["templateId"]), {})
		if item.get("passiveTrait", "") == trait_name:
			return true
	return false


func _damage(
	actor: Dictionary, weapon: int, target: Dictionary, critical: bool, commander: Dictionary
) -> int:
	if weapon == 0:
		return 0
	var item: Dictionary = _items[weapon]
	var value: int = 0
	if item["damageKind"] == "physical":
		var weapon_power: int = int(item["power"])
		if _effective(weapon, target):
			weapon_power *= 2
		value = (
			int(actor["attributes"]["strength"])
			+ _bonus(actor, "strength", commander)
			+ weapon_power
		)
	elif item["damageKind"] == "healing":
		value = int(actor["attributes"]["magic"]) + 10
	else:
		value = (
			int(actor["attributes"]["magic"])
			+ _bonus(actor, "magic", commander)
			+ int(item["power"])
		)
	if not target.is_empty():
		value += _advantage(actor, target)
		if item.get("bonusDamage", "") == "missingHp":
			value += int(actor["maxHp"]) - int(actor["hp"])
		if not item["ignoresDefense"]:
			if item["damageKind"] == "physical":
				value -= _physical_defense(target, commander)
			elif item["damageKind"] == "magic":
				value -= _magic_defense(target, commander)
		if critical:
			value *= 2
		var target_weapon: Dictionary = item_definition(weapon_id(target))
		if (
			target_weapon.get("halvesIncomingDamage", false)
			or has_passive_trait(target, "halves_incoming_damage")
		):
			value >>= 1
	return maxi(value, 1)


func _hit(actor: Dictionary, weapon: int, target: Dictionary, commander: Dictionary) -> int:
	var value: int = (
		3 * (int(actor["attributes"]["skill"]) + _bonus(actor, "skill", commander))
		+ int(_items[weapon]["hit"])
		+ _proficiency(actor, commander)
	)
	if not target.is_empty():
		value += _advantage(actor, target) * 15
	value = clampi(value, 0, 200)
	if not target.is_empty():
		value = clampi(value - _avoid(target, commander), 0, 100)
	return value


func _critical(actor: Dictionary, weapon: int, target: Dictionary, commander: Dictionary) -> int:
	var value: int = (
		int(actor["attributes"]["skill"])
		+ _bonus(actor, "skill", commander)
		+ int(_items[weapon]["critical"])
		+ _proficiency(actor, commander)
	)
	if has_passive_trait(actor, "critical_missing_hp"):
		value += int(actor["maxHp"]) - int(actor["hp"])
	if (
		not target.is_empty()
		and (
			has_passive_trait(actor, "prevents_critical")
			or has_passive_trait(target, "prevents_critical")
		)
	):
		value = 0
	return mini(value, 99)


func _physical_defense(unit: Dictionary, commander: Dictionary) -> int:
	var value: int = (
		int(unit["attributes"]["defense"])
		+ _bonus(unit, "defense", commander)
		+ int(_defense[_terrain_at(unit)])
	)
	var shield_bonus: int = 0
	for held: Dictionary in unit["inventory"]:
		var item: Dictionary = _items.get(int(held["templateId"]), {})
		if item.get("passiveTrait", "") == "physical_shield":
			shield_bonus = maxi(shield_bonus, int(item.get("defenseBonus", 0)))
	return value + shield_bonus


func _magic_defense(unit: Dictionary, commander: Dictionary) -> int:
	var value: int = (int(unit["attributes"]["magic"]) + _bonus(unit, "magic", commander)) >> 1
	var shield_bonus: int = 0
	for held: Dictionary in unit["inventory"]:
		var item: Dictionary = _items.get(int(held["templateId"]), {})
		if item.get("passiveTrait", "") == "magic_shield":
			shield_bonus = maxi(shield_bonus, int(item.get("magicDefenseBonus", 0)))
	return value + shield_bonus


func _avoid(unit: Dictionary, commander: Dictionary) -> int:
	return clampi(
		(
			2 * effective_speed(unit, commander)
			+ int(unit["attributes"]["luck"])
			+ _bonus(unit, "luck", commander)
			+ int(_evasion[_terrain_at(unit)])
		),
		0,
		200
	)


func _bonus(unit: Dictionary, stat: String, commander: Dictionary) -> int:
	var value: int = 0
	var flags: int = int(unit["flags"])
	if stat == "strength" and (flags & Enums.UnitFlag.BUFF_STRENGTH) != 0:
		value = 5
	elif stat == "magic" and (flags & Enums.UnitFlag.BUFF_MAGIC) != 0:
		value = 5
	if _receives_command(unit, commander):
		var difference: int = int(commander["attributes"][stat]) - int(unit["attributes"][stat])
		if difference > 0:
			value += difference >> 2
	return value


func _proficiency(unit: Dictionary, commander: Dictionary) -> int:
	var value: int = _quotient(int(unit["proficiency"]), 10)
	if _receives_command(unit, commander):
		value += int(commander["proficiency"]) >> 1
	return mini(value, 99)


func _receives_command(unit: Dictionary, commander: Dictionary) -> bool:
	return (
		not commander.is_empty()
		and int(unit["faction"]) == Enums.Faction.ALLY
		and not Enums.is_monster_group(int(unit["classGroup"]))
	)


func _advantage(actor: Dictionary, target: Dictionary) -> int:
	var first_id: int = weapon_id(actor)
	var second_id: int = weapon_id(target)
	var first_item: Dictionary = _items[first_id]
	var second_item: Dictionary = _items[second_id]
	if (
		first_item.get("ignoreTriangle", false)
		or second_item.get("ignoreTriangle", false)
		or _effective(first_id, target)
		or _effective(second_id, actor)
	):
		return 0
	var first_type: int = int(first_item["categoryMask"])
	var second_type: int = int(second_item["categoryMask"])
	if (
		[first_type, second_type]
		in [
			[Enums.WeaponCategory.SWORD, Enums.WeaponCategory.AXE],
			[Enums.WeaponCategory.AXE, Enums.WeaponCategory.LANCE],
			[Enums.WeaponCategory.LANCE, Enums.WeaponCategory.SWORD],
		]
	):
		return 1
	if (
		[second_type, first_type]
		in [
			[Enums.WeaponCategory.SWORD, Enums.WeaponCategory.AXE],
			[Enums.WeaponCategory.AXE, Enums.WeaponCategory.LANCE],
			[Enums.WeaponCategory.LANCE, Enums.WeaponCategory.SWORD],
		]
	):
		return -1
	var first_magic: int = int(first_item.get("magicTriangleGroup", -1))
	var second_magic: int = int(second_item.get("magicTriangleGroup", -1))
	if first_magic >= 0 and second_magic >= 0:
		if (first_magic + 1) % 3 == second_magic:
			return 1
		if (second_magic + 1) % 3 == first_magic:
			return -1
	return 0


func _effective(weapon: int, target: Dictionary) -> bool:
	if target.is_empty():
		return false
	for group: Variant in _items[weapon]["effectiveGroups"]:
		if int(group) == int(target["classGroup"]):
			return true
	return false


func _terrain_at(unit: Dictionary) -> int:
	if _battle_map == null:
		return 0
	return _battle_map.terrain_at(Vector2i(int(unit["x"]), int(unit["y"])))


func _quotient(value: int, divisor: int) -> int:
	return int(float(value) / float(divisor))
