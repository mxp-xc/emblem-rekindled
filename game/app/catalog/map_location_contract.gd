# 关卡地图与地点奖励契约校验模块（v2 规则化瓦片版）。
# 不依赖旧 map.json 穷举的 terrain / movementCosts / tileVariants，
# 全程纯内存结构校验，绝不在校验期同步 load() 任何纹理。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")


# 校验单场关卡的 v2 map.json 网格、调色板映射与全部宝箱/访村/隐藏拾取点定义。
static func validate(
	map: Dictionary, rules: Dictionary, tileset: Dictionary, story: Dictionary
) -> Dictionary:
	if (
		not SchemaChecks.positive_int(map.get("width"))
		or not SchemaChecks.positive_int(map.get("height"))
		or not SchemaChecks.is_int(map.get("tileSize"))
		or int(map["tileSize"]) != Constants.TILE_PIXELS
	):
		return SchemaChecks.failure("INVALID_MAP_DIMENSIONS", {"path": "map"})
	var width: int = int(map["width"])
	var height: int = int(map["height"])
	var tile_terrain: Array = rules["tileTerrain"]
	var max_tile_id: int = tile_terrain.size() - 1
	if not SchemaChecks.valid_grid(map.get("tiles"), width, height, 0, max_tile_id):
		return SchemaChecks.failure("INVALID_MAP_TILES", {"path": "map.tiles"})
	var palette_key: String = str(int(map.get("palette", -1)))
	var palette_map: Variant = tileset.get("palettes", {}).get(palette_key)
	if not palette_map is Dictionary:
		return SchemaChecks.failure("INVALID_MAP_PALETTE", {"path": "map.palette"})
	for y: int in range(height):
		for x: int in range(width):
			var tile_id: int = int(map["tiles"][y][x])
			if not palette_map.has(str(tile_id)):
				return SchemaChecks.failure(
					"UNMAPPED_TILESET_TILE", {"path": "map.tiles[%d][%d]=%d" % [y, x, tile_id]}
				)
	if not map.get("locations", []) is Array:
		return SchemaChecks.failure("INVALID_MAP_LOCATIONS", {"path": "map.locations"})
	var templates: Dictionary = {}
	for item: Dictionary in rules["itemTemplates"]:
		templates[int(item["id"])] = true
	if story.get("chapterEnd") is Dictionary and story["chapterEnd"].has("itemReward"):
		var reward: Variant = story["chapterEnd"]["itemReward"]
		if (
			not reward is Dictionary
			or not SchemaChecks.positive_int(reward.get("templateId"))
			or not templates.has(int(reward["templateId"]))
		):
			return SchemaChecks.failure("INVALID_CHAPTER_END_REWARD", {"path": "story.chapterEnd"})
	var default_opened_tile: int = int(rules.get("openedChestTileId", 88))
	var ids: Dictionary = {}
	var positions: Dictionary = {}
	for value: Variant in map.get("locations", []):
		var loc_check: Dictionary = _validate_location(
			value, map, tile_terrain, palette_map, templates, default_opened_tile, ids, positions
		)
		if not loc_check["ok"]:
			return loc_check
	if not story.get("locationEvents", []) is Array:
		return SchemaChecks.failure("INVALID_LOCATION_EVENTS", {"path": "story.locationEvents"})
	var seen_events: Dictionary = {}
	for event: Variant in story.get("locationEvents", []):
		if (
			not event is Dictionary
			or not SchemaChecks.non_empty_string(event.get("locationId"))
			or not ids.has(event["locationId"])
			or seen_events.has(event["locationId"])
		):
			return SchemaChecks.failure("INVALID_LOCATION_EVENT", {"path": "story.locationEvents"})
		seen_events[event["locationId"]] = true
	return {"ok": true}


static func _validate_location(
	value: Variant,
	map: Dictionary,
	tile_terrain: Array,
	palette_map: Dictionary,
	templates: Dictionary,
	default_opened_tile: int,
	ids: Dictionary,
	positions: Dictionary
) -> Dictionary:
	if not value is Dictionary or not SchemaChecks.non_empty_string(value.get("id")):
		return SchemaChecks.failure("INVALID_LOCATION_ID", {"path": "map.locations"})
	var loc_id: String = value["id"]
	if (
		ids.has(loc_id)
		or value.get("kind") not in ["chest", "visit", "waitPickup"]
		or not SchemaChecks.nonnegative_int(value.get("sourceIndex"))
	):
		return SchemaChecks.failure("INVALID_LOCATION_HEADER", {"path": "map.locations." + loc_id})
	var pos: Variant = value.get("position")
	var width: int = int(map["width"])
	var height: int = int(map["height"])
	if (
		not pos is Array
		or pos.size() != 2
		or not SchemaChecks.int_in(pos[0], 0, width - 1)
		or not SchemaChecks.int_in(pos[1], 0, height - 1)
	):
		return SchemaChecks.failure("INVALID_LOCATION_POS", {"path": "map.locations." + loc_id})
	var cell := Vector2i(int(pos[0]), int(pos[1]))
	if positions.has(cell):
		return SchemaChecks.failure("DUPLICATE_LOCATION_POS", {"path": "map.locations." + loc_id})
	var tile_id: int = int(map["tiles"][cell.y][cell.x])
	if not SchemaChecks.is_int(value.get("tileId")) or int(value["tileId"]) != tile_id:
		return SchemaChecks.failure("LOCATION_TILE_MISMATCH", {"path": "map.locations." + loc_id})
	var terrain: int = int(tile_terrain[tile_id])
	match value["kind"]:
		"waitPickup":
			if (
				int(value["sourceIndex"]) != ids.size()
				or (terrain != 3 and terrain != 4)
				or not value.get("reward") is Dictionary
				or value["reward"].get("kind") not in ["item", "weightedItem"]
				or not _visit_reward_valid(value["reward"], templates)
			):
				return SchemaChecks.failure(
					"INVALID_WAIT_PICKUP", {"path": "map.locations." + loc_id}
				)
		"visit":
			if (
				int(value["sourceIndex"]) != ids.size()
				or terrain != 6
				or value.has("weightedChoices")
				or not _visit_reward_valid(value.get("reward"), templates)
			):
				return SchemaChecks.failure(
					"INVALID_VISIT_LOCATION", {"path": "map.locations." + loc_id}
				)
		"chest":
			var opened_tile: int = int(value.get("openedTileId", default_opened_tile))
			if (
				terrain != 7
				or not SchemaChecks.int_in(opened_tile, 0, tile_terrain.size() - 1)
				or not palette_map.has(str(opened_tile))
				or value.has("reward") == value.has("weightedChoices")
			):
				return SchemaChecks.failure(
					"INVALID_CHEST_LOCATION", {"path": "map.locations." + loc_id}
				)
			if value.has("reward"):
				if (
					not value["reward"] is Dictionary
					or value.has("emptyWeight")
					or value["reward"].get("kind") not in ["item", "goldRange"]
					or not _visit_reward_valid(value["reward"], templates)
				):
					return SchemaChecks.failure(
						"INVALID_CHEST_REWARD", {"path": "map.locations." + loc_id}
					)
			else:
				if not _weighted_chest_valid(value, templates):
					return SchemaChecks.failure(
						"INVALID_CHEST_WEIGHTS", {"path": "map.locations." + loc_id}
					)
	ids[loc_id] = true
	positions[cell] = true
	return {"ok": true}


static func _weighted_chest_valid(value: Dictionary, templates: Dictionary) -> bool:
	if not value["weightedChoices"] is Array or value["weightedChoices"].is_empty():
		return false
	var total: int = 0
	for choice: Variant in value["weightedChoices"]:
		if (
			not choice is Dictionary
			or not SchemaChecks.is_int(choice.get("templateId"))
			or not templates.has(int(choice["templateId"]))
			or not SchemaChecks.int_in(choice.get("weight"), 1, Constants.MAX_INT32)
		):
			return false
		total += int(choice["weight"])
		if total > Constants.MAX_INT32:
			return false
	if value.has("emptyWeight"):
		if (
			not SchemaChecks.int_in(value["emptyWeight"], 1, 99)
			or total + int(value["emptyWeight"]) != 100
		):
			return false
	return true


static func _visit_reward_valid(value: Variant, templates: Dictionary) -> bool:
	if not value is Dictionary:
		return false
	match value.get("kind"):
		"item":
			return (
				value.size() == 2
				and SchemaChecks.positive_int(value.get("templateId"))
				and templates.has(int(value["templateId"]))
			)
		"gold":
			return (
				value.size() == 2
				and SchemaChecks.int_in(value.get("amount"), 1, Constants.MAX_GOLD)
			)
		"goldRange":
			return (
				value.size() == 3
				and SchemaChecks.int_in(value.get("minimum"), 1, Constants.MAX_GOLD)
				and SchemaChecks.int_in(value.get("maximum"), 1, Constants.MAX_GOLD)
				and int(value["minimum"]) <= int(value["maximum"])
			)
		"weightedItem":
			if (
				value.size() != 2
				or not value.get("weightedChoices") is Array
				or value["weightedChoices"].is_empty()
			):
				return false
			var total: int = 0
			for choice: Variant in value["weightedChoices"]:
				if (
					not choice is Dictionary
					or choice.size() != 2
					or not SchemaChecks.positive_int(choice.get("templateId"))
					or not templates.has(int(choice["templateId"]))
					or not SchemaChecks.int_in(choice.get("weight"), 1, 100)
				):
					return false
				total += int(choice["weight"])
				if total > 100:
					return false
			return true
	return false
