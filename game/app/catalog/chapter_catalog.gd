# 进程级不可变章节目录与轻量关卡投影器（替代原 chapter_content + chapter_projection）。
# 核心优化：
# 1. 进程内按 chapter_path 缓存已绝对化并校验通过的不可变章节包，消除重复 JSON 解析与 74 张贴图重复核验；
# 2. 展开 v2 catalog.json 的 profiles + archetypes 并一次性解析 textureBase，彻底取消 res:// 剥离拼接舞；
# 3. O(P) 直接检索转职目标 profile，彻底消除原递归全量重投影 _resolve()；
# 4. 全部投影输出采用干净公开契约字段，零 _library / _context 等私有键泄露，零 features/ 依赖。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const Deployment = preload("res://gameplay/deployment_binder.gd")
const Progression = preload("res://gameplay/unit_progression.gd")
const BattleProjector = preload("res://app/catalog/battle_projector.gd")
const JsonDocument = preload("res://app/catalog/json_document.gd")
const TextureOverrides = preload("res://app/catalog/texture_overrides.gd")
const CatalogValidator = preload("res://app/catalog/catalog_validator.gd")
const StageBinder = preload("res://app/catalog/battle_stage_binder.gd")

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


# 将指定关卡与运行上下文投影为完整的只读关卡内容包（委托无状态 BattleProjector）。
func project_battle(
	battle_id: String, raw_context: Dictionary = {}, prepare_promotions: bool = true
) -> Dictionary:
	return BattleProjector.project(self, battle_id, raw_context, prepare_promotions)


# 按敌方职业 ID 查询用于世界地图遭遇战的待机地图动画定义；无匹配时返回空字典。
func enemy_map_animation(class_id: int) -> Dictionary:
	var map_pool: Dictionary = catalog.get("mapAnimationPool", {})
	for profile: Dictionary in profiles.values():
		var unit_def: Dictionary = profile.get("unit", {})
		if (
			int(unit_def.get("classId", -1)) == class_id
			and int(unit_def.get("faction", -1)) == Enums.Faction.ENEMY
		):
			var anim_key: String = str(profile.get("mapAnimation", ""))
			if not anim_key.is_empty():
				return map_pool.get(anim_key, {})
	return {}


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
