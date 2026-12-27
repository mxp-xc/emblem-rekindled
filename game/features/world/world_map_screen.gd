# 世界大地图纯表现与交互界面（从原巨石 story_player.gd 中独立拆出）。
# 职责：基于 ViewportCamera 渲染世界地图、路线连线、据点状态脉冲、领队与外部注入遭遇敌人的紧包围盒精灵；
# 集成底部拇指友好据点信息卡、PixelSoftkeyBar、PixelRowButton 据点菜单及脏帧重绘时钟，零 gameplay/ 依赖。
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
const ViewportCamera = preload("res://core/viewport_camera.gd")
const FONT = preload("res://ui/fonts/NotoSansCJKsc-Regular.woff2")
const MessagePanel = preload("res://ui/message_panel.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSoftkeyBar = preload("res://ui/primitives/pixel_softkey_bar.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

var world_active: bool = false
var world_ready: bool = false
var visible_world_nodes: Array[int] = []
var selected_world_node: int = 0
var world_actor_frame: int = 0
var dialogue: Control
var choices: VBoxContainer

var _content: Dictionary = {}
var _assets: RefCounted
var _base_dir: String = ""
var _background: Texture2D
var _finger: Texture2D
var _markers: Array[Texture2D] = []
var _actor_frames: Array[Dictionary] = []
var _encounter_frames: Array[Dictionary] = []
var _world_encounter: Variant = null
var _world_view: RefCounted = ViewportCamera.new()
var _world_layer: Control
var _menu_surface: Control
var _softkeys: Control
var _safe_area: Rect2 = Rect2()
var _world_rect: Rect2 = Rect2()
var _hud_rect: Rect2 = Rect2()
var _px_scale: int = 3
var _tick_seconds: float = float(Constants.TICK_MILLIS) / 1000.0
var _elapsed: float = 0.0
var _idle_ticks: Vector2i = Vector2i(0, 6)
var _encounter_ticks: Vector3i = Vector3i(0, 6, 0)
var _unlock_state: Vector3i = Vector3i(-1, 11, -1)
var _node_ids: Vector3i = Vector3i(0, -1, 0)
var _progress_summary: Vector2i = Vector2i(1, 0)
var _flags: int = 0
var _travel_pos := Vector2(-1.0, -1.0)
var _focus_target := Vector2.ZERO
var _focus_pending: bool = false
var _touches: Dictionary = {}


# 初始化世界大地图画布、底部据点信息栏、菜单浮层与对白条，支持换关原地幂等重绑。
func setup(content: Dictionary, shared_assets: RefCounted = null) -> void:
	_content = content
	var entry: Dictionary = content.get("entry", {}) if content.get("entry") is Dictionary else {}
	_base_dir = str(entry.get("spriteDirectory", entry.get("resourceDirectory", "")))
	var timing: Dictionary = (
		content.get("timing", {}) if content.get("timing") is Dictionary else {}
	)
	_tick_seconds = maxf(0.001, float(timing.get("tickMillis", Constants.TICK_MILLIS)) / 1000.0)
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	_bind_world_assets(str(entry.get("resourceDirectory", "")))
	if _world_layer != null:
		_menu_surface.bind_assets(_assets)
		_softkeys.bind_assets(_assets)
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
	_world_layer = Control.new()
	_world_layer.name = "WorldMap"
	_world_layer.clip_contents = true
	_world_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_world_layer.draw.connect(_draw_world)
	add_child(_world_layer)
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
	_softkeys = PixelSoftkeyBar.new()
	_softkeys.bind_assets(_assets)
	for btn: Button in _softkeys.buttons():
		btn.focus_mode = Control.FOCUS_NONE
	_softkeys.primary_pressed.connect(advance)
	_softkeys.secondary_pressed.connect(func() -> void: handle_wheel(1))
	_softkeys.back_pressed.connect(go_back)
	add_child(_softkeys)
	gui_input.connect(_handle_pointer_input)
	resized.connect(_layout)
	_layout()
	hide()


# 更新系统移动安全区，重排地图视口、底部据点信息栏、菜单浮层与软键栏。
func set_safe_area(area: Rect2) -> void:
	if _safe_area != area:
		_safe_area = area
		_layout()


# 进入并展示当前世界进度状态；guidance=true 时播放通关引导对话与新目标节点解锁特效。
func show_world(
	progress: Dictionary, guidance: bool = false, bonus_available: bool = false
) -> void:
	var completed: bool = (
		bool(progress.get("chapterCompleted", false)) and progress.has("chapterResult")
	)
	_flags = (1 if completed else 0) | (2 if bonus_available else 0)
	_progress_summary = Vector2i(int(progress.get("worldStep", 1)), int(progress.get("gold", 0)))
	show()
	world_active = true
	world_ready = false
	world_actor_frame = 0
	_idle_ticks.x = 0
	_unlock_state = Vector3i(-1, 11, -1)
	_travel_pos = Vector2(-1.0, -1.0)
	_focus_pending = false
	_world_view.cancel_pointer()
	_touches.clear()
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
	_node_ids = Vector3i(current_id, next_id, 0)
	music_requested.emit("worldMusic")
	_configure_world_view()
	_sync_softkeys()
	_layout()
	_world_layer.queue_redraw()
	if guidance and next_id >= 0:
		var msg := "进度已保留。菜单可记录、读取存档；已亮起的地点是队伍的下一目标。"
		await _speak({"sourceTextIndex": -1, "portraitId": 10, "text": msg}, "", "ally", true)
		await _focus_world_node(next_id)
		if next_id not in visible_world_nodes:
			visible_world_nodes.append(next_id)
		_node_ids.z = next_id
		_unlock_state = Vector3i(0, 11, -1)
		_elapsed = 0.0
		tick()
		await world_entrance_completed
		await _focus_world_node(current_id)
		await get_tree().create_timer(_tick_seconds * 5.0).timeout
	elif next_id >= 0 and next_id not in visible_world_nodes:
		visible_world_nodes.append(next_id)
	world_ready = true
	_sync_softkeys()
	if guidance:
		_show_world_menu()
	_world_layer.queue_redraw()


# 在世界大地图底部弹出羊皮卷提示消息，确认关闭后恢复原菜单状态。
func show_world_notice(text: String) -> void:
	var restore_menu: bool = is_menu_open() and (_flags & 4) == 0
	choices.hide()
	_menu_surface.hide()
	_sync_softkeys()
	await _speak({"sourceTextIndex": -1, "text": text}, "", "narration")
	if restore_menu:
		_show_world_menu()
	else:
		_sync_softkeys()


# 由 WorldController 注入或清除大地图随机遭遇标记及对应的敌人地图待机动画定义。
func set_world_encounter(marker: Variant, animation_def: Dictionary = {}) -> void:
	_world_encounter = marker.duplicate(true) if marker is Dictionary else null
	_encounter_frames.clear()
	_encounter_ticks = Vector3i(0, 6, 0)
	if _world_encounter is Dictionary and not animation_def.is_empty():
		_encounter_frames = _bind_animation_frames(animation_def)
		_encounter_ticks.y = maxi(
			1, roundi(float(animation_def.get("idleStepSeconds", 0.39)) / _tick_seconds)
		)
	if _world_layer != null:
		_world_layer.queue_redraw()


# 弹出前往目标据点的二次确认选项，玩家确认返回 true，取消返回 false。
func confirm_travel(node_id: int) -> bool:
	_flags |= 4
	var place := str(_content["story"]["world"]["nodes"][node_id]["name"])
	var res: int = await _choose([{"id": 1, "label": "前往" + place}, {"id": 0, "label": "返回"}])
	_flags &= ~4
	_sync_softkeys()
	return res == 1


# 弹出进入特典奖励关卡的二次确认选项，取消时自动恢复世界指令菜单。
func confirm_bonus_battle() -> bool:
	_flags |= 4
	var res: int = await _choose([{"id": 1, "label": "前往奖励关卡"}, {"id": 0, "label": "返回"}])
	_flags &= ~4
	if res != 1:
		_show_world_menu()
	else:
		_sync_softkeys()
	return res == 1


# 沿 WorldController 规划好的路点序列逐段缓动移动领队精灵，途中命中遭遇节点时提前中断。
func travel_along(waypoints: Array, enter_battle: bool = true, stop_node: int = -1) -> Dictionary:
	world_ready = false
	choices.hide()
	_menu_surface.hide()
	_world_view.cancel_pointer()
	_touches.clear()
	_sync_softkeys()
	var nodes: Array = _content["story"]["world"]["nodes"]
	var interrupted: bool = false
	for raw_wp: Variant in waypoints:
		var waypoint: int = int(raw_wp)
		var p_from: Array = nodes[_node_ids.x]["position"]
		var p_to: Array = nodes[waypoint]["position"]
		var from := Vector2(float(p_from[0]), float(p_from[1]))
		var to := Vector2(float(p_to[0]), float(p_to[1]))
		_travel_pos = from
		var tween: Tween = create_tween()
		tween.tween_method(
			func(pt: Vector2) -> void:
				_travel_pos = pt
				_world_view.focus_cell(Vector2i(pt.round()))
				_world_layer.queue_redraw(),
			from,
			to,
			maxf(_tick_seconds, from.distance_to(to) * 2.0 * _tick_seconds)
		)
		await tween.finished
		_node_ids.x = waypoint
		selected_world_node = waypoint
		world_node_reached.emit(waypoint)
		if waypoint == stop_node:
			interrupted = true
			break
	_travel_pos = Vector2(-1.0, -1.0)
	_world_layer.queue_redraw()
	if enter_battle and not interrupted:
		var narration: Variant = nodes[_node_ids.x].get("entryNarration", {})
		if narration is Dictionary and not str(narration.get("text", "")).is_empty():
			await _speak(narration, "", "ally", true)
	else:
		world_ready = true
		_sync_softkeys()
	return {"ok": true, "node": _node_ids.x, "interrupted": interrupted}


# 退出世界大地图态并清理所有临时手势、菜单与对白状态。
func leave_world() -> void:
	world_active = false
	world_ready = false
	_unlock_state = Vector3i(-1, 11, -1)
	_flags &= ~4
	_travel_pos = Vector2(-1.0, -1.0)
	_focus_pending = false
	_world_view.cancel_pointer()
	_touches.clear()
	if choices != null:
		choices.hide()
		_menu_surface.hide()
		dialogue.hide()
	_sync_softkeys()
	hide()


# 关闭当前打开的世界据点指令菜单或取消出行确认弹窗。
func close_menu() -> void:
	if (_flags & 4) != 0:
		choice_selected.emit(0)
		return
	if choices != null:
		choices.hide()
		_menu_surface.hide()
	_sync_softkeys()


# 返回世界据点操作菜单或出行确认框当前是否处于打开状态。
func is_menu_open() -> bool:
	return choices != null and choices.visible


# 返回所有可见世界节点的当前屏幕像素中心点快照（供 AppShell.diagnostic_snapshot 采样）。
func diagnostic_world_nodes() -> Array:
	var result: Array = []
	if not world_active:
		return result
	var nodes: Array = _content.get("story", {}).get("world", {}).get("nodes", [])
	for id: int in visible_world_nodes:
		if id >= 0 and id < nodes.size():
			var cell: Array = nodes[id]["position"]
			var pt: Vector2 = _world_view.screen_at(
				Vector2(float(cell[0]) + 0.5, float(cell[1]) + 0.5)
			)
			result.append({"id": id, "screen": [pt.x, pt.y]})
	return result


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
		_world_view.cancel_pointer()
		if selected_world_node == _node_ids.x:
			_show_world_menu()
		else:
			world_node_requested.emit(selected_world_node)


# 处理返回键：优先推进对白、取消出行确认或关闭据点菜单；基础大地图态保持留在世界内。
func go_back() -> void:
	_world_view.cancel_pointer()
	_touches.clear()
	if dialogue != null and dialogue.visible and not dialogue.notice_mode:
		dialogue.advance()
	elif (_flags & 4) != 0:
		choice_selected.emit(0)
	elif world_active and is_menu_open():
		close_menu()
	elif world_active and world_ready and selected_world_node != _node_ids.x:
		_focus_world_node(_node_ids.x)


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
		and (world_ready or _travel_pos.x >= 0.0)
		and not dialogue.visible
		and not is_menu_open()
	):
		if not _actor_frames.is_empty():
			_idle_ticks.x += 1
			if _idle_ticks.x >= _idle_ticks.y:
				_idle_ticks.x = 0
				world_actor_frame = (world_actor_frame + 1) % _actor_frames.size()
				_world_layer.queue_redraw()
		if not _encounter_frames.is_empty():
			_encounter_ticks.x += 1
			if _encounter_ticks.x >= _encounter_ticks.y:
				_encounter_ticks.x = 0
				_encounter_ticks.z = (_encounter_ticks.z + 1) % _encounter_frames.size()
				_world_layer.queue_redraw()
	if dialogue != null and dialogue.visible:
		dialogue.tick()
	elif _unlock_state.x >= 0 and _unlock_state.x < _unlock_state.y:
		_unlock_state.x += 1
		_unlock_state.z = floori(float(_unlock_state.x - 1) / 2.0) if _unlock_state.x <= 6 else -1
		_world_layer.queue_redraw()
		if _unlock_state.x == _unlock_state.y:
			world_entrance_completed.emit()
	elif world_active and _focus_pending:
		for axis: int in [0, 1]:
			_world_view.center[axis] = move_toward(
				_world_view.center[axis], _focus_target[axis], 0.25
			)
		_world_layer.queue_redraw()
		if _world_view.center.is_equal_approx(_focus_target):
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
		_world_view.cancel_pointer()
		_touches.clear()


func _bind_world_assets(res_dir: String) -> void:
	_finger = _assets.texture("finger")
	_markers.clear()
	for key: String in ["b0", "b1"]:
		var tex: Texture2D = _assets.story_image(key)
		if tex != null:
			_markers.append(tex)
	var world_data: Variant = _content.get("story", {}).get("world", {})
	if world_data is Dictionary:
		_background = _load_tex(res_dir, str(world_data.get("texture", "")))
	var units_anim: Variant = _content.get("mapAnimations", {}).get("units", {})
	if units_anim is Dictionary and units_anim.get("0") is Dictionary:
		var leader_def: Dictionary = units_anim["0"]
		_actor_frames = _bind_animation_frames(leader_def)
		_idle_ticks.y = maxi(
			1, roundi(float(leader_def.get("idleStepSeconds", 0.39)) / _tick_seconds)
		)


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


func _safe_bounds() -> Rect2:
	var full := Rect2(Vector2.ZERO, size)
	if not _safe_area.has_area() or not full.has_area():
		return full if full.has_area() else _safe_area
	var clipped: Rect2 = Rect2(_safe_area.position - position, _safe_area.size).intersection(full)
	return clipped if clipped.has_area() else full


func _configure_world_view() -> void:
	if _world_layer == null or _content.is_empty() or _world_layer.size.x <= 0.0:
		return
	_world_view.cancel_pointer()
	_touches.clear()
	var area: Rect2 = _safe_bounds()
	var factor: float = minf(
		area.size.x / PixelTokens.NATIVE_WIDTH, area.size.y / PixelTokens.NATIVE_HEIGHT
	)
	var world_data: Dictionary = _content["story"]["world"]
	_world_view.zoom = maxf(factor, _world_layer.size.y / 275.0)
	_world_view.configure(
		Vector2i(int(world_data["width"]), int(world_data["height"])),
		_world_layer.size,
		_world_layer.position,
		size
	)
	var nodes: Array = world_data["nodes"]
	if selected_world_node >= 0 and selected_world_node < nodes.size():
		var cell: Array = nodes[selected_world_node]["position"]
		_world_view.focus_cell(Vector2i(int(cell[0]), int(cell[1])))
	_focus_target = _world_view.center
	_world_rect = Rect2(_world_layer.position, _world_layer.size)
	if _focus_pending:
		_focus_pending = false
		world_focus_completed.emit()


func _sync_softkeys() -> void:
	if _softkeys == null:
		return
	if dialogue != null and dialogue.visible:
		_softkeys.configure_primary("继续", true, true)
		_softkeys.configure_secondary("", false, false)
		_softkeys.configure_back("", false, false)
	elif is_menu_open():
		_softkeys.configure_primary("确认", true, true)
		_softkeys.configure_secondary("", false, false)
		_softkeys.configure_back("返回", true, true)
	elif world_active and world_ready:
		var on_cur: bool = selected_world_node == _node_ids.x
		var multi: bool = visible_world_nodes.size() > 1
		_softkeys.configure_primary("据点菜单" if on_cur else "前往据点", true, true)
		_softkeys.configure_secondary("切换据点", multi, multi)
		_softkeys.configure_back("回驻地", not on_cur, not on_cur)
	else:
		_softkeys.configure_primary("", false, false)
		_softkeys.configure_secondary("", false, false)
		_softkeys.configure_back("", false, false)
	queue_redraw()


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
	_sync_softkeys()
	_layout()
	await dialogue.completed
	dialogue.hide()
	_sync_softkeys()
	_layout()


func _choose(option_items: Array) -> int:
	_rebuild_menu_rows(option_items, true)
	var result: int = await choice_selected
	choices.hide()
	_menu_surface.hide()
	_sync_softkeys()
	return result


func _show_world_menu() -> void:
	_world_view.cancel_pointer()
	var items: Array[Dictionary] = [{"id": "inventory", "label": "物品整理"}]
	if (_flags & 2) != 0:
		items.append({"id": "bonus", "label": "奖励关卡"})
	for entry: Array in [["save", "记录存档"], ["load", "读取存档"], ["gold", "换取金币"], ["title", "回主菜单"]]:
		items.append({"id": entry[0], "label": entry[1]})
	if (_flags & 1) != 0:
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
	_sync_softkeys()
	_layout()
	NavigableView.grab_first_enabled(choices.get_children())


func _focus_world_node(id: int) -> void:
	selected_world_node = id
	_sync_softkeys()
	var before: Vector2 = _world_view.center
	var cell: Array = _content["story"]["world"]["nodes"][id]["position"]
	_world_view.focus_cell(Vector2i(int(cell[0]), int(cell[1])))
	_focus_target = _world_view.center
	_world_view.center = before
	_world_layer.queue_redraw()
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
				_world_view.begin_pointer(event.position, ptr)
			elif _world_view.pointer_id == ptr:
				_world_view.cancel_pointer()
				if not event.canceled:
					go_back()
		return
	var prev_center: Vector2 = _world_view.center
	var bounds := Rect2(_world_view.viewport_origin, _world_view.viewport_size)
	if is_click or is_touch:
		var ptr: int = event.index if is_touch else 1000
		if event.pressed and not event.canceled and bounds.has_point(event.position):
			if is_touch:
				_touches[ptr] = event.position
			if not is_touch or _touches.size() == 1:
				_world_view.begin_pointer(event.position, ptr)
			else:
				_world_view.cancel_pointer()
		elif not event.pressed:
			if is_touch:
				_touches.erase(ptr)
			if event.canceled:
				_world_view.cancel_pointer()
			else:
				_select_world_cell(_world_view.end_pointer(event.position, ptr))
	elif event is InputEventMouseMotion:
		_world_view.drag_pointer(event.position, 1000)
	elif event is InputEventScreenDrag:
		_world_view.drag_pointer(event.position, event.index)
	if not _world_view.center.is_equal_approx(prev_center):
		_world_layer.queue_redraw()


func _layout() -> void:
	if _world_layer == null:
		return
	var area: Rect2 = _safe_bounds()
	if not area.has_area():
		return
	_px_scale = PixelTokens.integer_scale(area)
	var u: int = maxi(1, _px_scale)
	_menu_surface.set_px_scale(u)
	_softkeys.set_px_scale(u)
	var bar_h: float = minf(
		maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * u)), area.size.y * 0.17
	)
	_softkeys.position = Vector2(area.position.x, area.end.y - bar_h)
	_softkeys.size = Vector2(area.size.x, bar_h)
	var hud_h: float = clampf(float(28 * u), 36.0, area.size.y * 0.16)
	_hud_rect = Rect2(
		Vector2(area.position.x, _softkeys.position.y - hud_h), Vector2(area.size.x, hud_h)
	)
	var map_h: float = maxf(float(Constants.TILE_PIXELS), area.size.y - bar_h - hud_h)
	_world_layer.position = area.position
	_world_layer.size = Vector2(area.size.x, map_h)
	if _world_rect != Rect2(_world_layer.position, _world_layer.size):
		_configure_world_view()
	dialogue.set_content_area(Rect2(area.position, Vector2(area.size.x, area.size.y - bar_h)))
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
	var base_w: int = 208 if (_flags & 4) != 0 else (136 if (_flags & 1) != 0 else 116)
	var panel_w: float = maxf(108.0, minf(float(base_w * u), area.size.x - float(12 * u)))
	_menu_surface.size = Vector2(panel_w, panel_h)
	_menu_surface.position = (
		_world_layer.position + (_world_layer.size - _menu_surface.size) * 0.5
		if (_flags & 4) != 0
		else area.position + Vector2(float(6 * u), float(8 * u))
	)
	choices.position = Vector2(pad, pad)
	choices.size = Vector2(maxf(48.0, panel_w - pad * 2.0), maxf(32.0, panel_h - pad * 2.0))
	queue_redraw()


func _node_origin(id: int) -> Vector2:
	var cell: Array = _content["story"]["world"]["nodes"][id]["position"]
	return _world_view.screen_at(Vector2(float(cell[0]), float(cell[1]))) - _world_layer.position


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
	var on_cur: bool = selected_world_node == _node_ids.x
	var on_next: bool = selected_world_node == _node_ids.y
	var badge: String = "● 当前驻地" if on_cur else ("◆ 下一目标" if on_next else "○ 已通据点")
	var badge_col: Color = (
		PixelTokens.TEXT_GOLD
		if on_cur
		else (PixelTokens.TEXT_POSITIVE if on_next else PixelTokens.TEXT_SECONDARY)
	)
	var step_str: String = "通关" if (_flags & 1) != 0 else "第%d战" % _progress_summary.x
	var meta_str := "%s · %dG" % [step_str, _progress_summary.y]
	var inner: Rect2 = _hud_rect.grow(-float(6 * u))
	var cap_sz: int = PixelTokens.font_size("caption", u)
	var head_sz: int = PixelTokens.font_size("heading", u)
	var top_base: float = inner.position.y + FONT.get_ascent(cap_sz)
	var bot_base: float = inner.end.y - FONT.get_descent(head_sz)
	draw_string(
		FONT,
		Vector2(inner.position.x, top_base),
		badge,
		HORIZONTAL_ALIGNMENT_LEFT,
		inner.size.x * 0.5,
		cap_sz,
		badge_col
	)
	draw_string(
		FONT,
		Vector2(inner.position.x, top_base),
		meta_str,
		HORIZONTAL_ALIGNMENT_RIGHT,
		inner.size.x,
		cap_sz,
		PixelTokens.TEXT_GOLD
	)
	draw_string(
		FONT,
		Vector2(inner.position.x, bot_base),
		place,
		HORIZONTAL_ALIGNMENT_LEFT,
		inner.size.x,
		head_sz,
		PixelTokens.TEXT_PRIMARY
	)


func _draw_world() -> void:
	if _background == null or _content.is_empty():
		return
	var zoom: float = _world_view.zoom
	var bg_pos: Vector2 = _world_view.screen_at(Vector2.ZERO) - _world_layer.position
	_world_layer.draw_texture_rect(_background, Rect2(bg_pos, _background.get_size() * zoom), false)
	var half_tile := Vector2(12.0, 12.0) * zoom
	for idx: int in range(1, visible_world_nodes.size()):
		var p0: Vector2 = _node_origin(visible_world_nodes[idx - 1]) + half_tile
		var p1: Vector2 = _node_origin(visible_world_nodes[idx]) + half_tile
		_world_layer.draw_line(p0, p1, PixelTokens.BORDER_OUTER, maxf(3.0, zoom * 2.2))
		_world_layer.draw_line(p0, p1, PixelTokens.TEXT_GOLD, maxf(1.0, zoom * 1.1))
	var nodes: Array = _content["story"]["world"]["nodes"]
	for id: int in visible_world_nodes:
		var center: Vector2 = _node_origin(id) + half_tile
		if id == _node_ids.y:
			var pulse_r: float = (10.5 if world_actor_frame % 2 == 0 else 8.5) * zoom
			_world_layer.draw_arc(
				center, pulse_r, 0.0, TAU, 32, PixelTokens.TEXT_FOCUS, maxf(1.5, zoom)
			)
		elif id == _node_ids.x:
			_world_layer.draw_arc(
				center, 8.0 * zoom, 0.0, TAU, 32, PixelTokens.FACTION_PLAYER, maxf(1.5, zoom)
			)
		var mid: int = int(nodes[id]["markerId"])
		if mid < 0 or mid >= _markers.size():
			_world_layer.draw_circle(center, 4.0 * zoom, PixelTokens.BORDER_OUTER)
			_world_layer.draw_circle(
				center,
				3.0 * zoom,
				PixelTokens.TEXT_GOLD if id == _node_ids.y else PixelTokens.BORDER_HIGHLIGHT
			)
			_world_layer.draw_circle(center, 1.8 * zoom, PixelTokens.FACTION_PLAYER)
		else:
			var m_sz: Vector2 = _markers[mid].get_size() * zoom
			_world_layer.draw_texture_rect(
				_markers[mid],
				Rect2(center + Vector2(0.0, 12.0 * zoom) - m_sz * Vector2(0.5, 1.0), m_sz),
				false
			)
	if _world_encounter is Dictionary and not _encounter_frames.is_empty():
		var ef: Dictionary = _encounter_frames[_encounter_ticks.z % _encounter_frames.size()]
		var eo: Vector2 = _node_origin(int(_world_encounter["node"]))
		_world_layer.draw_texture_rect(
			ef["texture"], Rect2(eo + ef["offset"] * zoom, ef["size"] * zoom), false
		)
	if not _actor_frames.is_empty():
		var af: Dictionary = _actor_frames[world_actor_frame % _actor_frames.size()]
		var ao: Vector2 = (
			_world_view.screen_at(_travel_pos) - _world_layer.position
			if _travel_pos.x >= 0.0
			else _node_origin(_node_ids.x)
		)
		_world_layer.draw_texture_rect(
			af["texture"], Rect2(ao + af["offset"] * zoom, af["size"] * zoom), false
		)
	if world_active and world_ready and _finger != null:
		var bob: float = 2.0 * zoom if world_actor_frame % 2 == 1 else 0.0
		var f_sz: Vector2 = _finger.get_size() * zoom
		_world_layer.draw_texture_rect(
			_finger,
			Rect2(
				_node_origin(selected_world_node) + Vector2(-bob, 12.0 * zoom) - f_sz * 0.5, f_sz
			),
			false
		)
	if _unlock_state.z >= 0:
		var cc: Vector2 = _node_origin(_node_ids.z) + half_tile
		if _unlock_state.z in [0, 1]:
			var rad: float = (5.0 if _unlock_state.z == 0 else 10.0) * zoom
			_world_layer.draw_circle(cc, rad, PixelTokens.BORDER_HIGHLIGHT)
			_world_layer.draw_circle(cc, maxf(1.0, rad - 2.0 * zoom), PixelTokens.TEXT_GOLD)
		elif _unlock_state.z == 2:
			_world_layer.draw_arc(
				cc, 12.0 * zoom, 0.0, TAU, 48, PixelTokens.TEXT_FOCUS, maxf(1.0, zoom)
			)
			_world_layer.draw_arc(
				cc, 10.5 * zoom, 0.0, TAU, 48, PixelTokens.BORDER_GOLD, maxf(1.0, zoom)
			)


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
