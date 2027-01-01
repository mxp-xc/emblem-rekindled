# 战场瓦片棋盘、单位紧包围盒精灵动画、GPU 灰阶已行动层与手势光标主视图。
# 消费 ViewportCamera、tileset.json 平铺查找表（_tile_lut）、4 行 GPU 灰阶 Shader、
# 两遍合批范围高亮与格变门控悬停，彻底消除预烘焙整图贴图与置灰帧。
extends Control

signal cell_selected(cell: Vector2i)
signal cell_double_clicked(cell: Vector2i)
signal cell_hovered(cell: Vector2i)
signal empty_clicked
signal right_clicked
signal interacted
signal view_changed

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const ViewportCamera = preload("res://core/viewport_camera.gd")
const Overlays = preload("res://features/tactical_map/tactical_map_overlays.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")

const DOUBLE_TAP_WINDOW_MS: int = 350
const WHEEL_PAN_STEP_PX: float = 72.0
const ALIGN_C: HorizontalAlignment = HORIZONTAL_ALIGNMENT_CENTER
const FIELD_COLORS: Dictionary = {
	"move": PixelTokens.FACTION_PLAYER,
	"enemy": PixelTokens.FACTION_ENEMY,
	"attack": PixelTokens.HP_LOW,
	"heal": PixelTokens.FACTION_ALLY,
	"trade": PixelTokens.FIELD_TRADE,
}
const ACTED_GRAYSCALE_SHADER: String = """shader_type canvas_item;
void fragment() {
	vec4 c = texture(TEXTURE, UV) * COLOR;
	float l = dot(c.rgb, vec3(0.299, 0.587, 0.114));
	COLOR = vec4(vec3(l * 0.72), c.a);
}
"""

var view: RefCounted = ViewportCamera.new()
var content: Dictionary = {}
var selected: Vector2i = Vector2i(-1, -1)
var animation_frames: Dictionary = {}
var frame_indices: Dictionary = {}
var last_ticks: Dictionary = {}
var animation_clock: float = 0.0
var touches: Dictionary = {}
var was_multitouch: bool = false
var movement: Dictionary = {}
var attack_outline: Dictionary = {}
var danger_cells: Dictionary = {}
var matchup_pins: Dictionary = {}
var commander_overlay: Dictionary = {}
var range_kind: String = "move"
var target_cells: Array[Vector2i] = []
var route: Array = []
var preview_unit_id: int = -1
var hovered: Vector2i = Vector2i(-1, -1)
var action_hint: String = "":
	set(value):
		if action_hint != value:
			action_hint = value
			_request_redraw()
var animation_positions: Dictionary = {}
var presentation_hidden_ids: Array = []
var presentation_hidden_factions: Array = []
var presentation_revealed_ids: Array = []
var presentation_positions: Dictionary = {}
var presentation_offset: Vector2 = Vector2.ZERO
var affected_cells: Dictionary = {}
var selection_enabled: bool = true
var last_tap_cell: Vector2i = Vector2i(-1, -1)
var last_tap_ms: int = -1000
var play_area: Rect2 = Rect2()

var _tileset_texture: Texture2D = null
var _tileset_path: String = ""
var _tileset_tile_size: int = Constants.TILE_PIXELS
var _tileset_columns: int = 16
var _map_width: int = 0
var _map_height: int = 0
var _tile_lut: PackedInt32Array = PackedInt32Array()
var _frame_boxes: Dictionary = {}
var _range_textures: Dictionary = {}
var _danger_texture: Texture2D = null
var _named_boss_ids: Dictionary = {}
var _acted_layer: Control = null
var _active_layer: Control = null


func _init() -> void:
	_acted_layer = _create_overlay_layer("ActedUnitsLayer", _draw_acted_layer)
	var mat := ShaderMaterial.new()
	mat.shader = Shader.new()
	mat.shader.code = ACTED_GRAYSCALE_SHADER
	_acted_layer.material = mat
	_active_layer = _create_overlay_layer("ActiveOverlayLayer", _draw_active_layer)


func _ready() -> void:
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	resized.connect(_resize)
	mouse_exited.connect(_on_mouse_exited)
	_resize()


func _on_mouse_exited() -> void:
	if hovered != Vector2i(-1, -1):
		hovered = Vector2i(-1, -1)
		_request_redraw()


# 绑定或原地重绑当前关卡投影数据（载入共享 TileSet、预构建平铺瓦片 LUT 与紧包围盒精灵帧）。
func setup(data: Dictionary, _shared_assets: RefCounted = null) -> void:
	content = data.duplicate()
	_build_range_textures()
	_named_boss_ids.clear()
	for boss_id: Variant in data.get("rules", {}).get("chapterRules", {}).get(
		"namedBossSourceIds", []
	):
		_named_boss_ids[int(boss_id)] = true
	_sync_tileset_lut(true)
	animation_frames.clear()
	_frame_boxes.clear()
	frame_indices.clear()
	last_ticks.clear()
	animation_positions.clear()
	var dir: String = str(data.get("entry", {}).get("resourceDirectory", ""))
	var anim_units: Dictionary = data.get("mapAnimations", {}).get("units", {})
	for unit: Dictionary in data.get("units", []):
		var id: int = int(unit["id"])
		var parsed: Dictionary = _load_frame_set(anim_units.get(str(id), {}), dir, false)
		animation_frames[id] = parsed["frames"]
		_frame_boxes[id] = parsed["boxes"]
		frame_indices[id] = 0
		last_ticks[id] = animation_clock
	_resize()
	view.focus_cell(Vector2i(8, 11))
	_request_redraw()


func _process(delta: float) -> void:
	if content.is_empty() or not is_visible_in_tree():
		return
	animation_clock += delta
	var changed: bool = false
	var anim_units: Dictionary = content.get("mapAnimations", {}).get("units", {})
	for unit: Dictionary in content.get("units", []):
		if not bool(unit["visible"]) or int(unit.get("action", 0)) == Enums.ActionState.ACTED:
			continue
		var id: int = int(unit["id"])
		var def: Dictionary = anim_units.get(str(id), {})
		if def.is_empty():
			continue
		var moving: bool = animation_positions.has(id)
		var step: float = float(def["walkStepSeconds" if moving else "idleStepSeconds"])
		if animation_clock - float(last_ticks.get(id, 0.0)) >= step:
			var seq: Array = def["walkSequence" if moving else "idleSequence"]
			if not seq.is_empty():
				frame_indices[id] = (int(frame_indices.get(id, 0)) + 1) % seq.size()
				last_ticks[id] = animation_clock
				changed = true
	if changed:
		_request_redraw()


func _resize() -> void:
	var grid := Vector2i(20, 25)
	if not content.is_empty() and content.get("map") is Dictionary:
		grid = Vector2i(int(content["map"]["width"]), int(content["map"]["height"]))
	var area: Rect2 = play_area if play_area.has_area() else Rect2(Vector2.ZERO, size)
	if area != Rect2(view.viewport_origin, view.viewport_size):
		cancel_gesture()
	view.configure(grid, area.size, area.position, size)
	view_changed.emit()
	_request_redraw()


# 设置扣除底部 HUD 与系统安全区后的有效棋盘交互视口矩形。
func set_play_area(area: Rect2) -> void:
	play_area = area
	_resize()


# 以当前棋盘视口中心为锚点调整相机缩放倍率。
func set_zoom(value: float) -> void:
	view.zoom_at(value, view.viewport_origin + view.viewport_size * 0.5)
	view_changed.emit()
	_request_redraw()


# 按当前屏幕短边自适应贴合整张地图宽度或高度。
func fit_to_viewport() -> void:
	cancel_gesture()
	view.fit_to_viewport()
	view_changed.emit()
	_request_redraw()


# 将相机聚焦到在场主角（优先 ID 0，回退至首个存活正式队员），可选同步选中该格。
func focus_hero(select_unit: bool = true) -> int:
	var cell := Vector2i(-1, -1)
	var chosen: int = -1
	for unit: Dictionary in content.get("units", []):
		if bool(unit["formal"]) and bool(unit["visible"]) and int(unit["hp"]) > 0:
			if chosen < 0 or int(unit["id"]) == 0:
				chosen = int(unit["id"])
				cell = Vector2i(int(unit["x"]), int(unit["y"]))
	if cell.x < 0:
		return -1
	view.focus_cell(cell)
	if select_unit:
		selected = cell
		cell_selected.emit(cell)
	_request_redraw()
	return chosen


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		cancel_gesture()


# 取消一切进行中的拖拽、多指触控与双击计时状态。
func cancel_gesture() -> void:
	view.cancel_pointer()
	touches.clear()
	was_multitouch = false
	last_tap_cell = Vector2i(-1, -1)
	hovered = Vector2i(-1, -1)


# 同步可变地图网格状态（如开箱后瓦片 ID 变为 88），原地刷新平铺 _tile_lut 无需叠加贴图。
func set_map_state(state: Dictionary) -> void:
	var map_payload: Variant = state.get("map", state)
	if map_payload is Dictionary:
		content["map"] = map_payload.duplicate(true)
		_sync_tileset_lut(false)
	_request_redraw()


# 更新当前在场单位快照列表并请求重绘。
func set_units(units: Array) -> void:
	content["units"] = units
	_request_redraw()


# 在召唤、克隆或转职后增量校验并重绑变更单位的 v2 紧包围盒动画帧（无预烘焙 completedFrame）。
func rebind_units(data: Dictionary, changed_ids: Array[int]) -> Dictionary:
	var anims: Variant = data.get("mapAnimations", {})
	var entry: Variant = data.get("entry", {})
	if (
		not data.get("units") is Array
		or not anims is Dictionary
		or not anims.get("units") is Dictionary
		or not entry is Dictionary
		or not entry.get("resourceDirectory") is String
	):
		return {"ok": false, "error": "INVALID_UNIT_REBIND_SOURCE"}
	var ids: Dictionary = {}
	for unit: Dictionary in data["units"]:
		ids[int(unit["id"])] = true
	var pending: Dictionary = {}
	var dir: String = str(entry["resourceDirectory"])
	for id: int in changed_ids:
		if not ids.has(id) or pending.has(id):
			return {"ok": false, "error": "INVALID_UNIT_REBIND_ID", "id": id}
		var parsed: Dictionary = _load_frame_set(anims["units"].get(str(id)), dir, true)
		if not bool(parsed["ok"]):
			return {"ok": false, "error": str(parsed["error"]), "id": id}
		pending[id] = parsed
	for id: int in pending:
		animation_frames[id] = pending[id]["frames"]
		_frame_boxes[id] = pending[id]["boxes"]
		frame_indices[id] = 0
		last_ticks[id] = animation_clock
		animation_positions.erase(id)
		presentation_positions.erase(id)
		presentation_revealed_ids.erase(id)
	content = data.duplicate()
	_sync_tileset_lut(true)
	_request_redraw()
	return {"ok": true}


# 设置移动或检视范围高亮格集合及颜色语义类型（move / enemy / attack / heal / trade），
# 可选附加移动后攻击边界格 outline（红色外圈）。
func set_movement_field(
	field: Dictionary, kind: String = "move", outline: Dictionary = {}
) -> void:
	movement = field
	attack_outline = outline
	affected_cells.clear()
	range_kind = kind
	target_cells.clear()
	action_hint = ""
	_request_redraw()


# 设置地图范围魔法受影响格高亮集合。
func set_affected_cells(cells: Dictionary) -> void:
	affected_cells = cells
	_request_redraw()


# 设置攻击/法杖/交换目标射程格、候选目标准星与顶部操作提示文案。
func set_action_field(field: Dictionary, targets: Array, kind: String) -> void:
	set_movement_field(field, kind)
	for target: Dictionary in targets:
		target_cells.append(Vector2i(int(target["x"]), int(target["y"])))
	action_hint = {"attack": "选择攻击目标", "heal": "选择杖目标", "trade": "选择交换对象"}.get(kind, "")
	_request_redraw()


# 设置敌方危险区、沙盘破阵标尺与统帅阵线联结叠加数据（传入 null 时保持原值）。
func set_danger_zone(
	cells: Variant, pins: Variant = null, commander: Variant = null
) -> void:
	if cells is Dictionary:
		danger_cells = cells
	if pins is Dictionary:
		matchup_pins = pins
	if commander is Dictionary:
		commander_overlay = commander
	_request_redraw()


# 预览单位移动折线路径；传入 unit_id >= 0 时在终点格叠加半透明单位虚影。
func preview_route(path: Array, unit_id: int = -1) -> void:
	route = path.duplicate()
	preview_unit_id = unit_id
	_request_redraw()


# 沿给定格子路径插值播放单位逐格移动动画（读取 timing.tickMillis，每格 2 tick，支持倍速）。
func play_move(id: int, path: Array, speed_scale: float = 1.0) -> void:
	if path.is_empty():
		return
	preview_route(path, -1)
	animation_positions[id] = Vector2(path[0])
	var step_sec: float = (
		2.0 * float(content.get("timing", {}).get("tickMillis", 65)) / 1000.0 / maxf(0.25, speed_scale)
	)
	var tween: Tween = create_tween()
	var step_cb: Callable = func(pos: Vector2) -> void:
		animation_positions[id] = pos
		_request_redraw()
	for idx: int in range(1, path.size()):
		tween.tween_method(step_cb, Vector2(path[idx - 1]), Vector2(path[idx]), step_sec)
	if path.size() > 1:
		await tween.finished
	else:
		tween.kill()
	animation_positions.erase(id)
	route.clear()
	preview_unit_id = -1
	_request_redraw()

# 准备关卡开场演出的隐藏单位、隐藏阵营与初始覆盖站位。
func prepare_opening(definition: Dictionary) -> void:
	clear_presentation()
	for id: Variant in definition.get("hiddenUnitIds", []):
		presentation_hidden_ids.append(int(id))
	for faction: Variant in definition.get("hiddenFactions", []):
		presentation_hidden_factions.append(int(faction))
	var overrides: Dictionary = definition.get("unitPositionOverrides", {})
	for id_key: String in overrides:
		var cell: Array = overrides[id_key]
		presentation_positions[int(id_key)] = Vector2(float(cell[0]), float(cell[1]))
	_request_redraw()


# 返回当前在棋盘表现层可见的全部单位列表（过滤剧情隐藏单位与未揭晓隐藏阵营）。
func visible_units() -> Array:
	var result: Array = []
	for unit: Dictionary in content.get("units", []):
		var uid: int = int(unit["id"])
		var faction: int = int(unit["faction"])
		var faction_shown: bool = (
			faction not in presentation_hidden_factions or uid in presentation_revealed_ids
		)
		if bool(unit["visible"]) and uid not in presentation_hidden_ids and faction_shown:
			result.append(unit)
	return result


# 清空全部剧情临时隐藏、揭晓、覆盖坐标与震屏偏移。
func clear_presentation() -> void:
	for col: Variant in [
		presentation_hidden_ids, presentation_hidden_factions, presentation_revealed_ids,
		presentation_positions, animation_positions, matchup_pins, commander_overlay,
	]:
		col.clear()
	presentation_offset = Vector2.ZERO
	_request_redraw()


# 将相机缩放到最小全览倍率并居中整张地图。
func show_overview() -> void:
	view.zoom_at(view.minimum_zoom(), view.viewport_origin + view.viewport_size * 0.5)
	view.center = Vector2(view.grid_size) * 0.5
	view_changed.emit()
	_request_redraw()


# 返回地图实际渲染区域与当前视口的交集矩形（供浮层菜单与特效裁剪定位）。
func content_rect() -> Rect2:
	var map_px: Vector2 = (
		Vector2(view.grid_size) * float(ViewportCamera.TILE_PIXELS) * float(view.zoom)
	)
	return Rect2(view.screen_at(Vector2.ZERO), map_px).intersection(
		Rect2(view.viewport_origin, view.viewport_size)
	)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		# 动机：格变门控悬停，鼠标在同格内微移时零信号、零深拷贝、零无效重绘。
		var prev_center: Vector2 = view.center
		var was_drag: bool = bool(view.dragging)
		view.drag_pointer(event.position, 1000)
		var is_drag: bool = bool(view.dragging)
		var next_hov: Vector2i = Vector2i(-1, -1) if is_drag else view.cell_at(event.position)
		var hov_changed: bool = next_hov != hovered
		if hov_changed:
			hovered = next_hov
			cell_hovered.emit(hovered)
		accept_event()
		if is_drag or view.center != prev_center or was_drag != is_drag:
			interacted.emit()
			view_changed.emit()
			_request_redraw()
		elif hov_changed:
			_request_redraw()
		return
	if event is InputEventMouseButton:
		if event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			if event.pressed:
				var dir: float = 1.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else -1.0
				var factor: float = event.factor if event.factor > 0.0 else 1.0
				view.cancel_pointer()
				view.pan_by(Vector2(0.0, dir * WHEEL_PAN_STEP_PX * factor))
				var wheel_cell: Vector2i = view.cell_at(event.position)
				if wheel_cell != hovered:
					hovered = wheel_cell
					cell_hovered.emit(hovered)
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			if event.pressed and not event.canceled:
				view.cancel_pointer()
				right_clicked.emit()
		elif event.button_index == MOUSE_BUTTON_LEFT:
			if event.canceled:
				view.cancel_pointer()
			elif event.pressed:
				view.begin_pointer(event.position, 1000)
			elif int(view.pointer_id) == 1000:
				_select(view.end_pointer(event.position, 1000))
		else:
			return
	elif event is InputEventScreenTouch:
		if event.pressed and not event.canceled:
			touches[event.index] = event.position
			if touches.size() == 1 and not was_multitouch:
				view.begin_pointer(event.position, event.index)
			else:
				view.cancel_pointer()
				was_multitouch = true
				last_tap_cell = Vector2i(-1, -1)
		else:
			touches.erase(event.index)
			if event.canceled:
				view.cancel_pointer()
			elif not was_multitouch and int(view.pointer_id) == event.index:
				_select(view.end_pointer(event.position, event.index))
			if touches.is_empty():
				view.cancel_pointer()
				was_multitouch = false
	elif event is InputEventScreenDrag:
		if not touches.has(event.index):
			return
		touches[event.index] = event.position
		if not was_multitouch:
			view.drag_pointer(event.position, event.index)
	else:
		return
	interacted.emit()
	view_changed.emit()
	accept_event()
	_request_redraw()


func _select(cell: Vector2i) -> void:
	if cell.x < 0 or not selection_enabled:
		if cell.x < 0 and selection_enabled:
			empty_clicked.emit()
		last_tap_cell = Vector2i(-1, -1)
		return
	var now: int = Time.get_ticks_msec()
	if cell == last_tap_cell and now - last_tap_ms <= DOUBLE_TAP_WINDOW_MS:
		last_tap_cell = Vector2i(-1, -1)
		cell_double_clicked.emit(cell)
	else:
		last_tap_cell = cell
		last_tap_ms = now
		cell_selected.emit(cell)


func _draw() -> void:
	_acted_layer.queue_redraw()
	_active_layer.queue_redraw()
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_DEEP)
	if content.is_empty():
		return
	var zoom_f: float = float(view.zoom)
	var tile_px: float = float(ViewportCamera.TILE_PIXELS) * zoom_f
	var origin: Vector2 = view.screen_at(Vector2.ZERO) + presentation_offset * zoom_f
	_draw_visible_tiles(origin, tile_px)
	Overlays.draw_danger_zone(self, danger_cells, _danger_texture, origin, tile_px, zoom_f)
	_draw_batched_fields(origin, tile_px, zoom_f)
	var preview_tex: Texture2D = null
	var preview_box := Rect2()
	if route.size() > 1 and preview_unit_id >= 0 and animation_frames.has(preview_unit_id):
		var frames: Array = animation_frames[preview_unit_id]
		var boxes: Array = _frame_boxes.get(preview_unit_id, [])
		if not frames.is_empty() and not boxes.is_empty():
			preview_tex = frames[0]
			preview_box = boxes[0]
	Overlays.draw_route_preview(
		self, route, preview_tex, preview_box, origin, tile_px, zoom_f, view.screen_at
	)


func _draw_visible_tiles(origin: Vector2, tile_px: float) -> void:
	if _tileset_texture == null or _tile_lut.is_empty() or _map_width <= 0 or _map_height <= 0:
		return
	var min_x: int = maxi(0, floori(-origin.x / tile_px))
	var max_x: int = mini(_map_width - 1, ceili((size.x - origin.x) / tile_px) - 1)
	var min_y: int = maxi(0, floori(-origin.y / tile_px))
	var max_y: int = mini(_map_height - 1, ceili((size.y - origin.y) / tile_px) - 1)
	if min_x > max_x or min_y > max_y:
		return
	var src_sz := Vector2(_tileset_tile_size, _tileset_tile_size)
	var dst_sz := Vector2(tile_px, tile_px)
	for y: int in range(min_y, max_y + 1):
		var row_off: int = y * _map_width
		var dst_y: float = origin.y + float(y) * tile_px
		for x: int in range(min_x, max_x + 1):
			var idx: int = _tile_lut[row_off + x]
			var sx: float = float((idx % _tileset_columns) * _tileset_tile_size)
			var sy: float = float((idx / _tileset_columns) * _tileset_tile_size)
			var dst := Rect2(Vector2(origin.x + float(x) * tile_px, dst_y), dst_sz)
			draw_texture_rect_region(_tileset_texture, dst, Rect2(Vector2(sx, sy), src_sz))


func _draw_batched_fields(origin: Vector2, tile_px: float, zoom_f: float) -> void:
	var tile_sz := Vector2(tile_px, tile_px)
	var line_w: float = maxf(1.0, zoom_f)
	if not movement.is_empty():
		# 动机：两遍绘制分离贴图格底与几何边框，避免逐格交替纹理打断 GPU 合批。
		var fill_tex: Texture2D = _range_textures.get(range_kind, _range_textures.get("move"))
		if fill_tex != null:
			for cell: Vector2i in movement:
				draw_texture_rect(fill_tex, Rect2(origin + Vector2(cell) * tile_px, tile_sz), false)
		var base_col: Color = FIELD_COLORS.get(range_kind, PixelTokens.FACTION_PLAYER)
		var border_col := Color(
			base_col.lightened(0.45 if range_kind == "trade" else 0.35),
			0.98 if range_kind == "trade" else 0.9
		)
		var border_w: float = line_w * (2.0 if range_kind == "trade" else 1.0)
		var inset := Vector2.ONE * zoom_f
		var inner_sz := Vector2.ONE * float(Constants.TILE_PIXELS - 2) * zoom_f
		for cell: Vector2i in movement:
			var r := Rect2(origin + Vector2(cell) * tile_px + inset, inner_sz)
			draw_rect(r, border_col, false, border_w)
	if not attack_outline.is_empty():
		var atk_tex: Texture2D = _range_textures.get("attack")
		var atk_border := Color(PixelTokens.HP_LOW.lightened(0.28), 0.85)
		var atk_inset := Vector2.ONE * zoom_f
		var atk_inner := Vector2.ONE * float(Constants.TILE_PIXELS - 2) * zoom_f
		for cell: Vector2i in attack_outline:
			if atk_tex != null:
				draw_texture_rect(atk_tex, Rect2(origin + Vector2(cell) * tile_px, tile_sz), false)
			var ar := Rect2(origin + Vector2(cell) * tile_px + atk_inset, atk_inner)
			draw_rect(ar, atk_border, false, line_w)
	if not affected_cells.is_empty():
		var aoe_fill := Color(PixelTokens.TEXT_WARNING, 0.42)
		for cell: Vector2i in affected_cells:
			draw_rect(Rect2(origin + Vector2(cell) * tile_px, tile_sz).grow(-zoom_f), aoe_fill)
		for cell: Vector2i in affected_cells:
			var r: Rect2 = Rect2(origin + Vector2(cell) * tile_px, tile_sz).grow(-zoom_f)
			draw_rect(r, PixelTokens.TEXT_GOLD, false, line_w)


func _draw_acted_layer() -> void:
	if not content.is_empty():
		_draw_units_for_layer(_acted_layer, true)

func _draw_active_layer() -> void:
	if content.is_empty():
		return
	var zoom_f: float = float(view.zoom)
	var tile_px: float = float(ViewportCamera.TILE_PIXELS) * zoom_f
	var origin: Vector2 = view.screen_at(Vector2.ZERO) + presentation_offset * zoom_f
	_draw_units_for_layer(_active_layer, false)
	Overlays.draw_matchup_pins(_active_layer, matchup_pins, origin, tile_px, zoom_f)
	Overlays.draw_commander_links(_active_layer, commander_overlay, origin, tile_px, zoom_f)
	for cell: Vector2i in target_cells:
		_draw_cursor(_active_layer, cell, PixelTokens.TEXT_GOLD, false)
	if selected.x >= 0:
		_draw_cursor(_active_layer, selected, PixelTokens.TEXT_DANGER, selected in target_cells)
	if hovered.x >= 0 and hovered != selected and selection_enabled:
		_draw_cursor(_active_layer, hovered, PixelTokens.TEXT_FOCUS, hovered in target_cells)
	if not action_hint.is_empty():
		_draw_action_hint(_active_layer)


func _draw_units_for_layer(layer: Control, acted_only: bool) -> void:
	var zoom_f: float = float(view.zoom)
	var tile_px: float = float(ViewportCamera.TILE_PIXELS) * zoom_f
	var origin: Vector2 = view.screen_at(Vector2.ZERO) + presentation_offset * zoom_f
	var anim_units: Dictionary = content.get("mapAnimations", {}).get("units", {})
	for unit: Dictionary in visible_units():
		if (int(unit.get("action", 0)) == Enums.ActionState.ACTED) != acted_only:
			continue
		var id: int = int(unit["id"])
		var frames: Array = animation_frames.get(id, [])
		var boxes: Array = _frame_boxes.get(id, [])
		var def: Dictionary = anim_units.get(str(id), {})
		if frames.is_empty() or boxes.is_empty() or def.is_empty():
			continue
		var seq: Array = def["walkSequence" if animation_positions.has(id) else "idleSequence"]
		if seq.is_empty():
			continue
		var raw_idx: int = int(seq[int(frame_indices.get(id, 0)) % seq.size()])
		var frame_idx: int = clampi(raw_idx, 0, frames.size() - 1)
		var tex: Texture2D = frames[frame_idx]
		if tex == null:
			continue
		var box: Rect2 = boxes[frame_idx]
		var fallback_pos := Vector2(float(unit["x"]), float(unit["y"]))
		var world: Vector2 = animation_positions.get(
			id, presentation_positions.get(id, fallback_pos)
		)
		var draw_pos: Vector2 = origin + world * tile_px + box.position * zoom_f
		layer.draw_texture_rect(tex, Rect2(draw_pos, box.size * zoom_f), false)
		Overlays.draw_unit_indicators(layer, unit, world, origin, tile_px, zoom_f, _named_boss_ids)


func _draw_cursor(layer: Control, cell: Vector2i, color: Color, is_target: bool) -> void:
	var zoom_f: float = float(view.zoom)
	var cell_origin: Vector2 = view.screen_at(Vector2(cell)) + presentation_offset * zoom_f
	var rect: Rect2 = (
		Rect2(cell_origin, Vector2.ONE * float(ViewportCamera.TILE_PIXELS) * zoom_f).grow(-zoom_f)
	)
	var width: float = maxf(2.0, 2.0 * zoom_f)
	for corner: Vector2 in [Vector2.ZERO, Vector2.RIGHT, Vector2.DOWN, Vector2.ONE]:
		var pt: Vector2 = rect.position + rect.size * corner
		var dir := Vector2(1.0 if corner.x == 0.0 else -1.0, 1.0 if corner.y == 0.0 else -1.0)
		for axis: Vector2 in [Vector2.RIGHT, Vector2.DOWN]:
			var end_pt: Vector2 = pt + dir * axis * 7.0 * zoom_f
			layer.draw_line(pt, end_pt, PixelTokens.BORDER_OUTER, width + 2.0 * zoom_f)
			layer.draw_line(pt, end_pt, color, width)
	if is_target:
		var center_pt: Vector2 = rect.get_center()
		for dir: Vector2 in [Vector2(-1, -1), Vector2(1, -1), Vector2(-1, 1), Vector2.ONE]:
			var p0: Vector2 = center_pt + dir * 3.0 * zoom_f
			var p1: Vector2 = center_pt + dir * 8.0 * zoom_f
			layer.draw_line(p0, p1, PixelTokens.BORDER_OUTER, width + 2.0 * zoom_f)
			layer.draw_line(p0, p1, PixelTokens.HP_LOW, width)


func _draw_action_hint(layer: Control) -> void:
	var area: Rect2 = content_rect()
	if not area.has_area():
		return
	var u: int = PixelTokens.integer_scale(area)
	var f: Font = PixelTheme.FONT
	var fsz: int = PixelTokens.font_size("body", u)
	var text_w: float = f.get_string_size(action_hint, 0, -1, fsz).x + float(20 * u)
	var panel_w: float = minf(maxf(48.0, area.size.x - float(8 * u)), text_w)
	var panel_h: float = float(fsz + 12 * u)
	var panel := Rect2(
		Vector2(area.get_center().x - panel_w * 0.5, area.position.y + float(4 * u)),
		Vector2(panel_w, panel_h)
	)
	PixelSurface.draw_surface(layer, panel, "header", maxi(1, u / 2), null, false, true, 0)
	var ty: float = panel.position.y + (panel_h + f.get_ascent(fsz) - f.get_descent(fsz)) * 0.5
	var pos := Vector2(panel.position.x, ty)
	var shadow := PixelTokens.TEXT_SHADOW
	layer.draw_string(f, pos + Vector2.ONE, action_hint, ALIGN_C, panel_w, fsz, shadow)
	layer.draw_string(f, pos, action_hint, ALIGN_C, panel_w, fsz, PixelTokens.TEXT_FOCUS)


func _create_overlay_layer(layer_name: String, draw_callback: Callable) -> Control:
	var layer := Control.new()
	layer.name = layer_name
	layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	layer.draw.connect(draw_callback)
	add_child(layer)
	return layer


func _request_redraw() -> void:
	queue_redraw()
	_acted_layer.queue_redraw()
	_active_layer.queue_redraw()


func _load_frame_set(def: Variant, dir: String, strict: bool) -> Dictionary:
	if (
		not def is Dictionary
		or not def.get("frames") is Array
		or (strict and def["frames"].is_empty())
	):
		return {"ok": false, "error": "MISSING_UNIT_ANIMATION", "frames": [], "boxes": []}
	var frames: Array[Texture2D] = []
	var boxes: Array[Rect2] = []
	for frame: Variant in def["frames"]:
		if not frame is Dictionary or not frame.get("texture") is String:
			if strict:
				return {"ok": false, "error": "INVALID_UNIT_ANIMATION_TEXTURE"}
			continue
		var path: String = _resolve_path(dir, str(frame["texture"]))
		if strict and not ResourceLoader.exists(path):
			return {"ok": false, "error": "INVALID_UNIT_ANIMATION_TEXTURE"}
		var res: Resource = load(path) if (not strict or ResourceLoader.exists(path)) else null
		if strict and not res is Texture2D:
			return {"ok": false, "error": "INVALID_UNIT_ANIMATION_TEXTURE"}
		var tex: Texture2D = res as Texture2D
		frames.append(tex)
		var fb: Vector2 = tex.get_size() if tex != null else Vector2(24.0, 24.0)
		var pos := Vector2(float(frame.get("offsetX", 0)), float(frame.get("offsetY", 0)))
		var sz := Vector2(float(frame.get("width", fb.x)), float(frame.get("height", fb.y)))
		boxes.append(Rect2(pos, sz))
	return {"ok": true, "frames": frames, "boxes": boxes}


func _sync_tileset_lut(reload_texture: bool) -> void:
	var ts: Variant = content.get("tileset", {})
	if reload_texture and ts is Dictionary:
		var dir: String = str(content.get("entry", {}).get("resourceDirectory", ""))
		var path: String = _resolve_path(dir, str(ts.get("texture", "")))
		if not path.is_empty() and path != _tileset_path and ResourceLoader.exists(path):
			_tileset_texture = load(path) as Texture2D
			_tileset_path = path
		_tileset_tile_size = maxi(1, int(ts.get("tileSize", Constants.TILE_PIXELS)))
		_tileset_columns = maxi(1, int(ts.get("columns", 16)))
	var map_data: Variant = content.get("map", {})
	if not map_data is Dictionary or not map_data.get("tiles") is Array:
		_map_width = 0
		_map_height = 0
		_tile_lut = PackedInt32Array()
		return
	_map_width = maxi(0, int(map_data.get("width", 0)))
	_map_height = maxi(0, int(map_data.get("height", 0)))
	var palettes: Dictionary = ts.get("palettes", {}) if ts is Dictionary else {}
	var pal_key: String = str(int(map_data.get("palette", 0)))
	var pal_map: Dictionary = palettes[pal_key] if palettes.get(pal_key) is Dictionary else {}
	var base_map: Dictionary = palettes["0"] if palettes.get("0") is Dictionary else {}
	var rows: Array = map_data["tiles"]
	_tile_lut.resize(_map_width * _map_height)
	for y: int in range(_map_height):
		var row: Array = rows[y] if y < rows.size() and rows[y] is Array else []
		for x: int in range(_map_width):
			var tid: int = int(row[x]) if x < row.size() else 0
			var key: String = str(tid)
			_tile_lut[y * _map_width + x] = int(pal_map.get(key, base_map.get(key, tid)))


func _build_range_textures() -> void:
	if _danger_texture == null:
		_danger_texture = Overlays.build_danger_texture()
	if not _range_textures.is_empty():
		return
	var px: int = Constants.TILE_PIXELS
	for kind: String in FIELD_COLORS:
		var col: Color = FIELD_COLORS[kind]
		var image := Image.create_empty(px, px, false, Image.FORMAT_RGBA8)
		image.fill(Color.TRANSPARENT)
		var hi_alpha: float = 0.72 if kind == "trade" else 0.56
		var lo_alpha: float = 0.38 if kind == "trade" else 0.22
		for y: int in range(1, px - 1):
			for x: int in range(1, px - 1):
				image.set_pixel(x, y, Color(col, hi_alpha if (x + y) % 2 == 0 else lo_alpha))
		_range_textures[kind] = ImageTexture.create_from_image(image)


static func _resolve_path(directory: String, raw_path: String) -> String:
	if raw_path.is_empty() or raw_path.begins_with("res://") or raw_path.begins_with("user://"):
		return raw_path
	return (
		("res://" + raw_path.trim_prefix("/"))
		if directory.is_empty()
		else directory.path_join(raw_path)
	)
