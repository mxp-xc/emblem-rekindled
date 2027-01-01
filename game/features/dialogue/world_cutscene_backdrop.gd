# 过场世界大地图背景与据点/领队/标记解锁渲染器（供 CutscenePlayer 组合使用）。
# 负责 worldNarration 与 worldMarker 阶段的世界大地图贴图、初始可见据点、领队待机精灵、
# 三段解锁光环、呼吸脉冲与地名标牌，避免开场世界大地图呈现空白底图。
extends RefCounted

const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")

var active: bool = false
var visible_nodes: Array[int] = []
var focus_node: int = -1
var marker_node: int = -1
var marker_phase: int = -1

var _backdrop: Texture2D = null
var _world_data: Dictionary = {}
var _markers: Array[Texture2D] = []
var _leader_frames: Array[Dictionary] = []
var _leader_step_ticks: int = 6
var _ticks: int = 0
var _marker_remaining_ticks: int = 0
var _marker_elapsed_ticks: int = 0


# 绑定当前关卡的世界据点贴图（b0/b1）与领队待机精灵帧缓存。
func bind_assets(content: Dictionary, assets: RefCounted, tick_seconds: float) -> void:
	_world_data = (
		content.get("story", {}).get("world", {})
		if content.get("story", {}).get("world") is Dictionary
		else {}
	)
	_markers.clear()
	for key: String in ["b0", "b1"]:
		var tex: Texture2D = assets.story_image(key)
		if tex != null:
			_markers.append(tex)
	_leader_frames.clear()
	_leader_step_ticks = 6
	var units_anim: Variant = content.get("mapAnimations", {}).get("units", {})
	var leader_id: String = str(
		int(content.get("rules", {}).get("chapterRules", {}).get("worldLeaderUnitId", 0))
	)
	if not units_anim is Dictionary or not units_anim.get(leader_id) is Dictionary:
		return
	var leader_def: Dictionary = units_anim[leader_id]
	var step_sec: float = float(leader_def.get("idleStepSeconds", 0.39))
	_leader_step_ticks = maxi(1, roundi(step_sec / maxf(0.001, tick_seconds)))
	var entry: Dictionary = content.get("entry", {}) if content.get("entry") is Dictionary else {}
	var res_dir: String = str(entry.get("resourceDirectory", ""))
	var base_dir: String = str(entry.get("spriteDirectory", res_dir))
	var frames: Variant = leader_def.get("frames", [])
	var seq: Variant = leader_def.get("idleSequence", [])
	if not frames is Array or not seq is Array:
		return
	for raw_idx: Variant in seq:
		var idx: int = int(raw_idx)
		if idx < 0 or idx >= frames.size() or not frames[idx] is Dictionary:
			continue
		var frame: Dictionary = frames[idx]
		var raw_path: String = str(frame.get("texture", ""))
		var path: String = (
			raw_path
			if raw_path.begins_with("res://") or raw_path.begins_with("user://")
			else (
				"res://" + raw_path.trim_prefix("/")
				if base_dir.is_empty()
				else base_dir.path_join(raw_path)
			)
		)
		if path.is_empty() or not ResourceLoader.exists(path):
			continue
		var tex: Texture2D = load(path) as Texture2D
		if tex == null:
			continue
		(
			_leader_frames
			. append(
				{
					"texture": tex,
					"offset":
					Vector2(
						float(frame.get("offsetX", leader_def.get("spriteOffsetX", 0))),
						float(frame.get("offsetY", leader_def.get("spriteOffsetY", 0)))
					),
					"size":
					Vector2(
						float(frame.get("width", tex.get_width())),
						float(frame.get("height", tex.get_height()))
					),
				}
			)
		)


# 进入 worldNarration 阶段，加载大地图底图并初始化可见据点与领队位置。
func begin_narration(step: Dictionary) -> void:
	_ensure_backdrop()
	visible_nodes.clear()
	for raw_id: Variant in _world_data.get("initialVisibleNodes", []):
		var nid: int = int(raw_id)
		if nid not in visible_nodes:
			visible_nodes.append(nid)
	focus_node = int(step.get("focusNode", _world_data.get("focusNode", 0)))
	if focus_node >= 0 and focus_node not in visible_nodes:
		visible_nodes.append(focus_node)
	marker_node = -1
	marker_phase = -1
	_marker_remaining_ticks = 0
	_marker_elapsed_ticks = 0
	_ticks = 0


# 启动 worldMarker 据点点亮与扩散光环倒计时。
func begin_marker(step: Dictionary) -> void:
	_ensure_backdrop()
	var node_id: int = int(step.get("nodeId", _world_data.get("focusNode", 0)))
	if node_id >= 0 and node_id not in visible_nodes:
		visible_nodes.append(node_id)
	focus_node = node_id
	marker_node = node_id
	marker_phase = 0
	_marker_elapsed_ticks = 0
	_marker_remaining_ticks = maxi(1, int(step.get("sourceWaitTicks", 20)))


# 推进一帧逻辑时钟；返回 {redraw: bool, markerCompleted: bool}。
func tick() -> Dictionary:
	if not active:
		return {"redraw": false, "markerCompleted": false}
	_ticks += 1
	var redraw: bool = _ticks % _leader_step_ticks == 0
	var done: bool = false
	if _marker_remaining_ticks > 0:
		_marker_elapsed_ticks += 1
		var next_phase: int = (
			floori(float(_marker_elapsed_ticks - 1) / 2.0) if _marker_elapsed_ticks <= 6 else -1
		)
		if next_phase != marker_phase or _marker_elapsed_ticks % 2 == 0:
			marker_phase = next_phase
			redraw = true
		_marker_remaining_ticks -= 1
		if _marker_remaining_ticks == 0:
			done = true
	return {"redraw": redraw, "markerCompleted": done}


# 清空世界过场状态并退出不透明大地图覆盖态。
func clear() -> void:
	active = false
	_backdrop = null
	visible_nodes.clear()
	focus_node = -1
	marker_node = -1
	marker_phase = -1
	_marker_remaining_ticks = 0
	_marker_elapsed_ticks = 0
	_ticks = 0


# 返回当前世界过场的只读展示状态（供诊断快照与黑盒测试使用）。
func state_snapshot(host_visible: bool) -> Dictionary:
	return {
		"active": host_visible and active,
		"visibleNodes": visible_nodes.duplicate(),
		"focusNode": focus_node,
		"markerNode": marker_node,
		"markerPhase": marker_phase,
		"hasLeaderSprite": not _leader_frames.is_empty(),
	}


# 在宿主 CanvasItem 上绘制世界大地图底图、可见据点、领队待机精灵、解锁光环与地名标牌。
func draw(
	canvas: CanvasItem, full_size: Vector2, area: Rect2, px_scale: int, assets: RefCounted
) -> void:
	if not active or _backdrop == null:
		return
	canvas.draw_rect(Rect2(Vector2.ZERO, full_size), PixelTokens.BG_DEEP)
	var fit: float = minf(
		area.size.x / maxf(1.0, _backdrop.get_width()),
		area.size.y / maxf(1.0, _backdrop.get_height())
	)
	var draw_size: Vector2 = _backdrop.get_size() * fit
	var map_origin: Vector2 = area.get_center() - draw_size * 0.5
	canvas.draw_texture_rect(_backdrop, Rect2(map_origin, draw_size), false)
	var nodes: Array = _world_data.get("nodes", [])
	var tile_px: float = maxf(1.0, float(_world_data.get("tileSize", 24))) * fit
	var half_tile := Vector2(tile_px * 0.5, tile_px * 0.5)
	var pulse_idx: int = _ticks / _leader_step_ticks
	for nid: int in visible_nodes:
		if nid < 0 or nid >= nodes.size():
			continue
		var node_info: Dictionary = nodes[nid]
		var cell: Array = node_info["position"]
		var center: Vector2 = (
			map_origin + Vector2(float(cell[0]), float(cell[1])) * tile_px + half_tile
		)
		if nid == marker_node:
			var pulse_r: float = (10.5 if pulse_idx % 2 == 0 else 8.5) * fit
			canvas.draw_arc(center, pulse_r, 0.0, TAU, 32, PixelTokens.TEXT_FOCUS, maxf(1.5, fit))
		elif nid == focus_node:
			canvas.draw_arc(
				center, 8.0 * fit, 0.0, TAU, 32, PixelTokens.FACTION_PLAYER, maxf(1.5, fit)
			)
		var mid: int = int(node_info.get("markerId", -1))
		if mid < 0 or mid >= _markers.size():
			canvas.draw_circle(center, 4.0 * fit, PixelTokens.BORDER_OUTER)
			canvas.draw_circle(
				center,
				3.0 * fit,
				PixelTokens.TEXT_GOLD if nid == marker_node else PixelTokens.BORDER_HIGHLIGHT
			)
			canvas.draw_circle(center, 1.8 * fit, PixelTokens.FACTION_PLAYER)
		else:
			var m_sz: Vector2 = _markers[mid].get_size() * fit
			canvas.draw_texture_rect(
				_markers[mid],
				Rect2(center + Vector2(0.0, 12.0 * fit) - m_sz * Vector2(0.5, 1.0), m_sz),
				false
			)
	if not _leader_frames.is_empty() and focus_node >= 0 and focus_node < nodes.size():
		var fcell: Array = nodes[focus_node]["position"]
		var forigin: Vector2 = map_origin + Vector2(float(fcell[0]), float(fcell[1])) * tile_px
		var af: Dictionary = _leader_frames[pulse_idx % _leader_frames.size()]
		canvas.draw_texture_rect(
			af["texture"], Rect2(forigin + af["offset"] * fit, af["size"] * fit), false
		)
	var label_node: int = marker_node if marker_node >= 0 else focus_node
	if label_node >= 0 and label_node < nodes.size():
		var lnode: Dictionary = nodes[label_node]
		var lcell: Array = lnode["position"]
		var lcenter: Vector2 = (
			map_origin + Vector2(float(lcell[0]), float(lcell[1])) * tile_px + half_tile
		)
		if label_node == marker_node:
			_draw_unlock_ring(canvas, lcenter, fit)
		_draw_place_label(canvas, lcenter, str(lnode.get("name", "")), fit, px_scale, assets)


func _ensure_backdrop() -> void:
	if _backdrop == null:
		var tex_path: String = str(_world_data.get("texture", ""))
		if not tex_path.is_empty() and ResourceLoader.exists(tex_path):
			_backdrop = load(tex_path) as Texture2D
	active = _backdrop != null


func _draw_unlock_ring(canvas: CanvasItem, center: Vector2, fit: float) -> void:
	if marker_phase in [0, 1]:
		var rad: float = (5.0 if marker_phase == 0 else 10.0) * fit
		canvas.draw_circle(center, rad, PixelTokens.BORDER_HIGHLIGHT)
		canvas.draw_circle(center, maxf(1.0, rad - 2.0 * fit), PixelTokens.TEXT_GOLD)
	elif marker_phase == 2:
		canvas.draw_arc(center, 12.0 * fit, 0.0, TAU, 48, PixelTokens.TEXT_FOCUS, maxf(1.0, fit))
		canvas.draw_arc(center, 10.5 * fit, 0.0, TAU, 48, PixelTokens.BORDER_GOLD, maxf(1.0, fit))


func _draw_place_label(
	canvas: CanvasItem,
	center: Vector2,
	place_name: String,
	fit: float,
	px_scale: int,
	assets: RefCounted
) -> void:
	if place_name.is_empty():
		return
	var u: int = maxi(1, px_scale)
	var font_sz: int = PixelTokens.font_size("caption", u)
	var text_sz: Vector2 = PixelTheme.FONT.get_string_size(
		place_name, HORIZONTAL_ALIGNMENT_CENTER, -1, font_sz
	)
	var pad := Vector2(float(4 * u), float(2 * u))
	var box_w: float = text_sz.x + pad.x * 2.0
	var box_h: float = text_sz.y + pad.y * 2.0
	var rect := Rect2(Vector2(center.x - box_w * 0.5, center.y + 14.0 * fit), Vector2(box_w, box_h))
	PixelSurface.draw_surface(canvas, rect, "header", maxi(1, u / 2), assets, false, true, 0)
	var ty: float = (
		rect.position.y
		+ (box_h + PixelTheme.FONT.get_ascent(font_sz) - PixelTheme.FONT.get_descent(font_sz)) * 0.5
	)
	canvas.draw_string(
		PixelTheme.FONT,
		Vector2(rect.position.x + 1.0, ty + 1.0),
		place_name,
		HORIZONTAL_ALIGNMENT_CENTER,
		box_w,
		font_sz,
		PixelTokens.TEXT_SHADOW
	)
	canvas.draw_string(
		PixelTheme.FONT,
		Vector2(rect.position.x, ty),
		place_name,
		HORIZONTAL_ALIGNMENT_CENTER,
		box_w,
		font_sz,
		PixelTokens.TEXT_GOLD
	)
