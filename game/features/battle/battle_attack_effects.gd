# 独立战斗舞台的物理与魔法攻击精灵/光束/投掷物/粒子特效调度器。
# 全部读取 catalog v2 语义字段，并复用 BattleSceneEffects 的咏唱环与暴击火星，
# 拆分物理蓄力、魔法咏唱、持续轨迹与命中爆发阶段以消除旧 851 行巨石函数。
extends RefCounted

const SceneEffects = preload("res://features/battle/battle_scene_effects.gd")
const SIN_30: Array[int] = [0, 514, 889, 1024, 882, 501, 0, -526, -896, -1024, -874, -488]
const MAGIC_KINDS: Array[int] = [3, 4, 5, 6, 7, 8, 11, 12]

var layers: Array[Dictionary] = []
var _sprites: Array[Dictionary] = []
var _effects: Dictionary
var _attacker: Dictionary
var _defender: Dictionary
var _hit: bool = true
var _critical: bool = false
var _magic: bool = false
var _effect_kind: int = 0
var _cls: int = 0
var _side: int = 0
var _thrown: bool = false
var _lance: bool = false
var _next_id: int = 0
var _wind_spawned: bool = false
var _cast_spawned: bool = false
var _critical_intro_spawned: bool = false
var _projectile: Dictionary
var _distance: int = 0
var _orbit_center: Vector2i = Vector2i.ZERO
var _orbit_radius: int = 0
var _rng: RandomNumberGenerator
var _critical_light_sprite: Dictionary = {}
var _wind_sprites: Array[Dictionary] = []


# 校验指定动作组与结算结果组合是否受运行时特效调度器支持。
static func supports(action: Dictionary, outcome: String) -> bool:
	var kind: int = int(action.get("effectKind", -1))
	var cls: int = int(action.get("presentationClass", -1))
	var thrown: bool = bool(action.get("thrown", false))
	var base_ok: bool = (
		kind in MAGIC_KINDS
		or (kind in [0, 1] and (cls in [0, 2, 4, 5, 6, 8] or (cls == 7 and not thrown)))
	)
	if not base_ok:
		return false
	if outcome in ["hit", "miss"]:
		return true
	return (
		outcome == "critical"
		and (
			kind in MAGIC_KINDS
			or (
				kind in [0, 1]
				and ((thrown and cls in [0, 2, 4]) or (not thrown and cls in [0, 2, 4, 5, 6, 7, 8]))
			)
		)
	)


# 初始化单次打击的特效上下文、投掷物资源与攻防水平跨度。
func _init(
	action: Dictionary,
	defender: Dictionary,
	outcome: String,
	effects: Dictionary,
	projectile: Dictionary = {},
	rng: RandomNumberGenerator = null
) -> void:
	assert(supports(action, outcome))
	_effects = effects
	_attacker = action
	_defender = defender
	_effect_kind = int(action["effectKind"])
	_cls = int(action["presentationClass"])
	_side = int(action["side"])
	_thrown = bool(action["thrown"])
	_lance = bool(action["lance"])
	_magic = _effect_kind in MAGIC_KINDS
	_hit = outcome != "miss"
	_critical = outcome == "critical"
	_rng = rng if rng != null else RandomNumberGenerator.new()
	_projectile = projectile
	assert(not _thrown or not projectile.is_empty())
	var from_edge: int = int(action["originX"]) + int(action["frames"][3][0])
	var to_edge: int = (
		int(defender["originX"]) + int(defender["bodyWidth"]) - int(defender["frames"][0][0]) + 5
	)
	if _side == 1:
		from_edge = int(action["originX"]) + int(action["bodyWidth"]) - int(action["frames"][3][0])
		to_edge = int(defender["originX"]) + int(defender["frames"][0][0]) - 5
	_distance = to_edge - from_edge


# 是否仍有存活的拖尾特效、光束或暴击粒子需要在后续打击中继续播放。
func has_live_effects() -> bool:
	return not _sprites.is_empty()


# 跟随攻击方运动状态推进一个 50 逻辑单位 tick 并重建渲染图层列表。
func advance(motion: RefCounted) -> void:
	_tick_sprites()
	_trigger_cast_and_intro(motion)
	_trigger_physical_criticals(motion)
	_trigger_magic_cast(motion)
	_update_magic_active(motion)
	_trigger_magic_specials_and_settle(motion)
	_trigger_thrown_and_impact(motion)
	_rebuild_layers()


func _tick_sprites() -> void:
	for index: int in range(_sprites.size() - 1, -1, -1):
		var sprite: Dictionary = _sprites[index]
		if sprite.has("beam"):
			sprite["beam"]["elapsed"] += 50
			if int(sprite["beam"]["elapsed"]) >= int(sprite["beam"]["duration"]):
				_sprites.remove_at(index)
			continue
		if sprite.has("particles"):
			sprite["particles"].advance()
			if not sprite["particles"].alive:
				_sprites.remove_at(index)
			continue
		sprite["position"] += sprite["velocity"]
		sprite["elapsed"] += 50
		if sprite["elapsed"] >= sprite["period"]:
			sprite["elapsed"] = 0
			sprite["frame"] += 1
			if sprite["frame"] >= sprite["definition"]["frames"].size():
				sprite["frame"] = 0
				if sprite["cycles"] > 0:
					sprite["cycles"] -= 1
				if sprite["cycles"] == 0:
					_sprites.remove_at(index)


func _trigger_cast_and_intro(motion: RefCounted) -> void:
	if not _magic and motion.source_state == 2 and not _wind_spawned and _cls == 8:
		_wind_spawned = true
		_spawn_floor_centered(_effects["wind_cast"], _attacker, true, 3)
	if _magic and motion.source_state == 2 and not _cast_spawned:
		_cast_spawned = true
		if _cls == 10:
			var cx: int = int(_attacker["centerX"])
			var cy: int = int(_attacker["centerY"])
			for center: Vector2i in [
				Vector2i(cx - 8, cy - 50), Vector2i(cx - 28, cy - 40), Vector2i(cx + 12, cy - 40)
			]:
				_spawn({"frames": SceneEffects.cast_ring_frames()}, center, true, 1)
		elif not _critical:
			_spawn(
				{"frames": SceneEffects.cast_ring_frames()},
				Vector2i(
					int(_attacker["centerX"]),
					int(_attacker["floorY"]) - int(_attacker["frames"][2][1]) - 12
				),
				true,
				1
			)
		var cast_fx: Dictionary = _effects["wind_cast"]
		if _cls == 10 or _effect_kind == 6:
			_spawn_floor_centered(cast_fx, _attacker, true, 3)
		if _effect_kind == 5:
			_spawn(
				cast_fx,
				Vector2i(
					int(_defender["centerX"]) - (int(cast_fx["virtualWidth"]) >> 1),
					int(_attacker["floorY"]) - int(cast_fx["virtualHeight"])
				),
				true,
				3
			)
	var intro_time: bool = (
		motion.source_state == 7
		or (motion.source_state == 2 and (_magic or _cls != 4 or _thrown))
		or (
			motion.source_state == 3
			and motion.source_step == 0
			and _cls == 4
			and not _magic
			and not _thrown
		)
	)
	if _critical and intro_time and not _critical_intro_spawned:
		_critical_intro_spawned = true
		if _cls != 10:
			var intro: Dictionary = _effects["bomb"]
			_spawn(
				intro,
				Vector2i(
					int(_attacker["centerX"]) - (int(intro["virtualWidth"]) >> 1),
					(
						int(_attacker["floorY"])
						- int(_attacker["frames"][1][1])
						- int(intro["virtualHeight"])
					)
				),
				true,
				1
			)
		if motion.source_state == 7 and _cls != 7:
			_spawn_floor_centered(_effects["power"], _attacker, true, 3)


func _trigger_physical_criticals(motion: RefCounted) -> void:
	if not _critical or _magic or _thrown:
		return
	if _cls in [2, 6] and motion.source_state == 8 and motion.source_step == 0:
		_spawn_floor_centered(_effects["smoke"], _attacker, false, 1, 200, Vector2i(0, -1))
	if motion.critical_preimpact:
		if _cls == 4:
			_spawn_floor_centered(_effects["smoke"], _attacker, false, 1, 200, Vector2i(0, -1))
		_spawn_center(_effects["bomb"], _defender, false, 1)
		if _cls == 0:
			_spawn_defender_floor(_effects["power"], true, 3)
	if _cls == 4 and motion.source_state == 3 and motion.source_step == 16:
		_spawn_defender_floor(_effects["power"], true, 3)
	if _cls == 0 and motion.source_state == 3 and motion.source_step == 14:
		var strike: Dictionary = _effects["strike_right" if _side == 1 else "strike_left"]
		var strike_x: int = (
			motion.position.x
			+ (10 if _side == 1 else int(_attacker["frames"][3][0]) - 10)
			- (int(strike["virtualWidth"]) if _side == 1 else 0)
		)
		var strike_y: int = (
			int(_attacker["floorY"])
			- int(_attacker["strikeOffsetY"])
			- (int(strike["virtualHeight"]) >> 1)
		)
		_spawn_triple_slash(strike, strike_x, strike_y, 150, 0)
	if _cls in [5, 8] and motion.source_state == 3 and motion.source_step == 0:
		_spawn_floor_centered(_effects["power"], _attacker, true, 3)
		var strike: Dictionary = _effects["strike_right" if _side == 1 else "strike_left"]
		var strike_x: int = (
			int(_attacker["centerX"]) - (int(strike["virtualWidth"]) if _side == 1 else 0)
		)
		var strike_y: int = (
			(
				int(_attacker["floorY"]) - int(_attacker["strikeOffsetY"])
				if _cls == 5
				else int(_defender["centerY"])
			)
			- (int(strike["virtualHeight"]) >> 1)
		)
		_spawn_triple_slash(strike, strike_x, strike_y, 300, _distance)


func _spawn_triple_slash(
	strike: Dictionary, base_x: int, base_y: int, period: int, vx: int
) -> void:
	var half_h: int = int(strike["virtualHeight"]) >> 1
	for index: int in range(3):
		var sx: int = base_x + (0 if index == 0 else (10 if _side == 1 else -10))
		var sy: int = base_y + (0 if index == 0 else (-half_h if index == 1 else half_h))
		var vy: int = 0 if index == 0 else (2 if index == 1 else -2)
		_spawn({"frames": [strike]}, Vector2i(sx, sy), true, 1, period, Vector2i(vx, vy))


func _trigger_magic_cast(motion: RefCounted) -> void:
	if not _magic or _effect_kind not in [3, 4, 5, 6, 7, 8]:
		return
	if motion.source_state != 3 or motion.source_step != 1:
		return
	var magic_key: String = (
		"fire" if _effect_kind in [3, 4] else ("wind" if _effect_kind in [5, 6] else "light")
	)
	var magic: Dictionary = _effects[magic_key]
	_orbit_center = Vector2i(
		int(_defender["centerX"]) - (int(magic["virtualWidth"]) >> 1),
		int(_defender["floorY"]) - int(magic["virtualHeight"])
	)
	if _effect_kind in [5, 6]:
		var x: int = (
			_orbit_center.x
			if _effect_kind == 5
			else int(_attacker["centerX"]) - (int(magic["virtualWidth"]) if _side == 1 else 0)
		)
		var count: int = (3 if _critical else 2) if _effect_kind == 5 else (6 if _critical else 3)
		for index: int in range(count):
			if index == 3:
				x += (int(magic["virtualWidth"]) >> 1) * (1 if _side == 1 else -1)
			_spawn(
				magic,
				Vector2i(x, _orbit_center.y - (index % 3) * (int(magic["virtualHeight"]) - 1)),
				true,
				-1
			)
			_sprites[-1]["wind_age"] = 0
			_wind_sprites.append(_sprites[-1])
	elif _effect_kind in [4, 8]:
		_orbit_center.y -= 5
		_orbit_radius = maxi(20, (int(_defender["frames"][0][0]) >> 1) - 5)
		for index: int in range(3):
			var angle: int = (
				(index * 120 + (210 if _effect_kind == 4 and not _critical else 0)) % 360
			)
			_spawn(magic, _orbit_position(angle), true, 3)
			_sprites[-1]["orbit_angle"] = angle
	elif _effect_kind == 3 and _critical:
		var spread: int = (int(_defender["frames"][0][0]) >> 1) - 5
		for x: int in [_orbit_center.x, _orbit_center.x + spread, _orbit_center.x - spread]:
			_spawn(
				magic,
				Vector2i(x - _distance, _orbit_center.y),
				true,
				-1,
				100,
				Vector2i(int(float(_distance) / 4.0), 0)
			)
			_sprites[-1]["critical_fire"] = x
	elif _effect_kind == 7 and _critical:
		_spawn(
			magic,
			Vector2i(_orbit_center.x - _distance, _orbit_center.y),
			true,
			-1,
			100,
			Vector2i(int(float(_distance) / 4.0), 0)
		)
		_sprites[-1]["critical_light"] = true
		_critical_light_sprite = _sprites[-1]
	else:
		_spawn(magic, _orbit_center, true, 3)


func _update_magic_active(motion: RefCounted) -> void:
	if not _magic or motion.source_state != 3 or motion.source_step <= 1:
		return
	var smoke_positions: Array[Vector2i] = []
	if not _wind_sprites.is_empty():
		_update_wind_sprites(smoke_positions)
	if not _critical_light_sprite.is_empty():
		var sprite: Dictionary = _critical_light_sprite
		if motion.source_step == 2:
			sprite["cycles"] = 4
		elif motion.source_step == 5:
			sprite["cycles"] = 2
			sprite["velocity"] = Vector2i.ZERO
		var half_w: int = int(_defender["frames"][0][0]) >> 1
		var x: int = _orbit_center.x + _rng.randi_range(-half_w, half_w)
		sprite["position"].x = x
		if motion.source_step % 2 == 0:
			smoke_positions.append(
				Vector2i(x, int(_defender["floorY"]) - int(_effects["smoke"]["virtualHeight"]))
			)
	for sprite: Dictionary in _sprites:
		if sprite.has("critical_fire") and motion.source_step == 5:
			sprite["position"].x = int(sprite["critical_fire"])
			sprite["velocity"] = Vector2i.ZERO
			sprite["cycles"] = 2
		if sprite.has("orbit_angle"):
			if _critical and motion.source_step == 2:
				sprite["cycles"] = 6
			sprite["position"] = _orbit_position(int(sprite["orbit_angle"]))
			if _effect_kind == 8 or _critical:
				sprite["orbit_angle"] = (int(sprite["orbit_angle"]) + 30) % 360
				if _effect_kind == 8 and motion.source_step % 6 == 0:
					smoke_positions.append(
						(
							sprite["position"]
							+ Vector2i(
								0,
								(
									int(sprite["definition"]["virtualHeight"])
									- int(_effects["smoke"]["virtualHeight"])
								)
							)
						)
					)
	if _critical and _effect_kind == 4 and motion.source_step == 22:
		(
			_sprites
			. append(
				{
					"beam": {"elapsed": 0, "duration": 500},
					"position": Vector2i(int(_defender["centerX"]), int(_attacker["floorY"])),
					"foreground": true,
					"instance": -1,
				}
			)
		)
	for at: Vector2i in smoke_positions:
		_spawn(_effects["smoke"], at, _effect_kind == 7, 1, 200, Vector2i(0, -1))


func _update_wind_sprites(smoke_positions: Array[Vector2i]) -> void:
	var delay: int = 1 if _effect_kind == 5 else 2
	var spread: int = mini(int(_defender["frames"][0][0]) >> 1, 15)
	var x: int = _orbit_center.x + _rng.randi_range(-spread, spread)
	for index: int in range(_wind_sprites.size()):
		var wind: Dictionary = _wind_sprites[index]
		if index == 3:
			x = _orbit_center.x + _rng.randi_range(-spread, spread)
		wind["wind_age"] += 1
		var jitter_x: int = 0 if index in [0, 3] else _rng.randi_range(-5, 5)
		if int(wind["wind_age"]) > delay:
			if _critical and _effect_kind == 6 and int(wind["wind_age"]) > delay + 18:
				continue
			if _critical and _effect_kind == 6 and int(wind["wind_age"]) == delay + 18:
				wind["velocity"].x = 8 if index >= 3 else -8
				if index == 0:
					var strike: Dictionary = _effects[
						"strike_right" if _side == 1 else "strike_left"
					]
					var wind_h: int = int(_effects["wind"]["virtualHeight"])
					var strike_pos := Vector2i(
						int(_defender["centerX"]) - (int(strike["virtualWidth"]) >> 1),
						int(_defender["floorY"]) - wind_h - (wind_h >> 1)
					)
					for vy: int in [0, 6, -6]:
						_spawn({"frames": [strike]}, strike_pos, true, 2, 100, Vector2i(0, vy))
			wind["position"].x = x + jitter_x
		else:
			if _effect_kind == 6:
				wind["position"].x += int(float(_distance) / 2.0)
				if index == 0:
					smoke_positions.append(
						(
							wind["position"]
							+ Vector2i(
								0,
								(
									int(_effects["wind"]["virtualHeight"])
									- int(_effects["smoke"]["virtualHeight"])
								)
							)
						)
					)
			if int(wind["wind_age"]) == delay:
				wind["cycles"] = 6 if _critical else 3


func _trigger_magic_specials_and_settle(motion: RefCounted) -> void:
	if not _magic:
		return
	if motion.source_state == 3:
		if _effect_kind == 11 and motion.source_step <= 10:
			var rx: int = int(_defender["centerX"]) + _rng.randi_range(-20, 20)
			var ry: int = int(_defender["centerY"]) + _rng.randi_range(-15, 15)
			_spawn({"frames": SceneEffects.cast_ring_frames()}, Vector2i(rx, ry - 12), true, 1, 50)
		elif _effect_kind == 12 and motion.source_step in [5, 7, 10]:
			var span: int = int(_defender["centerX"]) - int(_attacker["centerX"])
			var bx: int = int(_attacker["centerX"]) + int(float(span) / 2.0)
			if motion.source_step == 7:
				bx += int(float(span) / 4.0)
			elif motion.source_step == 10:
				bx += int(float(span) / 4.0) * 2
			var power: Dictionary = _effects["power"]
			_spawn(
				power,
				Vector2i(
					bx - (int(power["virtualWidth"]) >> 1),
					int(_attacker["floorY"]) - int(power["virtualHeight"])
				),
				true,
				3
			)
			(
				_sprites
				. append(
					{
						"beam": {"elapsed": 0, "duration": 200},
						"position": Vector2i(bx, int(_attacker["floorY"])),
						"foreground": true,
						"instance": -1,
					}
				)
			)
		elif _effect_kind == 12 and _hit and motion.source_step == 14:
			_spawn_center(_effects["bomb"], _defender, true, 1)
	if _hit and motion.settled and _effect_kind not in [11, 12]:
		if _effect_kind in [3, 4]:
			_spawn_center(_effects["bomb"], _defender, true, 1)
		var smoke: Dictionary = _effects["smoke"]
		_spawn(
			smoke,
			Vector2i(
				(
					int(_defender["centerX"])
					- ((int(smoke["virtualWidth"]) >> 1) if _effect_kind in [5, 6] else 0)
				),
				int(_defender["floorY"]) - int(smoke["virtualHeight"])
			),
			_effect_kind not in [5, 6],
			1,
			200,
			Vector2i(0, -1)
		)
		if _effect_kind in [5, 6]:
			_spawn_center(_effects["bomb"], _defender, false, 1)


func _trigger_thrown_and_impact(motion: RefCounted) -> void:
	if _magic:
		return
	if (
		not _critical
		and motion.source_state == 3
		and motion.source_step == 0
		and _cls == 0
		and not _thrown
	):
		_spawn_floor_centered(_effects["smoke"], _attacker, false, 1, 200, Vector2i(0, -1))
	if _thrown and motion.source_state == 3:
		if motion.source_step == 0:
			var px: int = (
				int(_defender["centerX"])
				+ (38 - int(_projectile["virtualWidth"]) if _side == 1 else -38)
			)
			var py: int = int(_defender["centerY"]) - 35
			if _lance:
				px = (
					int(_defender["centerX"])
					+ (30 - int(_projectile["virtualWidth"]) if _side == 1 else -30)
				)
				py = int(_defender["centerY"]) - (int(_projectile["virtualHeight"]) >> 1)
			_spawn({"frames": [_projectile]}, Vector2i(px, py), false, 6 if _lance else 1, 50)
		elif motion.source_step == 5 and not _lance:
			_spawn(
				{"frames": [_projectile]},
				Vector2i(
					int(_defender["centerX"]) - (int(_projectile["virtualWidth"]) >> 1),
					int(_defender["centerY"]) - 12
				),
				false,
				1,
				50
			)
	if (
		motion.source_state == 3
		and (
			(motion.source_step == 0 and _cls == 5 and not _critical)
			or (motion.source_step == 1 and _thrown and _hit)
		)
	):
		var strike: Dictionary = _effects["strike_right" if _side == 1 else "strike_left"]
		var sx: int = int(_attacker["centerX"]) + (_distance if _thrown else 0)
		var sy: int = (
			(
				int(_defender["floorY"]) - int(_attacker["strikeOffsetY"])
				if int(_attacker["strikeOffsetY"]) != 0
				else int(_defender["centerY"])
			)
			if _thrown
			else int(_attacker["floorY"]) - int(_attacker["strikeOffsetY"])
		)
		_spawn(
			{"frames": [strike]},
			Vector2i(
				sx - (int(strike["virtualWidth"]) if _side == 1 else 0),
				sy - (int(strike["virtualHeight"]) >> 1)
			),
			true,
			1,
			100 if _thrown else 300,
			Vector2i(0 if _thrown else _distance, 0)
		)
	if _hit and _cls == 7 and motion.source_state == 3 and motion.source_step == 0:
		_spawn_defender_floor(_effects["power"], true, 3)
	if _hit and motion.impact_started:
		var bomb: Dictionary = _effects["bomb"]
		var target_y: int = (
			int(_defender["floorY"]) - int(_attacker["strikeOffsetY"])
			if int(_attacker["strikeOffsetY"]) != 0
			else int(_defender["centerY"])
		)
		_spawn(
			bomb,
			Vector2i(
				int(_defender["centerX"]) - (int(bomb["virtualWidth"]) >> 1),
				target_y - (int(bomb["virtualHeight"]) >> 1)
			),
			false,
			1
		)
		if _cls in [2, 6] and not _thrown:
			_spawn_floor_centered(_effects["power"], _defender, true, 3)
		if _critical:
			(
				_sprites
				. append(
					{
						"particles": SceneEffects.CriticalSparks.new(_rng),
						"position": Vector2i(int(_defender["centerX"]), int(_defender["centerY"])),
						"foreground": true,
						"instance": -1,
					}
				)
			)


func _rebuild_layers() -> void:
	layers.clear()
	for foreground: bool in [false, true]:
		for sprite: Dictionary in _sprites:
			if sprite["foreground"] != foreground:
				continue
			if sprite.has("beam") or sprite.has("particles"):
				if sprite["instance"] < 0:
					sprite["instance"] = _next_id
					_next_id += 1
				var entry := {
					"position": sprite["position"],
					"instance": sprite["instance"],
					"foreground": foreground,
				}
				if sprite.has("beam"):
					entry["beam"] = sprite["beam"]
				else:
					entry["particles"] = sprite["particles"]
				layers.append(entry)
				continue
			var frame_def: Dictionary = sprite["definition"]["frames"][sprite["frame"]]
			var draw_at: Vector2i = (
				sprite["position"] + Vector2i(int(frame_def["offsetX"]), int(frame_def["offsetY"]))
			)
			if (
				bool(frame_def.get("empty", false))
				or draw_at.x >= 240
				or draw_at.y >= 320
				or draw_at.x + int(frame_def["width"]) <= 0
				or draw_at.y + int(frame_def["height"]) <= 0
			):
				continue
			if sprite["instance"] < 0:
				sprite["instance"] = _next_id
				_next_id += 1
			(
				layers
				. append(
					{
						"texture": frame_def["texture"],
						"position": draw_at,
						"instance": sprite["instance"],
						"foreground": foreground,
					}
				)
			)


func _spawn_center(
	definition: Dictionary, target: Dictionary, foreground: bool, cycles: int
) -> void:
	_spawn(
		definition,
		Vector2i(
			int(target["centerX"]) - (int(definition["virtualWidth"]) >> 1),
			int(target["centerY"]) - (int(definition["virtualHeight"]) >> 1)
		),
		foreground,
		cycles
	)


func _spawn_floor_centered(
	definition: Dictionary,
	target: Dictionary,
	foreground: bool,
	cycles: int,
	period: int = 100,
	velocity: Vector2i = Vector2i.ZERO
) -> void:
	_spawn(
		definition,
		Vector2i(
			int(target["centerX"]) - (int(definition["virtualWidth"]) >> 1),
			int(target["floorY"]) - int(definition["virtualHeight"])
		),
		foreground,
		cycles,
		period,
		velocity
	)


func _spawn_defender_floor(definition: Dictionary, foreground: bool, cycles: int) -> void:
	_spawn(
		definition,
		Vector2i(
			int(_defender["centerX"]) - (int(definition["virtualWidth"]) >> 1),
			int(_attacker["floorY"]) - int(definition["virtualHeight"])
		),
		foreground,
		cycles
	)


func _spawn(
	definition: Dictionary,
	position: Vector2i,
	foreground: bool,
	cycles: int,
	period: int = 100,
	velocity: Vector2i = Vector2i.ZERO
) -> void:
	(
		_sprites
		. append(
			{
				"definition": definition,
				"position": position,
				"velocity": velocity,
				"foreground": foreground,
				"instance": -1,
				"frame": 0,
				"elapsed": 0,
				"period": period,
				"cycles": cycles,
			}
		)
	)


func _orbit_position(angle: int) -> Vector2i:
	var index: int = angle / 30
	var ox: int = (_orbit_radius * SIN_30[(index + 3) % 12]) >> 10
	var oy: int = int(float(_orbit_radius * SIN_30[index]) / 3.0) >> 10
	return _orbit_center + Vector2i(ox, oy)
