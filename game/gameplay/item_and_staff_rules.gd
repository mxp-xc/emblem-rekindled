# 单位背包、装备、交换、法杖与消耗品规则单一模块。
# 整合原 unit_inventory 与散落在 battle_state 中的法杖/果实/金之袋/回复戒规则；
# 全部逻辑驱动自 rules.json 语义字段，并移除 J2ME 治疗杖废抽与无意义回复戒空转。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")

const BAG_CAPACITY: int = Constants.BAG_CAPACITY
const WAREHOUSE_CAPACITY: int = Constants.WAREHOUSE_CAPACITY

var _combat: RefCounted
var _roll: Callable
var _progression: RefCounted


# 绑定战斗规则、随机源与晋升规则（世界界面无需随机/晋升时可传空）。
func _init(
	combat: RefCounted, random_source: Callable = Callable(), progression: RefCounted = null
) -> void:
	_combat = combat
	_roll = random_source
	_progression = progression


# 装备指定实例 ID 的武器并置顶至背包首位。
func equip(actor: Dictionary, instance_id: String) -> Dictionary:
	for held: Dictionary in actor["inventory"]:
		if held["id"] == instance_id:
			if not can_equip(actor, held):
				return SchemaChecks.failure("EQUIPMENT_NOT_ALLOWED")
			actor["equippedInstanceId"] = instance_id
			actor["inventory"].erase(held)
			actor["inventory"].push_front(held)
			return {"ok": true, "kind": "equip", "unit": actor["id"], "item": instance_id}
	return SchemaChecks.failure("ITEM_NOT_OWNED")


# 按操作类型（use / equip / discard）列出单位当前背包中的全部候选项。
func candidates(actor: Dictionary, operation: String) -> Array[Dictionary]:
	var items: Array[Dictionary] = []
	for held: Dictionary in actor["inventory"]:
		var eligible: bool = false
		match operation:
			"use":
				eligible = can_use(actor, held)
			"equip":
				eligible = can_equip(actor, held)
			"discard":
				eligible = _can_discard(held)
		if eligible:
			items.append(held.duplicate(true))
	return items


# 转发至 CombatRules 校验可装备性。
func can_equip(actor: Dictionary, held: Dictionary) -> bool:
	return _combat.can_equip(actor, held)


func _can_discard(held: Dictionary) -> bool:
	var item: Dictionary = _combat.item_definition(int(held["templateId"]))
	return not item.get("undiscardable", false)


# 丢弃指定物品并重新自动装备下一件合法武器。
func discard(actor: Dictionary, instance_id: String) -> Dictionary:
	var held: Dictionary = held_item(actor, instance_id)
	if held.is_empty():
		return SchemaChecks.failure("ITEM_NOT_OWNED")
	if not _can_discard(held):
		return SchemaChecks.failure("ITEM_CANNOT_BE_DISCARDED")
	actor["inventory"].erase(held)
	auto_equip(actor)
	return {"ok": true, "kind": "discard", "unit": actor["id"], "item": instance_id}


# 战斗结束后清理耗尽的武器与法杖，刷新自动装备并移除单战临时力/魔增益。
func cleanup_combat(actor: Dictionary) -> void:
	if not actor["inventory"].is_empty():
		for index: int in range(actor["inventory"].size() - 1, -1, -1):
			var held: Dictionary = actor["inventory"][index]
			var item: Dictionary = _combat.item_definition(int(held["templateId"]))
			var is_gear: bool = (int(item.get("categoryMask", 0)) & Enums.WeaponCategory.ITEM) == 0
			if is_gear and int(held["durability"]) <= 0:
				actor["inventory"].remove_at(index)
	auto_equip(actor)
	actor["flags"] = (
		int(actor["flags"]) & ~(Enums.UnitFlag.BUFF_STRENGTH | Enums.UnitFlag.BUFF_MAGIC)
	)


# 对比战前参与者快照与战后状态，收集本次行动中耗尽或损毁的物品列表。
func broken_items(participants: Array, current_units: Dictionary) -> Array[Dictionary]:
	var broken: Array[Dictionary] = []
	for participant: Dictionary in participants:
		var current: Dictionary = current_units.get(int(participant["id"]), {})
		if current.is_empty():
			continue
		for held: Dictionary in participant["inventory"]:
			var remaining: Dictionary = held_item(current, held["id"])
			if (
				int(held["durability"]) > 0
				and (remaining.is_empty() or int(remaining["durability"]) <= 0)
			):
				(
					broken
					. append(
						{
							"unit": participant["id"],
							"item": held["id"],
							"templateId": held["templateId"],
						}
					)
				)
	return broken


# 武器命中后增加熟练度，并在未触发幸运之戒护持时扣除 1 点耐久。
func consume_weapon(actor: Dictionary) -> void:
	actor["proficiency"] = mini(Constants.MAX_PROFICIENCY, int(actor["proficiency"]) + 1)
	if not find_passive_trait(actor, "durability_ward").is_empty():
		if int(_roll.call(100)) < int(actor["attributes"]["luck"]):
			return
	for held: Dictionary in actor["inventory"]:
		if held["id"] == actor["equippedInstanceId"]:
			held["durability"] = int(held["durability"]) - 1
			if int(held["durability"]) <= 0:
				actor["equippedInstanceId"] = ""
				if int(actor["faction"]) == Enums.Faction.ENEMY:
					actor["inventory"].erase(held)
					auto_equip(actor)
			return


# 从背包中挑选首件合法武器并置顶装备。
func auto_equip(actor: Dictionary) -> void:
	actor["equippedInstanceId"] = ""
	for held: Dictionary in actor["inventory"]:
		if can_equip(actor, held):
			actor["equippedInstanceId"] = held["id"]
			actor["inventory"].erase(held)
			actor["inventory"].push_front(held)
			return


# 按语义被动词条（如 physical_shield / magic_shield / revive_ring / member_card）查找首件耐久有效物品。
func find_passive_trait(actor: Dictionary, trait_name: String) -> Dictionary:
	for held: Dictionary in actor["inventory"]:
		var item: Dictionary = _combat.item_definition(int(held["templateId"]))
		if item.get("passiveTrait", "") == trait_name:
			var needs_durability: bool = int(item.get("defaultDurability", 0)) > 0
			if not needs_durability or int(held["durability"]) > 0:
				return held
	return {}


# 按语义被动词条消耗 1 点耐久（例如护盾、复活戒或密之匙），耗尽时自动移出背包。
func consume_passive_trait(actor: Dictionary, trait_name: String) -> Dictionary:
	var held: Dictionary = find_passive_trait(actor, trait_name)
	if held.is_empty():
		return {}
	var snapshot: Dictionary = held.duplicate(true)
	held["durability"] = int(held["durability"]) - 1
	if int(held["durability"]) <= 0:
		actor["inventory"].erase(held)
	return snapshot


# 击败携带标记掉落的敌人后，将掉落物转入击杀者背包或队伍仓库。
func transfer_drop(
	dead: Dictionary,
	recipient: Dictionary,
	warehouse: Array,
	retain_source: bool,
	held_ids: Dictionary
) -> Dictionary:
	var marked: int = int(dead["dropTemplateId"])
	if marked <= 0:
		return {}
	for held: Dictionary in dead["inventory"]:
		if int(held["templateId"]) != marked:
			continue
		var destination: String = "inventory"
		if recipient["inventory"].size() >= BAG_CAPACITY:
			if warehouse.size() >= WAREHOUSE_CAPACITY:
				return {}
			destination = "warehouse"
		var awarded: Dictionary = held
		if retain_source:
			awarded = held.duplicate(true)
			var index: int = 1
			while held_ids.has("%s:drop_%d" % [held["id"], index]):
				index += 1
			awarded["id"] = "%s:drop_%d" % [held["id"], index]
		if destination == "inventory":
			recipient["inventory"].append(awarded)
		else:
			warehouse.append(awarded)
		if not retain_source:
			dead["inventory"].erase(held)
			if dead["equippedInstanceId"] == held["id"]:
				dead["equippedInstanceId"] = ""
		return {
			"unit": recipient["id"],
			"item": awarded.duplicate(true),
			"destination": destination,
		}
	return {}


# 查找单位背包中指定 instance_id 的持有物品引用（返回实际字典或空字典）。
func held_item(actor: Dictionary, instance_id: String) -> Dictionary:
	for held: Dictionary in actor["inventory"]:
		if held["id"] == instance_id:
			return held
	return {}


# 查询持有物品对应的法杖模式（"heal" / "repair" / "teleport" / "summon" / ""）。
func staff_mode(actor: Dictionary, held: Dictionary) -> String:
	if held.is_empty() or int(held["durability"]) <= 0:
		return ""
	if (int(actor["equipMask"]) & Enums.WeaponCategory.STAFF) == 0:
		return ""
	var kind: String = str(_combat.item_definition(int(held["templateId"])).get("staffKind", ""))
	if kind in ["heal", "buff_strength", "buff_magic"]:
		return "heal"
	if kind in ["repair", "teleport", "summon"]:
		return kind
	return ""


# 判定单位是否可以用指定法杖对目标施放治疗或力/魔强化。
func can_heal(actor: Dictionary, target: Dictionary, instance_id: String) -> bool:
	var held: Dictionary = held_item(actor, instance_id)
	if staff_mode(actor, held) != "heal":
		return false
	return (
		int(actor["id"]) != int(target["id"])
		and _combat.in_range(actor, target, int(held["templateId"]))
	)


# 执行治疗之杖、远愈之杖、力之杖或魔之杖效果。
# 动机：按现代清晰算法直接计算治疗量，移除原版 J2ME 无意义的空抽暴击随机数。
func apply_heal_staff(actor: Dictionary, target: Dictionary, instance_id: String) -> Dictionary:
	if not can_heal(actor, target, instance_id):
		return SchemaChecks.failure("INVALID_HEAL_TARGET")
	var held: Dictionary = held_item(actor, instance_id)
	var template_id: int = int(held["templateId"])
	var kind: String = str(_combat.item_definition(template_id).get("staffKind", ""))
	if kind in ["buff_strength", "buff_magic"]:
		target["flags"] = (
			(int(target["flags"]) & ~(Enums.UnitFlag.BUFF_STRENGTH | Enums.UnitFlag.BUFF_MAGIC))
			| (
				Enums.UnitFlag.BUFF_STRENGTH
				if kind == "buff_strength"
				else Enums.UnitFlag.BUFF_MAGIC
			)
		)
		return {
			"ok": true,
			"kind": "staff_buff",
			"actor": actor["id"],
			"target": target["id"],
			"item": instance_id,
			"expiredItem": consume_held(actor, instance_id),
		}
	var before: int = int(target["hp"])
	target["hp"] = mini(int(target["maxHp"]), before + _combat.healing_amount(actor, template_id))
	return {
		"ok": true,
		"kind": "heal",
		"actor": actor["id"],
		"target": target["id"],
		"item": instance_id,
		"expiredItem": consume_held(actor, instance_id),
		"hpBefore": before,
		"hpAfter": target["hp"],
		"healed": int(target["hp"]) - before,
	}


# 判断持有物品是否可以在战局“使用”菜单中主动使用。
func can_use(actor: Dictionary, held: Dictionary) -> bool:
	if int(held.get("durability", 0)) <= 0:
		return false
	var item: Dictionary = _combat.item_definition(int(held["templateId"]))
	if item.is_empty():
		return false
	var consumable: String = str(item.get("consumableKind", ""))
	if consumable == "promotion":
		return _progression != null and _progression.eligible(actor)
	if consumable in ["gold_bag", "stat_boost"]:
		return true
	return item.has("selfHealAmount") or item.has("selfHealMode")


# 执行非晋升类消耗品/自愈武器使用（药草、丹药、圣水、圣系武器自愈、金之袋、属性果实）。
func apply_consumable(actor: Dictionary, instance_id: String, current_gold: int) -> Dictionary:
	var held: Dictionary = held_item(actor, instance_id)
	if held.is_empty() or int(held["durability"]) <= 0:
		return SchemaChecks.failure("ITEM_NOT_OWNED")
	var template_id: int = int(held["templateId"])
	var item: Dictionary = _combat.item_definition(template_id)
	var consumable: String = str(item.get("consumableKind", ""))
	if consumable == "gold_bag":
		var gold_range: Array = item.get("goldRange", [1000, 3000])
		var min_gold: int = int(gold_range[0])
		var max_gold: int = int(gold_range[1])
		var rolled: int = min_gold + int(_roll.call(max_gold - min_gold + 1))
		var gold_after: int = mini(Constants.MAX_GOLD, current_gold + rolled)
		return {
			"ok": true,
			"kind": "use_item",
			"effect": "gold",
			"actor": actor["id"],
			"item": instance_id,
			"templateId": template_id,
			"goldBefore": current_gold,
			"goldAfter": gold_after,
			"rolledGold": rolled,
			"creditedGold": gold_after - current_gold,
			"consumed": true,
			"expiredItem": consume_held(actor, instance_id),
		}
	if consumable == "stat_boost":
		var stat: String = str(item["boostStat"])
		var root_stat: bool = stat in ["maxHp", "move"]
		var before: int = int(actor[stat] if root_stat else actor["attributes"][stat])
		var hp_before: int = int(actor["hp"])
		var max_hp_before: int = int(actor["maxHp"])
		var after: int = mini(int(item["boostCap"]), before + int(item["boostAmount"]))
		if root_stat:
			actor[stat] = after
		else:
			actor["attributes"][stat] = after
		actor["hp"] = mini(int(actor["hp"]), int(actor["maxHp"]))
		return {
			"ok": true,
			"kind": "use_item",
			"effect": "attribute",
			"actor": actor["id"],
			"item": instance_id,
			"templateId": template_id,
			"stat": stat,
			"statBefore": before,
			"statAfter": after,
			"hpBefore": hp_before,
			"hpAfter": actor["hp"],
			"maxHpBefore": max_hp_before,
			"maxHpAfter": actor["maxHp"],
			"consumed": true,
			"expiredItem": consume_held(actor, instance_id),
		}
	if item.has("selfHealAmount") or item.has("selfHealMode"):
		var before: int = int(actor["hp"])
		var heal_amount: int = _self_heal_amount(actor, item)
		var consumed: bool = before < int(actor["maxHp"])
		var expired: Dictionary = {}
		if consumed:
			actor["hp"] = mini(int(actor["maxHp"]), before + heal_amount)
			expired = consume_held(actor, instance_id)
		return {
			"ok": true,
			"kind": "use_item",
			"actor": actor["id"],
			"item": instance_id,
			"templateId": template_id,
			"hpBefore": before,
			"hpAfter": actor["hp"],
			"healed": int(actor["hp"]) - before,
			"consumed": consumed,
			"expiredItem": expired,
		}
	return SchemaChecks.failure("ITEM_NOT_USABLE")


# 回合开始时执行回复之戒自动回血（仅对存活且受伤的单位生效，跳过阵亡或满血者）。
func apply_regen_ring(actor: Dictionary) -> int:
	if not actor["visible"] or int(actor["hp"]) <= 0 or int(actor["hp"]) >= int(actor["maxHp"]):
		return 0
	if find_passive_trait(actor, "regen_ring").is_empty():
		return 0
	var percent: int = int(_roll.call(11)) + 10
	var recovered: int = floori(float(int(actor["maxHp"]) * percent) / 100.0)
	var before: int = int(actor["hp"])
	actor["hp"] = mini(int(actor["maxHp"]), before + recovered)
	return int(actor["hp"]) - before


# 消耗持有物品 1 点耐久；多耐久物品归零时返回该物品快照以便弹出损毁提示。
func consume_held(actor: Dictionary, instance_id: String) -> Dictionary:
	var held: Dictionary = held_item(actor, instance_id)
	if held.is_empty():
		return {}
	held["durability"] = int(held["durability"]) - 1
	if int(held["durability"]) <= 0:
		actor["inventory"].erase(held)
		if held["id"] == actor["equippedInstanceId"]:
			auto_equip(actor)
		if int(_combat.item_definition(int(held["templateId"]))["defaultDurability"]) > 1:
			return held.duplicate(true)
	return {}


# 在两名单位之间转移或互换物品（自动维护无效装备槽清理）。
func trade(
	actor: Dictionary, recipient: Dictionary, instance_id: String, exchange_id: String
) -> Dictionary:
	var held: Dictionary = held_item(actor, instance_id)
	var exchanged: Dictionary = (
		held_item(recipient, exchange_id) if not exchange_id.is_empty() else {}
	)
	if held.is_empty() or (not exchange_id.is_empty() and exchanged.is_empty()):
		return SchemaChecks.failure("ITEM_NOT_OWNED")
	if exchanged.is_empty() and recipient["inventory"].size() >= BAG_CAPACITY:
		return SchemaChecks.failure("INVENTORY_FULL")
	if exchanged.is_empty():
		actor["inventory"].erase(held)
		recipient["inventory"].append(held)
	else:
		var source_slot: int = actor["inventory"].find(held)
		var destination_slot: int = recipient["inventory"].find(exchanged)
		actor["inventory"][source_slot] = exchanged
		recipient["inventory"][destination_slot] = held
	for owner: Dictionary in [actor, recipient]:
		if held_item(owner, owner["equippedInstanceId"]).is_empty():
			owner["equippedInstanceId"] = ""
	return {
		"ok": true,
		"kind": "trade",
		"actor": actor["id"],
		"target": recipient["id"],
		"item": instance_id,
		"exchange": exchange_id,
	}


func _self_heal_amount(actor: Dictionary, item: Dictionary) -> int:
	if item.has("selfHealAmount"):
		return int(item["selfHealAmount"])
	var mode: String = str(item.get("selfHealMode", ""))
	if mode == "full":
		return int(actor["maxHp"]) - int(actor["hp"])
	if mode == "weaponPower":
		return int(item["power"])
	return 0
