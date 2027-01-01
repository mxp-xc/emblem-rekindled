# 像素战棋标准列表行按钮原语。
# 内置左侧图标槽位、主标题、金色已装备 E 徽标、右对齐等宽数值列、呼吸 finger 焦点光标、
# 琥珀锁定源项高亮态及 2px 按压下沉触觉反馈；最小触控高度 >= 48px，仅聚焦期间开启光标呼吸时钟。
extends Button

const FONT = preload("res://ui/fonts/NotoSansCJKsc-Regular.woff2")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const PRESS_SINK_PX: float = 2.0
const FINGER_HALF_PERIOD_SEC: float = 0.39
const TABULAR_CHARS: String = "0123456789/+-:%×→."

var title_text: String = ""
var value_text: String = ""
var value_color: Color = PixelTokens.TEXT_GOLD
var row_icon: Texture2D = null
var finger_texture: Texture2D = null
var reserve_icon_slot: bool = false
var locked: bool = false
var equipped: bool = false
var px_scale: int = 3
var _pulse_elapsed: float = 0.0
var _finger_shifted: bool = false


func _init() -> void:
	custom_minimum_size = Vector2(float(48 * px_scale), PixelTokens.MIN_TOUCH_PX)
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	focus_mode = Control.FOCUS_ALL
	clip_text = true
	var empty := PixelTheme.empty_box()
	for state_name: String in ["normal", "hover", "pressed", "disabled", "focus"]:
		add_theme_stylebox_override(state_name, empty)
	for color_key: String in [
		"font_color",
		"font_hover_color",
		"font_focus_color",
		"font_pressed_color",
		"font_hover_pressed_color",
		"font_disabled_color",
	]:
		add_theme_color_override(color_key, Color(0.0, 0.0, 0.0, 0.0))
	set_process(false)
	NavigableView.connect_hover_focus(self)
	focus_entered.connect(_sync_pulse_clock)
	focus_exited.connect(_sync_pulse_clock)
	visibility_changed.connect(_sync_pulse_clock)
	mouse_entered.connect(queue_redraw)
	mouse_exited.connect(queue_redraw)
	button_down.connect(queue_redraw)
	button_up.connect(queue_redraw)


func _process(delta: float) -> void:
	if not has_focus() or not is_visible_in_tree() or disabled:
		_finger_shifted = false
		set_process(false)
		queue_redraw()
		return
	_pulse_elapsed += delta
	var next_shift: bool = int(floorf(_pulse_elapsed / FINGER_HALF_PERIOD_SEC)) % 2 == 1
	if next_shift != _finger_shifted:
		_finger_shifted = next_shift
		queue_redraw()


# 绑定共享 UiAssets 以获取 finger 焦点手指贴图。
func bind_assets(assets: RefCounted) -> void:
	if assets != null and assets.has_method("texture"):
		finger_texture = assets.call("texture", "finger")
	queue_redraw()


# 设置整数像素倍率，同步更新最小行高（保底 >= 48px）。
func set_px_scale(scale: int) -> void:
	var clamped: int = maxi(1, scale)
	if px_scale == clamped:
		return
	px_scale = clamped
	custom_minimum_size.y = maxf(PixelTokens.MIN_TOUCH_PX, float(16 * px_scale))
	queue_redraw()


# 一次性配置列表行主标题、右侧数值、左侧图标及启用状态，并同步 Button.text 供自动化探针读取。
func configure(
	title: String, right_value: String = "", icon_texture: Texture2D = null, enabled: bool = true
) -> void:
	title_text = title
	value_text = right_value
	row_icon = icon_texture
	disabled = not enabled
	text = title if right_value.is_empty() else "%s %s" % [title, right_value]
	_sync_pulse_clock()
	queue_redraw()


# 设置交换源锁定琥珀高亮状态。
func set_locked(is_locked: bool) -> void:
	if locked == is_locked:
		return
	locked = is_locked
	queue_redraw()


# 设置武器/饰品已装备金色 E 徽章状态。
func set_equipped(is_equipped: bool) -> void:
	if equipped == is_equipped:
		return
	equipped = is_equipped
	queue_redraw()


# 设置右侧数值列文本与语义颜色。
func set_value(right_value: String, color: Color = PixelTokens.TEXT_GOLD) -> void:
	value_text = right_value
	value_color = color
	text = title_text if right_value.is_empty() else "%s %s" % [title_text, right_value]
	queue_redraw()


func _sync_pulse_clock() -> void:
	var should_pulse: bool = has_focus() and is_visible_in_tree() and not disabled
	if not should_pulse:
		_pulse_elapsed = 0.0
		_finger_shifted = false
	set_process(should_pulse)
	queue_redraw()


func _draw() -> void:
	var u: int = maxi(1, px_scale)
	var pressing: bool = is_pressed() and not disabled
	var focused: bool = has_focus() and not disabled
	var hovered: bool = is_hovered() and not disabled
	var sink := Vector2(0.0, PRESS_SINK_PX if pressing else 0.0)
	var bg: Color = PixelTokens.BG_ELEVATED
	var border: Color = PixelTokens.BORDER_METAL
	var border_w: int = maxi(1, u / 2)
	if disabled:
		bg = PixelTokens.BG_SURFACE
		border = PixelTokens.BORDER_OUTER
	elif pressing:
		bg = PixelTokens.ROW_PRESSED
		border = PixelTokens.BORDER_GOLD
	elif locked:
		bg = PixelTokens.ROW_LOCKED
		border = PixelTokens.BORDER_GOLD
		border_w = maxi(2, u - 1)
	elif focused:
		bg = PixelTokens.ROW_SELECTED
		border = PixelTokens.BORDER_GOLD
		border_w = maxi(2, u - 1)
	elif hovered:
		bg = PixelTokens.ROW_HOVER
		border = PixelTokens.BORDER_HIGHLIGHT
	_draw_row_box(Rect2(Vector2.ZERO, size), bg, border, border_w, focused and not pressing)
	var font: Font = FONT
	var body_size: int = PixelTokens.font_size("body", u)
	var num_size: int = PixelTokens.font_size("number", u)
	var left_x: float = float(4 * u)
	if focused:
		_draw_finger(
			Vector2(float(2 * u) + (float(2 * u) if _finger_shifted else 0.0), 0.0) + sink, u
		)
		left_x = float(16 * u)
	if row_icon != null or reserve_icon_slot:
		var slot_px: float = float(16 * u)
		if row_icon != null:
			var fit: float = minf(
				slot_px / maxf(1.0, row_icon.get_width()),
				slot_px / maxf(1.0, row_icon.get_height())
			)
			var icon_size: Vector2 = row_icon.get_size() * minf(float(u), fit)
			var icon_pos := (
				Vector2(left_x + (slot_px - icon_size.x) * 0.5, (size.y - icon_size.y) * 0.5) + sink
			)
			var modulate_col: Color = Color(0.6, 0.65, 0.72, 0.8) if disabled else Color.WHITE
			draw_texture_rect(row_icon, Rect2(icon_pos, icon_size), false, modulate_col)
		left_x += slot_px + float(3 * u)
	var right_edge: float = size.x - float(5 * u)
	if not value_text.is_empty():
		var val_col: Color = PixelTokens.TEXT_MUTED if disabled else value_color
		var val_width: float = _draw_tabular_right(
			font, value_text, right_edge, size.y * 0.5 + sink.y, num_size, val_col
		)
		right_edge -= val_width + float(4 * u)
	if equipped:
		var badge_w: float = float(9 * u)
		var badge_h: float = float(9 * u)
		var badge_rect := Rect2(
			Vector2(right_edge - badge_w, (size.y - badge_h) * 0.5) + sink,
			Vector2(badge_w, badge_h)
		)
		draw_rect(badge_rect, PixelTokens.BORDER_OUTER)
		draw_rect(badge_rect.grow(-1.0), PixelTokens.BORDER_GOLD)
		var cap_size: int = PixelTokens.font_size("caption", u)
		var baseline: float = (
			badge_rect.position.y
			+ (badge_h + font.get_ascent(cap_size) - font.get_descent(cap_size)) * 0.5
		)
		draw_string(
			font,
			Vector2(badge_rect.position.x, baseline),
			"E",
			HORIZONTAL_ALIGNMENT_CENTER,
			badge_w,
			cap_size,
			PixelTokens.TEXT_DARK
		)
		right_edge -= badge_w + float(3 * u)
	var display_title: String = title_text if not title_text.is_empty() else text
	var avail_w: float = maxf(0.0, right_edge - left_x)
	if not display_title.is_empty() and avail_w > 4.0:
		var title_col: Color = (
			PixelTokens.TEXT_MUTED
			if disabled
			else (PixelTokens.TEXT_FOCUS if focused or hovered else PixelTokens.TEXT_PRIMARY)
		)
		var text_y: float = (
			(size.y + font.get_ascent(body_size) - font.get_descent(body_size)) * 0.5 + sink.y
		)
		draw_string(
			font,
			Vector2(left_x + 1.0, text_y + 1.0),
			display_title,
			HORIZONTAL_ALIGNMENT_LEFT,
			avail_w,
			body_size,
			PixelTokens.TEXT_SHADOW
		)
		draw_string(
			font,
			Vector2(left_x, text_y),
			display_title,
			HORIZONTAL_ALIGNMENT_LEFT,
			avail_w,
			body_size,
			title_col
		)


func _draw_row_box(
	rect: Rect2, bg: Color, border: Color, border_w: int, show_top_sheen: bool
) -> void:
	draw_rect(rect, PixelTokens.BORDER_OUTER)
	var inner: Rect2 = rect.grow(-1.0)
	draw_rect(inner, border)
	var fill_rect: Rect2 = inner.grow(-float(border_w))
	if fill_rect.has_area():
		draw_rect(fill_rect, bg)
		if show_top_sheen:
			draw_rect(
				Rect2(fill_rect.position, Vector2(fill_rect.size.x, 1.0)),
				PixelTokens.BORDER_HIGHLIGHT
			)


func _draw_finger(offset: Vector2, u: int) -> void:
	if finger_texture != null:
		var f_size: Vector2 = finger_texture.get_size() * float(u)
		var pos := Vector2(offset.x, (size.y - f_size.y) * 0.5 + offset.y)
		draw_texture_rect(finger_texture, Rect2(pos, f_size), false)
		return
	var cy: float = floorf(size.y * 0.5 + offset.y)
	var ox: float = floorf(offset.x + float(2 * u))
	for step_i: int in range(4):
		var span: float = float((4 - step_i) * u)
		draw_rect(
			Rect2(ox + float(step_i * u), cy - span * 0.5, float(u), span), PixelTokens.TEXT_GOLD
		)


func _draw_tabular_right(
	font: Font, content_str: String, right_x: float, center_y: float, font_sz: int, col: Color
) -> float:
	var digit_slot: float = (
		ceilf(font.get_string_size("8", HORIZONTAL_ALIGNMENT_LEFT, -1, font_sz).x) + 1.0
	)
	var baseline: float = center_y + (font.get_ascent(font_sz) - font.get_descent(font_sz)) * 0.5
	var cursor_x: float = right_x
	for idx: int in range(content_str.length() - 1, -1, -1):
		var ch: String = content_str.substr(idx, 1)
		var ch_w: float = (
			digit_slot
			if TABULAR_CHARS.contains(ch)
			else font.get_string_size(ch, HORIZONTAL_ALIGNMENT_LEFT, -1, font_sz).x
		)
		cursor_x -= ch_w
		draw_string(
			font,
			Vector2(cursor_x + 1.0, baseline + 1.0),
			ch,
			HORIZONTAL_ALIGNMENT_LEFT,
			ch_w + 2.0,
			font_sz,
			PixelTokens.TEXT_SHADOW
		)
		draw_string(
			font,
			Vector2(cursor_x, baseline),
			ch,
			HORIZONTAL_ALIGNMENT_LEFT,
			ch_w + 2.0,
			font_sz,
			col
		)
	return right_x - cursor_x
