# 战局奖励、升级成长、自动/手动转职与退场复活结算器。
# 提供转职外观前置检查，并在退场与复活节点捕获阶段性只读快照，
# 让表现层不再需要回溯覆写单位状态。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Statistics = preload("res://gameplay/chapter_statistics.gd")

var _ctx: RefCounted


# 绑定共享 BattleContext。
func _init(ctx: RefCounted) -> void:
	_ctx = ctx


# 结算单挑后的击杀掉落物与经验/升级/转职奖励。
func settle_combat(actor: Dictionary, target: Dictionary, strikes: Array[Dictionary]) -> Dictionary:
	var rewards: Dictionary = {"experience": {}, "loot": []}
	var dead: Dictionary = (
		actor if int(actor["hp"]) <= 0 else (target if int(target["hp"]) <= 0 else {})
	)
	if not dead.is_empty() and int(dead["faction"]) == Enums.Faction.ENEMY:
		var killer: Dictionary = target if dead == actor else actor
		var recipient: Dictionary = reward_recipient(killer)
		if not recipient.is_empty():
			var revival_item: Dictionary = _ctx.item_rules.find_passive_trait(dead, "revive_ring")
			var is_revival_drop: bool = (
				_ctx.combat_rules.item_definition(int(dead["dropTemplateId"])).get(
					"passiveTrait", ""
				)
				== "revive_ring"
			)
			var retain_source: bool = not is_revival_drop and not revival_item.is_empty()
			var held_ids: Dictionary = {}
			if retain_source:
				for owner: Dictionary in _ctx.units.values():
					for held: Dictionary in owner["inventory"]:
						held_ids[held["id"]] = true
				for held: Dictionary in _ctx.warehouse:
					held_ids[held["id"]] = true
			var loot: Dictionary = _ctx.item_rules.transfer_drop(
				dead, recipient, _ctx.warehouse, retain_source, held_ids
			)
			if not loot.is_empty():
				rewards["loot"].append(loot)
	if not dead.is_empty() and int(dead["faction"]) != Enums.Faction.ENEMY:
		return rewards
	var fighter: Dictionary = target if _ctx.phase == Enums.Phase.ENEMY else actor
	var opponent: Dictionary = actor if _ctx.phase == Enums.Phase.ENEMY else target
	var recipient: Dictionary = reward_recipient(fighter)
	if recipient.is_empty():
		return rewards
	var hit: bool = false
	for strike: Dictionary in strikes:
		if (
			strike["hit"]
			and int(_ctx.units[int(strike["attacker"])]["faction"]) != Enums.Faction.ENEMY
		):
			hit = true
			break
	rewards["experience"] = award_experience(
		recipient,
		opponent,
		experience_kill(opponent, not dead.is_empty(), []),
		hit,
		int(fighter["faction"]) == Enums.Faction.ALLY
	)
	return rewards


# 结算远古元素联动击杀条件（全部元素均触发过阶段标记后才算最终击杀）。
func experience_kill(target: Dictionary, killed: bool, prior_defeats: Array) -> bool:
	if not killed or int(target["classGroup"]) != Enums.ClassGroup.ELEMENTAL:
		return killed
	for unit: Dictionary in _ctx.units.values():
		if (
			int(unit["classGroup"]) == Enums.ClassGroup.ELEMENTAL
			and int(unit["id"]) != int(target["id"])
		):
			if (
				(int(unit["flags"]) & Enums.UnitFlag.PHASE_TRIGGERED) == 0
				and int(unit["id"]) not in prior_defeats
			):
				return false
	return true


# 根据行动方阵营解析本次经验/掉落的实际收益归属（友军非魔物归属指挥官）。
func reward_recipient(fighter: Dictionary) -> Dictionary:
	if int(fighter["hp"]) <= 0 or int(fighter["faction"]) == Enums.Faction.ENEMY:
		return {}
	if int(fighter["faction"]) == Enums.Faction.ALLY:
		return {} if Enums.is_monster_group(int(fighter["classGroup"])) else _ctx.commander()
	return fighter


# 发放经验值并处理“共享经验”开关下的全队同步升级与自动晋升。
func award_experience(
	actor: Dictionary, target: Dictionary, killed: bool, hit: bool, borrowed: bool
) -> Dictionary:
	var commander: Dictionary = _ctx.commander().duplicate(true)
	var amount: int = _ctx.combat_rules.experience_gain(
		actor, target, killed, hit, borrowed, commander
	)
	var recipients: Array[Dictionary] = []
	if _ctx.share_experience and int(actor["faction"]) == Enums.Faction.PLAYER:
		for recipient: Dictionary in _ctx.units.values():
			if (
				int(recipient["id"]) != int(actor["id"])
				and int(recipient["faction"]) == Enums.Faction.PLAYER
				and recipient["formal"]
				and _ctx.alive(recipient)
				and int(recipient["level"]) < Constants.MAX_LEVEL
				and not Enums.is_monster_group(int(recipient["classGroup"]))
			):
				var shared_amount: int = _ctx.combat_rules.experience_gain(
					recipient, target, killed, hit, borrowed, commander
				)
				if shared_amount > 0:
					recipients.append({"unit": recipient, "amount": shared_amount})
	if amount <= 0 and recipients.is_empty():
		return {}
	var reward: Dictionary = _gain_experience(actor, amount)
	if _ctx.share_experience and int(actor["faction"]) == Enums.Faction.PLAYER:
		var shared: Array[Dictionary] = []
		for entry: Dictionary in recipients:
			shared.append(_gain_experience(entry["unit"], int(entry["amount"])))
		reward["shared"] = shared
	return reward


# 结算归零单位的复活戒触发、远古元素联动阶段切换与正式退场，返回阶段快照与变更记录。
func finish_defeats(ids: Array) -> Dictionary:
	var pre_retirement_units: Array = _ctx.units_snapshot()
	var revivals: Array[Dictionary] = []
	var retirements: Array[Dictionary] = []
	var updates: Array[Dictionary] = []
	for identity_var: Variant in ids:
		var identity: int = int(identity_var)
		var actor: Dictionary = _ctx.units[identity]
		if int(actor["hp"]) > 0 or not actor["visible"]:
			continue
		var changed: Array[Dictionary] = []
		if int(actor["classGroup"]) == Enums.ClassGroup.ELEMENTAL:
			actor["flags"] = int(actor["flags"]) | Enums.UnitFlag.PHASE_TRIGGERED
			var ready: bool = true
			for unit: Dictionary in _ctx.units.values():
				if (
					int(unit["classGroup"]) == Enums.ClassGroup.ELEMENTAL
					and (int(unit["flags"]) & Enums.UnitFlag.PHASE_TRIGGERED) == 0
				):
					ready = false
					break
			if ready:
				var ordered: Array = _ctx.units.values()
				ordered.reverse()
				for unit: Dictionary in ordered:
					if int(unit["classGroup"]) == Enums.ClassGroup.ELEMENTAL and unit["visible"]:
						retirements.append(
							{"unitId": int(unit["id"]), "before": unit.duplicate(true)}
						)
						unit["visible"] = false
						unit["flags"] = int(unit["flags"]) | Enums.UnitFlag.HIDDEN
						changed.append(
							{"unitId": int(unit["id"]), "hp": unit["hp"], "visible": false}
						)
			else:
				actor["hp"] = 1
				changed.append({"unitId": identity, "hp": 1, "visible": true})
		else:
			var ring: Dictionary = _ctx.item_rules.find_passive_trait(actor, "revive_ring")
			if ring.is_empty():
				if int(actor["faction"]) == Enums.Faction.PLAYER:
					Statistics.increment(_ctx.chapter_stats, "playerRetirements")
				elif int(actor["faction"]) == Enums.Faction.ALLY:
					Statistics.increment(_ctx.chapter_stats, "allyRetirements")
				retirements.append({"unitId": identity, "before": actor.duplicate(true)})
				actor["visible"] = false
				actor["flags"] = int(actor["flags"]) | Enums.UnitFlag.HIDDEN
			else:
				var ring_snapshot: Dictionary = ring.duplicate(true)
				var old_action: int = int(actor["action"])
				actor["hp"] = actor["maxHp"]
				actor["flags"] = int(actor["flags"]) | Enums.UnitFlag.PHASE_TRIGGERED
				if int(actor["faction"]) == _ctx.phase:
					actor["action"] = _ctx.acted_state_for(actor)
				_ctx.item_rules.consume_passive_trait(actor, "revive_ring")
				(
					revivals
					. append(
						{
							"unit": identity,
							"hpBefore": 0,
							"hpAfter": actor["hp"],
							"actionBefore": old_action,
							"actionAfter": actor["action"],
							"consumedItem": ring_snapshot,
							"expiredItem":
							(
								ring_snapshot
								if (
									int(actor["faction"]) == Enums.Faction.PLAYER
									and int(ring_snapshot["durability"]) == 1
								)
								else {}
							),
						}
					)
				)
			changed.append({"unitId": identity, "hp": actor["hp"], "visible": actor["visible"]})
		updates.append({"triggerUnitId": identity, "units": changed})
	return {
		"revivals": revivals,
		"retirements": retirements,
		"updates": updates,
		"preRetirementUnits": pre_retirement_units,
	}


# 在消耗随机或提交行动前校验所有可能触发转职的角色外观是否就绪。
func promotion_preflight(only_id: int = -1, prospective_id: int = -1) -> Dictionary:
	for actor: Dictionary in _ctx.units.values():
		if (
			(only_id >= 0 and int(actor["id"]) != only_id)
			or int(actor["faction"]) != Enums.Faction.PLAYER
			or not _ctx.alive(actor)
		):
			continue
		if _ctx.progression.definition(int(actor["classId"])).is_empty():
			continue
		var owns_emblem: bool = _has_promotion_emblem(actor)
		if not owns_emblem and int(actor["id"]) != prospective_id:
			continue
		var identity: int = int(actor["id"])
		var target: Dictionary = _ctx.promotion_targets.get(
			identity, _ctx.promotion_targets.get(str(identity), {})
		)
		var error: Variant = _ctx.promotion_errors.get(
			identity, _ctx.promotion_errors.get(str(identity), "")
		)
		if target.is_empty() or not str(error).is_empty():
			return SchemaChecks.failure("PROMOTION_PRESENTATION_UNAVAILABLE")
	return {"ok": true}


# 预检敌军掉落晋升纹章并触发即时升级转职的情形。
func promotion_drop_preflight(actor_id: int, target_id: int) -> Dictionary:
	var actor: Dictionary = _ctx.units[actor_id]
	var target: Dictionary = _ctx.units[target_id]
	var enemy: Dictionary = (
		actor
		if int(actor["faction"]) == Enums.Faction.ENEMY
		else (target if int(target["faction"]) == Enums.Faction.ENEMY else {})
	)
	if enemy.is_empty():
		return {"ok": true}
	var drop_def: Dictionary = _ctx.combat_rules.item_definition(int(enemy["dropTemplateId"]))
	if drop_def.get("consumableKind", "") != "promotion":
		return {"ok": true}
	if not _has_promotion_emblem(enemy):
		return {"ok": true}
	var fighter: Dictionary = target if int(enemy["id"]) == actor_id else actor
	if int(fighter["id"]) == target_id and not _ctx.combat_rules.can_counter(fighter, enemy):
		return {"ok": true}
	var recipient: Dictionary = reward_recipient(fighter)
	if recipient.is_empty():
		return {"ok": true}
	var promotion: Dictionary = _ctx.progression.definition(int(recipient["classId"]))
	if promotion.is_empty() or int(recipient["level"]) + 1 != int(promotion["minimumLevel"]):
		return {"ok": true}
	if not _drop_may_enter_bag(recipient, actor, target):
		return {"ok": true}
	return promotion_preflight(int(recipient["id"]), int(recipient["id"]))


# 执行单位晋升并同步关联的转职外观字段（名称、职业名、地图精灵与偏移）。
func promote_unit(actor: Dictionary, instance_id: String) -> Dictionary:
	var result: Dictionary = _ctx.progression.apply(actor, _ctx.combat_rules)
	var identity: int = int(actor["id"])
	var target: Dictionary = _ctx.promotion_targets.get(
		identity, _ctx.promotion_targets.get(str(identity), {})
	)
	for field: String in ["name", "className", "sprite", "spriteOffsetX", "spriteOffsetY"]:
		if target.has(field):
			actor[field] = target[field]
	assert(result["ok"], "Promotion was preflighted before mutation")
	_ctx.item_rules.consume_held(actor, instance_id)
	return result


func _gain_experience(actor: Dictionary, amount: int) -> Dictionary:
	var before: int = int(actor["experience"])
	actor["experience"] = (before + amount) % 100
	var growth: Dictionary = {}
	if before + amount >= 100:
		actor["level"] = int(actor["level"]) + 1
		var rates: Dictionary = _ctx.growth_rates[int(actor["growthTemplateId"])]
		for stat: String in Constants.STAT_ORDER:
			var increment: int = 1 if _ctx.full_growth or _ctx.roll(100) < int(rates[stat]) else 0
			var value: int = int(
				actor[stat] if stat in ["maxHp", "move"] else actor["attributes"][stat]
			)
			increment = mini(increment, maxi(0, int(_ctx.stat_caps[stat]) - value))
			if stat in ["maxHp", "move"]:
				actor[stat] = int(actor[stat]) + increment
			else:
				actor["attributes"][stat] = int(actor["attributes"][stat]) + increment
			growth[stat] = increment
	var promotion: Dictionary = {}
	if not growth.is_empty() and _ctx.progression.eligible(actor, true):
		for held: Dictionary in actor["inventory"]:
			var item: Dictionary = _ctx.combat_rules.item_definition(int(held["templateId"]))
			if item.get("consumableKind", "") == "promotion" and int(held["durability"]) > 0:
				promotion = promote_unit(actor, held["id"])
				break
	var result: Dictionary = {
		"unit": actor["id"],
		"amount": amount,
		"before": before,
		"after": actor["experience"],
		"level": actor["level"],
		"growth": growth,
	}
	if not promotion.is_empty():
		result["promotion"] = promotion
	return result


func _has_promotion_emblem(actor: Dictionary) -> bool:
	for held: Dictionary in actor["inventory"]:
		if int(held["durability"]) <= 0:
			continue
		var item: Dictionary = _ctx.combat_rules.item_definition(int(held["templateId"]))
		if item.get("consumableKind", "") == "promotion":
			return true
	return false


func _drop_may_enter_bag(recipient: Dictionary, actor: Dictionary, target: Dictionary) -> bool:
	if recipient["inventory"].size() < Constants.BAG_CAPACITY:
		return true
	if int(recipient["id"]) not in [int(actor["id"]), int(target["id"])]:
		return false
	var cleaned: Dictionary = recipient.duplicate(true)
	_ctx.item_rules.cleanup_combat(cleaned)
	if cleaned["inventory"].size() < Constants.BAG_CAPACITY:
		return true
	var opponent: Dictionary = target if int(recipient["id"]) == int(actor["id"]) else actor
	var weapon: int = _ctx.combat_rules.weapon_id(recipient)
	var outgoing: int = 2 * (2 if _ctx.combat_rules.item_definition(weapon)["doubleStrike"] else 1)
	var incoming: int = 0
	if (
		int(recipient["id"]) == int(target["id"])
		or _ctx.combat_rules.can_counter(opponent, recipient)
	):
		var opponent_weapon: int = _ctx.combat_rules.weapon_id(opponent)
		incoming = (
			2 * (2 if _ctx.combat_rules.item_definition(opponent_weapon)["doubleStrike"] else 1)
		)
	for held: Dictionary in cleaned["inventory"]:
		if held["id"] == recipient["equippedInstanceId"] and int(held["durability"]) <= outgoing:
			return true
		var trait_name: String = str(
			_ctx.combat_rules.item_definition(int(held["templateId"])).get("passiveTrait", "")
		)
		if (
			trait_name in ["physical_shield", "magic_shield"]
			and int(held["durability"]) <= incoming
		):
			return true
	return false
