# 章节静态资产一次性校验器（由 ChapterCatalog 首次载入时执行一次）。
# 校验 rules.json / tileset.json / controls.json / catalog.json 静态界面、音频、地图动画与特效资源，
# 杜绝每次切关或读档槽位都重复校验 74 张 UI 贴图与整库模板。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const MapAttackRules = preload("res://gameplay/map_attack_rules.gd")
const StageBinder = preload("res://app/catalog/battle_stage_binder.gd")


# 一次性校验章节级全部静态资产与资源存在性（全程不调用 load() 解码贴图）。
static func validate_chapter_static(
	chapter: Dictionary,
	rules: Dictionary,
	controls: Dictionary,
	tileset: Dictionary,
	catalog: Dictionary
) -> Dictionary:
	for key: String in [
		"music",
		"battleMusic",
		"titleMusic",
		"worldMusic",
		"victoryMusic",
		"defeatMusic",
	]:
		var res_path: Variant = chapter.get(key)
		if not SchemaChecks.non_empty_string(res_path) or not ResourceLoader.exists(res_path):
			return SchemaChecks.failure("MISSING_AUDIO_RESOURCE", {"path": "chapter." + key})
	if not _controls_valid(controls):
		return SchemaChecks.failure("INVALID_CONTROLS", {"path": "controls.opening"})
	if not _rules_valid(rules):
		return SchemaChecks.failure("INVALID_CHAPTER_RULES", {"path": "rules"})
	if not _tileset_valid(tileset):
		return SchemaChecks.failure("INVALID_TILESET", {"path": "tileset"})
	var stage_check: Dictionary = StageBinder.validate_catalog_stage(catalog)
	if not stage_check["ok"]:
		return stage_check
	if not _map_effects_valid(catalog.get("mapEffects")):
		return SchemaChecks.failure("INVALID_MAP_EFFECTS", {"path": "catalog.mapEffects"})
	for item: Dictionary in rules["itemTemplates"]:
		if item.get("actionMode") == "map_attack":
			if not catalog["mapEffects"].has(item.get("mapEffect", "")):
				return SchemaChecks.failure(
					"MISSING_MAP_EFFECT_FOR_ITEM",
					{"path": "rules.itemTemplates.%d" % int(item["id"])}
				)
	if not _map_animations_valid(catalog.get("mapAnimationPool")):
		return SchemaChecks.failure("INVALID_MAP_ANIMATIONS", {"path": "catalog.mapAnimationPool"})
	if not _interface_static_valid(catalog.get("interface"), rules):
		return SchemaChecks.failure("INVALID_INTERFACE_CATALOG", {"path": "catalog.interface"})
	return {"ok": true}


# 校验单场关卡部署 spawns 引用的物品模板、基础属性模板与成长模板合法性。
static func validate_spawns(spawns: Array, rules: Dictionary) -> Dictionary:
	var declared_items: Dictionary = {}
	for item: Dictionary in rules["itemTemplates"]:
		declared_items[int(item["id"])] = true
	var bases: Dictionary = {}
	for row: Dictionary in rules["baseStats"]:
		bases[int(row["id"])] = true
	var growth: Dictionary = {}
	for row: Dictionary in rules["growthRates"]:
		growth[int(row["id"])] = true
	var jobs: Dictionary = {}
	for job: Dictionary in rules["jobTemplates"]:
		jobs[int(job["id"])] = int(job["classGroup"])
	for index: int in range(spawns.size()):
		var spawn: Variant = spawns[index]
		if not spawn is Dictionary or not spawn.get("itemChoices") is Array:
			return SchemaChecks.failure("INVALID_SPAWN_ITEMS", {"path": "spawns[%d]" % index})
		var refs: Array = spawn["itemChoices"].duplicate()
		refs.append(spawn.get("dropTemplateId"))
		for id: Variant in refs:
			if not SchemaChecks.nonnegative_int(id):
				return SchemaChecks.failure("INVALID_SPAWN_ITEM_ID", {"path": "spawns[%d]" % index})
			if int(id) != 0 and not declared_items.has(int(id)):
				return SchemaChecks.failure(
					"UNKNOWN_SPAWN_ITEM", {"path": "spawns[%d]:%d" % [index, int(id)]}
				)
		var unused_element_growth: bool = (
			spawn.has("explicitStats")
			and int(spawn.get("faction", -1)) == Enums.Faction.ENEMY
			and int(spawn.get("level", 0)) == Constants.MAX_LEVEL
			and int(jobs.get(int(spawn["classId"]), -1)) == Enums.ClassGroup.ELEMENTAL
			and int(spawn.get("growthTemplateId", -1)) == 20
		)
		if (
			not SchemaChecks.is_int(spawn.get("growthTemplateId"))
			or (not growth.has(int(spawn["growthTemplateId"])) and not unused_element_growth)
		):
			return SchemaChecks.failure("UNKNOWN_SPAWN_GROWTH", {"path": "spawns[%d]" % index})
		if not spawn.has("explicitStats"):
			if (
				not SchemaChecks.is_int(spawn.get("baseTemplateId"))
				or not bases.has(int(spawn["baseTemplateId"]))
				or not SchemaChecks.is_int(spawn.get("initialGrowthTemplateId"))
				or not growth.has(int(spawn["initialGrowthTemplateId"]))
			):
				return SchemaChecks.failure("UNKNOWN_SPAWN_BASE", {"path": "spawns[%d]" % index})
	return {"ok": true}


static func _controls_valid(controls: Dictionary) -> bool:
	if not controls.get("opening") is Array or controls["opening"].is_empty():
		return false
	for text: Variant in controls["opening"]:
		if not SchemaChecks.non_empty_string(text):
			return false
	return true


static func _tileset_valid(tileset: Dictionary) -> bool:
	if (
		not SchemaChecks.is_int(tileset.get("tileSize"))
		or int(tileset["tileSize"]) != Constants.TILE_PIXELS
		or not SchemaChecks.positive_int(tileset.get("columns"))
		or not SchemaChecks.non_empty_string(tileset.get("texture"))
		or not ResourceLoader.exists(tileset["texture"])
		or not tileset.get("palettes") is Dictionary
		or tileset["palettes"].is_empty()
	):
		return false
	return true


static func _rules_valid(rules: Dictionary) -> bool:
	for key: String in [
		"itemTemplates",
		"jobTemplates",
		"baseStats",
		"growthRates",
		"terrainDefense",
		"terrainEvasion",
		"baseMovementCosts",
		"tileTerrain",
		"aiClassOrder",
		"alliances",
		"shopStocks",
		"nodeShopStockIndices",
	]:
		if not rules.get(key) is Array or rules[key].is_empty():
			return false
	if (
		not rules.get("statCaps") is Dictionary
		or not SchemaChecks.nonnegative_int(rules.get("initialGold"))
	):
		return false
	var item_ids: Dictionary = {}
	for item: Variant in rules["itemTemplates"]:
		if not item is Dictionary or not SchemaChecks.nonnegative_int(item.get("id")):
			return false
		item_ids[int(item["id"])] = true
		if item.get("actionMode") == "map_attack" and not MapAttackRules.valid_definition(item):
			return false
	for stock: Variant in rules["shopStocks"]:
		if not stock is Array:
			return false
		for template_id: Variant in stock:
			if not SchemaChecks.positive_int(template_id) or not item_ids.has(int(template_id)):
				return false
	for index: Variant in rules["nodeShopStockIndices"]:
		if not SchemaChecks.int_in(index, 0, rules["shopStocks"].size() - 1):
			return false
	return _chapter_rules_valid(rules.get("chapterRules", {}))


static func _chapter_rules_valid(chapter_rules: Variant) -> bool:
	if not chapter_rules is Dictionary:
		return false
	if chapter_rules.has("namedBossSourceIds"):
		if not chapter_rules["namedBossSourceIds"] is Array:
			return false
		for source_id: Variant in chapter_rules["namedBossSourceIds"]:
			if not SchemaChecks.int_in(source_id, 0, 255):
				return false
	if chapter_rules.has("stageLevels"):
		if not chapter_rules["stageLevels"] is Array:
			return false
		for stage_level: Variant in chapter_rules["stageLevels"]:
			if not SchemaChecks.int_in(stage_level, 1, Constants.MAX_LEVEL):
				return false
	if chapter_rules.has("battleStageLevels"):
		if not chapter_rules["battleStageLevels"] is Dictionary:
			return false
		for battle_key: Variant in chapter_rules["battleStageLevels"]:
			if (
				not SchemaChecks.non_empty_string(battle_key)
				or not SchemaChecks.int_in(
					chapter_rules["battleStageLevels"][battle_key], 1, Constants.MAX_LEVEL
				)
			):
				return false
	return true


static func _map_effects_valid(value: Variant) -> bool:
	if not value is Dictionary:
		return false
	for key: Variant in value:
		var effect: Variant = value[key]
		if (
			not SchemaChecks.non_empty_string(key)
			or not effect is Dictionary
			or int(effect.get("logicalTickUnits", 0)) != 50
		):
			return false
		match effect.get("kind"):
			"shake":
				if (
					not SchemaChecks.positive_int(effect.get("durationUnits"))
					or int(effect["durationUnits"]) % 50 != 0
					or not _point_valid(effect.get("shakeModuli"))
					or int(effect["shakeModuli"][0]) <= 0
					or int(effect["shakeModuli"][1]) <= 0
				):
					return false
			"sprite":
				var sprite: Variant = effect.get("sprite")
				if (
					not sprite is Dictionary
					or not sprite.get("frames") is Array
					or sprite["frames"].is_empty()
					or not effect.get("sequence") is Array
					or effect["sequence"].is_empty()
				):
					return false
				for frame: Variant in sprite["frames"]:
					if (
						not frame is Dictionary
						or not SchemaChecks.non_empty_string(frame.get("texture"))
						or not ResourceLoader.exists(frame["texture"])
					):
						return false
			_:
				return false
	return true


static func _map_animations_valid(pool: Variant) -> bool:
	if not pool is Dictionary or pool.is_empty():
		return false
	for anim: Variant in pool.values():
		if (
			not anim is Dictionary
			or not anim.get("frames") is Array
			or anim["frames"].is_empty()
			or not anim.get("idleSequence") is Array
			or anim["idleSequence"].is_empty()
			or not anim.get("walkSequence") is Array
			or anim["walkSequence"].is_empty()
		):
			return false
		for frame: Variant in anim["frames"]:
			if (
				not frame is Dictionary
				or not SchemaChecks.non_empty_string(frame.get("texture"))
				or not ResourceLoader.exists(frame["texture"])
			):
				return false
	return true


static func _interface_static_valid(value: Variant, rules: Dictionary) -> bool:
	if (
		not value is Dictionary
		or not value.get("items") is Dictionary
		or not value.get("textures") is Dictionary
		or not value.get("labels") is Dictionary
		or not value.get("unitInformation") is Dictionary
		or not value["unitInformation"].get("pages") is Array
		or value["unitInformation"]["pages"].size() != 3
		or not value.get("equipMaskIcons") is Dictionary
		or not value.get("mapHud") is Dictionary
		or not value["mapHud"].get("icons") is Dictionary
	):
		return false
	for item: Dictionary in rules["itemTemplates"]:
		var id: int = int(item["id"])
		if id <= 0:
			continue
		var meta: Variant = value["items"].get(str(id))
		if (
			not meta is Dictionary
			or not meta.get("name") is Dictionary
			or not SchemaChecks.non_empty_string(meta["name"].get("text"))
			or not meta.get("description") is Dictionary
			or not meta["description"].get("text") is String
		):
			return false
	for req_key: String in [
		"window_frame",
		"content_frame",
		"item_detail_sample",
		"button_0",
		"button_1",
		"button_2",
		"side_arrow_0",
		"side_arrow_1",
		"header_sample",
		"experience",
		"attribute_13",
		"finger",
		"map_hud_background",
		"map_hud_enemy_background",
		"map_hud_hp_empty",
		"map_hud_hp_full",
		"battle_hud_top",
		"battle_hud_bottom",
		"forecast_hud_top",
		"forecast_hud_bottom",
		"battle_hp_full",
		"battle_hp_empty",
		"corner_0",
		"corner_1",
		"corner_2",
		"corner_3",
	]:
		if not value["textures"].has(req_key):
			return false
	for tex: Variant in value["textures"].values():
		if (
			not tex is Dictionary
			or not SchemaChecks.non_empty_string(tex.get("texture"))
			or not ResourceLoader.exists(tex["texture"])
		):
			return false
	for role: String in ["menu", "back", "hp", "level", "evasion", "defense"]:
		var ref: Variant = value["mapHud"]["icons"].get(role)
		if not ref is String or not value["textures"].has(ref):
			return false
	for mask: String in ["1", "2", "4", "8", "16", "32"]:
		var ref: Variant = value["equipMaskIcons"].get(mask)
		if not ref is String or not value["textures"].has(ref):
			return false
	return _battle_hud_valid(value.get("battleHud"), value["textures"])


static func _battle_hud_valid(hud: Variant, textures: Dictionary) -> bool:
	if not hud is Dictionary:
		return false
	for key: String in [
		"nativeReferenceLayout",
		"numberFont",
		"currentHp",
		"predictionRow",
		"segmentedHpBar",
		"forecast",
	]:
		if not hud.get(key) is Dictionary:
			return false
	var font: Dictionary = hud["numberFont"]
	if not font.get("glyphs") is Dictionary:
		return false
	for character: String in "0123456789/*-+":
		if not textures.has(font["glyphs"].get(character)):
			return false
	return true


static func _point_valid(value: Variant) -> bool:
	return (
		value is Array
		and value.size() == 2
		and SchemaChecks.is_int(value[0])
		and SchemaChecks.is_int(value[1])
	)
