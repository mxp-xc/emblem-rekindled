# 世界大地图规则会话模块。
# 整合原 world_inventory、world_encounters 及曾泄露在 app/main.gd 中的金钱福利与奖励关卡判定；
# 所有关卡映射、遭遇频率、奖励数值均读取自 rules.json["chapterRules"]["worldRules"]。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Combat = preload("res://gameplay/combat_rules.gd")
const Items = preload("res://gameplay/item_and_staff_rules.gd")

var _rules: Dictionary
var _world_rules: Dictionary
var _items: Dictionary = {}
var _combat: RefCounted
var _inventory: RefCounted


# 根据章节 rules.json 初始化世界大地图商店、仓库、遭遇战与福利规则。
func _init(rules: Dictionary) -> void:
	_rules = rules
	_world_rules = rules.get("chapterRules", {}).get("worldRules", {})
	for item: Dictionary in _rules["itemTemplates"]:
		_items[int(item["id"])] = item
	_combat = Combat.new(_rules)
	_inventory = Items.new(_combat)


# 执行世界整备操作（open_shop / buy / sell / trade / deposit / take / finish），不修改原输入。
func apply_inventory(progress: Dictionary, operation: String, details: Dictionary) -> Dictionary:
	var next: Dictionary = progress.duplicate(true)
	var owner: Dictionary = actor(next, int(details.get("unit", -1)))
	if owner.is_empty():
		return SchemaChecks.failure("UNIT_NOT_IN_PARTY")
	if operation == "open_shop":
		var special: bool = not _inventory.consume_passive_trait(owner, "member_card").is_empty()
		return {"ok": true, "progress": next, "special": special}
	if operation == "sell":
		var held: Dictionary = _inventory.held_item(owner, str(details.get("item", "")))
		if held.is_empty():
			return SchemaChecks.failure("ITEM_NOT_OWNED")
		next["gold"] = mini(Constants.MAX_GOLD, int(next["gold"]) + sale_price(held))
		owner["inventory"].erase(held)
		if owner["equippedInstanceId"] == held["id"]:
			owner["equippedInstanceId"] = ""
		return {"ok": true, "progress": next}
	if operation == "buy":
		var template_id: int = int(details.get("template", -1))
		var available: bool = false
		for entry: Dictionary in shop_stock(next, bool(details.get("special", false))):
			if int(entry["templateId"]) == template_id:
				available = true
				break
		if not available:
			return SchemaChecks.failure("ITEM_NOT_FOR_SALE")
		var price: int = int(_items[template_id]["price"])
		if int(next["gold"]) < price:
			return SchemaChecks.failure("INSUFFICIENT_GOLD")
		var in_bag: bool = owner["inventory"].size() < Constants.BAG_CAPACITY
		if not in_bag and next["warehouse"].size() >= Constants.WAREHOUSE_CAPACITY:
			return SchemaChecks.failure("WAREHOUSE_FULL")
		var bought: Dictionary = {
			"id": _new_item_id(next),
			"templateId": template_id,
			"durability": int(_items[template_id]["defaultDurability"]),
		}
		var destination: Array = owner["inventory"] if in_bag else next["warehouse"]
		destination.append(bought)
		next["gold"] = int(next["gold"]) - price
		return {
			"ok": true,
			"progress": next,
			"destination": "inventory" if in_bag else "warehouse",
		}
	if operation == "finish":
		_inventory.auto_equip(owner)
		if details.has("partner"):
			var partner: Dictionary = actor(next, int(details["partner"]))
			if partner.is_empty():
				return SchemaChecks.failure("UNIT_NOT_IN_PARTY")
			_inventory.auto_equip(partner)
		for member: Dictionary in next["party"]:
			if str(member.get("equippedInstanceId", "")).is_empty():
				_inventory.auto_equip(member)
		return {"ok": true, "progress": next}
	if operation == "trade":
		var partner: Dictionary = actor(next, int(details.get("partner", -1)))
		if partner.is_empty() or int(partner["id"]) == int(owner["id"]):
			return SchemaChecks.failure("INVALID_TRADE_TARGET")
		var result: Dictionary = _inventory.trade(
			owner, partner, str(details.get("item", "")), str(details.get("exchange", ""))
		)
		if not result["ok"]:
			return result
		return {"ok": true, "progress": next}
	if operation not in ["deposit", "take"]:
		return SchemaChecks.failure("INVALID_WORLD_OPERATION")
	var source: Array = owner["inventory"] if operation == "deposit" else next["warehouse"]
	var target_list: Array = next["warehouse"] if operation == "deposit" else owner["inventory"]
	var held: Dictionary = {}
	for item: Dictionary in source:
		if item["id"] == details.get("item", ""):
			held = item
			break
	if held.is_empty():
		return SchemaChecks.failure("ITEM_NOT_OWNED")
	var limit: int = (
		Constants.WAREHOUSE_CAPACITY if operation == "deposit" else Constants.BAG_CAPACITY
	)
	if target_list.size() >= limit:
		return SchemaChecks.failure(
			"WAREHOUSE_FULL" if operation == "deposit" else "INVENTORY_FULL"
		)
	source.erase(held)
	target_list.append(held)
	if operation == "deposit" and owner["equippedInstanceId"] == held["id"]:
		owner["equippedInstanceId"] = ""
	return {"ok": true, "progress": next}


# 领取世界地图金钱福利（受 MAX_GOLD 上限约束，由 worldRules.goldBenefit 配置）。
func grant_gold_benefit(progress: Dictionary) -> Dictionary:
	var next: Dictionary = progress.duplicate(true)
	var before: int = int(next["gold"])
	var benefit: int = int(_world_rules.get("goldBenefit", 10000))
	next["gold"] = mini(Constants.MAX_GOLD, before + benefit)
	return {"ok": true, "progress": next, "credited": int(next["gold"]) - before}


# 检查当前世界进度是否允许开启奖励关卡，并返回目标 battleId。
func bonus_battle_status(progress: Dictionary, already_used: bool) -> Dictionary:
	var bonus: Dictionary = _world_rules.get("bonusBattle", {})
	var battle_id: String = str(bonus.get("battleId", ""))
	var min_step: int = int(bonus.get("minWorldStep", 6))
	if battle_id.is_empty() or already_used:
		return {"available": false, "battleId": battle_id}
	var available: bool = (
		int(progress.get("worldStep", 0)) >= min_step
		and not bool(progress.get("chapterCompleted", false))
	)
	return {"available": available, "battleId": battle_id}


# 根据世界节点 ID 查询对应主线关卡 battleId。
func battle_id_for_node(node_id: int) -> String:
	var mapping: Dictionary = _world_rules.get("nodeBattles", {})
	return str(mapping.get(str(node_id), "m%d" % node_id))


# 根据世界遭遇图标的职业 ID 解析对应的遭遇战 battleId（无硬编码 17/18）。
func encounter_battle_id(class_id: int) -> String:
	if class_id < 0 or class_id > 40:
		return ""
	var routes: Array = _world_rules.get("encounters", {}).get("routes", [])
	for entry: Variant in routes:
		if entry is Dictionary and int(entry.get("classId", -1)) == class_id:
			return str(entry.get("battleId", ""))
	var group: int = int(class_id / 4)
	if Enums.is_monster_group(group) and routes.size() >= 2:
		return str(routes[-1].get("battleId", ""))
	if not routes.is_empty():
		return str(routes[0].get("battleId", ""))
	return ""


# 按当前路线规划从 current 移动到 destination 途径的有序世界节点序列。
static func travel_nodes(route: Array, current: int, destination: int) -> Variant:
	var start: int = -1
	var end: int = -1
	var seen: Dictionary = {}
	for index: int in range(route.size()):
		if not SchemaChecks.int_in(route[index], 0, 127) or seen.has(int(route[index])):
			return null
		var node: int = int(route[index])
		seen[node] = true
		if node == current:
			start = index
		if node == destination:
			end = index
	if start < 0 or end < 0:
		return null
	var result: Array[int] = []
	if start != end:
		var direction: int = 1 if end > start else -1
		for index: int in range(start + direction, end + direction, direction):
			result.append(int(route[index]))
	return result


# 推进世界大地图定时遭遇刷新（纯函数，不修改输入状态）。
func advance_encounter(
	state: Dictionary,
	progress_step: int,
	traveling: bool,
	elapsed_ms: int,
	completed_nodes: Array,
	current_node: int,
	random_source: Callable
) -> Dictionary:
	var encounters: Dictionary = _world_rules.get("encounters", {})
	var interval_ms: int = int(encounters.get("intervalMs", 10000))
	var min_step: int = int(encounters.get("minWorldStep", 6))
	if (
		state.size() != 2
		or not SchemaChecks.int_in(state.get("lastCheckMs"), 0, elapsed_ms)
		or not state.has("marker")
		or progress_step < 0
		or current_node < 0
	):
		return SchemaChecks.failure("INVALID_ENCOUNTER_STATE")
	var current: Variant = state["marker"]
	if (
		current != null
		and (
			not current is Dictionary
			or current.size() != 2
			or not SchemaChecks.int_in(current.get("node"), 0, 127)
			or not SchemaChecks.int_in(current.get("classId"), 0, 40)
		)
	):
		return SchemaChecks.failure("INVALID_ENCOUNTER_STATE")
	if (
		progress_step < min_step
		or traveling
		or elapsed_ms - int(state["lastCheckMs"]) < interval_ms
	):
		return {"ok": true, "state": state.duplicate(true)}
	var candidates: Array[int] = []
	var seen: Dictionary = {}
	for value: Variant in completed_nodes:
		if not SchemaChecks.int_in(value, 0, 127) or seen.has(int(value)):
			return SchemaChecks.failure("INVALID_ENCOUNTER_NODES")
		seen[int(value)] = true
		if int(value) != current_node:
			candidates.append(int(value))
	candidates.sort()
	if candidates.is_empty() or not random_source.is_valid():
		return SchemaChecks.failure("INVALID_ENCOUNTER_NODES")
	var rolls: Array[int] = []
	for limit: int in [100, candidates.size(), 100]:
		var value: Variant = random_source.call(limit)
		if not SchemaChecks.int_in(value, 0, limit - 1):
			return SchemaChecks.failure("INVALID_RANDOM_RESULT")
		rolls.append(int(value))
	var marker: Variant = null
	if rolls[2] < 60:
		var routes: Array = encounters.get("routes", [])
		var common_class: int = int(routes[0]["classId"]) if routes.size() >= 1 else 28
		var rare_class: int = int(routes[1]["classId"]) if routes.size() >= 2 else 32
		marker = {
			"node": candidates[rolls[1]],
			"classId": rare_class if rolls[0] < 25 else common_class,
		}
	return {"ok": true, "state": {"lastCheckMs": elapsed_ms, "marker": marker}}


# 查找正式队伍中指定 ID 的角色引用。
func actor(progress: Dictionary, id: int) -> Dictionary:
	for member: Dictionary in progress["party"]:
		if int(member["id"]) == id:
			return member
	return {}


# 返回当前世界据点商店（或密之匙隐藏商店）的商品列表。
func shop_stock(progress: Dictionary, special: bool = false) -> Array[Dictionary]:
	var stock: Array[Dictionary] = []
	var node: int = int(progress.get("worldLocation", progress["worldNode"]))
	var index: int = 0 if special else int(_rules["nodeShopStockIndices"][node])
	for value: Variant in _rules["shopStocks"][index]:
		var template_id: int = int(value)
		(
			stock
			. append(
				{
					"templateId": template_id,
					"durability": int(_items[template_id]["defaultDurability"]),
					"price": int(_items[template_id]["price"]),
				}
			)
		)
	return stock


# 计算持有物品按剩余耐久折算的出售价格。
func sale_price(held: Dictionary) -> int:
	if held.is_empty() or int(held["durability"]) <= 0:
		return 1
	var definition: Dictionary = _items[int(held["templateId"])]
	var half: int = floori(float(definition["price"]) / 2.0)
	var maximum: int = int(definition["defaultDurability"])
	return half if maximum <= 0 else floori(float(half) * int(held["durability"]) / maximum)


# 校验角色在世界整备界面是否可装备指定物品。
func can_equip(owner: Dictionary, held: Dictionary) -> bool:
	return _inventory.can_equip(owner, held)


# 一次性构建世界整备/商店界面所需的商品列表、装备资格、出售折价与试装属性差值元数据。
func build_inventory_view_meta(progress: Dictionary) -> Dictionary:
	var equip_map: Dictionary = {}
	var sale_prices: Dictionary = {}
	var baselines: Dictionary = {}
	var previews: Dictionary = {}
	var stock_normal: Array[Dictionary] = shop_stock(progress, false)
	var stock_special: Array[Dictionary] = shop_stock(progress, true)
	for held: Dictionary in progress.get("warehouse", []):
		sale_prices[str(held["id"])] = sale_price(held)
	for member: Dictionary in progress.get("party", []):
		var uid: String = str(int(member["id"]))
		var member_equip: Dictionary = {}
		var member_previews: Dictionary = {}
		baselines[uid] = _combat.information(member, {})
		for held: Dictionary in member.get("inventory", []):
			var key: String = str(held["id"])
			member_equip[key] = _can_equip_or_use(member, held)
			sale_prices[key] = sale_price(held)
			if _inventory.can_equip(member, held):
				member_previews[key] = _preview_equip_info(member, held)
		for held: Dictionary in progress.get("warehouse", []):
			var key: String = str(held["id"])
			member_equip[key] = _can_equip_or_use(member, held)
			if _inventory.can_equip(member, held):
				member_previews[key] = _preview_equip_info(member, held)
		for stock_list: Array in [stock_normal, stock_special]:
			for item: Dictionary in stock_list:
				var tid_key: String = "tpl:" + str(int(item["templateId"]))
				member_equip[tid_key] = _can_equip_or_use(member, item)
				if _inventory.can_equip(member, item):
					member_previews[tid_key] = _preview_equip_info(member, item)
		equip_map[uid] = member_equip
		previews[uid] = member_previews
	return {
		"shopStockNormal": stock_normal,
		"shopStockSpecial": stock_special,
		"canEquip": equip_map,
		"salePrices": sale_prices,
		"baselines": baselines,
		"previewStats": previews,
	}


func _preview_equip_info(member: Dictionary, held: Dictionary) -> Dictionary:
	var sim: Dictionary = member.duplicate(true)
	var item_copy: Dictionary = held.duplicate(true)
	var item_id: String = str(item_copy.get("id", "__preview__"))
	item_copy["id"] = item_id
	var found: bool = false
	for existing: Dictionary in sim.get("inventory", []):
		if str(existing.get("id", "")) == item_id:
			found = true
			break
	if not found:
		sim["inventory"].append(item_copy)
	sim["equippedInstanceId"] = item_id
	return _combat.information(sim, {})


func _can_equip_or_use(owner: Dictionary, held: Dictionary) -> bool:
	var tid: int = int(held.get("templateId", 0))
	var definition: Dictionary = _items.get(tid, {})
	var cat: int = int(definition.get("categoryMask", 0))
	if (cat & Enums.WeaponCategory.ITEM) != 0:
		return true
	if (cat & Enums.WeaponCategory.STAFF) != 0:
		return (int(owner.get("equipMask", 0)) & Enums.WeaponCategory.STAFF) != 0
	return _inventory.can_equip(owner, held)


func _new_item_id(progress: Dictionary) -> String:
	var ids: Dictionary = {}
	for member: Dictionary in progress["party"]:
		for held: Dictionary in member["inventory"]:
			ids[held["id"]] = true
	for held: Dictionary in progress["warehouse"]:
		ids[held["id"]] = true
	var index: int = 0
	while ids.has("%s:shop_%d" % [progress["chapterId"], index]):
		index += 1
	return "%s:shop_%d" % [progress["chapterId"], index]
