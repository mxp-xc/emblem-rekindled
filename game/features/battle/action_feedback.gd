# 战后与行动反馈播放器（治疗光环/回复步进、掉落/修复/损毁通知、成长结算面板与首次升级教程）。
# 使用 ActionFeedbackPlanner 数据驱动规划队列、MapPresentationDirector 统一光环、PixelSurface 与
# UiAssets 共享缓存，并采用脏 tick 重绘（仅在逻辑 tick 推进时刷新画布）。
extends Control

signal completed

const Planner = preload("res://features/battle/action_feedback_planner.gd")
const GrowthSummary = preload("res://features/battle/growth_summary.gd")
const MapPresenter = preload("res://features/battle/map_presentation_director.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

var playing: bool = false
var current_step: Dictionary = {}
var model: RefCounted
var summary: Control
var _content: Dictionary = {}
var _map: Control
var _hud: Control
var _assets: RefCounted
var _actors: Array = []
var _queue: Array[Dictionary] = []
var _elapsed: float = 0.0
var _tick_seconds: float = 0.065
var _combat: bool = false
var _read_tutorial: bool = false
var _tutorial_lines: PackedStringArray = PackedStringArray()
var _tutorial_row: int = 0
var _tutorial_scroll: int = 0
var _tutorial_clip: Control
var _tutorial_text: Label
var _content_area: Rect2 = Rect2()


# 绑定当前关卡数据、地图画布、底部 HUD 与共享 UiAssets（支持换关幂等原地重绑）。
func setup(
	content: Dictionary, tactical_map: Control, hud: Control, shared_assets: RefCounted = null
) -> void:
	_content = content
	_map = tactical_map
	_hud = hud
	_tick_seconds = float(content["timing"]["tickMillis"]) / 1000.0
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	if summary != null:
		summary.bind_assets(_assets)
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_tutorial_clip = Control.new()
	_tutorial_clip.clip_contents = true
	_tutorial_clip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_tutorial_clip)
	_tutorial_text = Label.new()
	_tutorial_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tutorial_text.add_theme_font_override("font", PixelTheme.FONT)
	_tutorial_text.add_theme_color_override("font_color", PixelTokens.TEXT_PRIMARY)
	_tutorial_clip.add_child(_tutorial_text)
	summary = GrowthSummary.new()
	summary.name = "GrowthSummary"
	summary.bind_assets(_assets)
	add_child(summary)
	if _content_area.has_area():
		summary.set_content_area(_content_area)
	summary.confirmed.connect(_start_next)
	gui_input.connect(_handle_touch)
	resized.connect(queue_redraw)
	set_process(false)
	hide()


# 根据行动结算结果规划并依次播放反馈队列；若玩家阅读完首次升级教程则返回 true。
func play(result: Dictionary, actors: Array, tutorial_seen: bool, player_phase: bool) -> bool:
	_actors = actors.duplicate(true)
	_queue = Planner.sequence(
		result,
		actors,
		_content["interface"],
		tutorial_seen,
		player_phase,
		_content.get("rules", {})
	)
	_combat = result.get("kind") == "combat"
	_read_tutorial = false
	_prepend_action_header(result)
	if _queue.is_empty():
		return false
	playing = true
	_elapsed = 0.0
	if _combat:
		_hud.hide()
	show()
	_start_next()
	set_process(true)
	await completed
	_hud.show()
	return _read_tutorial


# 推进一个 65ms 逻辑 tick（由 _process 或确定性测试驱动）。
func advance() -> void:
	if not playing:
		return
	if current_step.get("kind") == "summary":
		return
	if current_step.get("kind") == "tutorial":
		if _tutorial_scroll > 0:
			_tutorial_scroll = maxi(0, _tutorial_scroll - 7)
			queue_redraw()
		return
	model.advance()
	if current_step["kind"] == "healing":
		_refresh_healed_hp()
	if model.finished:
		_start_next()
	queue_redraw()


# 确认关闭成长面板、跳过轻量化经验条或翻页升级教程。
func go_back() -> void:
	if current_step.get("kind") == "summary":
		summary.confirm()
		return
	if current_step.get("kind") == "exp_toast":
		_start_next()
		return
	if current_step.get("kind") != "tutorial" or _tutorial_scroll > 0:
		return
	_tutorial_row += 1
	if _tutorial_row >= _tutorial_lines.size() - 1:
		_read_tutorial = true
		_start_next()
	else:
		_tutorial_scroll = 19
	queue_redraw()


# 处理成长面板与教程翻页快捷键。
func handle_key(event: InputEventKey) -> bool:
	if current_step.get("kind") == "summary":
		return summary.handle_key(event)
	if (
		(event.is_action_pressed("ui_accept") or event.is_action_pressed("ui_down"))
		and not event.is_echo()
	):
		go_back()
		return true
	return false


# 转发滚轮步进至成长结算面板。
func handle_wheel(direction: int) -> void:
	if current_step.get("kind") == "summary":
		summary.handle_wheel(direction)


# 更新安全叠加区域并同步到成长结算面板。
func set_content_area(area: Rect2) -> void:
	if summary != null:
		summary.set_content_area(area)
	if _content_area != area:
		_content_area = area
		queue_redraw()


func _prepend_action_header(result: Dictionary) -> void:
	if result.get("kind") == "summon_notice":
		_queue.push_front(
			{"kind": "message", "text": "召唤", "durationUnits": 1200, "unit": result["actor"]}
		)
	elif result.get("kind") == "staff_buff":
		(
			_queue
			. push_front(
				{
					"kind": "message",
					"text": _actor(int(result["target"]))["name"],
					"secondLine": "能力提升",
					"durationUnits": 1200,
					"unit": result["target"],
				}
			)
		)
	elif result.get("consumed") == false:
		(
			_queue
			. push_front(
				{
					"kind": "message",
					"text": "没有生命损失，无法使用",
					"durationUnits": 1200,
					"unit": result["actor"],
				}
			)
		)
	elif result.get("kind") == "heal" or int(result.get("healed", 0)) > 0:
		(
			_queue
			. push_front(
				{
					"kind": "healing",
					"unit": result.get("target", result["actor"]),
					"before": int(result["hpBefore"]),
					"after": int(result["hpAfter"]),
				}
			)
		)


func _process(delta: float) -> void:
	if not playing or current_step.get("kind") == "summary":
		return
	_elapsed += delta
	while _elapsed >= _tick_seconds and playing:
		_elapsed -= _tick_seconds
		advance()


func _start_next() -> void:
	_tutorial_clip.hide()
	summary.hide()
	if _queue.is_empty():
		current_step = {}
		playing = false
		set_process(false)
		hide()
		completed.emit()
		return
	current_step = _queue.pop_front()
	_hud.visible = not (_combat or current_step["kind"] == "tutorial")
	if current_step["kind"] == "summary":
		model = null
		summary.present(current_step["rows"])
		queue_redraw()
		return
	var actor: Dictionary = _actor(int(current_step["unit"]))
	if not actor.is_empty():
		_map.view.focus_cell(Vector2i(int(actor["x"]), int(actor["y"])))
		_map.queue_redraw()
	match current_step["kind"]:
		"healing":
			model = _HealingTimeline.new(int(current_step["before"]), int(current_step["after"]))
			_refresh_healed_hp()
		"tutorial":
			_tutorial_row = 0
			_tutorial_scroll = 0
			_tutorial_lines = PackedStringArray()
			var target_tid: int = int(current_step.get("tutorialId", 6))
			for tutorial: Dictionary in _content["story"]["tutorials"]:
				if int(tutorial["id"]) == target_tid:
					_tutorial_lines.append_array(
						PixelTheme.wrap_text(str(tutorial["text"]), 224.0, 12)
					)
			_tutorial_text.text = "\n".join(_tutorial_lines)
			_tutorial_clip.show()
		_:
			model = Planner.new(current_step)
	queue_redraw()


func _actor(id: int) -> Dictionary:
	for actor: Dictionary in _actors:
		if int(actor["id"]) == id:
			return actor
	return {}


func _refresh_healed_hp() -> void:
	var actor: Dictionary = _actor(int(current_step["unit"]))
	if actor.is_empty():
		return
	actor["hp"] = model.hp
	_map.set_units(_actors)
	_hud.present(Vector2i(int(actor["x"]), int(actor["y"])), actor)


func _handle_touch(event: InputEvent) -> void:
	if current_step.get("kind") == "summary":
		return
	if (
		(event is InputEventScreenTouch and not event.pressed and not event.canceled)
		or (
			event is InputEventMouseButton
			and not event.pressed
			and not event.canceled
			and event.button_index == MOUSE_BUTTON_LEFT
		)
	):
		go_back()


func _draw() -> void:
	if current_step.is_empty() or current_step.get("kind") == "summary":
		return
	var bounds: Rect2 = _content_area if _content_area.has_area() else Rect2(Vector2.ZERO, size)
	var area: Rect2 = PixelTheme.portrait_area(bounds.size)
	area.position += bounds.position
	var factor: float = area.size.x / PixelTokens.NATIVE_WIDTH
	var px_scale: int = PixelTokens.integer_scale(area)
	var height: float = (bounds.size.y if _combat else _map.view.viewport_size.y) / factor
	var kind: String = current_step["kind"]
	if kind == "healing":
		if model != null and model.circle_phase >= 0:
			var actor: Dictionary = _actor(int(current_step["unit"]))
			if not actor.is_empty():
				var center: Vector2 = _map.view.screen_at(
					Vector2(float(actor["x"]) + 0.5, float(actor["y"]) + 0.5)
				)
				MapPresenter.draw_aura(
					self, center, _map.view.zoom, model.circle_phase, Color.WHITE
				)
		return
	var panel := Rect2(0.0, 0.0, PixelTokens.NATIVE_WIDTH, 32.0)
	match kind:
		"exp_toast":
			panel.size.y = 40.0
		"message":
			if current_step.has("secondLine") or current_step.has("templateId"):
				panel.size.y = 52.0
			if current_step.has("warehouseNotice"):
				panel.size.y = 70.0
		"tutorial":
			panel = Rect2(0.0, bounds.size.y / factor - 52.0, PixelTokens.NATIVE_WIDTH, 52.0)
	if kind != "tutorial":
		panel.position.y = (height - panel.size.y) * 0.5
	var origin: Vector2 = area.position + panel.position * factor
	var panel_rect := Rect2(origin, panel.size * factor)
	PixelSurface.draw_surface(
		self,
		panel_rect,
		"header" if kind in ["message", "exp_toast"] else "window",
		px_scale,
		_assets,
		kind == "growth",
		true,
		0
	)
	if kind == "exp_toast":
		_draw_exp_toast(origin, panel.size, factor)
	elif kind == "message":
		_draw_message(origin, panel.size, factor)
	elif kind == "tutorial":
		_tutorial_clip.position = origin + Vector2(4.0, 6.0) * factor
		_tutorial_clip.size = Vector2(232.0, 40.0) * factor
		_tutorial_text.position = Vector2(2.0, -_tutorial_row * 19.0 + _tutorial_scroll) * factor
		var font_sz: int = roundi(12.0 * factor)
		_tutorial_text.add_theme_font_size_override("font_size", font_sz)
		_tutorial_text.add_theme_constant_override(
			"line_spacing", roundi(19.0 * factor - PixelTheme.FONT.get_height(font_sz))
		)


func _draw_exp_toast(origin: Vector2, dimensions: Vector2, factor: float) -> void:
	var before: int = int(current_step.get("before", 0))
	var after: int = int(current_step.get("after", 0))
	var amount: int = int(current_step.get("amount", 0))
	var shared: int = int(current_step.get("sharedCount", 0))
	var title: String = "%s  EXP +%d%s" % [
		str(current_step.get("name", "")),
		amount,
		" · 全队共享" if shared > 0 else "",
	]
	_draw_text(
		title,
		origin + Vector2(dimensions.x * 0.5, 16.0) * factor,
		factor,
		PixelTokens.TEXT_GOLD,
		true
	)
	var ratio: float = clampf(float(model.tick) / 7.0, 0.0, 1.0) if model != null else 1.0
	var shown: float = lerpf(float(before), float(after), ratio)
	var bar_w: float = dimensions.x - 66.0
	var bar_pos: Vector2 = origin + Vector2(12.0, 24.0) * factor
	var bar_rect := Rect2(bar_pos, Vector2(bar_w, 7.0) * factor)
	draw_rect(bar_rect.grow(maxf(1.0, factor * 0.5)), PixelTokens.BORDER_OUTER)
	draw_rect(bar_rect, PixelTokens.HP_TRACK)
	draw_rect(
		Rect2(bar_pos, Vector2(bar_w * clampf(shown / 100.0, 0.0, 1.0), 7.0) * factor),
		PixelTokens.TEXT_GOLD
	)
	_draw_text(
		"%d/100" % roundi(shown),
		origin + Vector2(dimensions.x - 48.0, 31.0) * factor,
		factor,
		PixelTokens.TEXT_PRIMARY,
		false
	)


func _draw_message(origin: Vector2, dimensions: Vector2, factor: float) -> void:
	var baseline: float = 21.0
	var notice_icon: Variant = current_step.get("noticeIcon")
	if notice_icon is String and not notice_icon.is_empty():
		var icon: Texture2D = _assets.texture(notice_icon)
		if icon != null:
			var text_w: float = (
				PixelTheme
				. FONT
				. get_string_size(str(current_step["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, 12)
				. x
			)
			var icon_pos := (
				origin
				+ (
					Vector2(
						(dimensions.x - text_w) * 0.5 - icon.get_width() - 2.0,
						(32.0 - icon.get_height()) * 0.5
					)
					* factor
				)
			)
			draw_texture_rect(icon, Rect2(icon_pos, icon.get_size() * factor), false)
	_draw_text(
		str(current_step["text"]),
		origin + Vector2(dimensions.x * 0.5, baseline) * factor,
		factor,
		PixelTokens.TEXT_PRIMARY,
		true
	)
	if current_step.has("secondLine"):
		_draw_text(
			str(current_step["secondLine"]),
			origin + Vector2(dimensions.x * 0.5, 40.0) * factor,
			factor,
			PixelTokens.TEXT_GOLD,
			true
		)
	elif current_step.has("templateId"):
		var tid: int = int(current_step["templateId"])
		var item: Dictionary = _assets.item_meta(tid)
		var item_name: String = str(item.get("name", {}).get("text", item.get("name", "")))
		var name_w: float = (
			PixelTheme.FONT.get_string_size(item_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
		)
		var x: float = (dimensions.x - name_w) * 0.5
		var icon: Texture2D = _assets.item_icon(tid)
		if icon != null:
			draw_texture_rect(
				icon,
				Rect2(origin + Vector2(x - 14.0, 29.0) * factor, icon.get_size() * factor),
				false
			)
		_draw_text(
			item_name, origin + Vector2(x, 40.0) * factor, factor, PixelTokens.TEXT_GOLD, false
		)
		if current_step.has("warehouseNotice"):
			_draw_text(
				str(current_step["warehouseNotice"]),
				origin + Vector2(dimensions.x * 0.5, 59.0) * factor,
				factor,
				PixelTokens.TEXT_GOLD,
				true
			)


func _draw_text(
	value: String, position: Vector2, factor: float, color: Color, centered: bool
) -> void:
	var font_sz: int = roundi(12.0 * factor)
	var draw_pos: Vector2 = position
	if centered:
		draw_pos.x -= (
			PixelTheme.FONT.get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, font_sz).x * 0.5
		)
	draw_string(
		PixelTheme.FONT,
		draw_pos + Vector2(1.0, 1.0),
		value,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1,
		font_sz,
		PixelTokens.TEXT_SHADOW
	)
	draw_string(PixelTheme.FONT, draw_pos, value, HORIZONTAL_ALIGNMENT_LEFT, -1, font_sz, color)


class _HealingTimeline:
	extends RefCounted

	var tick: int = 0
	var hp: int = 0
	var circle_phase: int = -1
	var finished: bool = false
	var _target: int = 0
	var _tail: int = 0

	func _init(before: int, after: int) -> void:
		hp = before
		_target = after
		finished = after < before

	func advance() -> void:
		if finished:
			return
		tick += 1
		circle_phase = floori(float(tick - 1) / 2.0) if tick <= 6 else -1
		if tick == 1:
			return
		if _tail == 0:
			hp = mini(hp + 2, _target)
			if hp == _target:
				_tail = 2
		else:
			_tail += 1
			finished = _tail >= 12
