# 纯剧情过场、序章滚动、路线分支选择、单位进场/增援队列与通关评定通知播放器。
# 按 clean-cut 从原 1213 行 story_player.gd 中剥离全部世界大地图逻辑，彻底消除 gameplay/ 与
# features/menus 跨层/跨功能依赖（指挥官配置由 AppShell 注入回调，章节统计文本由 WorldController 预格式化）。
extends Control

signal choice_selected(value: int)
signal music_requested(kind: String)
signal arrival_queue_completed
signal world_marker_completed
signal opaque_state_changed

const Enums = preload("res://core/domain_enums.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const MessagePanel = preload("res://ui/message_panel.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSoftkeyBar = preload("res://ui/primitives/pixel_softkey_bar.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const PrologueView = preload("res://ui/prologue_view.gd")
const UiAssets = preload("res://ui/ui_assets.gd")
const WorldCutsceneBackdrop = preload("res://features/dialogue/world_cutscene_backdrop.gd")

var prologue: Control
var dialogue: Control
var choices: VBoxContainer
var current_text_index: int = -1
var selected_commander: int = 9
var selected_policy: int = 0
var selected_route: int = -1
var data: Dictionary = {}
var map: Control
var _assets: RefCounted
var _commander_handler: Callable = Callable()
var _commander_configuration: Dictionary = {}
var _elapsed: float = 0.0
var _tick_seconds: float = 0.065
var _route_panel: PanelContainer
var _log_panel: PanelContainer
var _log_label: Label
var _dialogue_log: Array[String] = []
var _skip_dialogue: bool = false
var _softkeys: Control
var _log_btn: Button
var _skip_btn: Button
var _world_scene: RefCounted = WorldCutsceneBackdrop.new()
var _opaque_backdrop: bool = false
var _arrival_queue_updates_remaining: int = 0
var _battle_area: Rect2 = Rect2()
var _safe_area: Rect2 = Rect2()
var _px_scale: int = 3


# 初始化剧情/序章/分支选择控件树，或换关时幂等重绑关卡数据与共享资源缓存。
func setup(
	content: Dictionary,
	tactical_map: Control,
	commander_handler: Callable = Callable(),
	shared_assets: RefCounted = null
) -> void:
	data = content
	map = tactical_map
	_commander_handler = commander_handler
	_tick_seconds = float(data["timing"]["tickMillis"]) / 1000.0
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	_world_scene.bind_assets(content, _assets, _tick_seconds)
	if dialogue != null:
		dialogue.setup(content, _assets)
		prologue.setup(content, _assets, false)
		_softkeys.bind_assets(_assets)
		_layout()
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_route_panel = PanelContainer.new()
	_route_panel.add_theme_stylebox_override("panel", PixelTheme.empty_box(14.0, 12.0))
	add_child(_route_panel)
	_route_panel.hide()
	choices = VBoxContainer.new()
	choices.add_theme_constant_override("separation", 4)
	choices.hide()
	_route_panel.add_child(choices)
	dialogue = MessagePanel.new()
	add_child(dialogue)
	dialogue.setup(content, _assets)
	prologue = PrologueView.new()
	prologue.name = "ChapterPrologue"
	add_child(prologue)
	prologue.setup(content, _assets, false)
	prologue.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	prologue.hide()
	_softkeys = PixelSoftkeyBar.new()
	_softkeys.bind_assets(_assets)
	_softkeys.configure_primary("继续", true, true)
	_softkeys.configure_secondary("记录", false, false)
	_softkeys.configure_back("返回", false, false)
	_softkeys.primary_pressed.connect(advance)
	_softkeys.secondary_pressed.connect(_toggle_log)
	_softkeys.back_pressed.connect(_on_softkey_back)
	add_child(_softkeys)
	_softkeys.hide()
	_build_log_panel()
	gui_input.connect(_handle_touch)
	resized.connect(_layout)
	set_process(false)
	_layout()
	hide()


# 当前是否处于全屏不透明遮挡态（序章/世界背景旁白/通关统计背景），供输入路由器暂停底层地图绘制。
func is_fullscreen_opaque() -> bool:
	return visible and (prologue.visible or _world_scene.active or _opaque_backdrop)


# 返回当前世界大地图过场的只读展示状态（供诊断与黑盒测试核对据点与标记演出）。
func world_scene_state() -> Dictionary:
	return _world_scene.state_snapshot(visible)


# 按序播放剧情指令数组，支持序章、对话、旁白、目标提示、镜头聚焦、进场、路线选择与指挥官配置。
func play(
	sequence: Array, commander_configuration: Dictionary = {}, opaque_backdrop: bool = false
) -> void:
	_commander_configuration = commander_configuration
	_opaque_backdrop = opaque_backdrop
	_dialogue_log.clear()
	_skip_dialogue = false
	if _log_panel != null:
		_log_panel.hide()
	choices.hide()
	_route_panel.hide()
	_softkeys.hide()
	dialogue.hide()
	prologue.hide()
	show()
	opaque_state_changed.emit()
	set_process(true)
	queue_redraw()
	for step: Dictionary in sequence:
		if str(step.get("kind", "")) in ["routeChoice", "commanderSetup", "objective", "notice"]:
			_skip_dialogue = false
		await _step(step)
		var wait_ticks: int = int(step.get("sourceWaitTicksAfter", 0))
		if wait_ticks > 0 and not _skip_dialogue:
			await get_tree().create_timer(wait_ticks * _tick_seconds).timeout
	_skip_dialogue = false
	if _log_panel != null:
		_log_panel.hide()
	current_text_index = -1
	_world_scene.clear()
	_opaque_backdrop = false
	set_process(false)
	hide()
	opaque_state_changed.emit()
	queue_redraw()


# 调用宿主注入的指挥官配置界面回调并记录所选指挥官与方针。
func choose_commander(configuration: Dictionary) -> Dictionary:
	if not configuration.get("candidates") is Array or configuration["candidates"].is_empty():
		return {"ok": false, "error": "NO_ELIGIBLE_COMMANDER"}
	if not _commander_handler.is_valid():
		return {"ok": false, "error": "MISSING_COMMANDER_HANDLER"}
	var selected: Dictionary = await _commander_handler.call(configuration)
	selected_commander = int(selected["commander"])
	selected_policy = int(selected["policy"])
	return {"ok": true, "commander": selected_commander, "policy": selected_policy}


# 顺序播放领域层提交的增援/分身单位进场与现身队列。
func play_unit_arrivals(arrivals: Array) -> void:
	if arrivals.is_empty():
		return
	current_text_index = -1
	show()
	set_process(true)
	dialogue.hide()
	choices.hide()
	_route_panel.hide()
	_softkeys.hide()
	for arrival: Dictionary in arrivals:
		var id: int = int(arrival["unit"])
		var origin: Vector2i = arrival["from"]
		var destination: Vector2i = arrival["to"]
		await _focus_battle(origin)
		_elapsed = 0.0
		_arrival_queue_updates_remaining = 13
		if bool(arrival["revealed"]):
			if origin == destination:
				await _step({"kind": "revealUnits", "unitIds": [id]})
			else:
				await _entrance(
					{
						"unitId": id,
						"from": [origin.x, origin.y],
						"to": [destination.x, destination.y],
					}
				)
		if _arrival_queue_updates_remaining > 0:
			await arrival_queue_completed
	current_text_index = -1
	set_process(false)
	hide()


# 展示阻塞式系统提示弹窗并等待玩家确认关闭。
func show_notice(text: String, button_text: String = "确认") -> void:
	show()
	set_process(true)
	_softkeys.configure_primary(button_text, true, true)
	await _notice({"sourceTextIndex": -1, "text": text})
	_softkeys.configure_primary("继续", true, true)
	set_process(false)
	hide()


# 同步安全战场区域与全屏安全区边界。
func set_battle_area(area: Rect2, safe_area: Rect2 = Rect2()) -> void:
	if _battle_area == area and _safe_area == safe_area:
		return
	_battle_area = area
	_safe_area = safe_area
	_layout()


# 推进当前正在播放的序章、对话或确认当前聚焦的分支选项。
func advance() -> void:
	if _log_panel != null and _log_panel.visible:
		_log_panel.hide()
		return
	if prologue.visible:
		prologue.skip()
	elif dialogue.visible:
		dialogue.advance()
	elif choices.visible:
		NavigableView.activate_focused(choices.get_children())


# 返回/跳过当前过场步骤。
func go_back() -> void:
	if _log_panel != null and _log_panel.visible:
		_log_panel.hide()
		return
	if prologue.visible:
		prologue.skip()
	elif dialogue.visible and (not dialogue.notice_mode or _opaque_backdrop):
		dialogue.advance()


# 处理过场与分支选择的键盘快捷键。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if _log_panel != null and _log_panel.visible and event.keycode in [KEY_UP, KEY_DOWN]:
		handle_wheel(-1 if event.keycode == KEY_UP else 1)
		return true
	if choices.visible and event.keycode in [KEY_UP, KEY_DOWN]:
		handle_wheel(-1 if event.keycode == KEY_UP else 1)
		return true
	if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE, KEY_DOWN]:
		if choices.visible and event.keycode == KEY_DOWN:
			return false
		if dialogue.visible and dialogue.notice_mode and event.keycode == KEY_DOWN:
			return true
		advance()
		return true
	return false


# 滚轮步进路线分支选项或滚动剧情对白记录浮层。
func handle_wheel(direction: int) -> void:
	if _log_panel != null and _log_panel.visible:
		var scroll: ScrollContainer = null
		for child: Node in _log_panel.get_children():
			if child is ScrollContainer:
				scroll = child
				break
		if scroll != null:
			scroll.scroll_vertical = maxi(0, scroll.scroll_vertical + direction * 48)
		return
	if choices.visible:
		NavigableView.step_buttons(choices.get_children(), direction)


# 推进一个 65ms 逻辑 tick（驱动序章滚动、打字机推进、世界过场脉冲与增援队列门限）。
func tick() -> void:
	if _arrival_queue_updates_remaining > 0:
		_arrival_queue_updates_remaining -= 1
		if _arrival_queue_updates_remaining == 0:
			arrival_queue_completed.emit()
	if _world_scene.active:
		var world_tick: Dictionary = _world_scene.tick()
		if bool(world_tick["redraw"]):
			queue_redraw()
		if bool(world_tick["markerCompleted"]):
			world_marker_completed.emit()
	if prologue.visible:
		prologue.tick()
	elif dialogue.visible:
		dialogue.tick()


func _process(delta: float) -> void:
	if (
		not visible
		or (
			not dialogue.visible
			and not prologue.visible
			and _arrival_queue_updates_remaining == 0
			and not _world_scene.active
		)
	):
		_elapsed = 0.0
		return
	_elapsed += delta
	while _elapsed >= _tick_seconds:
		_elapsed -= _tick_seconds
		tick()


func _step(step: Dictionary) -> void:
	match step["kind"]:
		"prologue":
			current_text_index = int(step["text"]["sourceTextIndex"])
			var image: Texture2D = (
				_assets.story_image(str(step["image"])) if step.has("image") else null
			)
			_elapsed = 0.0
			_layout()
			prologue.present(str(step["text"]["text"]), image)
			opaque_state_changed.emit()
			_softkeys.configure_primary("跳过", true, true)
			_softkeys.show()
			await prologue.completed
			prologue.hide()
			opaque_state_changed.emit()
			_softkeys.hide()
		"notice":
			await _notice(
				step["text"], str(step.get("heading", "")), int(step.get("durationUnits", -1))
			)
		"worldNarration":
			_world_scene.begin_narration(step)
			opaque_state_changed.emit()
			music_requested.emit("worldMusic")
			queue_redraw()
			await _speak(step["text"], "", "ally", true)
		"worldMarker":
			var was_active: bool = _world_scene.active
			_world_scene.begin_marker(step)
			if not was_active:
				opaque_state_changed.emit()
			_elapsed = 0.0
			queue_redraw()
			await world_marker_completed
		"enterBattle":
			_world_scene.clear()
			opaque_state_changed.emit()
			music_requested.emit("music")
			queue_redraw()
		"focus":
			await _step_focus(step)
		"dialogue":
			await _speak(step["text"])
		"instruction":
			await _speak(step["text"], "", "narration")
		"objective":
			await _notice(step["text"], str(data["story"]["battleName"]["text"]))
		"battleTitle":
			await _notice(step["text"], "", int(step["sourceDurationUnits"]))
		"missionComplete":
			music_requested.emit("victoryMusic")
			await _notice(step["text"], "", 3000)
		"gameOver":
			music_requested.emit("defeatMusic")
			await _notice(step["text"], "", 2000)
		"unitEntrance":
			await _entrance(step)
		"parallelEntrances":
			await _step_parallel_entrances(step)
		"revealUnits":
			for value: Variant in step["unitIds"]:
				var id: int = int(value)
				map.presentation_hidden_ids.erase(id)
				if id not in map.presentation_revealed_ids:
					map.presentation_revealed_ids.append(id)
			map.queue_redraw()
		"revealFaction":
			map.presentation_hidden_factions.erase(int(step["faction"]))
			map.queue_redraw()
			var wait_t: int = int(step.get("sourceWaitTicks", 0))
			if wait_t > 0:
				await get_tree().create_timer(wait_t * _tick_seconds).timeout
		"commanderSetup":
			var configured: Dictionary = await choose_commander(_commander_configuration)
			if not configured["ok"]:
				selected_commander = -1
				selected_policy = 0
		"tutorial":
			for text: String in data["controls"]["opening"]:
				await _speak({"text": text, "sourceTextIndex": -1}, "操作指引", "narration")
		"routeChoice":
			var options: Array = []
			for route: Dictionary in step["options"]:
				options.append({"id": int(route["routeIndex"]), "label": route["label"]})
			selected_route = await _choose(options)


func _step_focus(step: Dictionary) -> void:
	var position: Variant = (
		_unit_position(int(step["unitId"]))
		if step.has("unitId")
		else Vector2(int(step["cell"][0]), int(step["cell"][1]))
	)
	if position == null:
		return
	var cell := Vector2i(position)
	if bool(step.get("instant", false)):
		map.view.focus_cell(cell)
		map.queue_redraw()
	else:
		await _focus_battle(cell, float(step.get("sourceMaxFocusPixels", 12.0)))
	var hold: int = int(step.get("sourceWaitTicks", 0)) + int(step.get("holdTicksAfter", 0))
	if hold > 0:
		await get_tree().create_timer(hold * _tick_seconds).timeout


func _step_parallel_entrances(step: Dictionary) -> void:
	await _focus_battle(Vector2i(int(step["focus"][0]), int(step["focus"][1])))
	if step["units"].is_empty():
		return
	var tween := create_tween().set_parallel(true)
	var arrivals: int = 0
	for entrance: Dictionary in step["units"]:
		var id: int = int(entrance["unitId"])
		var points: Dictionary = _entrance_points(entrance)
		if points.is_empty():
			continue
		arrivals += 1
		map.presentation_revealed_ids.append(id)
		map.presentation_hidden_ids.erase(id)
		var from: Vector2 = points["from"]
		var to: Vector2 = points["to"]
		map.presentation_positions[id] = from
		tween.tween_method(
			func(pos: Vector2) -> void:
				map.presentation_positions[id] = pos
				map.queue_redraw(),
			from,
			to,
			maxf(_tick_seconds, from.distance_to(to) * 2.0 * _tick_seconds)
		)
	if arrivals > 0:
		await tween.finished
	else:
		tween.kill()
	var hold_after: int = int(step.get("sourceHoldTicksAfter", 0))
	if hold_after > 0:
		await get_tree().create_timer(hold_after * _tick_seconds).timeout


func _entrance(step: Dictionary) -> void:
	var id: int = int(step["unitId"])
	var points: Dictionary = _entrance_points(step)
	if points.is_empty():
		return
	var from: Vector2 = points["from"]
	var to: Vector2 = points["to"]
	await _focus_battle(Vector2i(from))
	map.presentation_positions[id] = from
	map.presentation_revealed_ids.append(id)
	map.presentation_hidden_ids.erase(id)
	var tween := create_tween()
	tween.tween_method(
		func(pos: Vector2) -> void:
			map.presentation_positions[id] = pos
			map.queue_redraw(),
		from,
		to,
		maxf(_tick_seconds, from.distance_to(to) * 2.0 * _tick_seconds)
	)
	await tween.finished


func _entrance_points(step: Dictionary) -> Dictionary:
	var pos: Variant = _unit_position(int(step["unitId"]))
	if pos == null:
		return {}
	if step.has("offset"):
		var offset := Vector2(int(step["offset"][0]), int(step["offset"][1]))
		return {"from": pos + offset, "to": pos}
	return {
		"from": Vector2(int(step["from"][0]), int(step["from"][1])),
		"to": Vector2(int(step["to"][0]), int(step["to"][1])),
	}


func _unit_position(id: int) -> Variant:
	for actor: Dictionary in map.content.get("units", []):
		if int(actor["id"]) == id:
			return map.presentation_positions.get(id, Vector2(int(actor["x"]), int(actor["y"])))
	return null


func _focus_battle(cell: Vector2i, max_pixels: float = 12.0) -> void:
	while true:
		var current: Vector2 = map.view.center * 24.0
		map.view.focus_cell(cell)
		var target: Vector2 = map.view.center * 24.0
		map.view.center = current / 24.0
		if current.is_equal_approx(target):
			return
		for axis: int in [0, 1]:
			var delta: float = target[axis] - current[axis]
			if not is_zero_approx(delta):
				var distance: float = clampf(floorf(absf(delta) * 0.5), 1.0, max_pixels)
				current[axis] = move_toward(current[axis], target[axis], distance)
		map.view.center = current / 24.0
		map.queue_redraw()
		await get_tree().create_timer(_tick_seconds).timeout


func _speak(
	line: Dictionary, heading: String = "", tone: String = "ally", portrait_right: bool = false
) -> void:
	var speaker_id: Variant = line.get("speakerId")
	var speaker: Dictionary = (
		data["story"]["speakers"].get(str(int(speaker_id)), {}) if speaker_id != null else {}
	)
	var speaker_name: String = str(speaker.get("name", heading))
	var line_text: String = str(line["text"])
	_dialogue_log.append(
		("%s：%s" % [speaker_name, line_text]) if not speaker_name.is_empty() else line_text
	)
	if _skip_dialogue:
		return
	if not _world_scene.active and speaker_id != null:
		var pos: Variant = _unit_position(int(speaker_id))
		if pos != null:
			await _focus_battle(Vector2i(pos))
	current_text_index = int(line.get("sourceTextIndex", -1))
	var portrait_id: Variant = speaker.get("portraitId", line.get("portraitId"))
	var face: Texture2D = (
		_assets.story_image("portraits_%02d" % int(portrait_id)) if portrait_id != null else null
	)
	_elapsed = 0.0
	_softkeys.hide()
	if _log_btn != null:
		_log_btn.visible = not _dialogue_log.is_empty()
		_skip_btn.show()
	_layout()
	dialogue.present(
		line_text,
		face,
		speaker_name,
		"enemy" if int(speaker.get("faction", 0)) == Enums.Faction.ENEMY else tone,
		portrait_right
	)
	await dialogue.completed
	if _log_panel != null:
		_log_panel.hide()
	if _log_btn != null:
		_log_btn.hide()
		_skip_btn.hide()
	dialogue.hide()


func _build_log_panel() -> void:
	_log_btn = _make_dialogue_pill("DialogueLogBtn", "记录", _toggle_log)
	_skip_btn = _make_dialogue_pill("DialogueSkipBtn", "跳过", _on_skip_pressed)
	_log_panel = PanelContainer.new()
	_log_panel.name = "DialogueLogPanel"
	_log_panel.add_theme_stylebox_override("panel", PixelTheme.empty_box(12.0, 10.0))
	var surface := PixelSurface.new()
	surface.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	surface.set_variant("window")
	surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	surface.bind_assets(_assets)
	_log_panel.add_child(surface)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_log_panel.add_child(scroll)
	_log_label = Label.new()
	_log_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_log_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_log_label.add_theme_color_override("font_color", PixelTokens.TEXT_PRIMARY)
	_log_label.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	scroll.add_child(_log_label)
	add_child(_log_panel)
	_log_panel.hide()


func _toggle_log() -> void:
	if _log_panel == null or not dialogue.visible:
		return
	if _log_panel.visible:
		_log_panel.hide()
		return
	_log_label.text = "\n\n".join(_dialogue_log)
	_log_panel.show()
	_layout()


func _on_skip_pressed() -> void:
	if _log_panel != null and _log_panel.visible:
		_log_panel.hide()
		return
	if dialogue.visible and not dialogue.notice_mode:
		_skip_dialogue = true
		dialogue.reading = false
		dialogue.completed.emit()
		return
	go_back()


func _on_softkey_back() -> void:
	_on_skip_pressed()


func _notice(line: Dictionary, heading: String = "", duration_units: int = -1) -> void:
	current_text_index = int(line.get("sourceTextIndex", -1))
	_elapsed = 0.0
	dialogue.present_notice(str(line["text"]), heading, duration_units)
	_softkeys.hide()
	_layout()
	await dialogue.completed
	dialogue.hide()


func _choose(options: Array) -> int:
	current_text_index = -1
	for child: Node in choices.get_children():
		choices.remove_child(child)
		child.queue_free()
	for option: Dictionary in options:
		var btn := PixelRowButton.new()
		btn.name = "Choice_" + str(option["id"])
		btn.bind_assets(_assets)
		btn.set_px_scale(_px_scale)
		btn.configure(str(option["label"]), "", null, true)
		var id: int = int(option["id"])
		btn.pressed.connect(func() -> void: choice_selected.emit(id))
		choices.add_child(btn)
	choices.show()
	_route_panel.show()
	_softkeys.hide()
	_layout()
	NavigableView.grab_first_enabled(choices.get_children())
	var result: int = await choice_selected
	choices.hide()
	_route_panel.hide()
	_softkeys.hide()
	return result


func _handle_touch(event: InputEvent) -> void:
	if (
		(event is InputEventScreenTouch and not event.pressed and not event.canceled)
		or (
			event is InputEventMouseButton
			and not event.pressed
			and not event.canceled
			and event.button_index == MOUSE_BUTTON_LEFT
		)
	):
		if dialogue.visible or prologue.visible:
			advance()


func _layout() -> void:
	if _softkeys == null:
		return
	var area: Rect2 = _safe_area if _safe_area.has_area() else Rect2(Vector2.ZERO, size)
	var battle_area: Rect2 = _battle_area if _battle_area.has_area() else Rect2(Vector2.ZERO, size)
	var controls: Rect2 = area if _world_scene.active or _opaque_backdrop else battle_area
	_px_scale = PixelTokens.integer_scale(controls)
	dialogue.set_content_area(controls)
	prologue.set_safe_area(area)
	_softkeys.set_px_scale(_px_scale)
	var bar_h: float = maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * _px_scale))
	_softkeys.position = Vector2(controls.position.x, controls.end.y - bar_h)
	_softkeys.size = Vector2(controls.size.x, bar_h)
	for btn: Control in choices.get_children():
		if btn.has_method("set_px_scale"):
			btn.set_px_scale(_px_scale)
	var panel_w: float = minf(controls.size.x - 32.0, maxf(240.0, float(132 * _px_scale)))
	_route_panel.size = Vector2(panel_w, _route_panel.get_combined_minimum_size().y)
	_route_panel.position = controls.get_center() - _route_panel.size * 0.5
	if _log_btn != null:
		var fsz: int = PixelTokens.font_size("body", _px_scale)
		var pill_h: float = maxf(52.0, float(18 * _px_scale))
		var pad_x: float = maxf(12.0, float(5 * _px_scale))
		var top_y: float = controls.position.y + float(5 * _px_scale)
		_log_btn.add_theme_font_size_override("font_size", fsz)
		_skip_btn.add_theme_font_size_override("font_size", fsz)
		var log_w: float = maxf(
			92.0, PixelTheme.FONT.get_string_size(_log_btn.text, 0, -1, fsz).x + 32.0
		)
		var skip_w: float = maxf(
			92.0, PixelTheme.FONT.get_string_size(_skip_btn.text, 0, -1, fsz).x + 32.0
		)
		_log_btn.position = Vector2(controls.position.x + pad_x, top_y)
		_log_btn.size = Vector2(log_w, pill_h)
		_skip_btn.position = Vector2(controls.end.x - skip_w - pad_x, top_y)
		_skip_btn.size = Vector2(skip_w, pill_h)
	if _log_panel != null and _log_panel.visible:
		_log_label.add_theme_font_size_override("font_size", PixelTokens.font_size("body", _px_scale))
		var pad := float(8 * _px_scale)
		var pill_h: float = maxf(52.0, float(18 * _px_scale))
		var top_off: float = float(8 * _px_scale) + pill_h
		var panel_h: float = maxf(120.0, controls.size.y * 0.52)
		_log_panel.position = Vector2(controls.position.x + pad, controls.position.y + top_off)
		_log_panel.size = Vector2(maxf(120.0, controls.size.x - pad * 2.0), panel_h)
	queue_redraw()


func _make_dialogue_pill(btn_name: String, label_text: String, handler: Callable) -> Button:
	var btn := Button.new()
	btn.name = btn_name
	btn.text = label_text
	btn.focus_mode = Control.FOCUS_NONE
	var box := StyleBoxFlat.new()
	box.bg_color = Color(PixelTokens.BG_HEADER, 0.88)
	box.border_color = PixelTokens.BORDER_METAL
	box.set_border_width_all(1)
	box.set_corner_radius_all(0)
	box.anti_aliasing = false
	var hov: StyleBoxFlat = box.duplicate()
	hov.bg_color = PixelTokens.ROW_HOVER
	hov.border_color = PixelTokens.BORDER_HIGHLIGHT
	btn.add_theme_stylebox_override("normal", box)
	btn.add_theme_stylebox_override("hover", hov)
	btn.add_theme_stylebox_override("pressed", hov)
	btn.add_theme_stylebox_override("focus", hov)
	btn.add_theme_color_override("font_color", PixelTokens.TEXT_PRIMARY)
	btn.add_theme_color_override("font_hover_color", PixelTokens.TEXT_FOCUS)
	btn.pressed.connect(handler)
	add_child(btn)
	btn.hide()
	return btn


func _draw() -> void:
	if _opaque_backdrop:
		draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_DEEP)
	if _world_scene.active:
		var area: Rect2 = _safe_area if _safe_area.has_area() else Rect2(Vector2.ZERO, size)
		_world_scene.draw(self, size, area, _px_scale, _assets)
	if _route_panel != null and _route_panel.visible:
		PixelSurface.draw_surface(
			self, _route_panel.get_rect(), "window", _px_scale, _assets, true, true, 0
		)
