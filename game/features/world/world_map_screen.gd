# 世界大地图纯表现与交互界面（从原巨石 story_player.gd 中独立拆出）。
# 职责：组合 WorldMapCanvas 地图渲染与视口手势子控件，编排底部据点信息卡、
# PixelRowButton 据点菜单、通关引导对白及脏帧重绘时钟；浮层避让 SafeViewportBox 安全区，零 gameplay/ 依赖。
extends Control

signal music_requested(kind: String)
signal world_action_requested(kind: String)
signal world_node_requested(node_id: int)
signal world_node_reached(node_id: int)
signal world_entrance_completed
signal world_focus_completed
signal choice_selected(value: int)

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const WorldMapCanvas = preload("res://features/world/world_map_canvas.gd")
const MessagePanel = preload("res://ui/message_panel.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const SafeViewportBox = preload("res://ui/layout/safe_viewport_box.gd")
const UiAssets = preload("res://ui/ui_assets.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")

var world_active: bool = false
var world_ready: bool = false
var visible_world_nodes: Array[int] = []
var selected_world_node: int = 0
var world_actor_frame: int = 0
var dialogue: MessagePanel
var choices: VBoxContainer

var _content: Dictionary = {}
var _assets: UiAssets
var _safe_box: SafeViewportBox
var _canvas: WorldMapCanvas
var _menu_surface: PixelSurface
var _safe_area: Rect2 = Rect2()
var _hud_rect: Rect2 = Rect2()
var _px_scale: int = 3
var _tick_seconds: float = float(Constants.TICK_MILLIS) / 1000.0
var _elapsed: float = 0.0
var _idle_ticks: Vector2i = Vector2i(0, 6)
var _encounter_ticks: Vector3i = Vector3i(0, 6, 0)
var _unlock_state: Vector3i = Vector3i(-1, 11, -1)
var _current_node_id: int = 0
var _next_node_id: int = -1
var _reveal_node_id: int = 0
var _progress_summary: Vector2i = Vector2i(1, 0)
var _completed: bool = false
var _bonus_available: bool = false
var _encounter_node: int = -1
var _assistance_unlocked: bool = false
var _choice_active: bool = false
var _focus_target := Vector2.ZERO
var _focus_pending: bool = false


# 初始化世界大地图画布、底部据点信息栏、菜单浮层与对白条，支持换关原地幂等重绑。
func setup(content: Dictionary, shared_assets: UiAssets = null) -> void:
	_content = content
	var entry: Dictionary = content.get("entry", {}) if content.get("entry") is Dictionary else {}
	var res_dir: String = str(entry.get("resourceDirectory", ""))
	var base_dir: String = str(entry.get("spriteDirectory", res_dir))
	var timing: Dictionary = (
		content.get("timing", {}) if content.get("timing") is Dictionary else {}
	)
	_tick_seconds = maxf(0.001, float(timing.get("tickMillis", Constants.TICK_MILLIS)) / 1000.0)
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	if _canvas != null:
		var step_sec: float = _canvas.bind_assets(content, _assets, res_dir, base_dir)
		_idle_ticks.y = maxi(1, roundi(step_sec / _tick_seconds))
		_menu_surface.bind_assets(_assets)
		for child: Node in choices.get_children():
			if child.has_method("bind_assets"):
				child.bind_assets(_assets)
		if dialogue != null:
			dialogue.setup(content, _assets)
		_layout()
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_safe_box = SafeViewportBox.new()
	_safe_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_safe_box)
	_canvas = WorldMapCanvas.new()
	var step_sec: float = _canvas.bind_assets(content, _assets, res_dir, base_dir)
	_idle_ticks.y = maxi(1, roundi(step_sec / _tick_seconds))
	add_child(_canvas)
	_menu_surface = PixelSurface.new()
	_menu_surface.name = "WorldMenuPanel"
	_menu_surface.set_show_corners(true)
	_menu_surface.set_show_shadow(true)
	_menu_surface.bind_assets(_assets)
	add_child(_menu_surface)
	_menu_surface.hide()
	choices = VBoxContainer.new()
	choices.add_theme_constant_override("separation", 3)
	choices.hide()
	_menu_surface.add_child(choices)
	dialogue = MessagePanel.new()
	add_child(dialogue)
	dialogue.setup(content)
	gui_input.connect(_handle_pointer_input)
	resized.connect(_layout)
	_layout()
	hide()


# 更新系统移动安全区，重排地图视口、底部据点信息栏与菜单浮层。
func set_safe_area(area: Rect2) -> void:
	if _safe_area != area:
		_safe_area = area
		if _safe_box != null:
			_safe_box.set_safe_area(area)
		_layout()


# 进入并展示当前世界进度状态；guidance=true 时播放通关引导对话与新目标节点解锁特效。
func show_world(
	progress: Dictionary,
	guidance: bool = false,
	bonus_available: bool = false,
	assistance_unlocked: bool = false
) -> void:
	_completed = bool(progress.get("chapterCompleted", false)) and progress.has("chapterResult")
	_bonus_available = bonus_available
	_assistance_unlocked = assistance_unlocked
	_choice_active = false
	_progress_summary = Vector2i(int(progress.get("worldStep", 1)), int(progress.get("gold", 0)))
	show()
	world_active = true
	world_ready = false
	world_actor_frame = 0
	_idle_ticks.x = 0
	_unlock_state = Vector3i(-1, 11, -1)
	_focus_pending = false
	_canvas.travel_pos = Vector2(-1.0, -1.0)
	_canvas.cancel_pointer()
	dialogue.hide()
	choices.hide()
	_menu_surface.hide()
	var current_id: int = int(progress.get("worldLocation", progress["worldNode"]))
	selected_world_node = current_id
	var path: Array = _content["story"]["world"]["routes"][int(progress["route"])]
	var step: int = int(progress.get("worldStep", 1))
	visible_world_nodes.clear()
	for raw_id: Variant in path.slice(0, step):
		visible_world_nodes.append(int(raw_id))
	var next_id: int = int(path[step]) if step < path.size() else -1
	_current_node_id = current_id
	_next_node_id = next_id
	_reveal_node_id = 0
	music_requested.emit("worldMusic")
	_sync_canvas_state()
	_layout()
	_configure_world_view(true)
	queue_redraw()
	_canvas.queue_redraw()
	if guidance and next_id >= 0:
		var msg := "进度已保留。菜单可记录、读取存档；已亮起的地点是队伍的下一目标。"
		await _speak({"sourceTextIndex": -1, "portraitId": 10, "text": msg}, "", "ally", true)
		await _focus_world_node(next_id)
		if next_id not in visible_world_nodes:
			visible_world_nodes.append(next_id)
		_reveal_node_id = next_id
		_unlock_state = Vector3i(0, 11, -1)
		_sync_canvas_state()
		_elapsed = 0.0
		tick()
		await world_entrance_completed
		await _focus_world_node(current_id)
		await get_tree().create_timer(_tick_seconds * 5.0).timeout
	elif next_id >= 0 and next_id not in visible_world_nodes:
		visible_world_nodes.append(next_id)
	world_ready = true
	_sync_canvas_state()
	queue_redraw()
	if guidance:
		_show_world_menu()
	_canvas.queue_redraw()


# 在世界大地图底部弹出羊皮卷提示消息，确认关闭后恢复原菜单状态。
func show_world_notice(text: String) -> void:
	var restore_menu: bool = is_menu_open() and not _choice_active
	choices.hide()
	_menu_surface.hide()
	queue_redraw()
	await _speak({"sourceTextIndex": -1, "text": text}, "", "narration")
	if restore_menu:
		_show_world_menu()
	else:
		queue_redraw()


# 由 WorldController 注入或清除大地图随机遭遇标记及对应的敌人地图待机动画定义。
func set_world_encounter(marker: Variant, animation_def: Dictionary = {}) -> void:
	_encounter_ticks = Vector3i(0, 6, 0)
	_encounter_node = int(marker.get("node", -1)) if marker is Dictionary else -1
	if marker is Dictionary and not animation_def.is_empty():
		_encounter_ticks.y = maxi(
			1, roundi(float(animation_def.get("idleStepSeconds", 0.39)) / _tick_seconds)
		)
	if _canvas != null:
		_canvas.encounter_frame = 0
		_canvas.bind_encounter(marker, animation_def)


# 弹出前往目标据点的二次确认选项，玩家确认返回 true，取消返回 false。
func confirm_travel(node_id: int) -> bool:
	_choice_active = true
	var place := str(_content["story"]["world"]["nodes"][node_id]["name"])
	var res: int = await _choose([{"id": 1, "label": "前往" + place}, {"id": 0, "label": "返回"}])
	_choice_active = false
	queue_redraw()
	return res == 1


# 弹出进入奖励关卡的二次确认选项，取消时自动恢复世界指令菜单。
func confirm_bonus_battle() -> bool:
	_choice_active = true
	var res: int = await _choose([{"id": 1, "label": "前往奖励关卡"}, {"id": 0, "label": "返回"}])
	_choice_active = false
	if res != 1:
		_show_world_menu()
	else:
		queue_redraw()
	return res == 1


# 沿 WorldController 规划好的路点序列逐段缓动移动领队精灵，途中命中遭遇节点时提前中断。
func travel_along(waypoints: Array, enter_battle: bool = true, stop_node: int = -1) -> Dictionary:
	world_ready = false
	_sync_canvas_state()
	choices.hide()
	_menu_surface.hide()
	_canvas.cancel_pointer()
	queue_redraw()
	var nodes: Array = _content["story"]["world"]["nodes"]
	var interrupted: bool = false
	for raw_wp: Variant in waypoints:
		var waypoint: int = int(raw_wp)
		var p_from: Array = nodes[_current_node_id]["position"]
		var p_to: Array = nodes[waypoint]["position"]
		var from := Vector2(float(p_from[0]), float(p_from[1]))
		var to := Vector2(float(p_to[0]), float(p_to[1]))
		_canvas.travel_pos = from
		var tween: Tween = create_tween()
		tween.tween_method(
			func(pt: Vector2) -> void:
				_canvas.travel_pos = pt
				_canvas.camera.focus_cell(Vector2i(pt.round()))
				_canvas.queue_redraw(),
			from,
			to,
			maxf(_tick_seconds, from.distance_to(to) * 2.0 * _tick_seconds)
		)
		await tween.finished
		_current_node_id = waypoint
		selected_world_node = waypoint
		_sync_canvas_state()
		world_node_reached.emit(waypoint)
		if waypoint == stop_node:
			interrupted = true
			break
	_canvas.travel_pos = Vector2(-1.0, -1.0)
	_canvas.queue_redraw()
	if enter_battle and not interrupted:
		var narration: Variant = nodes[_current_node_id].get("entryNarration", {})
		if narration is Dictionary and not str(narration.get("text", "")).is_empty():
			await _speak(narration, "", "ally", true)
	else:
		world_ready = true
		_sync_canvas_state()
		queue_redraw()
	return {"ok": true, "node": _current_node_id, "interrupted": interrupted}


# 退出世界大地图态并清理所有临时手势、菜单与对白状态。
func leave_world() -> void:
	world_active = false
	world_ready = false
	_unlock_state = Vector3i(-1, 11, -1)
	_choice_active = false
	_focus_pending = false
	if _canvas != null:
		_canvas.travel_pos = Vector2(-1.0, -1.0)
		_canvas.cancel_pointer()
		_sync_canvas_state()
	if choices != null:
		choices.hide()
		_menu_surface.hide()
		dialogue.hide()
	queue_redraw()
	hide()


# 关闭当前打开的世界据点指令菜单或取消出行确认弹窗。
func close_menu() -> void:
	if _choice_active:
		choice_selected.emit(0)
		return
	if choices != null:
		choices.hide()
		_menu_surface.hide()
	queue_redraw()


# 返回世界据点操作菜单或出行确认框当前是否处于打开状态。
func is_menu_open() -> bool:
	return choices != null and choices.visible


# 返回所有可见世界节点的当前屏幕像素中心点快照（供 AppShell.diagnostic_snapshot 采样）。
func diagnostic_world_nodes() -> Array:
	if _canvas == null:
		return []
	_sync_canvas_state()
	return _canvas.diagnostic_nodes()


# 推进当前对白、激活当前聚焦菜单项，或在就绪地图上激活当前选中据点。
func advance() -> void:
	if dialogue != null and dialogue.visible:
		dialogue.advance()
	elif is_menu_open():
		if not NavigableView.activate_focused(choices.get_children()):
			var first: BaseButton = NavigableView.grab_first_enabled(choices.get_children())
			if first != null:
				first.pressed.emit()
	elif world_active and world_ready and not _focus_pending:
		_canvas.cancel_pointer()
		if selected_world_node == _current_node_id:
			_show_world_menu()
		else:
			world_node_requested.emit(selected_world_node)


# 处理返回键：优先推进对白、取消出行确认或关闭据点菜单；基础大地图态保持留在世界内。
func go_back() -> void:
	_canvas.cancel_pointer()
	if dialogue != null and dialogue.visible and not dialogue.notice_mode:
		dialogue.advance()
	elif _choice_active:
		choice_selected.emit(0)
	elif world_active and is_menu_open():
		close_menu()
	elif world_active and world_ready and selected_world_node != _current_node_id:
		_focus_world_node(_current_node_id)


# 处理大地图方向键切换可见据点、菜单上下导航与回车/空格确认。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if is_menu_open() and event.keycode in [KEY_UP, KEY_DOWN]:
		handle_wheel(-1 if event.keycode == KEY_UP else 1)
		return true
	if world_active and not dialogue.visible and not is_menu_open():
		if not world_ready:
			return true
		if (
			event.keycode in [KEY_LEFT, KEY_UP, KEY_RIGHT, KEY_DOWN]
			and not visible_world_nodes.is_empty()
		):
			var dir: int = -1 if event.keycode in [KEY_LEFT, KEY_UP] else 1
			var cur: int = maxi(0, visible_world_nodes.find(selected_world_node))
			_focus_world_node(visible_world_nodes[posmod(cur + dir, visible_world_nodes.size())])
			return true
	if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE, KEY_DOWN]:
		if is_menu_open() and event.keycode == KEY_DOWN:
			return false
		if not (dialogue.visible and dialogue.notice_mode and event.keycode == KEY_DOWN):
			advance()
		return true
	return false


# 滚轮在已展开的菜单行间步进焦点，或在空闲大地图上循环切换可见据点。
func handle_wheel(direction: int) -> void:
	if is_menu_open():
		NavigableView.step_buttons(choices.get_children(), direction)
	elif world_active and world_ready and not dialogue.visible and visible_world_nodes.size() > 1:
		var cur: int = maxi(0, visible_world_nodes.find(selected_world_node))
		var step: int = 1 if direction >= 0 else -1
		_focus_world_node(visible_world_nodes[posmod(cur + step, visible_world_nodes.size())])


# 推进一帧大地图逻辑时钟：仅在精灵帧切换、解锁光圈推进或相机平滑追焦时触发脏帧重绘。
func tick() -> void:
	if (
		world_active
		and (world_ready or _canvas.travel_pos.x >= 0.0)
		and not dialogue.visible
		and not is_menu_open()
	):
		if _canvas.actor_frame_count() > 0:
			_idle_ticks.x += 1
			if _idle_ticks.x >= _idle_ticks.y:
				_idle_ticks.x = 0
				world_actor_frame = (world_actor_frame + 1) % _canvas.actor_frame_count()
				_canvas.actor_frame = world_actor_frame
				_canvas.queue_redraw()
		if _canvas.encounter_frame_count() > 0:
			_encounter_ticks.x += 1
			if _encounter_ticks.x >= _encounter_ticks.y:
				_encounter_ticks.x = 0
				_encounter_ticks.z = (_encounter_ticks.z + 1) % _canvas.encounter_frame_count()
				_canvas.encounter_frame = _encounter_ticks.z
				_canvas.queue_redraw()
	if dialogue != null and dialogue.visible:
		dialogue.tick()
	elif _unlock_state.x >= 0 and _unlock_state.x < _unlock_state.y:
		_unlock_state.x += 1
		_unlock_state.z = floori(float(_unlock_state.x - 1) / 2.0) if _unlock_state.x <= 6 else -1
		_canvas.unlock_phase = _unlock_state.z
		_canvas.queue_redraw()
		if _unlock_state.x == _unlock_state.y:
			world_entrance_completed.emit()
	elif world_active and _focus_pending:
		for axis: int in [0, 1]:
			_canvas.camera.center[axis] = move_toward(
				_canvas.camera.center[axis], _focus_target[axis], 0.25
			)
		_canvas.queue_redraw()
		if _canvas.camera.center.is_equal_approx(_focus_target):
			_focus_pending = false
			world_focus_completed.emit()


func _process(delta: float) -> void:
	if not visible or (not world_active and (dialogue == null or not dialogue.visible)):
		_elapsed = 0.0
		return
	_elapsed += delta
	while _elapsed >= _tick_seconds:
		_elapsed -= _tick_seconds
		tick()


func _notification(what: int) -> void:
	if what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_APPLICATION_PAUSED]:
		if _canvas != null:
			_canvas.cancel_pointer()


func _safe_bounds() -> Rect2:
	if _safe_box == null:
		return Rect2(Vector2.ZERO, size)
	_safe_box.set_safe_area(_safe_area)
	return _safe_box.effective_safe_area()


func _sync_canvas_state() -> void:
	if _canvas == null:
		return
	_canvas.visible_nodes = visible_world_nodes
	_canvas.current_node_id = _current_node_id
	_canvas.next_node_id = _next_node_id
	_canvas.reveal_node_id = _reveal_node_id
	_canvas.selected_node_id = selected_world_node
	_canvas.world_active = world_active
	_canvas.world_ready = world_ready
	_canvas.actor_frame = world_actor_frame
	_canvas.encounter_frame = _encounter_ticks.z
	_canvas.unlock_phase = _unlock_state.z


func _configure_world_view(force: bool = false) -> void:
	if _canvas == null or _content.is_empty():
		return
	_sync_canvas_state()
	_canvas.configure_view(_safe_bounds(), size, force)
	_focus_target = _canvas.camera.center
	if _focus_pending:
		_focus_pending = false
		world_focus_completed.emit()


func _speak(line: Dictionary, heading: String, tone: String, portrait_right: bool = false) -> void:
	var sid: Variant = line.get("speakerId")
	var speakers: Dictionary = _content.get("story", {}).get("speakers", {})
	var speaker: Dictionary = speakers.get(str(int(sid)), {}) if sid != null else {}
	var pid: Variant = speaker.get("portraitId", line.get("portraitId"))
	var face: Texture2D = _assets.story_image("portraits_%02d" % int(pid)) if pid != null else null
	_elapsed = 0.0
	var final_tone: String = (
		"enemy" if int(speaker.get("faction", 0)) == Enums.Faction.ENEMY else tone
	)
	dialogue.present(
		str(line.get("text", "")),
		face,
		str(speaker.get("name", heading)),
		final_tone,
		portrait_right
	)
	_layout()
	await dialogue.completed
	dialogue.hide()
	_layout()


func _choose(option_items: Array) -> int:
	_rebuild_menu_rows(option_items, true)
	var result: int = await choice_selected
	choices.hide()
	_menu_surface.hide()
	queue_redraw()
	return result


# 同步辅助功能解锁状态（控制世界菜单是否展示“换取金币”入口）。
func set_assistance_unlocked(unlocked: bool) -> void:
	_assistance_unlocked = unlocked
	if world_active and choices != null and choices.visible and not _choice_active:
		_show_world_menu()


func _show_world_menu() -> void:
	_canvas.cancel_pointer()
	var items: Array[Dictionary] = [{"id": "inventory", "label": "物品整理"}]
	if _bonus_available:
		items.append({"id": "bonus", "label": "奖励关卡"})
	items.append({"id": "save", "label": "记录存档"})
	items.append({"id": "load", "label": "读取存档"})
	if _assistance_unlocked:
		items.append({"id": "gold", "label": "换取金币"})
	items.append({"id": "title", "label": "回主菜单"})
	if _completed:
		items.append({"id": "chapter_record", "label": "查看通关记录"})
	_rebuild_menu_rows(items, false)


func _rebuild_menu_rows(items: Array, is_choice: bool) -> void:
	for child: Node in choices.get_children():
		choices.remove_child(child)
		child.queue_free()
	for entry: Dictionary in items:
		var row := PixelRowButton.new()
		row.name = ("Choice_%d" % int(entry["id"])) if is_choice else ("World_" + str(entry["id"]))
		row.bind_assets(_assets)
		row.set_px_scale(_px_scale)
		row.configure(str(entry["label"]))
		if is_choice:
			row.pressed.connect(choice_selected.emit.bind(int(entry["id"])))
		else:
			row.pressed.connect(world_action_requested.emit.bind(str(entry["id"])))
		choices.add_child(row)
	choices.show()
	_menu_surface.show()
	_layout()
	NavigableView.grab_first_enabled(choices.get_children())


func _focus_world_node(id: int) -> void:
	selected_world_node = id
	_sync_canvas_state()
	queue_redraw()
	var before: Vector2 = _canvas.camera.center
	var cell: Array = _content["story"]["world"]["nodes"][id]["position"]
	_canvas.camera.focus_cell(Vector2i(int(cell[0]), int(cell[1])))
	_focus_target = _canvas.camera.center
	_canvas.camera.center = before
	_canvas.queue_redraw()
	if not before.is_equal_approx(_focus_target):
		_focus_pending = true
		await world_focus_completed


func _select_world_cell(cell: Vector2i) -> void:
	var nodes: Array = _content["story"]["world"]["nodes"]
	for id: int in visible_world_nodes:
		var pos: Array = nodes[id]["position"]
		if cell == Vector2i(int(pos[0]), int(pos[1])):
			if selected_world_node == id:
				advance()
			else:
				_focus_world_node(id)
			return


func _handle_pointer_input(event: InputEvent) -> void:
	var is_touch: bool = event is InputEventScreenTouch
	var is_click: bool = event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT
	if dialogue != null and dialogue.visible:
		if (is_touch or is_click) and not event.pressed and not event.canceled:
			advance()
		return
	if not world_active or not world_ready:
		return
	if is_menu_open():
		if is_touch or is_click:
			var ptr: int = event.index if is_touch else 1000
			if event.pressed and not event.canceled:
				_canvas.camera.begin_pointer(event.position, ptr)
			elif _canvas.camera.pointer_id == ptr:
				_canvas.cancel_pointer()
				if not event.canceled:
					go_back()
		return
	if (is_touch or is_click) and _hud_rect.has_point(event.position):
		if not event.pressed and not event.canceled:
			advance()
		return
	var picked: Vector2i = _canvas.handle_pointer(event)
	if picked.x >= 0:
		_select_world_cell(picked)


func _layout() -> void:
	if _canvas == null:
		return
	var area: Rect2 = _safe_bounds()
	if not area.has_area():
		return
	_px_scale = PixelTokens.integer_scale(area)
	var u: int = maxi(1, _px_scale)
	_menu_surface.set_px_scale(u)
	var cap_sz: int = PixelTokens.font_size("caption", u)
	var head_sz: int = PixelTokens.font_size("heading", u)
	var pad_y: float = float(5 * u)
	var row_gap: float = float(2 * u)
	var min_hud_h: float = (
		pad_y * 2.0
		+ PixelTheme.FONT.get_height(cap_sz)
		+ row_gap
		+ PixelTheme.FONT.get_height(head_sz)
	)
	var hud_h: float = minf(maxf(min_hud_h, float(38 * u)), area.size.y * 0.22)
	_hud_rect = Rect2(Vector2(area.position.x, area.end.y - hud_h), Vector2(area.size.x, hud_h))
	var map_h: float = maxf(float(Constants.TILE_PIXELS), _hud_rect.position.y)
	_canvas.position = Vector2.ZERO
	_canvas.size = Vector2(size.x, map_h)
	_configure_world_view(false)
	dialogue.set_content_area(area)
	var pad := float(7 * u)
	var row_h: float = maxf(PixelTokens.MIN_TOUCH_PX, float(16 * u))
	for child: Node in choices.get_children():
		if child.has_method("set_px_scale"):
			child.set_px_scale(u)
	var count: int = maxi(1, choices.get_child_count())
	var panel_h: float = minf(
		maxf(64.0, map_h - float(8 * u)),
		pad * 2.0 + float(count) * row_h + float(maxi(0, count - 1) * 3)
	)
	var base_w: int = 208 if _choice_active else (136 if _completed else 116)
	var panel_w: float = maxf(108.0, minf(float(base_w * u), area.size.x - float(12 * u)))
	_menu_surface.size = Vector2(panel_w, panel_h)
	_menu_surface.position = (
		_canvas.position + (_canvas.size - _menu_surface.size) * 0.5
		if _choice_active
		else area.position + Vector2(float(6 * u), float(8 * u))
	)
	choices.position = Vector2(pad, pad)
	choices.size = Vector2(maxf(48.0, panel_w - pad * 2.0), maxf(32.0, panel_h - pad * 2.0))
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_DEEP)
	if not world_active or (dialogue != null and dialogue.visible) or not _hud_rect.has_area():
		return
	var u: int = maxi(1, _px_scale)
	PixelSurface.draw_surface(self, _hud_rect, "card", u, _assets)
	var nodes: Array = _content.get("story", {}).get("world", {}).get("nodes", [])
	var place: String = (
		str(nodes[selected_world_node]["name"])
		if selected_world_node >= 0 and selected_world_node < nodes.size()
		else ""
	)
	var on_cur: bool = selected_world_node == _current_node_id
	var on_next: bool = selected_world_node == _next_node_id
	var has_encounter: bool = _encounter_node >= 0 and _encounter_node == selected_world_node
	var badge: String = "● 当前驻地" if on_cur else ("◆ 下一目标" if on_next else "○ 已通据点")
	var badge_col: Color = (
		PixelTokens.TEXT_GOLD
		if on_cur
		else (PixelTokens.TEXT_POSITIVE if on_next else PixelTokens.TEXT_SECONDARY)
	)
	var role_tag: String = (
		"遭遇战"
		if has_encounter
		else (
			"主线推进"
			if on_next
			else (("整备 · 奖励关卡" if _bonus_available else "整备 · 商店") if on_cur else "往返据点")
		)
	)
	var role_col: Color = (
		PixelTokens.TEXT_DANGER
		if has_encounter
		else (
			PixelTokens.TEXT_GOLD
			if on_next
			else (
				PixelTokens.TEXT_POSITIVE
				if (on_cur and _bonus_available)
				else PixelTokens.TEXT_SECONDARY
			)
		)
	)
	var step_str: String = "通关" if _completed else "第%d战" % _progress_summary.x
	var meta_str := "%s · %dG" % [step_str, _progress_summary.y]
	var pad_x: float = float(6 * u)
	var pad_y: float = float(5 * u)
	var inner := Rect2(
		_hud_rect.position + Vector2(pad_x, pad_y),
		Vector2(
			maxf(0.0, _hud_rect.size.x - pad_x * 2.0), maxf(0.0, _hud_rect.size.y - pad_y * 2.0)
		)
	)
	var cap_sz: int = PixelTokens.font_size("caption", u)
	var head_sz: int = PixelTokens.font_size("heading", u)
	var top_base: float = inner.position.y + PixelTheme.FONT.get_ascent(cap_sz)
	var bot_base: float = maxf(
		(
			inner.position.y
			+ PixelTheme.FONT.get_height(cap_sz)
			+ float(2 * u)
			+ PixelTheme.FONT.get_ascent(head_sz)
		),
		inner.end.y - PixelTheme.FONT.get_descent(head_sz)
	)
	draw_string(
		PixelTheme.FONT,
		Vector2(inner.position.x, top_base),
		badge,
		HORIZONTAL_ALIGNMENT_LEFT,
		inner.size.x * 0.5,
		cap_sz,
		badge_col
	)
	draw_string(
		PixelTheme.FONT,
		Vector2(inner.position.x, top_base),
		meta_str,
		HORIZONTAL_ALIGNMENT_RIGHT,
		inner.size.x,
		cap_sz,
		PixelTokens.TEXT_GOLD
	)
	draw_string(
		PixelTheme.FONT,
		Vector2(inner.position.x, bot_base),
		place,
		HORIZONTAL_ALIGNMENT_LEFT,
		inner.size.x * 0.62,
		head_sz,
		PixelTokens.TEXT_PRIMARY
	)
	draw_string(
		PixelTheme.FONT,
		Vector2(inner.position.x, bot_base),
		role_tag,
		HORIZONTAL_ALIGNMENT_RIGHT,
		inner.size.x,
		cap_sz,
		role_col
	)
