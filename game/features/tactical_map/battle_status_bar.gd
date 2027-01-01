# 战场顶部独立状态栏（回合数、剩余可行动人数、一键切未行动/结束回合）。
# 视觉与底部 MapHud 保持同一套暗石板深蓝底板与银白金属分隔线，右侧预留给全局设置入口。
extends Control

signal cycle_ready_pressed
signal end_turn_pressed

const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")

var _turn_button: Button
var _round_number: int = 1
var _ready_count: int = 0
var _total_count: int = 0
var _px_scale: int = 2
var _turn_rect: Rect2 = Rect2()
var _top_bleed: float = 0.0


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_turn_button = _make_button("TurnReadyButton", _on_turn_pressed)
	resized.connect(_layout)
	hide()


# 计算当前安全区下的顶栏高度（与底部 MapHud 按同一基准缩放，留足上下呼吸空间）。
static func preferred_height(safe: Rect2) -> float:
	var factor: float = PixelTokens.pixel_factor(safe)
	return clampf(32.0 * factor, 52.0, 68.0)


# 更新回合数与未行动单位统计并刷新布局。
func present(readiness: Dictionary, _danger_active: bool = false) -> void:
	_round_number = int(readiness.get("round", 1))
	_ready_count = int(readiness.get("ready", 0))
	_total_count = int(readiness.get("total", 0))
	var all_done: bool = _total_count > 0 and _ready_count == 0
	_turn_button.text = (
		"第%d回合 · 结束回合" % _round_number
		if all_done
		else "第%d回合 · 余%d/%d" % [_round_number, _ready_count, _total_count]
	)
	_turn_button.add_theme_color_override(
		"font_color", PixelTokens.TEXT_GOLD if all_done else PixelTokens.TEXT_PRIMARY
	)
	_layout()
	queue_redraw()


# 按战场渲染宽度与顶栏高度定位独立顶栏并同步像素缩放倍率；top_bleed 用于将顶栏底色延伸覆盖至刘海/挖孔区顶部。
func set_content_area(area: Rect2, bar_height: float = 0.0, top_bleed: float = 0.0) -> void:
	if not area.has_area():
		return
	_px_scale = maxi(1, PixelTokens.integer_scale(area))
	_top_bleed = maxf(0.0, top_bleed)
	var content_h: float = bar_height if bar_height > 0.0 else preferred_height(area)
	position = Vector2(area.position.x, area.position.y - _top_bleed)
	size = Vector2(area.size.x, content_h + _top_bleed)
	_layout()
	queue_redraw()


func _make_button(btn_name: String, handler: Callable) -> Button:
	var btn := Button.new()
	btn.name = btn_name
	btn.focus_mode = Control.FOCUS_NONE
	btn.flat = true
	btn.mouse_filter = Control.MOUSE_FILTER_STOP
	btn.add_theme_stylebox_override("normal", PixelTheme.empty_box(6.0, 2.0))
	btn.add_theme_stylebox_override("hover", PixelTheme.empty_box(6.0, 2.0))
	btn.add_theme_stylebox_override("pressed", PixelTheme.empty_box(6.0, 2.0))
	btn.add_theme_stylebox_override("focus", PixelTheme.empty_box(6.0, 2.0))
	btn.add_theme_color_override("font_hover_color", PixelTokens.TEXT_FOCUS)
	btn.add_theme_color_override("font_pressed_color", PixelTokens.TEXT_GOLD)
	btn.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	btn.add_theme_constant_override("shadow_offset_x", 1)
	btn.add_theme_constant_override("shadow_offset_y", 1)
	btn.pressed.connect(handler)
	btn.mouse_entered.connect(queue_redraw)
	btn.mouse_exited.connect(queue_redraw)
	btn.button_down.connect(queue_redraw)
	btn.button_up.connect(queue_redraw)
	add_child(btn)
	return btn


func _on_turn_pressed() -> void:
	if _total_count > 0 and _ready_count == 0:
		end_turn_pressed.emit()
	else:
		cycle_ready_pressed.emit()


func _layout() -> void:
	if _turn_button == null or size.x <= 0.0:
		return
	var u: int = maxi(1, _px_scale)
	var content_top: float = _top_bleed
	var content_h: float = maxf(28.0, size.y - content_top - 1.0)
	var fsz: int = PixelTokens.font_size("body", u)
	var pad_x: float = maxf(10.0, float(5 * u))
	var btn_h: float = clampf(content_h - 12.0, 28.0, content_h - 8.0)
	var btn_y: float = content_top + floorf((content_h - btn_h) * 0.5)
	_turn_button.add_theme_font_size_override("font_size", fsz)
	var turn_text_w: float = PixelTheme.FONT.get_string_size(_turn_button.text, 0, -1, fsz).x
	var right_reserve: float = maxf(112.0, float(46 * u))
	var turn_w: float = clampf(turn_text_w + float(18 * u), 112.0, maxf(112.0, size.x - right_reserve))
	_turn_rect = Rect2(Vector2(pad_x, btn_y), Vector2(turn_w, btn_h))
	var hit_h: float = maxf(PixelTokens.MIN_TOUCH_PX, content_h)
	var hit_y: float = content_top + floorf((content_h - hit_h) * 0.5)
	_turn_button.position = Vector2(_turn_rect.position.x + float(5 * u), hit_y)
	_turn_button.size = Vector2(_turn_rect.size.x - float(5 * u), hit_h)
	_turn_button.alignment = HORIZONTAL_ALIGNMENT_LEFT


func _draw() -> void:
	if size.x <= 0.0 or size.y <= 0.0:
		return
	var u: int = maxi(1, _px_scale)
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_HEADER)
	draw_rect(Rect2(0.0, size.y - 1.0, size.x, 1.0), PixelTokens.BORDER_METAL)
	var all_done: bool = _total_count > 0 and _ready_count == 0
	if _turn_rect.has_area():
		var t_rect: Rect2 = _turn_rect
		if _turn_button.button_pressed:
			t_rect.position.y += 1.0
		if all_done or _turn_button.is_hovered() or _turn_button.button_pressed:
			var fill: Color = (
				PixelTokens.ROW_LOCKED
				if all_done
				else (PixelTokens.ROW_PRESSED if _turn_button.button_pressed else PixelTokens.ROW_HOVER)
			)
			draw_rect(t_rect, fill)
			draw_rect(
				t_rect,
				PixelTokens.BORDER_GOLD if all_done else PixelTokens.BORDER_METAL,
				false,
				1.0
			)
		var stripe_h: float = maxf(12.0, t_rect.size.y - 10.0)
		var stripe := Rect2(
			Vector2(t_rect.position.x + float(2 * u), t_rect.get_center().y - stripe_h * 0.5),
			Vector2(maxf(3.0, float(2 * u)), stripe_h)
		)
		draw_rect(stripe.grow(1.0), PixelTokens.BORDER_OUTER)
		draw_rect(stripe, PixelTokens.BORDER_GOLD if all_done else PixelTokens.FACTION_PLAYER)
