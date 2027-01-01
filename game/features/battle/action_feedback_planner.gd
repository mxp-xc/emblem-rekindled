# 战后与行动反馈队列规划器与消息计时器（取代旧 reward_timeline.gd）。
# 读取 rules["chapterRules"] 驱动的升级教程 ID 与能力提升图标，移除模板 ID 魔法数字，
# 输出供 ActionFeedback 与 GrowthSummary 消费的纯数据反馈步骤序列。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const UiAssets = preload("res://ui/ui_assets.gd")
const LOGIC_UNITS: int = 50
const GROWTH_ORDER: Array[String] = [
	"maxHp", "strength", "skill", "speed", "magic", "defense", "luck", "move"
]
const STAT_LABELS: Dictionary = {
	"strength": "力量",
	"skill": "技巧",
	"speed": "速度",
	"defense": "防御",
	"magic": "魔力",
	"luck": "幸运",
	"maxHp": "最大HP",
	"move": "移动",
}
const EQUIP_MASK_NAMES: Array[String] = ["剑", "枪", "斧", "弓", "魔法", "杖"]

var tick: int = 0
var finished: bool = false
var _remaining_units: int = 0


# 根据领域层行动/战斗结算结果生成有序反馈步骤序列（治疗/修复/掉落/成长汇总/教程/损毁提示）。
static func sequence(
	result: Dictionary,
	actors: Array,
	interface: Dictionary,
	tutorial_seen: bool,
	player_phase: bool = true,
	rules: Dictionary = {}
) -> Array[Dictionary]:
	var chapter_rules: Dictionary = rules.get("chapterRules", {})
	var stat_boost_icon: String = str(chapter_rules.get("statBoostIcon", "item_10"))
	var level_tutorial_id: int = int(chapter_rules.get("levelUpTutorialId", 6))
	var item_templates: Dictionary = _index_item_templates(rules)
	var queue: Array[Dictionary] = []
	var expiry: Array[Dictionary] = []
	_append_direct_action_notices(queue, result, interface, stat_boost_icon)
	_append_expiry_notices(expiry, result, interface)
	_append_broken_weapon_notices(queue, result, interface, item_templates)
	_append_location_and_loot_notices(queue, result)
	var location: Dictionary = result.get("location", result)
	var rewards: Dictionary = location.get("rewards", {})
	var rows: Array[Dictionary] = _build_growth_rows(result, rewards, actors, interface)
	if not rows.is_empty():
		var has_upgrade: bool = false
		for row: Dictionary in rows:
			if int(row["levelAfter"]) > int(row["levelBefore"]) or row.has("promotion"):
				has_upgrade = true
				break
		if has_upgrade:
			queue.append({"kind": "summary", "unit": rows[0]["unit"], "rows": rows})
		else:
			var primary: Dictionary = rows[0]
			for row: Dictionary in rows:
				if int(row["amount"]) > 0:
					primary = row
					break
			queue.append(
				{
					"kind": "exp_toast",
					"unit": primary["unit"],
					"name": primary["name"],
					"before": int(primary["experienceBefore"]),
					"after": int(primary["experienceAfter"]),
					"amount": int(primary["amount"]),
					"sharedCount": maxi(0, rows.size() - 1),
					"durationUnits": 650,
				}
			)
	var primary_exp: Dictionary = rewards.get("experience", {})
	if not primary_exp.is_empty() and not tutorial_seen and player_phase:
		(
			queue
			. append(
				{
					"kind": "tutorial",
					"unit": primary_exp["unit"],
					"tutorialId": level_tutorial_id,
				}
			)
		)
	return queue + expiry


# 初始化单条定时消息步骤的倒计时模型。
func _init(step: Dictionary) -> void:
	_remaining_units = int(step["durationUnits"])


# 推进一个 50 逻辑单位 tick，计时归零时标记步骤结束。
func advance() -> void:
	if finished:
		return
	tick += 1
	if _remaining_units > 0:
		_remaining_units -= LOGIC_UNITS
	else:
		finished = true


static func _index_item_templates(rules: Dictionary) -> Dictionary:
	var indexed: Dictionary = {}
	for template: Dictionary in rules.get("itemTemplates", []):
		indexed[int(template["id"])] = template
	return indexed


static func _is_breakable_weapon(template_id: int, templates: Dictionary) -> bool:
	if templates.has(template_id):
		return str(templates[template_id].get("damageKind", "")) in ["physical", "magic"]
	return template_id < 60


static func _append_direct_action_notices(
	queue: Array[Dictionary], result: Dictionary, interface: Dictionary, stat_boost_icon: String
) -> void:
	if result.get("kind") == "repair":
		var item_key: String = str(int(result["repairedItem"]["templateId"]))
		(
			queue
			. append(
				{
					"kind": "message",
					"text": interface["items"][item_key]["name"]["text"],
					"secondLine": "修复",
					"durationUnits": 1200,
					"unit": result["target"],
				}
			)
		)
	elif result.get("effect") == "gold":
		(
			queue
			. append(
				{
					"kind": "message",
					"text": "获得",
					"secondLine": "%d金" % int(result["creditedGold"]),
					"durationUnits": 1200,
					"unit": result["actor"],
				}
			)
		)
	elif result.get("effect") == "attribute":
		var item_key: String = str(int(result["templateId"]))
		var stat_name: String = str(STAT_LABELS.get(result["stat"], result["stat"]))
		(
			queue
			. append(
				{
					"kind": "message",
					"text": interface["items"][item_key]["name"]["text"] + "使用",
					"secondLine":
					"%s %d→%d" % [stat_name, int(result["statBefore"]), int(result["statAfter"])],
					"durationUnits": 1200,
					"unit": result["actor"],
					"noticeIcon": stat_boost_icon,
				}
			)
		)


static func _append_expiry_notices(
	expiry: Array[Dictionary], result: Dictionary, interface: Dictionary
) -> void:
	for revival: Dictionary in result.get("revivals", []):
		var consumed: Dictionary = revival.get("expiredItem", {})
		if not consumed.is_empty():
			var item_key: String = str(int(consumed.get("templateId", 80)))
			(
				expiry
				. append(
					{
						"kind": "message",
						"text": interface["items"][item_key]["name"]["text"] + "消失",
						"durationUnits": 1200,
						"unit": revival["unit"],
						"noticeIcon": interface["items"][item_key]["icon"],
					}
				)
			)
	var expired: Dictionary = result.get("expiredItem", {})
	if not expired.is_empty():
		var item_key: String = str(int(expired["templateId"]))
		(
			expiry
			. append(
				{
					"kind": "message",
					"text": interface["items"][item_key]["name"]["text"] + "消失",
					"durationUnits": 1200,
					"unit": result["actor"],
					"noticeIcon": interface["items"][item_key]["icon"],
				}
			)
		)


static func _append_broken_weapon_notices(
	queue: Array[Dictionary], result: Dictionary, interface: Dictionary, templates: Dictionary
) -> void:
	for actor: Dictionary in result.get("participants", []):
		if int(actor["faction"]) != Enums.Faction.PLAYER:
			continue
		var inventory: Array = actor["inventory"].duplicate()
		inventory.reverse()
		for held: Dictionary in inventory:
			var template_id: int = int(held["templateId"])
			if not _is_breakable_weapon(template_id, templates):
				continue
			for broken: Dictionary in result.get("brokenItems", []):
				if (
					int(broken["unit"]) == int(actor["id"])
					and int(broken["templateId"]) == template_id
					and broken.get("item", held["id"]) == held["id"]
				):
					var item_key: String = str(template_id)
					(
						queue
						. append(
							{
								"kind": "message",
								"text": interface["items"][item_key]["name"]["text"] + "消失",
								"durationUnits": 1200,
								"unit": actor["id"],
								"noticeIcon": interface["items"][item_key]["icon"],
							}
						)
					)


static func _append_location_and_loot_notices(queue: Array[Dictionary], result: Dictionary) -> void:
	var location: Dictionary = result.get("location", result)
	if (
		(result.get("kind") in ["open_chest", "visit"] or result.has("location"))
		and not bool(location.get("claimed", false))
		and location.get("reason") == "WAREHOUSE_FULL"
	):
		queue.append(
			{"kind": "message", "text": "仓库已满", "durationUnits": 1200, "unit": location["actor"]}
		)
	if result.get("kind") in ["visit", "open_chest"] and bool(result.get("claimed", false)):
		var reward: Dictionary = result.get("reward", {})
		if reward.get("kind") == "empty":
			queue.append(
				{"kind": "message", "text": "(空)", "durationUnits": 1200, "unit": result["actor"]}
			)
		elif reward.get("kind") == "gold":
			(
				queue
				. append(
					{
						"kind": "message",
						"text": "获得",
						"secondLine": "%d金" % int(reward["amount"]),
						"durationUnits": 1200,
						"unit": result["actor"],
					}
				)
			)
	var rewards: Dictionary = location.get("rewards", {})
	for loot: Dictionary in rewards.get("loot", []):
		var step: Dictionary = {
			"kind": "message",
			"text": "获得",
			"templateId": loot["item"]["templateId"],
			"durationUnits": 1200,
			"unit": loot["unit"],
		}
		if loot["destination"] == "warehouse":
			step["warehouseNotice"] = "人物携带已满存入仓库"
		queue.append(step)


static func _build_growth_rows(
	result: Dictionary, rewards: Dictionary, actors: Array, interface: Dictionary
) -> Array[Dictionary]:
	var units: Dictionary = {}
	for actor: Dictionary in actors:
		units[int(actor["id"])] = actor
	var primary_experience: Dictionary = rewards.get("experience", {})
	var awards: Array = []
	if not primary_experience.is_empty():
		awards = [primary_experience] + primary_experience.get("shared", [])
	elif result.has("promotion"):
		var promoted_actor: Dictionary = units[int(result["promotion"]["unit"])]
		awards = [
			{
				"unit": promoted_actor["id"],
				"level": promoted_actor["level"],
				"before": promoted_actor["experience"],
				"after": promoted_actor["experience"],
				"amount": 0,
				"growth": {},
				"promotion": result["promotion"],
			}
		]
	var rows: Array[Dictionary] = []
	for experience: Dictionary in awards:
		var unit: Dictionary = units[int(experience["unit"])]
		var level: int = int(experience.get("level", unit["level"]))
		var exp_before: int = int(experience["before"])
		var exp_amount: int = int(experience["amount"])
		var growth: Dictionary = {
			"unit": unit["id"],
			"name": unit["name"],
			"levelBefore": level - int(not experience["growth"].is_empty()),
			"levelAfter": level,
			"experienceBefore": exp_before,
			"experienceAfter": int(experience.get("after", (exp_before + exp_amount) % 100)),
			"amount": exp_amount,
			"before": [],
			"after": [],
			"increments": [],
		}
		var promotion: Dictionary = experience.get("promotion", {})
		if not promotion.is_empty():
			_attach_promotion_details(growth, promotion, interface)
		for stat: String in GROWTH_ORDER:
			var after: int = int(
				unit[stat] if stat in ["maxHp", "move"] else unit["attributes"][stat]
			)
			var increment: int = (
				int(experience["growth"].get(stat, 0))
				+ int(promotion.get("increments", {}).get(stat, 0))
			)
			growth["before"].append(after - increment)
			growth["after"].append(after)
			growth["increments"].append(increment)
		rows.append(growth)
	return rows


static func _attach_promotion_details(
	growth: Dictionary, promotion: Dictionary, interface: Dictionary
) -> void:
	growth["promotion"] = promotion.duplicate(true)
	growth["classBeforeName"] = interface["jobs"][str(int(promotion["classBefore"]))]["name"]["text"]
	growth["classAfterName"] = interface["jobs"][str(int(promotion["classAfter"]))]["name"]["text"]
	var equipment: Array[String] = []
	var equipment_icons: Array[Dictionary] = []
	var mask: int = int(promotion["equipMaskAfter"]) & ~int(promotion["equipMaskBefore"])
	for bit: int in range(EQUIP_MASK_NAMES.size()):
		if mask & (1 << bit):
			equipment.append(EQUIP_MASK_NAMES[bit])
			var icon: Dictionary = UiAssets.equip_mask_icon_entry(interface, 1 << bit)
			(
				equipment_icons
				. append(
					{
						"id": icon["id"],
						"texture": icon["texture"],
						"name": EQUIP_MASK_NAMES[bit],
					}
				)
			)
	growth["newEquipment"] = "、".join(equipment)
	growth["newEquipmentIcons"] = equipment_icons
