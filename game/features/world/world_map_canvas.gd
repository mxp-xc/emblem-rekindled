# 世界大地图纯画布与视口手势子控件（节点名固定为 WorldMap，供 WorldMapScreen 组合）。
# 负责世界背景、路线折线、据点标记脉冲、领队与遭遇战精灵帧渲染、新据点解锁光环
# 以及 ViewportCamera 缩放、平移与点选坐标换算。
extends Control

const Constants = preload("res://core/domain_constants.gd")
const ViewportCamera = preload("res://core/viewport_camera.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

var camera: ViewportCamera = ViewportCamera.new()
var visible_nodes: Array[int] = []
var current_node_id: int = 0
var next_node_id: int = -1
var reveal_node_id: int = 0
var selected_node_id: int = 0
var world_active: bool = false
var world_ready: bool = false
var actor_frame: int = 0
var encounter_frame: int = 0
var unlock_phase: int = -1
var travel_pos := Vector2(-1.0, -1.0)
var world_encounter: Variant = null

var _content: Dictionary = {}
var _base_dir: String = ""
var _background: Texture2D
var _finger: Texture2D
var _markers: Array[Texture2D] = []
var _actor_frames: Array[Dictionary] = []
var _encounter_frames: Array[Dictionary] = []
var _last_rect: Rect2 = Rect2()
var _touches: Dictionary = {}


func _init() -> void:
	name = "WorldMap"
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST


# 绑定当前章节的世界地图背景、据点图标、手指光标与领队待机动画帧，返回领队帧步进秒数。
func bind_assets(content: Dictionary, assets: UiAssets, res_dir: String, base_dir: String) -> float:
	_content = content
	_base_dir = base_dir
	_finger = assets.texture("finger")
	_markers.clear()
	for key: String in ["b0", "b1"]:
		var tex: Texture2D = assets.story_image(key)
		if tex != null:
			_markers.append(tex)
	var world_data: Variant = content.get("story", {}).get("world", {})
	if world_data is Dictionary:
		_background = _load_tex(res_dir, str(world_data.get("texture", "")))
	var units_anim: Variant = content.get("mapAnimations", {}).get("units", {})
	var leader_id: String = str(
		int(content.get("rules", {}).get("chapterRules", {}).get("worldLeaderUnitId", 0))
	)
	var step_sec: float = 0.39
	if units_anim is Dictionary and units_anim.get(leader_id) is Dictionary:
		var leader_def: Dictionary = units_anim[leader_id]
		_actor_frames = _bind_animation_frames(leader_def)
		step_sec = float(leader_def.get("idleStepSeconds", 0.39))
	return step_sec


# 绑定外部注入的遭遇战敌人待机动画帧。
func bind_encounter(marker: Variant, animation_def: Dictionary = {}) -> void:
	world_encounter = marker.duplicate(true) if marker is Dictionary else null
	if world_encounter is Dictionary and not animation_def.is_empty():
		_encounter_frames = _bind_animation_frames(animation_def)
	else:
		_encounter_frames.clear()
	queue_redraw()


# 返回当前领队待机帧总数。
func actor_frame_count() -> int:
	return _actor_frames.size()


# 返回当前遭遇战敌人待机帧总数。
func encounter_frame_count() -> int:
	return _encounter_frames.size()


# 清空进行中的指针与多指触控状态。
func cancel_pointer() -> void:
	camera.cancel_pointer()
	_touches.clear()


# 按最新画布矩形与安全区比例配置世界地图相机（仅在矩形变化或显式强制时重算）。
func configure_view(safe_area: Rect2, parent_size: Vector2, force: bool = false) -> void:
	var current_rect := Rect2(position, size)
	if not force and _last_rect == current_rect:
		return
	if _content.is_empty() or size.x <= 0.0:
		return
	cancel_pointer()
	var factor: float = minf(
		safe_area.size.x / PixelTokens.NATIVE_WIDTH, safe_area.size.y / PixelTokens.NATIVE_HEIGHT
	)
	var world_data: Dictionary = _content["story"]["world"]
	camera.zoom = maxf(factor, size.y / 275.0)
	camera.configure(
		Vector2i(int(world_data["width"]), int(world_data["height"])), size, position, parent_size
	)
	var nodes: Array = world_data.get("nodes", [])
	if selected_node_id >= 0 and selected_node_id < nodes.size():
		var pos: Array = nodes[selected_node_id]["position"]
		camera.focus_cell(Vector2i(int(pos[0]), int(pos[1])))
	elif not nodes.is_empty():
		var pos: Array = nodes[0]["position"]
		camera.focus_cell(Vector2i(int(pos[0]), int(pos[1])))
	_last_rect = current_rect
	queue_redraw()


# 返回所有可见据点的屏幕像素中心点快照（供 AppShell.diagnostic_snapshot 采样）。
func diagnostic_nodes() -> Array:
	var result: Array = []
	if not world_active:
		return result
	var nodes: Array = _content.get("story", {}).get("world", {}).get("nodes", [])
	for id: int in visible_nodes:
		if id >= 0 and id < nodes.size():
			var cell: Array = nodes[id]["position"]
			var pt: Vector2 = camera.screen_at(Vector2(float(cell[0]) + 0.5, float(cell[1]) + 0.5))
			result.append({"id": id, "screen": [pt.x, pt.y]})
	return result


# 处理地图拖拽、缩放与单击点选，若单击命中棋盘格则返回对应坐标，否则返回 Vector2i(-1, -1)。
func handle_pointer(event: InputEvent) -> Vector2i:
	var is_touch: bool = event is InputEventScreenTouch
	var is_click: bool = event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT
	var prev_center: Vector2 = camera.center
	var bounds := Rect2(camera.viewport_origin, camera.viewport_size)
	var picked := Vector2i(-1, -1)
	if is_click or is_touch:
		var ptr: int = event.index if is_touch else 1000
		if event.pressed and not event.canceled and bounds.has_point(event.position):
			if is_touch:
				_touches[ptr] = event.position
			if not is_touch or _touches.size() == 1:
				camera.begin_pointer(event.position, ptr)
			else:
				camera.cancel_pointer()
		elif not event.pressed:
			if is_touch:
				_touches.erase(ptr)
			if event.canceled:
				camera.cancel_pointer()
			else:
				picked = camera.end_pointer(event.position, ptr)
	elif event is InputEventMouseMotion:
		camera.drag_pointer(event.position, 1000)
	elif event is InputEventScreenDrag:
		camera.drag_pointer(event.position, event.index)
	if not camera.center.is_equal_approx(prev_center):
		queue_redraw()
	return picked


# 计算指定据点在画布局部坐标系下的左上角位置。
func node_origin(id: int) -> Vector2:
	var cell: Array = _content["story"]["world"]["nodes"][id]["position"]
	return camera.screen_at(Vector2(float(cell[0]), float(cell[1]))) - position


func _draw() -> void:
	if _background == null or _content.is_empty():
		return
	var zoom: float = camera.zoom
	var bg_pos: Vector2 = camera.screen_at(Vector2.ZERO) - position
	draw_texture_rect(_background, Rect2(bg_pos, _background.get_size() * zoom), false)
	var half_tile := Vector2(12.0, 12.0) * zoom
	for idx: int in range(1, visible_nodes.size()):
		var p0: Vector2 = node_origin(visible_nodes[idx - 1]) + half_tile
		var p1: Vector2 = node_origin(visible_nodes[idx]) + half_tile
		draw_line(p0, p1, PixelTokens.BORDER_OUTER, maxf(3.0, zoom * 2.2))
		draw_line(p0, p1, PixelTokens.TEXT_GOLD, maxf(1.0, zoom * 1.1))
	var nodes: Array = _content["story"]["world"]["nodes"]
	for id: int in visible_nodes:
		var center: Vector2 = node_origin(id) + half_tile
		if id == next_node_id:
			var pulse_r: float = (10.5 if actor_frame % 2 == 0 else 8.5) * zoom
			draw_arc(center, pulse_r, 0.0, TAU, 32, PixelTokens.TEXT_FOCUS, maxf(1.5, zoom))
		elif id == current_node_id:
			draw_arc(center, 8.0 * zoom, 0.0, TAU, 32, PixelTokens.FACTION_PLAYER, maxf(1.5, zoom))
		var mid: int = int(nodes[id]["markerId"])
		if mid < 0 or mid >= _markers.size():
			draw_circle(center, 4.0 * zoom, PixelTokens.BORDER_OUTER)
			draw_circle(
				center,
				3.0 * zoom,
				PixelTokens.TEXT_GOLD if id == next_node_id else PixelTokens.BORDER_HIGHLIGHT
			)
			draw_circle(center, 1.8 * zoom, PixelTokens.FACTION_PLAYER)
		else:
			var m_sz: Vector2 = _markers[mid].get_size() * zoom
			draw_texture_rect(
				_markers[mid],
				Rect2(center + Vector2(0.0, 12.0 * zoom) - m_sz * Vector2(0.5, 1.0), m_sz),
				false
			)
	if world_encounter is Dictionary and not _encounter_frames.is_empty():
		var ef: Dictionary = _encounter_frames[encounter_frame % _encounter_frames.size()]
		var eo: Vector2 = node_origin(int(world_encounter["node"]))
		draw_texture_rect(ef["texture"], Rect2(eo + ef["offset"] * zoom, ef["size"] * zoom), false)
	if not _actor_frames.is_empty():
		var af: Dictionary = _actor_frames[actor_frame % _actor_frames.size()]
		var ao: Vector2 = (
			camera.screen_at(travel_pos) - position
			if travel_pos.x >= 0.0
			else node_origin(current_node_id)
		)
		draw_texture_rect(af["texture"], Rect2(ao + af["offset"] * zoom, af["size"] * zoom), false)
	if world_active and world_ready and _finger != null:
		var bob: float = 2.0 * zoom if actor_frame % 2 == 1 else 0.0
		var f_sz: Vector2 = _finger.get_size() * zoom
		draw_texture_rect(
			_finger,
			Rect2(node_origin(selected_node_id) + Vector2(-bob, 12.0 * zoom) - f_sz * 0.5, f_sz),
			false
		)
	if unlock_phase >= 0:
		var cc: Vector2 = node_origin(reveal_node_id) + half_tile
		if unlock_phase in [0, 1]:
			var rad: float = (5.0 if unlock_phase == 0 else 10.0) * zoom
			draw_circle(cc, rad, PixelTokens.BORDER_HIGHLIGHT)
			draw_circle(cc, maxf(1.0, rad - 2.0 * zoom), PixelTokens.TEXT_GOLD)
		elif unlock_phase == 2:
			draw_arc(cc, 12.0 * zoom, 0.0, TAU, 48, PixelTokens.TEXT_FOCUS, maxf(1.0, zoom))
			draw_arc(cc, 10.5 * zoom, 0.0, TAU, 48, PixelTokens.BORDER_GOLD, maxf(1.0, zoom))


func _bind_animation_frames(anim_def: Dictionary) -> Array[Dictionary]:
	var bound: Array[Dictionary] = []
	var frames: Variant = anim_def.get("frames", [])
	var seq: Variant = anim_def.get("idleSequence", [])
	if not frames is Array or not seq is Array:
		return bound
	for raw_idx: Variant in seq:
		var idx: int = int(raw_idx)
		if idx >= 0 and idx < frames.size() and frames[idx] is Dictionary:
			var frame: Dictionary = frames[idx]
			var tex: Texture2D = _load_tex(_base_dir, str(frame.get("texture", "")))
			if tex != null:
				var off := Vector2(
					float(frame.get("offsetX", anim_def.get("spriteOffsetX", 0))),
					float(frame.get("offsetY", anim_def.get("spriteOffsetY", 0)))
				)
				var sz := Vector2(
					float(frame.get("width", tex.get_width())),
					float(frame.get("height", tex.get_height()))
				)
				bound.append({"texture": tex, "offset": off, "size": sz})
	return bound


static func _load_tex(directory: String, raw_path: String) -> Texture2D:
	if raw_path.is_empty():
		return null
	var path: String = (
		raw_path
		if raw_path.begins_with("res://") or raw_path.begins_with("user://")
		else (
			"res://" + raw_path.trim_prefix("/")
			if directory.is_empty()
			else directory.path_join(raw_path)
		)
	)
	return load(path) as Texture2D if ResourceLoader.exists(path) else null
