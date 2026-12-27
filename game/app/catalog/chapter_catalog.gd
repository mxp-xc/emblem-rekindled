# 进程级不可变章节目录与轻量关卡投影器（替代原 chapter_content + chapter_projection）。
# 核心优化：
# 1. 进程内按 chapter_path 缓存已绝对化并校验通过的不可变章节包，消除重复 JSON 解析与 74 张贴图重复核验；
# 2. 展开 v2 catalog.json 的 profiles + archetypes 并一次性解析 textureBase，彻底取消 res:// 剥离拼接舞；
# 3. O(P) 直接检索转职目标 profile，彻底消除原递归全量重投影 _resolve()；
# 4. 全部投影输出采用干净公开契约字段，零 _library / _context 等私有键泄露，零 features/ 依赖。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Deployment = preload("res://gameplay/deployment_binder.gd")
const Progression = preload("res://gameplay/unit_progression.gd")
const Clones = preload("res://gameplay/battle_clones.gd")
const Summons = preload("res://gameplay/battle_summons.gd")
const JsonDocument = preload("res://app/catalog/json_document.gd")
const TextureOverrides = preload("res://app/catalog/texture_overrides.gd")
const CatalogValidator = preload("res://app/catalog/catalog_validator.gd")
const StageBinder = preload("res://app/catalog/battle_stage_binder.gd")
const MapLocationContract = preload("res://app/catalog/map_location_contract.gd")
const StoryContract = preload("res://app/catalog/story_contract.gd")

const RESOURCE_KEYS: Array[String] = ["texture", "sprite"]

static var _cache: Dictionary = {}

var chapter_path: String = ""
var chapter: Dictionary = {}
var rules: Dictionary = {}
var controls: Dictionary = {}
var tileset: Dictionary = {}
var catalog: Dictionary = {}
var profiles: Dictionary = {}
var promotions: Dictionary = {}
var texture_overrides: Dictionary = {}
var _battles_cache: Dictionary = {}


# 读取或命中进程级不可变章节目录缓存；首次载入完成绝对路径归一化、覆写表应用与静态全检。
static func load_or_get(path: String) -> Dictionary:
	if _cache.has(path):
		return {"ok": true, "catalog": _cache[path]}
	var instance := new()
	var loaded: Dictionary = instance._load(path)
	if not loaded["ok"]:
		return loaded
	_cache[path] = instance
	return {"ok": true, "catalog": instance}


# 清空进程级章节缓存（供隔离测试夹具使用）。
static func clear_cache() -> void:
	_cache.clear()


# 按关卡 ID 惰性加载并缓存单个关卡的静态定义（battle.json / map.json / deployments / story）。
func battle_bundle(battle_id: String) -> Dictionary:
	if _battles_cache.has(battle_id):
		return {"ok": true, "bundle": _battles_cache[battle_id]}
	var battles: Dictionary = chapter.get("battles", {})
	if not battles.get(battle_id) is String:
		return SchemaChecks.failure("BATTLE_NOT_AVAILABLE", {"battleId": battle_id})
	var definition: Variant = JsonDocument.read(battles[battle_id])
	if not definition is Dictionary or definition.get("battleId") != battle_id:
		return SchemaChecks.failure("INVALID_BATTLE_DEFINITION", {"battleId": battle_id})
	if definition.has("textureOverrides"):
		return SchemaChecks.failure("OVERRIDES_ONLY_AT_CHAPTER", {"battleId": battle_id})
	for key: String in ["map", "deployments", "story", "stage", "scenePalette"]:
		if not SchemaChecks.non_empty_string(definition.get(key)):
			return SchemaChecks.failure(
				"MISSING_BATTLE_FIELD", {"battleId": battle_id, "field": key}
			)
	var map_data: Variant = JsonDocument.read(definition["map"])
	var records: Variant = JsonDocument.read(definition["deployments"])
	var fragment: Variant = JsonDocument.read(definition["story"])
	if not map_data is Dictionary or not records is Array or not fragment is Dictionary:
		return SchemaChecks.failure("UNREADABLE_BATTLE_FILES", {"battleId": battle_id})
	var base_dir: String = str(catalog.get("textureBase", ""))
	if not base_dir.is_empty():
		fragment = _absolutize(fragment, base_dir)
	if not texture_overrides.is_empty():
		fragment = TextureOverrides.apply(fragment, texture_overrides)
	var bundle: Dictionary = {
		"definition": definition,
		"map": map_data,
		"deployments": records,
		"storyFragment": fragment,
	}
	_battles_cache[battle_id] = bundle
	return {"ok": true, "bundle": bundle}


# 将指定关卡与运行上下文投影为完整的只读关卡内容包（含单位蓝图、舞台外观、剧情与转职目标）。
func project_battle(
	battle_id: String, raw_context: Dictionary = {}, prepare_promotions: bool = true
) -> Dictionary:
	var target_id: String = chapter["firstBattle"] if battle_id.is_empty() else battle_id
	if (
		target_id != chapter["firstBattle"]
		and (not raw_context.has("party") or not raw_context.has("partyOrder"))
	):
		return SchemaChecks.failure("MISSING_PARTY_SOURCE", {"battleId": target_id})
	var loaded_bundle: Dictionary = battle_bundle(target_id)
	if not loaded_bundle["ok"]:
		return loaded_bundle
	var bundle: Dictionary = loaded_bundle["bundle"]
	var definition: Dictionary = bundle["definition"]
	var records: Array = bundle["deployments"]
	var fragment: Dictionary = bundle["storyFragment"]
	var context: Dictionary = raw_context.duplicate(true)
	if (
		not SchemaChecks.nonnegative_int(context.get("worldStep", 0))
		or not context.get("bindings", {}) is Dictionary
		or not context.get("classes", {}) is Dictionary
		or not context.get("units", []) is Array
	):
		return SchemaChecks.failure("INVALID_PROJECT_CONTEXT")
	var allow_empty: bool = fragment.get("encounter", false) == true
	context["allowEmptySlots"] = allow_empty
	var temp_bounds: Vector2i = _temporary_bounds()
	var clones_def: Dictionary = Clones.definition(
		fragment.get("periodicClones"), records, temp_bounds
	)
	if not clones_def["ok"]:
		return clones_def
	var dynamic_state: Dictionary = _resolve_dynamic_bindings(
		records, fragment, context, temp_bounds, allow_empty
	)
	if not dynamic_state["ok"]:
		return dynamic_state
	var bind_options: Dictionary = {
		"identityBindings": context.get("bindings", {}),
		"classBindings": context.get("classes", {}),
		"replacedIndices": context.get("replacedIndices", []),
		"promotions": promotions,
		"initializationContext": context.get("initializationContext"),
		"allowEmptySlots": allow_empty,
		"chapterRules": rules.get("chapterRules", {}),
	}
	var bound: Dictionary = Deployment.bind(
		records, profiles, definition["profiles"], context.get("party", []), bind_options
	)
	if not bound["ok"]:
		return bound
	var unit_order: Dictionary = _compute_unit_order(bound["units"], context)
	if not unit_order["ok"]:
		return unit_order
	var dynamic_merged: Dictionary = _append_dynamic_actors(
		bound, unit_order, records, definition, context
	)
	if not dynamic_merged["ok"]:
		return dynamic_merged
	var presentation: Dictionary = _assemble_presentation(
		bound["units"], bound["profiles"], definition
	)
	if not presentation["ok"]:
		return presentation
	var story_result: Dictionary = _build_story(fragment, bound, records, context, target_id)
	if not story_result["ok"]:
		return story_result
	var story: Dictionary = story_result["story"]
	var entry: Dictionary = chapter.duplicate(true)
	entry.merge(definition, true)
	entry["id"] = chapter["id"]
	entry["battleId"] = target_id
	entry["chapterPath"] = chapter_path
	entry["resourceDirectory"] = ""
	var map_data: Dictionary = bundle["map"].duplicate(true)
	var validation: Dictionary = _validate_projected_battle(
		map_data, bound, presentation, story, records, target_id
	)
	if not validation["ok"]:
		return validation
	var content: Dictionary = {
		"ok": true,
		"entry": entry,
		"rules": rules,
		"controls": controls,
		"tileset": tileset,
		"map": map_data,
		"units": bound["units"],
		"unitOrder": unit_order["ids"],
		"spawns": bound["spawns"],
		"slots": bound["slots"],
		"profiles": bound["profiles"],
		"optionalIds": bound["optionalIds"],
		"referenceIds": bound.get("referenceIds", []),
		"inheritedParty": context.get("party", []).duplicate(true),
		"mapAnimations": presentation["mapAnimations"],
		"battleArt": presentation["battleArt"],
		"battleStage": presentation["battleStage"],
		"timing": catalog["timing"],
		"interface": presentation["interface"],
		"mapEffects": catalog["mapEffects"],
		"story": story,
		"deployments": records,
		"context": context,
		"summonCatalog": {"registry": catalog.get("summons", {}), "profiles": profiles},
		"promotionTargets": {},
		"promotionErrors": {},
	}
	if prepare_promotions:
		_attach_promotion_targets(content, definition)
	return content


# 在可选部署落地、克隆或召唤后基于已缓存目录快速重投影（零磁盘重读）。
func reproject(
	content: Dictionary, units: Array, clone_state: Dictionary = {}, summon_state: Dictionary = {}
) -> Dictionary:
	var context: Dictionary = content.get("context", {}).duplicate(true)
	context["units"] = units
	context["cloneState"] = clone_state
	context["summonState"] = summon_state
	var projected: Dictionary = project_battle(content["entry"]["battleId"], context, true)
	if projected.get("ok", false) and content.has("inheritedParty"):
		projected["inheritedParty"] = content["inheritedParty"].duplicate(true)
	return projected


# 返回首关部署顺序下已继承正式队伍成员的原生排序 ID 列表。
func party_order(party: Array) -> Dictionary:
	var result: Array[int] = []
	if party.is_empty():
		return {"ok": true, "ids": result}
	var first_bundle: Dictionary = battle_bundle(chapter["firstBattle"])
	if not first_bundle["ok"]:
		return first_bundle
	var bundle: Dictionary = first_bundle["bundle"]
	var bound: Dictionary = Deployment.bind(
		bundle["deployments"],
		profiles,
		bundle["definition"]["profiles"],
		[],
		{"chapterRules": rules.get("chapterRules", {})}
	)
	if not bound["ok"]:
		return bound
	var remaining: Dictionary = {}
	for actor: Dictionary in party:
		remaining[int(actor["id"])] = true
	for actor: Dictionary in bound["units"]:
		var id: int = int(actor["id"])
		if actor["formal"] and remaining.has(id):
			result.append(id)
			remaining.erase(id)
	for actor: Dictionary in party:
		var id: int = int(actor["id"])
		if remaining.has(id):
			result.append(id)
			remaining.erase(id)
	return {"ok": true, "ids": result}


func _load(path: String) -> Dictionary:
	chapter_path = path
	var raw_chapter: Variant = JsonDocument.read(path)
	if not raw_chapter is Dictionary:
		return SchemaChecks.failure("UNREADABLE_CHAPTER", {"path": path})
	for key: String in [
		"id",
		"firstBattle",
		"battles",
		"library",
		"rules",
		"controls",
		"tileset",
		"initialParty",
		"recruitByNode"
	]:
		if not raw_chapter.has(key):
			return SchemaChecks.failure("MISSING_CHAPTER_FIELD", {"field": key})
	var raw_rules: Variant = JsonDocument.read(raw_chapter["rules"])
	var raw_controls: Variant = JsonDocument.read(raw_chapter["controls"])
	var raw_tileset: Variant = JsonDocument.read(raw_chapter["tileset"])
	var raw_catalog: Variant = JsonDocument.read(raw_chapter["library"])
	if (
		not raw_rules is Dictionary
		or not raw_controls is Dictionary
		or not raw_tileset is Dictionary
		or not raw_catalog is Dictionary
		or int(raw_catalog.get("schemaVersion", 0)) != 2
	):
		return SchemaChecks.failure("INVALID_CHAPTER_ASSETS", {"path": path})
	var base_dir: String = str(raw_catalog.get("textureBase", ""))
	var abs_catalog: Dictionary = (
		_absolutize(raw_catalog, base_dir) if not base_dir.is_empty() else raw_catalog
	)
	var override_plan: Dictionary = TextureOverrides.read_plan(
		raw_chapter, abs_catalog, raw_tileset, JsonDocument.read
	)
	if not override_plan["ok"]:
		return override_plan
	texture_overrides = override_plan["overrides"]
	if not texture_overrides.is_empty():
		abs_catalog = TextureOverrides.apply(abs_catalog, texture_overrides)
		raw_tileset = TextureOverrides.apply(raw_tileset, texture_overrides)
	chapter = raw_chapter
	rules = raw_rules
	controls = raw_controls
	tileset = raw_tileset
	catalog = abs_catalog
	var expanded: Dictionary = _expand_profiles()
	if not expanded["ok"]:
		return expanded
	var promo: Dictionary = Progression.promotion_context(rules, profiles)
	if not promo["ok"]:
		return promo
	promotions = promo
	return CatalogValidator.validate_chapter_static(chapter, rules, controls, tileset, catalog)


func _expand_profiles() -> Dictionary:
	profiles.clear()
	var raw_profiles: Variant = catalog.get("profiles")
	var archetypes: Variant = catalog.get("archetypes")
	var map_anims: Variant = catalog.get("mapAnimationPool")
	if (
		not raw_profiles is Dictionary
		or not archetypes is Dictionary
		or not map_anims is Dictionary
	):
		return SchemaChecks.failure("INVALID_CATALOG_PROFILES")
	for profile_id: String in raw_profiles:
		var entry: Dictionary = raw_profiles[profile_id]
		var arch_id: String = str(entry.get("archetype", ""))
		if not archetypes.has(arch_id):
			return SchemaChecks.failure("MISSING_ARCHETYPE", {"profile": profile_id})
		var arch: Dictionary = archetypes[arch_id]
		var anim_id: String = str(arch.get("mapAnimation", ""))
		if not map_anims.has(anim_id) or map_anims[anim_id]["frames"].is_empty():
			return SchemaChecks.failure("MISSING_MAP_ANIMATION", {"profile": profile_id})
		var frame0: Dictionary = map_anims[anim_id]["frames"][0]
		var unit_def: Dictionary = entry["unit"].duplicate(true)
		unit_def["sprite"] = frame0["texture"]
		unit_def["spriteOffsetX"] = int(frame0["offsetX"])
		unit_def["spriteOffsetY"] = int(frame0["offsetY"])
		profiles[profile_id] = {
			"unit": unit_def,
			"mapAnimation": anim_id,
			"portrait": arch["portrait"],
			"appearances": arch["appearances"],
			"motion": arch["motion"],
		}
	return {"ok": true}


func _resolve_dynamic_bindings(
	records: Array,
	fragment: Dictionary,
	context: Dictionary,
	temp_bounds: Vector2i,
	allow_empty: bool
) -> Dictionary:
	context.erase("cloneBindings")
	context.erase("summonBindings")
	context.erase("replacedIndices")
	if not context.has("units"):
		return {"ok": true}
	var summons: Dictionary = Summons.current_bindings(
		catalog.get("summons", {}), records, context["units"], context.get("summonState", {})
	)
	if not summons["ok"]:
		return summons
	var current: Dictionary = Clones.current_bindings(
		fragment.get("periodicClones"),
		records,
		summons["staticUnits"],
		context.get("cloneState", {}),
		temp_bounds
	)
	if not current["ok"]:
		return current
	for binding: Dictionary in summons["bindings"]:
		if int(binding["afterCloneGeneration"]) >= int(current["nextGeneration"]):
			return SchemaChecks.failure("INVALID_SUMMON_CLONE_ANCHOR")
	var replaced: Array = current["replacedIndices"] + summons["replacedIndices"]
	var bound: Dictionary = (
		Deployment
		. infer_bindings(
			records,
			context.get("party", []),
			current["staticUnits"],
			{
				"replacedIndices": replaced,
				"promotions": promotions,
				"allowEmptySlots": allow_empty,
				"chapterRules": rules.get("chapterRules", {}),
			}
		)
	)
	if not bound["ok"]:
		return bound
	context["bindings"] = bound["bindings"]
	context["classes"] = bound["classes"]
	context["cloneBindings"] = current["bindings"]
	context["replacedIndices"] = replaced
	context["summonBindings"] = summons["bindings"]
	return {"ok": true}


func _append_dynamic_actors(
	bound: Dictionary,
	unit_order: Dictionary,
	records: Array,
	definition: Dictionary,
	context: Dictionary
) -> Dictionary:
	var boss_ids: Dictionary = {}
	for boss_id: Variant in rules.get("chapterRules", {}).get("namedBossSourceIds", []):
		boss_ids[int(boss_id)] = true
	var births: Array = context.get("cloneBindings", []).duplicate(true)
	births.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			return int(a["generation"]) < int(b["generation"])
	)
	for binding: Dictionary in births:
		var root: int = int(binding["templateDeploymentIndex"])
		var identity: int = int(binding["unitId"])
		var selected_class: int = -1
		for saved: Dictionary in context["units"]:
			if int(saved["id"]) == identity:
				selected_class = int(saved["classId"])
				break
		if selected_class < 0:
			return SchemaChecks.failure("MISSING_CLONE_UNIT")
		var family: Dictionary = Deployment.bind(
			[records[root]],
			profiles,
			definition["profiles"],
			[],
			{"classBindings": {0: selected_class}, "chapterRules": rules.get("chapterRules", {})}
		)
		if not family["ok"]:
			return family
		var unit: Dictionary = family["units"][0]
		var source_id: int = int(unit["id"])
		if int(unit["faction"]) == Enums.Faction.ENEMY and boss_ids.has(source_id):
			unit["bossInheritedStats"] = true
		unit["id"] = identity
		unit["visible"] = false
		for key: String in ["deploymentIndex", "deploymentSlot", "temporary"]:
			unit.erase(key)
		bound["units"].append(unit)
		bound["profiles"][identity] = family["profiles"][source_id]
		unit_order["ids"].append(identity)
	for binding: Dictionary in context.get("summonBindings", []):
		var family: Dictionary = Summons.blueprint(catalog.get("summons", {}), profiles, binding)
		if not family["ok"]:
			return family
		var identity: int = int(binding["unitId"])
		bound["units"].append(family["unit"])
		bound["profiles"][identity] = family["profile"]
		unit_order["ids"].append(identity)
	var dynamic: Dictionary = {}
	var ordered_births: Array[Dictionary] = []
	for binding: Dictionary in births:
		dynamic[int(binding["unitId"])] = true
		ordered_births.append(
			{
				"unit": int(binding["unitId"]),
				"anchor": int(binding["generation"]),
				"kind": 0,
				"generation": 0
			}
		)
	for binding: Dictionary in context.get("summonBindings", []):
		dynamic[int(binding["unitId"])] = true
		(
			ordered_births
			. append(
				{
					"unit": int(binding["unitId"]),
					"anchor": int(binding["afterCloneGeneration"]),
					"kind": 1,
					"generation": int(binding["generation"]),
				}
			)
		)
	ordered_births.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			if a["anchor"] != b["anchor"]:
				return a["anchor"] < b["anchor"]
			if a["kind"] != b["kind"]:
				return a["kind"] < b["kind"]
			return a["generation"] < b["generation"]
	)
	var ordered: Array[int] = []
	for identity: int in unit_order["ids"]:
		if not dynamic.has(identity):
			ordered.append(identity)
	for birth: Dictionary in ordered_births:
		ordered.append(int(birth["unit"]))
	unit_order["ids"] = ordered
	return {"ok": true}


func _assemble_presentation(
	units: Array, profile_bindings: Dictionary, definition: Dictionary
) -> Dictionary:
	var stage_id: String = str(definition["stage"])
	var palette_id: String = str(definition["scenePalette"])
	if not catalog["scenePalettes"].has(palette_id):
		return SchemaChecks.failure("UNKNOWN_SCENE_PALETTE", {"palette": palette_id})
	var stage: Dictionary = catalog["battleStage"].duplicate(false)
	stage["appearances"] = {}
	var palette: Dictionary = catalog["scenePalettes"][palette_id]
	var art: Dictionary = {
		"terrainBackgrounds": palette["terrainBackgrounds"],
		"backgrounds": palette["backgrounds"],
		"effects": catalog["sceneEffects"]["effects"],
		"effectPrograms": catalog["sceneEffects"].get("effectPrograms", {}),
		"appearances": {},
	}
	var animations: Dictionary = {"units": {}}
	var interface_data: Dictionary = catalog["interface"].duplicate(false)
	interface_data["textures"] = catalog["interface"]["textures"].duplicate(false)
	interface_data["portraitByUnitId"] = {}
	var appearances: Dictionary = catalog["appearancePool"]
	var map_animations: Dictionary = catalog["mapAnimationPool"]
	for unit: Dictionary in units:
		var id: int = int(unit["id"])
		var profile: Dictionary = profiles[profile_bindings[id]]
		animations["units"][str(id)] = map_animations[profile["mapAnimation"]]
		var portrait: Dictionary = profile["portrait"].duplicate(true)
		if portrait.get("texture") != null:
			var tex_id: String = "unit_portrait_%d" % id
			interface_data["textures"][tex_id] = portrait["texture"]
			portrait["texture"] = tex_id
		interface_data["portraitByUnitId"][str(id)] = portrait
		var stage_motion: Dictionary = profile["motion"].get(stage_id, {})
		for weapon: String in profile["appearances"]:
			var app_id: String = profile["appearances"][weapon]
			if not appearances.has(app_id) or not stage_motion.has(weapon):
				return SchemaChecks.failure(
					"MISSING_WEAPON_APPEARANCE", {"unit": id, "weapon": weapon}
				)
			var alias: String = "%d:%s" % [id, weapon]
			art["appearances"][alias] = appearances[app_id]
			stage["appearances"][alias] = stage_motion[weapon]
	return {
		"ok": true,
		"mapAnimations": animations,
		"battleArt": art,
		"battleStage": stage,
		"interface": interface_data,
	}


# O(P) 直接从章节缓存检索可转职角色的下一阶外观与动画完整性，不再递归全量重投影。
func _attach_promotion_targets(content: Dictionary, definition: Dictionary) -> void:
	var targets: Dictionary = {}
	var errors: Dictionary = {}
	var stage_id: String = str(definition["stage"])
	for actor: Dictionary in content["units"]:
		if not actor.has("promotionBaseClassId"):
			continue
		var base: int = int(actor["promotionBaseClassId"])
		if int(actor["classId"]) != base:
			continue
		var identity: int = int(actor["id"])
		var next_class: int = int(promotions["pairs"][base])
		var recipe: String = (
			"%s_%d_job_%d_faction_%d"
			% [
				"slot" if actor.get("temporary", false) else "source",
				int(actor["sourceId"]),
				next_class,
				int(actor["faction"]),
			]
		)
		var profile_id: Variant = definition["profiles"].get(recipe)
		if not profile_id is String or not profiles.has(profile_id):
			errors[identity] = "MISSING_PRESENTATION_PROFILE"
			continue
		var profile: Dictionary = profiles[profile_id]
		var stage_motion: Dictionary = profile["motion"].get(stage_id, {})
		var valid: bool = (
			int(profile["unit"]["classId"]) == next_class
			and catalog["mapAnimationPool"].has(profile["mapAnimation"])
			and not stage_motion.is_empty()
		)
		if valid:
			for weapon: String in profile["appearances"]:
				if (
					not catalog["appearancePool"].has(profile["appearances"][weapon])
					or not stage_motion.has(weapon)
				):
					valid = false
					break
		if not valid:
			errors[identity] = "INVALID_PROMOTION_PRESENTATION"
			continue
		targets[identity] = profile["unit"].duplicate(true)
	content["promotionTargets"] = targets
	content["promotionErrors"] = errors


func _build_story(
	fragment: Dictionary, bound: Dictionary, records: Array, context: Dictionary, battle_id: String
) -> Dictionary:
	var story: Dictionary = _merge_story(catalog["storyCommon"], fragment)
	story["battleId"] = battle_id
	var resolved_texts: Dictionary = _resolve_texts(story, catalog["texts"], "story")
	if not resolved_texts["ok"]:
		return resolved_texts
	story = resolved_texts["value"]
	var story_slots: Dictionary = bound["slots"].duplicate()
	for record: Dictionary in records:
		if record.has("deploymentSlot") and not story_slots.has(int(record["deploymentSlot"])):
			story_slots[int(record["deploymentSlot"])] = -1
	var story_ctx: Dictionary = context.duplicate(true)
	story_ctx["recruitByNode"] = chapter.get("recruitByNode", {})
	story_ctx["referenceIds"] = bound.get("referenceIds", [])
	return _resolve_story_steps(story, bound["units"], story_slots, story_ctx)


func _validate_projected_battle(
	map_data: Dictionary,
	bound: Dictionary,
	presentation: Dictionary,
	story: Dictionary,
	records: Array,
	battle_id: String
) -> Dictionary:
	var spawn_check: Dictionary = CatalogValidator.validate_spawns(bound["spawns"], rules)
	if not spawn_check["ok"]:
		return spawn_check
	var map_check: Dictionary = MapLocationContract.validate(map_data, rules, tileset, story)
	if not map_check["ok"]:
		return map_check
	var stage_check: Dictionary = StageBinder.validate_projected_stage(
		presentation["battleStage"], presentation["battleArt"], rules
	)
	if not stage_check["ok"]:
		return stage_check
	var ids: Dictionary = {}
	var occupied: Dictionary = {}
	var width: int = int(map_data["width"])
	var height: int = int(map_data["height"])
	for unit: Dictionary in bound["units"]:
		var id: int = int(unit["id"])
		if ids.has(id):
			return SchemaChecks.failure("DUPLICATE_UNIT_ID", {"unit": id})
		ids[id] = unit
		var cell := Vector2i(int(unit["x"]), int(unit["y"]))
		if cell.x < 0 or cell.y < 0 or cell.x >= width or cell.y >= height:
			return SchemaChecks.failure("UNIT_OUT_OF_BOUNDS", {"unit": id})
		if unit["visible"]:
			if occupied.has(cell):
				return SchemaChecks.failure("UNIT_OVERLAP", {"cell": cell})
			occupied[cell] = true
	for ref_id: int in bound.get("referenceIds", []):
		if not ids.has(ref_id):
			ids[ref_id] = {}
	if story.get("battleId") != battle_id:
		return SchemaChecks.failure("STORY_BATTLE_MISMATCH", {"battleId": battle_id})
	var story_check: Dictionary = StoryContract.validate(story, rules, ids, width, height, records)
	if not story_check["ok"]:
		return story_check
	if rules["nodeShopStockIndices"].size() < story["world"]["nodes"].size():
		return SchemaChecks.failure("INVALID_SHOP_NODE_INDICES")
	return {"ok": true}


func _compute_unit_order(units: Array, context: Dictionary) -> Dictionary:
	var party: Array = context.get("party", [])
	var native_order: Variant = context.get("partyOrder", [])
	if not native_order is Array or native_order.size() != party.size():
		return SchemaChecks.failure("INVALID_PARTY_ORDER")
	var expected: Dictionary = {}
	for member: Dictionary in party:
		expected[int(member["id"])] = true
	var seen: Dictionary = {}
	var deployed: Dictionary = {}
	for unit: Dictionary in units:
		deployed[int(unit["id"])] = true
	var result: Array[int] = []
	for id: Variant in native_order:
		if not SchemaChecks.is_int(id) or not expected.has(int(id)) or seen.has(int(id)):
			return SchemaChecks.failure("INVALID_PARTY_ORDER")
		seen[int(id)] = true
		if deployed.has(int(id)):
			result.append(int(id))
	for unit: Dictionary in units:
		if int(unit["id"]) not in result:
			result.append(int(unit["id"]))
	return {"ok": true, "ids": result}


func _resolve_story_steps(
	story: Dictionary, units: Array, slots: Dictionary, context: Dictionary
) -> Dictionary:
	var result: Dictionary = story.duplicate(true)
	var world_step: int = int(context.get("worldStep", 0))
	result["battleNumber"] = world_step + 1
	var actors: Dictionary = {}
	for unit: Dictionary in units:
		actors[int(unit["id"])] = unit
	for value: Variant in context.get("units", []):
		if value is Dictionary and SchemaChecks.is_int(value.get("id")):
			actors[int(value["id"])] = value
	var known_ids: Dictionary = {}
	for id: int in actors:
		known_ids[id] = true
	for id: int in context.get("referenceIds", []):
		known_ids[id] = true
	for seq_name: String in result["sequences"]:
		var sequence: Array = []
		for value: Variant in result["sequences"][seq_name]:
			if not value is Dictionary:
				return SchemaChecks.failure("INVALID_STORY_STEP", {"path": seq_name})
			if not _matches_step(value, world_step):
				continue
			var step: Dictionary = value.duplicate(true)
			step.erase("whenWorldStep")
			step.erase("unlessWorldStep")
			if step.get("kind") == "commanderSetup" and step.has("candidateSource"):
				var candidates: Array[int] = []
				for id: Variant in context.get("partyOrder", []):
					var actor: Dictionary = actors.get(int(id), {})
					if (
						actor.get("formal") == true
						and actor.get("visible") == true
						and int(actor.get("faction", -1)) == Enums.Faction.PLAYER
					):
						candidates.append(int(id))
				if candidates.is_empty():
					return SchemaChecks.failure("NO_VISIBLE_COMMANDER_CANDIDATES")
				step["candidates"] = candidates
				step["defaultCommanderId"] = candidates[0]
				step.erase("candidateSource")
			if (
				step.get("kind") == "parallelEntrances"
				and (step.has("deploymentSlots") or step.has("unitIds"))
			):
				var selected: Array[int] = _select_units(step, slots)
				var offset: Array = step["offset"]
				var entrances: Array = step.get("units", []).duplicate(true)
				for id: int in selected:
					if not actors.has(id):
						if not known_ids.has(id):
							return SchemaChecks.failure("UNKNOWN_ENTRANCE_UNIT", {"unit": id})
						continue
					var unit: Dictionary = actors[id]
					(
						entrances
						. append(
							{
								"kind": "unitEntrance",
								"unitId": id,
								"from":
								[int(unit["x"]) + int(offset[0]), int(unit["y"]) + int(offset[1])],
								"to": [int(unit["x"]), int(unit["y"])],
							}
						)
					)
				step["units"] = entrances
				step.erase("deploymentSlots")
				step.erase("unitIds")
				step.erase("offset")
				if entrances.is_empty():
					continue
			if step.get("kind") == "battleTitle" and step.get("text") is Dictionary:
				step["text"]["text"] = (
					"第%d战\n%s" % [world_step + 1, result.get("battleName", {}).get("text", "")]
				)
			if (
				step.get("kind") == "enterBattle"
				and not chapter["battles"].has(step.get("battleId"))
			):
				return SchemaChecks.failure(
					"UNKNOWN_ENTER_BATTLE", {"battleId": str(step.get("battleId"))}
				)
			sequence.append(step)
		result["sequences"][seq_name] = sequence
	var events: Array = []
	for value: Variant in result.get("turnEvents", []):
		var event: Dictionary = value.duplicate(true)
		if event.has("deploymentSlots"):
			event["unitIds"] = _select_units(event, slots)
			event.erase("deploymentSlots")
		events.append(event)
	result["turnEvents"] = events
	var route_check: Dictionary = _resolve_route_choices(result, context, world_step)
	if not route_check["ok"]:
		return route_check
	return {"ok": true, "story": result}


func _resolve_route_choices(result: Dictionary, context: Dictionary, world_step: int) -> Dictionary:
	var chosen: Array = []
	for step: Dictionary in result["sequences"].get("victory", []):
		if step.get("kind") == "routeChoice":
			chosen = step.get("options", []).duplicate(true)
			break
	if not chosen.is_empty():
		if result.get("encounter", false) == true:
			return SchemaChecks.failure("ENCOUNTER_CANNOT_CHOOSE_ROUTE")
		result["routeChoices"] = chosen
		return {"ok": true}
	var routes: Array = result.get("world", {}).get("routes", [])
	var min_encounter_step: int = int(
		rules.get("chapterRules", {}).get("worldRules", {}).get("encounters", {}).get(
			"minWorldStep", 6
		)
	)
	if result.get("encounter", false) == true:
		var route_id: int = int(context.get("route", -1))
		if (
			result.has("chapterEnd")
			or route_id < 0
			or route_id >= routes.size()
			or world_step < min_encounter_step
			or world_step > routes[route_id].size()
		):
			return SchemaChecks.failure("INVALID_ENCOUNTER_ROUTE")
		result["worldNode"] = int(routes[route_id][world_step - 1])
		result["routeChoices"] = []
		return {"ok": true}
	if result.has("chapterEnd"):
		var route_id: int = int(context.get("route", -1))
		if (
			route_id < 0
			or route_id >= routes.size()
			or world_step != routes[route_id].size() - 1
			or int(routes[route_id][world_step]) != int(result.get("worldNode", -1))
		):
			return SchemaChecks.failure("INVALID_CHAPTER_END_ROUTE")
		result["routeChoices"] = []
		return {"ok": true}
	if context.has("route"):
		var route_id: int = int(context["route"])
		if route_id < 0 or route_id >= routes.size() or world_step + 1 >= routes[route_id].size():
			return SchemaChecks.failure("INVALID_NEXT_ROUTE")
		var next_node: int = int(routes[route_id][world_step + 1])
		var node: Dictionary = result["world"]["nodes"][next_node]
		var route_entry: Dictionary = {
			"kind": "route", "routeIndex": route_id, "nodeId": next_node, "label": node["name"]
		}
		var recruit: Variant = context.get("recruitByNode", {}).get(str(next_node))
		if recruit != null:
			route_entry["portraitId"] = int(recruit)
		result["routeChoices"] = [route_entry]
	return {"ok": true}


func _temporary_bounds() -> Vector2i:
	var pool: Array = rules.get("chapterRules", {}).get("temporarySourcePool", [])
	if pool.is_empty():
		return Vector2i(95, 104)
	return Vector2i(int(pool[0]), int(pool[-1]))


static func _merge_story(common: Dictionary, fragment: Dictionary) -> Dictionary:
	var result: Dictionary = common.duplicate(true)
	for key: Variant in fragment:
		if key in ["images", "speakers", "sequences"] and fragment[key] is Dictionary:
			var combined: Dictionary = result.get(key, {}).duplicate(true)
			combined.merge(fragment[key].duplicate(true), true)
			result[key] = combined
		else:
			result[key] = (
				fragment[key].duplicate(true)
				if fragment[key] is Array or fragment[key] is Dictionary
				else fragment[key]
			)
	return result


static func _resolve_texts(value: Variant, texts: Dictionary, path: String) -> Dictionary:
	if value is Dictionary:
		var source: Dictionary = value
		if value.has("sourceTextIndex") and not value.has("text"):
			var index: Variant = value["sourceTextIndex"]
			if not SchemaChecks.nonnegative_int(index):
				return SchemaChecks.failure("INVALID_TEXT_INDEX", {"path": path})
			var line: Variant = texts.get(str(int(index)))
			if not line is Dictionary or not SchemaChecks.non_empty_string(line.get("text")):
				return SchemaChecks.failure(
					"MISSING_TEXT_ENTRY", {"path": path, "index": int(index)}
				)
			source = line.duplicate(true)
			source.merge(value, true)
		var result: Dictionary = {}
		for key: Variant in source:
			var resolved: Dictionary = _resolve_texts(source[key], texts, path + "." + str(key))
			if not resolved["ok"]:
				return resolved
			result[key] = resolved["value"]
		return {"ok": true, "value": result}
	if value is Array:
		var result: Array = []
		for index: int in range(value.size()):
			var resolved: Dictionary = _resolve_texts(value[index], texts, "%s[%d]" % [path, index])
			if not resolved["ok"]:
				return resolved
			result.append(resolved["value"])
		return {"ok": true, "value": result}
	return {"ok": true, "value": value}


static func _absolutize(value: Variant, base_dir: String) -> Variant:
	if value is Dictionary:
		var result: Dictionary = {}
		for key: Variant in value:
			var child: Variant = value[key]
			if (
				key is String
				and key in RESOURCE_KEYS
				and child is String
				and not child.is_empty()
				and not child.begins_with("res://")
			):
				result[key] = base_dir + child
			else:
				result[key] = _absolutize(child, base_dir)
		return result
	if value is Array:
		var result: Array = []
		for item: Variant in value:
			result.append(_absolutize(item, base_dir))
		return result
	return value


static func _select_units(selector: Dictionary, slots: Dictionary) -> Array[int]:
	var result: Array[int] = []
	for id: Variant in selector.get("unitIds", []):
		if SchemaChecks.nonnegative_int(id) and int(id) not in result:
			result.append(int(id))
	for slot: Variant in selector.get("deploymentSlots", []):
		if SchemaChecks.nonnegative_int(slot) and slots.has(int(slot)):
			var mapped: int = int(slots[int(slot)])
			if mapped >= 0 and mapped not in result:
				result.append(mapped)
	return result


static func _matches_step(value: Dictionary, world_step: int) -> bool:
	return (
		(not value.has("whenWorldStep") or int(value["whenWorldStep"]) == world_step)
		and (not value.has("unlessWorldStep") or int(value["unlessWorldStep"]) != world_step)
	)
