# 独立战斗舞台逐帧运行时模拟器（按 clean-cut 取代旧 battle_animation.gd）。
# 完全移除预渲染 clip / deaths / textures 回退分支，统一由 BattleFighterMotion、
# BattleAttackEffects 与 BattleSceneEffects 按 65ms 逻辑 tick 合成当帧渲染状态。
extends RefCounted

const FighterMotion = preload("res://features/battle/battle_fighter_motion.gd")
const AttackEffects = preload("res://features/battle/battle_attack_effects.gd")
const SceneEffects = preload("res://features/battle/battle_scene_effects.gd")

var finished: bool = false
var global_tick: int = -1
var current_index: int = 0
var frame: Dictionary = {}
var hp: Dictionary = {}
var _data: Dictionary
var _current_hp: RefCounted
var _timelines: Array[Dictionary] = []
var _carry: Array[Dictionary] = []
var _deaths: Array[RefCounted] = []
var _birth: Dictionary = {}
var _next_birth: int = 2
var _rng := RandomNumberGenerator.new()


# 接收 BattleStageBinder.prepare() 生成的战斗演出数据包并启动首轮打击模拟。
func _init(prepared: Dictionary) -> void:
	_data = prepared
	if prepared.has("visualSeed"):
		_rng.seed = int(prepared["visualSeed"])
	else:
		_rng.randomize()
	for source: Dictionary in prepared["timelines"]:
		_timelines.append(source.duplicate())
	for index: int in range(prepared["participants"].size()):
		var actor: Dictionary = prepared["participants"][index]
		hp[int(actor["id"])] = int(actor["hp"])
		_birth["unit:" + str(int(actor["id"]))] = index
	finished = _timelines.is_empty()
	if not finished:
		_start_action()


# 推进一个逻辑 tick，更新跨打击拖尾特效、阵亡爆点、攻防运动、震屏与当帧图层列表。
func advance() -> void:
	if finished:
		return
	global_tick += 1
	_advance_carry()
	_step_current_timeline()
	if _current_hp.died_this_tick:
		var current: Dictionary = _timelines[current_index]
		var defense_group: Dictionary = _data["defenseGroups"][current["defenseGroup"]]
		_deaths.append(
			SceneEffects.DeathBurst.new(
				int(current["strike"]["defender"]), defense_group, _data["battleEffects"]
			)
		)
	if _current_hp.finished:
		if current_index + 1 < _timelines.size():
			var previous: Dictionary = _timelines[current_index]
			if previous["effects"].has_live_effects():
				_carry.append({"index": current_index})
			current_index += 1
			_start_action()
			_step_current_timeline()
		else:
			finished = true
	_compose()


func _advance_carry() -> void:
	var live: Array[Dictionary] = []
	for carried: Dictionary in _carry:
		var timeline: Dictionary = _timelines[int(carried["index"])]
		timeline["effects"].advance(timeline["motion"])
		if timeline["effects"].has_live_effects():
			live.append(carried)
	_carry = live


func _step_current_timeline() -> void:
	_current_hp.advance()
	var current: Dictionary = _timelines[current_index]
	current["defender"].advance(_current_hp.motion, int(current["sourceSlot"]))
	current["effects"].advance(_current_hp.motion)
	current["scene"].advance(_current_hp.motion, global_tick, current["defender"])
	if _current_hp.defender_hp > 0 and current["defender"].has_jitter():
		current["defender"].apply_jitter(current["scene"].sample_hit_jitter())
	var strike: Dictionary = current["strike"]
	hp[int(strike["attacker"])] = _current_hp.attacker_hp
	hp[int(strike["defender"])] = _current_hp.defender_hp


func _start_action() -> void:
	var timeline: Dictionary = _timelines[current_index]
	var strike: Dictionary = timeline["strike"]
	var outcome: String = (
		"miss" if not bool(strike["hit"]) else ("critical" if bool(strike["critical"]) else "hit")
	)
	var source_slot: int = int(timeline["sourceSlot"])
	var action: Dictionary = _data["actionGroups"][timeline["actionGroup"]]
	var defender: Dictionary = _data["defenseGroups"][timeline["defenseGroup"]]
	_current_hp = FighterMotion.StrikeHpTracker.new(
		FighterMotion,
		action,
		defender,
		outcome,
		source_slot,
		int(hp[int(strike["attacker"])]),
		int(hp[int(strike["defender"])]),
		int(strike["damage"]),
		int(strike["heal"])
	)
	var placement: Dictionary = {}
	var terrains: Dictionary = _data["participantTerrains"]
	var art: Dictionary = _data["battleArt"]
	for actor: Dictionary in _data["participants"]:
		var unit_id: int = int(actor["id"])
		var role: String = "attacker" if unit_id == int(strike["attacker"]) else "defender"
		var terrain: int = int(terrains.get(unit_id, 0))
		var bg_key: String = str(art["terrainBackgrounds"][str(terrain)])
		placement[role] = FighterMotion.calculate_terrain_placement(
			action if role == "attacker" else defender,
			art["backgrounds"][bg_key],
			_data["stageGeometry"]
		)
	timeline["terrainPlacement"] = placement
	timeline["motion"] = _current_hp.motion
	timeline["defender"] = FighterMotion.DefenderMotion.new(defender)
	timeline["scene"] = SceneEffects.new(action, _rng, source_slot, outcome)
	timeline["effects"] = AttackEffects.new(
		action, defender, outcome, _data["battleEffects"], timeline.get("projectile", {}), _rng
	)


func _compose() -> void:
	var timeline: Dictionary = _timelines[current_index]
	var strike: Dictionary = timeline["strike"]
	var scene: RefCounted = timeline["scene"]
	var layers: Array[Dictionary] = []
	for spec: Array in [["defender", false], ["attacker", true]]:
		var role: String = spec[0]
		var foreground: bool = spec[1]
		var unit_id: int = int(strike[role])
		if int(hp[unit_id]) <= 0:
			continue
		var pose_source: RefCounted = (
			_current_hp.motion if role == "attacker" else timeline["defender"]
		)
		(
			layers
			. append(
				{
					"actor": role,
					"unit": unit_id,
					"appearance": _data["appearances"][str(unit_id)],
					"frame": pose_source.frame,
					"x": pose_source.position.x,
					"y": pose_source.position.y,
					"foreground": foreground,
					"order": _birth["unit:" + str(unit_id)],
				}
			)
		)
	for carried: Dictionary in _carry:
		var idx: int = int(carried["index"])
		_append_effect_layers(layers, _timelines[idx]["effects"], "action:" + str(idx))
	var slot: int = int(timeline["sourceSlot"])
	if slot == 1:
		_append_death_layers(layers)
	_append_effect_layers(layers, timeline["effects"], "action:" + str(current_index))
	if slot == 0:
		_append_death_layers(layers)
	layers.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			if a["foreground"] != b["foreground"]:
				return not bool(a["foreground"])
			return int(a["order"]) < int(b["order"])
	)
	var cloud: Dictionary = _data["battleEffects"]["cloud"]
	frame = {
		"backgroundOffset": [scene.offset.x, scene.offset.y],
		"terrainPlacement": timeline["terrainPlacement"],
		"participantTerrains": _data["participantTerrains"],
		"roles": {"attacker": int(strike["attacker"]), "defender": int(strike["defender"])},
		"layers": layers,
		"flash": scene.flash,
		"hp": hp.duplicate(),
		"actionTick": _current_hp.tick,
		"sky":
		{
			"cloud": cloud,
			"scroll": (global_tick + 1) % maxi(1, int(cloud["virtualWidth"]) - 1),
			"stage": _data["stageGeometry"]["stage"],
			"color": scene.sky_color,
			"criticalRemaining": scene.critical_sky_remaining,
		},
	}


func _append_effect_layers(
	layers: Array[Dictionary], attack_effects: RefCounted, namespace_id: String
) -> void:
	for effect: Dictionary in attack_effects.layers:
		var layer := {
			"x": effect["position"].x,
			"y": effect["position"].y,
			"instance": effect["instance"],
			"foreground": effect["foreground"],
		}
		if effect.has("beam"):
			layer["beam"] = effect["beam"]
		elif effect.has("particles"):
			layer["particles"] = effect["particles"]
		else:
			layer["textureSource"] = effect["texture"]
		_append_ordered_layer(layers, layer, namespace_id)


func _append_death_layers(layers: Array[Dictionary]) -> void:
	var alive: Array[RefCounted] = []
	for death: RefCounted in _deaths:
		var burst_layers: Array[Dictionary] = death.advance_and_layers()
		for layer: Dictionary in burst_layers:
			_append_ordered_layer(layers, layer, "death:" + str(death.unit_id))
		if not death.finished:
			alive.append(death)
	_deaths = alive


func _append_ordered_layer(
	layers: Array[Dictionary], source: Dictionary, namespace_id: String
) -> void:
	var id: String = namespace_id + ":" + str(int(source["instance"]))
	if not _birth.has(id):
		_birth[id] = _next_birth
		_next_birth += 1
	var entry: Dictionary = source.duplicate()
	entry["instanceId"] = id
	entry["order"] = _birth[id]
	layers.append(entry)
