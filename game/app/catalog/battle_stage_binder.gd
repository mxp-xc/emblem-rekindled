# 独立战斗舞台资产校验与运行时打击脚本绑定器（替代原 433 行 battle_clip_library.gd）。
# 按 clean-cut 彻底移除预渲染 clips / deaths / textures 死管线，直接绑定 v2 语义化 actionGroups /
# defenseGroups / sceneEffects / scenePalettes，零 features/ 反向依赖。
extends RefCounted

const SchemaChecks = preload("res://core/schema_checks.gd")
const CombatRules = preload("res://gameplay/combat_rules.gd")

const REQUIRED_ACTION_FIELDS: Array[String] = [
	"presentationClass",
	"side",
	"originX",
	"floorY",
	"centerX",
	"centerY",
	"strikeOffsetY",
	"bodyWidth",
	"bodyHeight",
	"framePeriodUnits",
]

var _stage: Dictionary
var _art: Dictionary
var _timing: Dictionary
var _combat: RefCounted
var _battle_map: RefCounted
var _broken_groups: Dictionary = {}


# 绑定当前关卡投影后的战斗舞台定义、共享 BattleMap 与战斗规则。
func _init(content: Dictionary, battle_map: RefCounted = null) -> void:
	rebind(content, battle_map)


# 在可选部署或换关后重新绑定战斗舞台、美术与共享地图引用。
func rebind(content: Dictionary, battle_map: RefCounted = null) -> void:
	_stage = content["battleStage"]
	_art = content["battleArt"]
	_timing = content["timing"]
	_battle_map = battle_map
	_combat = CombatRules.new(content["rules"], battle_map)
	_broken_groups.clear()


# 校验章节级独立战斗舞台（v2 battleStage + scenePalettes + sceneEffects + appearancePool）。
# 仅在 ChapterCatalog 首次载入时校验一次，不重复按战斗或存档槽位重演。
static func validate_catalog_stage(catalog: Dictionary) -> Dictionary:
	var timing: Variant = catalog.get("timing")
	if (
		not timing is Dictionary
		or int(timing.get("tickMillis", 0)) != 65
		or int(timing.get("logicTickUnits", 0)) != 50
	):
		return SchemaChecks.failure("INVALID_TIMING_CONTRACT", {"path": "catalog.timing"})
	var stage: Variant = catalog.get("battleStage")
	if not stage is Dictionary:
		return SchemaChecks.failure("INVALID_BATTLE_STAGE", {"path": "catalog.battleStage"})
	for key: String in ["viewport", "stage", "actionGroups", "defenseGroups"]:
		if not stage.get(key) is Dictionary or stage[key].is_empty():
			return SchemaChecks.failure(
				"INVALID_BATTLE_STAGE", {"path": "catalog.battleStage." + key}
			)
	for group_id: Variant in stage["actionGroups"]:
		var group: Variant = stage["actionGroups"][group_id]
		if not _valid_group(group, true):
			return SchemaChecks.failure(
				"INVALID_ACTION_GROUP", {"path": "battleStage.actionGroups." + str(group_id)}
			)
	for group_id: Variant in stage["defenseGroups"]:
		var group: Variant = stage["defenseGroups"][group_id]
		if not _valid_group(group, false):
			return SchemaChecks.failure(
				"INVALID_DEFENSE_GROUP", {"path": "battleStage.defenseGroups." + str(group_id)}
			)
	var appearances: Variant = catalog.get("appearancePool")
	if not appearances is Dictionary or appearances.is_empty():
		return SchemaChecks.failure("INVALID_APPEARANCE_POOL", {"path": "catalog.appearancePool"})
	var verified_textures: Dictionary = {}
	for app_id: Variant in appearances:
		var app: Variant = appearances[app_id]
		if not app is Dictionary or not _frames_valid(app.get("frames"), 1, verified_textures):
			return SchemaChecks.failure(
				"INVALID_APPEARANCE", {"path": "catalog.appearancePool." + str(app_id)}
			)
		if app.has("projectile"):
			var proj: Variant = app["projectile"]
			if (
				not proj is Dictionary
				or not proj.get("texture") is String
				or not _texture_exists(proj["texture"], verified_textures)
			):
				return SchemaChecks.failure(
					"INVALID_PROJECTILE", {"path": "catalog.appearancePool." + str(app_id)}
				)
	var palettes: Variant = catalog.get("scenePalettes")
	if not palettes is Dictionary or palettes.is_empty():
		return SchemaChecks.failure("INVALID_SCENE_PALETTES", {"path": "catalog.scenePalettes"})
	for pal_id: Variant in palettes:
		var pal: Variant = palettes[pal_id]
		if (
			not pal is Dictionary
			or not pal.get("terrainBackgrounds") is Dictionary
			or not pal.get("backgrounds") is Dictionary
			or pal["backgrounds"].is_empty()
		):
			return SchemaChecks.failure(
				"INVALID_SCENE_PALETTE", {"path": "catalog.scenePalettes." + str(pal_id)}
			)
		for bg_id: Variant in pal["backgrounds"]:
			var bg: Variant = pal["backgrounds"][bg_id]
			if not bg is Dictionary or not _frames_valid(bg.get("frames"), 3, verified_textures):
				return SchemaChecks.failure(
					"INVALID_SCENE_BACKGROUND",
					{"path": "scenePalettes.%s.backgrounds.%s" % [str(pal_id), str(bg_id)]}
				)
	var scene_effects: Variant = catalog.get("sceneEffects")
	if (
		not scene_effects is Dictionary
		or not scene_effects.get("effects") is Dictionary
		or not scene_effects["effects"].has("smoke")
		or not scene_effects["effects"].has("bomb")
	):
		return SchemaChecks.failure("INVALID_SCENE_EFFECTS", {"path": "catalog.sceneEffects"})
	for eff_id: Variant in scene_effects["effects"]:
		var eff: Variant = scene_effects["effects"][eff_id]
		if not eff is Dictionary:
			return SchemaChecks.failure(
				"INVALID_SCENE_EFFECT", {"path": "catalog.sceneEffects.effects." + str(eff_id)}
			)
		var valid_eff: bool = (
			_frames_valid(eff["frames"], 1, verified_textures)
			if eff.has("frames")
			else _frames_valid([eff], 1, verified_textures)
		)
		if not valid_eff:
			return SchemaChecks.failure(
				"INVALID_SCENE_EFFECT", {"path": "catalog.sceneEffects.effects." + str(eff_id)}
			)
	return {"ok": true}


# 校验单场关卡投影后的战斗外观与帧数是否和动作/防御组一一对应。
static func validate_projected_stage(
	battle_stage: Dictionary, battle_art: Dictionary, rules: Dictionary
) -> Dictionary:
	var items: Dictionary = {}
	for item: Dictionary in rules["itemTemplates"]:
		items[int(item["id"])] = item
	var stage_apps: Dictionary = battle_stage.get("appearances", {})
	var art_apps: Dictionary = battle_art.get("appearances", {})
	for key: String in art_apps:
		var binding: Variant = stage_apps.get(key)
		if not binding is Dictionary or not binding.get("canAttack") is bool:
			return SchemaChecks.failure("MISSING_STAGE_APPEARANCE", {"path": key})
		var def_group_id: Variant = binding.get("defenseGroup")
		if not battle_stage["defenseGroups"].has(def_group_id):
			return SchemaChecks.failure("MISSING_DEFENSE_GROUP", {"path": key})
		var frame_count: int = art_apps[key]["frames"].size()
		if battle_stage["defenseGroups"][def_group_id]["frames"].size() != frame_count:
			return SchemaChecks.failure("DEFENSE_FRAME_MISMATCH", {"path": key})
		if binding["canAttack"]:
			var act_group_id: Variant = binding.get("actionGroup")
			if (
				not battle_stage["actionGroups"].has(act_group_id)
				or battle_stage["actionGroups"][act_group_id]["frames"].size() != frame_count
			):
				return SchemaChecks.failure("ACTION_FRAME_MISMATCH", {"path": key})
		var weapon_id: int = key.get_slice(":", 1).to_int()
		if not items.has(weapon_id):
			return SchemaChecks.failure("UNKNOWN_APPEARANCE_WEAPON", {"path": key})
		var item: Dictionary = items[weapon_id]
		if item["damageKind"] in ["physical", "magic"]:
			var mode: String = str(item.get("actionMode", ""))
			if (
				(mode == "map_attack" and binding["canAttack"])
				or (mode == "combat" and not binding["canAttack"])
			):
				return SchemaChecks.failure("ACTION_MODE_MISMATCH", {"path": key})
	return {"ok": true}


# 为单挑战斗结算结果组装完整的独立战斗演出数据包（全运行时模拟，无预渲染 clip IO）。
func prepare(result: Dictionary) -> Dictionary:
	var appearances: Dictionary = {}
	for actor: Dictionary in result["participants"]:
		appearances[str(int(actor["id"]))] = _appearance(actor)
	var timelines: Array[Dictionary] = []
	var initiator: int = int(result["participants"][0]["id"])
	for strike: Dictionary in result["strikes"]:
		var attacker_key: String = appearances[str(int(strike["attacker"]))]
		var defender_key: String = appearances[str(int(strike["defender"]))]
		var action_group_id: String = str(_stage["appearances"][attacker_key]["actionGroup"])
		if (
			int(result["resolvedWeapons"][str(int(strike["attacker"]))])
			!= attacker_key.get_slice(":", 1).to_int()
		):
			action_group_id = _ordinary_group(action_group_id)
		var slot: int = 0 if int(strike["attacker"]) == initiator else 1
		var projectile: Dictionary = _art["appearances"][attacker_key].get("projectile", {})
		(
			timelines
			. append(
				{
					"sourceSlot": slot,
					"strike": strike,
					"actionGroup": action_group_id,
					"defenseGroup": str(_stage["appearances"][defender_key]["defenseGroup"]),
					"projectile": projectile,
				}
			)
		)
	var participant_terrains: Dictionary = {}
	for actor: Dictionary in result["participants"]:
		var cell := Vector2i(int(actor["x"]), int(actor["y"]))
		participant_terrains[int(actor["id"])] = (
			_battle_map.terrain_at(cell) if _battle_map != null else 0
		)
	return {
		"ok": true,
		"participants": result["participants"],
		"appearances": appearances,
		"timelines": timelines,
		"actionGroups": _stage["actionGroups"],
		"defenseGroups": _stage["defenseGroups"],
		"battleEffects": _art.get("effects", {}),
		"effectPrograms": _art.get("effectPrograms", {}),
		"battleArt": _art,
		"participantTerrains": participant_terrains,
		"stageGeometry": {"viewport": _stage["viewport"], "stage": _stage["stage"]},
		"tickMillis": int(_timing["tickMillis"]),
		"logicTickUnits": int(_timing["logicTickUnits"]),
	}


func _appearance(actor: Dictionary) -> String:
	return "%d:%d" % [int(actor["id"]), _combat.weapon_id(actor)]


func _ordinary_group(key: String) -> String:
	if _broken_groups.has(key):
		return _broken_groups[key]
	var original: Dictionary = _stage["actionGroups"][key]
	if not original["thrown"] and not original["lance"]:
		return key
	var signature: Dictionary = original.duplicate(true)
	signature.erase("thrown")
	signature.erase("lance")
	for candidate: String in _stage["actionGroups"]:
		var definition: Dictionary = _stage["actionGroups"][candidate].duplicate(true)
		if definition["thrown"] or definition["lance"]:
			continue
		definition.erase("thrown")
		definition.erase("lance")
		if definition == signature:
			_broken_groups[key] = candidate
			return candidate
	return key


static func _valid_group(group: Variant, is_action: bool) -> bool:
	if (
		not group is Dictionary
		or not group.get("frames") is Array
		or group["frames"].is_empty()
		or not group.get("floating") is bool
	):
		return false
	for field: String in REQUIRED_ACTION_FIELDS:
		if not SchemaChecks.is_int(group.get(field)):
			return false
	if is_action:
		if (
			not group.get("thrown") is bool
			or not group.get("lance") is bool
			or not SchemaChecks.is_int(group.get("effectKind"))
		):
			return false
	return true


static func _frames_valid(frames: Variant, minimum: int, verified: Dictionary) -> bool:
	if not frames is Array or frames.size() < minimum:
		return false
	for frame: Variant in frames:
		if (
			not frame is Dictionary
			or not frame.get("texture") is String
			or not _texture_exists(frame["texture"], verified)
			or not SchemaChecks.is_int(frame.get("offsetX"))
			or not SchemaChecks.is_int(frame.get("offsetY"))
		):
			return false
	return true


static func _texture_exists(path: String, verified: Dictionary) -> bool:
	if verified.has(path):
		return bool(verified[path])
	var ok: bool = ResourceLoader.exists(path)
	verified[path] = ok
	return ok
