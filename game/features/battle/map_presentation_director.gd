# 地图级演出统一导演（合并原 retirement_player / retirement_timeline / teleport_player /
# teleport_timeline / map_attack_player / map_attack_timeline 与通用 24px 像素光环绘制）。
# 变更动机：统一单一 65ms 脏 tick 时钟（仅在 tick 推进或震动时重绘），消除 3 套重复光环与 6 个碎片文件。
extends Control

signal retirement_completed
signal teleport_completed
signal map_attack_completed

const Constants = preload("res://core/domain_constants.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")

const LOGIC_UNITS: int = 50
const RETIRE_FRAME_UNITS: int = 100
const RETIRE_GATE_TICKS: int = 7
const TELEPORT_GATE_TICKS: int = 10

var _content: Dictionary = {}
var _map: Control
var _hud: Control
var _tick_seconds: float = 0.065
var _content_area: Rect2 = Rect2()
var _textures: Dictionary = {}
var _visual_rng := RandomNumberGenerator.new()

# 退场 / 复活爆点烟雾状态
var _retire_playing: bool = false
var _retire_gate_model: RefCounted = null
var _retire_active: Array[Dictionary] = []
var _revival_unit: Dictionary = {}
var _revival_actors: Array = []

# 传送光环状态
var _teleport_playing: bool = false
var _teleport_tick: int = 0
var _teleport_phase: int = -1
var _teleport_elapsed: float = 0.0
var _teleport_cell := Vector2i.ZERO

# 地图范围魔法状态
var _map_attack_playing: bool = false
var _map_attack_model: RefCounted = null
var _map_attack_effect: Dictionary = {}
var _map_attack_result: Dictionary = {}
var _map_attack_actors: Array = []
var _map_attack_final: Array = []
var _map_attack_elapsed: float = 0.0


# 静态复用入口：在指定画布上按原画 24px 比例绘制治疗/传送/登场通用光环。
static func draw_aura(
	canvas: CanvasItem, center: Vector2, zoom: float, phase: int, inner_color: Color
) -> void:
	if phase < 0:
		return
	var outer: Color = Color.CYAN
	if phase < 2:
		var radius: float = 5.0 if phase == 0 else 10.0
		canvas.draw_circle(center, radius * zoom, outer)
		canvas.draw_circle(center, (radius - 2.0) * zoom, inner_color)
	else:
		canvas.draw_arc(center, 12.0 * zoom, 0.0, TAU, 48, outer, zoom)
		canvas.draw_arc(center, 11.0 * zoom, 0.0, TAU, 48, outer, zoom)


# 绑定当前关卡数据、地图画布与底部 HUD（支持换关原地重绑，保留已加载缓存）。
func setup(
	content: Dictionary, tactical_map: Control, hud: Control, _shared_assets: RefCounted = null
) -> void:
	_content = content
	_map = tactical_map
	_hud = hud
	_tick_seconds = float(content["timing"]["tickMillis"]) / 1000.0
	_retire_playing = false
	_retire_gate_model = null
	_retire_active.clear()
	_revival_unit.clear()
	_revival_actors.clear()
	_teleport_playing = false
	_map_attack_playing = false
	_map_attack_model = null
	_visual_rng.randomize()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	set_process(false)
	hide()


# 设置当前安全叠加区域（裁剪范围魔法与退场特效边界）。
func set_content_area(area: Rect2) -> void:
	if _content_area != area:
		_content_area = area
		if visible:
			queue_redraw()


# 当前是否正在播放阻塞地图交互的地图范围魔法演出。
func is_blocking_input() -> bool:
	return _map_attack_playing


# 地图范围魔法播放期间吞掉键盘输入，防止误触发底层地图操作。
func handle_key(event: InputEventKey) -> bool:
	return _map_attack_playing and event.pressed


# 地图范围魔法播放期间忽略滚轮输入。
func handle_wheel(_direction: int) -> void:
	pass


# 地图范围魔法播放期间屏蔽返回键中断。
func go_back() -> void:
	pass


# 预加载地图魔法所需的精灵帧贴图，确保领域提交前资源就绪。
func preload_map_effect(preview: Dictionary) -> Dictionary:
	var reference: Variant = preview.get("mapEffect")
	var effects: Dictionary = _content.get("mapEffects", {})
	if not reference is String or not effects.get(reference) is Dictionary:
		return {"ok": false, "error": "MISSING_MAP_EFFECT"}
	var effect: Dictionary = effects[reference]
	if effect["kind"] == "sprite":
		for frame_def: Dictionary in effect["sprite"]["frames"]:
			var path: String = str(frame_def["texture"])
			if not _textures.has(path):
				var tex: Variant = load(path)
				if not tex is Texture2D:
					return {"ok": false, "error": "UNREADABLE_MAP_EFFECT_TEXTURE", "path": path}
				_textures[path] = tex
	return {"ok": true}


# 播放战败单位的地图退场爆点与烟雾演出，直至对话放行门限到达。
func play_retirement(unit: Dictionary) -> Dictionary:
	return await _play_retirement_or_revival(unit, {})


# 播放复活饰品触发时的原地烟雾与 HP 恢复演出。
func play_revival(unit: Dictionary, revival: Dictionary) -> Dictionary:
	return await _play_retirement_or_revival(unit, revival)


# 播放传送之杖落点瞬移光环演出。
func play_teleport(result: Dictionary) -> Dictionary:
	if _teleport_playing or result.get("kind") != "teleport":
		return {"ok": false, "error": "INVALID_TELEPORT_PRESENTATION"}
	_teleport_cell = Vector2i(result["to"])
	var actors: Array = _map.content.get("units", []).duplicate(true)
	var found: bool = false
	for actor: Dictionary in actors:
		if int(actor["id"]) == int(result["target"]):
			actor["x"] = _teleport_cell.x
			actor["y"] = _teleport_cell.y
			found = true
	if not found:
		return {"ok": false, "error": "MISSING_TELEPORT_TARGET"}
	_map.set_units(actors)
	_teleport_tick = 0
	_teleport_phase = 0
	_teleport_elapsed = 0.0
	_teleport_playing = true
	_ensure_active()
	await teleport_completed
	return {"ok": true}


# 播放地图范围魔法演出（逐目标聚焦、精灵/震屏闪光、伤害数字与倒下清理）。
func play_map_attack(result: Dictionary, final_actors: Array) -> Dictionary:
	var loaded: Dictionary = preload_map_effect(result)
	if not loaded["ok"]:
		return loaded
	_map_attack_result = result
	_map_attack_effect = _content["mapEffects"][result["mapEffect"]]
	_map_attack_final = final_actors.duplicate(true)
	_map_attack_actors = (
		result["preCombatUnits"].duplicate(true)
		if result.has("preCombatUnits")
		else final_actors.duplicate(true)
	)
	_map_attack_model = _MapAttackTimeline.new(result, _map_attack_effect)
	if _map_attack_model.finished:
		return {"ok": false, "error": "EMPTY_MAP_ATTACK_HITS"}
	_map_attack_elapsed = 0.0
	_map_attack_playing = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	_map.set_units(_map_attack_actors)
	_ensure_active()
	await map_attack_completed
	return {"ok": true}


func _play_retirement_or_revival(unit: Dictionary, revival: Dictionary) -> Dictionary:
	if _retire_playing:
		return {"ok": false, "error": "RETIREMENT_ALREADY_PLAYING"}
	var effects: Variant = _content.get("battleArt", {}).get("effects")
	if not effects is Dictionary or not effects.has("bomb") or not effects.has("smoke"):
		return {"ok": false, "error": "MISSING_RETIREMENT_EFFECTS"}
	for kind: String in ["bomb", "smoke"]:
		for frame_def: Dictionary in effects[kind]["frames"]:
			var path: String = str(frame_def["texture"])
			if not _textures.has(path):
				_textures[path] = load(path)
	if (
		not SchemaChecks.is_int(unit.get("id"))
		or not SchemaChecks.is_int(unit.get("x"))
		or not SchemaChecks.is_int(unit.get("y"))
	):
		return {"ok": false, "error": "INVALID_RETIREMENT_UNIT"}
	_revival_unit = unit.duplicate(true) if not revival.is_empty() else {}
	var actors: Array = _map.content.get("units", []).duplicate(true)
	var found: bool = false
	for actor: Dictionary in actors:
		if int(actor["id"]) == int(unit["id"]):
			actor["visible"] = not revival.is_empty()
			if not revival.is_empty():
				actor["hp"] = int(revival["hpBefore"])
			found = true
	if not found:
		return {"ok": false, "error": "MISSING_RETIREMENT_TARGET"}
	_revival_actors = actors
	_map.set_units(actors)
	_retire_gate_model = _RetirementTimeline.new(unit, effects)
	_retire_active.append({"timeline": _retire_gate_model, "elapsed": 0.0})
	_retire_playing = true
	_ensure_active()
	await retirement_completed
	return {"ok": true}


func _ensure_active() -> void:
	show()
	set_process(true)
	queue_redraw()


func _process(delta: float) -> void:
	var dirty: bool = false
	if not _retire_active.is_empty():
		dirty = _step_retirements(delta) or dirty
	if _teleport_playing:
		dirty = _step_teleport(delta) or dirty
	if _map_attack_playing:
		dirty = _step_map_attack(delta) or dirty
	if dirty:
		queue_redraw()
	if _retire_active.is_empty() and not _teleport_playing and not _map_attack_playing:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_process(false)
		hide()


func _step_retirements(delta: float) -> bool:
	var stepped: bool = false
	for index: int in range(_retire_active.size() - 1, -1, -1):
		var state: Dictionary = _retire_active[index]
		var timeline: RefCounted = state["timeline"]
		state["elapsed"] += delta
		while state["elapsed"] >= _tick_seconds and not timeline.finished:
			state["elapsed"] -= _tick_seconds
			timeline.advance()
			stepped = true
		if timeline.finished:
			_retire_active.remove_at(index)
			stepped = true
	if _retire_playing and _retire_gate_model != null and _retire_gate_model.gate_open:
		if not _revival_unit.is_empty():
			for actor: Dictionary in _revival_actors:
				if int(actor["id"]) == int(_revival_unit["id"]):
					actor.merge(_revival_unit, true)
			_map.set_units(_revival_actors)
			_revival_unit.clear()
			_revival_actors = []
		_retire_playing = false
		retirement_completed.emit()
	return stepped


func _step_teleport(delta: float) -> bool:
	var stepped: bool = false
	_teleport_elapsed += delta
	while _teleport_elapsed >= _tick_seconds and _teleport_playing:
		_teleport_elapsed -= _tick_seconds
		_teleport_tick += 1
		_teleport_phase = floori(float(_teleport_tick) / 2.0) if _teleport_tick < 6 else -1
		stepped = true
		if _teleport_tick >= TELEPORT_GATE_TICKS:
			_teleport_playing = false
			teleport_completed.emit()
	return stepped


func _step_map_attack(delta: float) -> bool:
	var stepped: bool = false
	_map_attack_elapsed += delta
	while _map_attack_elapsed >= _tick_seconds and _map_attack_playing:
		_map_attack_elapsed -= _tick_seconds
		_map_attack_model.advance()
		stepped = true
		if _map_attack_model.finished:
			_map_attack_playing = false
			mouse_filter = Control.MOUSE_FILTER_IGNORE
			_map.presentation_offset = Vector2.ZERO
			_map.set_units(_map_attack_final)
			_map.queue_redraw()
			map_attack_completed.emit()
			return true
		_refresh_map_attack_display()
	if _map_attack_playing and stepped:
		if _map_attack_model.shaking():
			var mod_x: int = int(_map_attack_effect["shakeModuli"][0])
			var mod_y: int = int(_map_attack_effect["shakeModuli"][1])
			_map.presentation_offset = Vector2(
				_visual_rng.randi_range(-(mod_x - 1), mod_x - 1),
				_visual_rng.randi_range(-(mod_y - 1), mod_y - 1)
			)
		else:
			_map.presentation_offset = Vector2.ZERO
		_map.queue_redraw()
	return stepped


func _refresh_map_attack_display() -> void:
	var current: Dictionary = _map_attack_model.current_hit()
	if current.is_empty():
		return
	var target: int = int(current["target"])
	for actor: Dictionary in _map_attack_actors:
		var id: int = int(actor["id"])
		if _map_attack_model.hp.has(id):
			actor["hp"] = _map_attack_model.hp[id]
		if _map_attack_model.hidden.has(id):
			actor["visible"] = false
		if id == target:
			var cell := Vector2i(int(actor["x"]), int(actor["y"]))
			if _map_attack_model.phase == "camera":
				_map.view.focus_cell(cell)
				_map.selected = cell
				_map.view_changed.emit()
			_hud.present(cell, actor)
	_map.set_units(_map_attack_actors)


func _draw() -> void:
	if _map == null:
		return
	var map_to_local: Transform2D = (
		get_global_transform().affine_inverse() * _map.get_global_transform()
	)
	var clip: Rect2 = map_to_local * _map.content_rect()
	if _content_area.has_area():
		clip = clip.intersection(_content_area)
	if not clip.has_area():
		return
	var zoom: float = _map.view.zoom
	if not _retire_active.is_empty():
		_draw_retirements(map_to_local, clip, zoom)
	if _teleport_playing and _teleport_phase >= 0:
		var center: Vector2 = (
			map_to_local * _map.view.screen_at(Vector2(_teleport_cell) + Vector2(0.5, 0.5))
		)
		draw_aura(self, center, zoom, _teleport_phase, PixelTokens.TEXT_GOLD)
	if _map_attack_playing:
		_draw_map_attack(map_to_local, clip, zoom)


func _draw_retirements(map_to_local: Transform2D, clip: Rect2, zoom: float) -> void:
	var effects: Dictionary = _content["battleArt"]["effects"]
	for state: Dictionary in _retire_active:
		var timeline: RefCounted = state["timeline"]
		for kind: String in ["bomb", "smoke"]:
			var idx: int = timeline.effect_frame(kind)
			if idx < 0:
				continue
			var frame_def: Dictionary = effects[kind]["frames"][idx]
			var tex: Texture2D = _textures.get(str(frame_def["texture"]))
			if tex == null:
				continue
			var anchor: Vector2 = timeline.effect_anchor(kind)
			var point: Vector2 = _map.view.screen_at(anchor / float(Constants.TILE_PIXELS))
			point += (
				(Vector2(frame_def["offsetX"], frame_def["offsetY"]) + _map.presentation_offset)
				* zoom
			)
			var dest: Rect2 = map_to_local * Rect2(point, tex.get_size() * zoom)
			var visible_rect: Rect2 = dest.intersection(clip)
			if visible_rect.has_area():
				var ratio: Vector2 = tex.get_size() / dest.size
				var src := Rect2(
					(visible_rect.position - dest.position) * ratio, visible_rect.size * ratio
				)
				draw_texture_rect_region(tex, visible_rect, src)


func _draw_map_attack(map_to_local: Transform2D, clip: Rect2, zoom: float) -> void:
	if _map_attack_effect["kind"] == "sprite":
		var idx: int = _map_attack_model.effect_frame()
		if idx >= 0:
			var sprite: Dictionary = _map_attack_effect["sprite"]
			var frame_def: Dictionary = sprite["frames"][idx]
			var tex: Texture2D = _textures.get(str(frame_def["texture"]))
			if tex != null:
				for actor: Dictionary in _map_attack_result["participants"]:
					if int(actor["id"]) not in _map_attack_result["targetIds"]:
						continue
					var anchor := Vector2(
						(
							int(_map_attack_effect["unitOffset"][0])
							- int(float(sprite["virtualWidth"]) * 0.5)
						),
						float(_map_attack_effect["unitOffset"][1]) - float(sprite["virtualHeight"])
					)
					var origin: Vector2 = _map.view.screen_at(
						Vector2(int(actor["x"]), int(actor["y"]))
					)
					origin += (anchor + Vector2(frame_def["offsetX"], frame_def["offsetY"])) * zoom
					if _map_attack_model.tick < int(_map_attack_effect["shakeUpdates"]):
						origin += (
							Vector2(
								_visual_rng.randi_range(
									int(_map_attack_effect["jitterRangeX"][0]),
									int(_map_attack_effect["jitterRangeX"][1])
								),
								_visual_rng.randi_range(
									int(_map_attack_effect["jitterRangeY"][0]),
									int(_map_attack_effect["jitterRangeY"][1])
								)
							)
							* zoom
						)
					var dest: Rect2 = map_to_local * Rect2(origin, tex.get_size() * zoom)
					var visible_rect: Rect2 = dest.intersection(clip)
					if visible_rect.has_area():
						var ratio: Vector2 = tex.get_size() / dest.size
						var src := Rect2(
							(visible_rect.position - dest.position) * ratio,
							visible_rect.size * ratio
						)
						draw_texture_rect_region(tex, visible_rect, src)
	if _map_attack_model.flashing():
		draw_rect(clip, Color.hex((int(_map_attack_effect["flashColor"]) << 8) | 255))
	if _map_attack_model.impact:
		var hit: Dictionary = _map_attack_model.current_hit()
		for actor: Dictionary in _map_attack_actors:
			if int(actor["id"]) != int(hit["target"]):
				continue
			var point: Vector2 = (
				map_to_local
				* _map.view.screen_at(Vector2(float(actor["x"]) + 0.5, float(actor["y"])))
			)
			var text: String = str(int(hit["damage"])) if bool(hit["hit"]) else "MISS"
			var font_sz: int = clampi(roundi(10.0 * zoom), 20, 36)
			var width: float = PixelTheme.FONT.get_string_size(text, 0, -1, font_sz).x
			point.x = clampf(
				point.x - width * 0.5, clip.position.x, maxf(clip.position.x, clip.end.x - width)
			)
			point.y = clampf(point.y, clip.position.y + font_sz, clip.end.y)
			draw_string(
				PixelTheme.FONT,
				point + Vector2(1.0, 1.0),
				text,
				0,
				-1,
				font_sz,
				PixelTokens.TEXT_SHADOW
			)
			draw_string(
				PixelTheme.FONT,
				point,
				text,
				0,
				-1,
				font_sz,
				PixelTokens.TEXT_PRIMARY if bool(hit["hit"]) else PixelTokens.TEXT_GOLD
			)


class _RetirementTimeline:
	extends RefCounted

	var tick: int = 0
	var gate_open: bool = false
	var finished: bool = false
	var _origin: Vector2
	var _effects: Dictionary

	func _init(unit: Dictionary, effects: Dictionary) -> void:
		_origin = Vector2(int(unit["x"]), int(unit["y"])) * float(Constants.TILE_PIXELS)
		_effects = effects

	func advance() -> void:
		if finished:
			return
		tick += 1
		gate_open = tick >= RETIRE_GATE_TICKS
		finished = gate_open and effect_frame("bomb") < 0 and effect_frame("smoke") < 0

	func effect_frame(kind: String) -> int:
		var idx: int = floori(float(tick * LOGIC_UNITS) / float(RETIRE_FRAME_UNITS))
		return idx if idx < _effects[kind]["frames"].size() else -1

	func effect_anchor(kind: String) -> Vector2:
		if kind == "bomb":
			var sprite: Dictionary = _effects[kind]
			return (
				_origin
				+ Vector2(
					12.0 - floorf(float(sprite["virtualWidth"]) * 0.5),
					12.0 - floorf(float(sprite["virtualHeight"]) * 0.5)
				)
			)
		return _origin + Vector2(0.0, float(-tick))


class _MapAttackTimeline:
	extends RefCounted

	var tick: int = 0
	var target_index: int = 0
	var phase: String = "focus"
	var finished: bool = false
	var hp: Dictionary = {}
	var hidden: Dictionary = {}
	var impact: bool = false
	var _hits: Array
	var _effect: Dictionary
	var _updates: Array
	var _has_updates: bool
	var _revival_ids: Array[int] = []
	var _elapsed_units: int = 0

	func _init(result: Dictionary, effect: Dictionary) -> void:
		_hits = result["hits"]
		_effect = effect
		_has_updates = result.has("updates")
		_updates = result.get("updates", [])
		for revival: Dictionary in result.get("revivals", []):
			_revival_ids.append(int(revival["unit"]))
		finished = _hits.is_empty()
		for hit: Dictionary in _hits:
			hp[int(hit["target"])] = int(hit["hpBefore"])

	func advance(camera_ready: bool = true) -> void:
		if finished:
			return
		tick += 1
		_elapsed_units += int(_effect["logicalTickUnits"])
		match phase:
			"focus":
				phase = "camera"
			"camera":
				if camera_ready:
					phase = "hold"
					_elapsed_units = 0
			"hold":
				if _elapsed_units >= (600 if target_index == 0 else 300):
					var hit: Dictionary = current_hit()
					hp[int(hit["target"])] = int(hit["hpAfter"])
					impact = true
					phase = "impact"
					_elapsed_units = 0
			"impact":
				if _elapsed_units >= 150:
					var id: int = int(current_hit()["target"])
					if _has_updates:
						for update: Dictionary in _updates:
							if int(update["triggerUnitId"]) != id:
								continue
							for unit: Dictionary in update["units"]:
								var uid: int = int(unit["unitId"])
								if uid in _revival_ids:
									hidden[uid] = true
								else:
									hp[uid] = int(unit["hp"])
									if not bool(unit["visible"]):
										hidden[uid] = true
					elif int(hp[id]) <= 0:
						hidden[id] = true
					impact = false
					phase = "tail"
					_elapsed_units = 0
			"tail":
				if _elapsed_units >= 550:
					phase = "next"
			"next":
				target_index += 1
				finished = target_index >= _hits.size()
				if not finished:
					phase = "focus"
					_elapsed_units = 0

	func current_hit() -> Dictionary:
		return {} if finished else _hits[target_index]

	func effect_frame() -> int:
		if _effect["kind"] != "sprite":
			return -1
		var elapsed: int = tick * int(_effect["logicalTickUnits"])
		var sequence: Array = _effect["sequence"]
		var step: int = int(float(elapsed) / float(_effect["stepUnits"]))
		if step >= sequence.size() * int(_effect["cycles"]):
			return -1
		return int(sequence[step % sequence.size()])

	func shaking() -> bool:
		return (
			_effect["kind"] == "shake"
			and tick * int(_effect["logicalTickUnits"]) < int(_effect["durationUnits"])
		)

	func flashing() -> bool:
		if _effect["kind"] != "shake":
			return false
		var remaining: int = int(_effect["flashUpdates"]) - tick
		return remaining > 0 and (remaining % 2 == 0) == bool(_effect["flashOnEven"])
