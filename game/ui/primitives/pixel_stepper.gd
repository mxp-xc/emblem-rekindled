# 像素步进器原语（左右 side_arrow_0/1 箭头按钮 + 中间凹陷值胶囊）。
# 用于指挥官切换、方针选择、档槽/标题项切换及离散设置项调节，左右箭头独立热区 >= 48x48px。
extends Control

signal index_changed(index: int)
signal stepped(direction: int)

const FONT = preload("res://ui/fonts/NotoSansCJKsc-Regular.woff2")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")

var prev_button: Button
var next_button: Button
var options: PackedStringArray = PackedStringArray()
var current_index: int = 0
var value_text: String = ""
var wrap_around: bool = true
var px_scale: int = 3


func _init() -> void:
	custom_minimum_size = Vector2(float(64 * px_scale), PixelTokens.MIN_TOUCH_PX)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_ALL
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	prev_button = _make_arrow("PrevOption", "<")
	prev_button.pressed.connect(func() -> void: step(-1))
	add_child(prev_button)
	next_button = _make_arrow("NextOption", ">")
	next_button.pressed.connect(func() -> void: step(1))
	add_child(next_button)
	focus_entered.connect(queue_redraw)
	focus_exited.connect(queue_redraw)
	resized.connect(_layout)
	_apply_styles()


# 绑定共享 UiAssets，挂载原生 side_arrow_0 / side_arrow_1 像素箭头贴图。
func bind_assets(assets: RefCounted) -> void:
	if assets != null and assets.has_method("texture"):
		var left_tex: Texture2D = assets.call("texture", "side_arrow_0")
		var right_tex: Texture2D = assets.call("texture", "side_arrow_1")
		if left_tex != null:
			prev_button.icon = left_tex
			prev_button.text = ""
		if right_tex != null:
			next_button.icon = right_tex
			next_button.text = ""
	_apply_styles()


# 更新整数像素倍率，同步按钮热区与中间值胶囊字号。
func set_px_scale(scale: int) -> void:
	var clamped: int = maxi(1, scale)
	if px_scale == clamped:
		return
	px_scale = clamped
	custom_minimum_size.y = maxf(PixelTokens.MIN_TOUCH_PX, float(16 * px_scale))
	_apply_styles()


# 绑定固定选项列表并选中初始下标（不触发信号）。
func set_options(items: PackedStringArray, selected: int = 0) -> void:
	options = items
	current_index = clampi(selected, 0, maxi(0, options.size() - 1))
	value_text = options[current_index] if not options.is_empty() else ""
	_sync_buttons()
	queue_redraw()


# 切换选中项下标；emit_signal 为 true 且值变化时发出 index_changed(index)。
func set_selected(index: int, emit_signal: bool = false) -> void:
	if options.is_empty():
		return
	var next_idx: int = clampi(index, 0, options.size() - 1)
	var changed: bool = next_idx != current_index
	current_index = next_idx
	value_text = options[current_index]
	_sync_buttons()
	queue_redraw()
	if changed and emit_signal:
		index_changed.emit(current_index)


# 直接设置外部托管模式下的当前展示文本及左右箭头可用态。
func set_value_text(label_text: String, can_prev: bool = true, can_next: bool = true) -> void:
	options = PackedStringArray()
	value_text = label_text
	prev_button.disabled = not can_prev
	next_button.disabled = not can_next
	queue_redraw()


# 按方向（-1 向左 / +1 向右）执行一步切换，发出 stepped(direction) 并在托管列表模式下更新选中项。
func step(direction: int) -> void:
	var delta_step: int = 1 if direction >= 0 else -1
	if not options.is_empty():
		var count: int = options.size()
		if count <= 1:
			return
		var target: int = (
			posmod(current_index + delta_step, count)
			if wrap_around
			else clampi(current_index + delta_step, 0, count - 1)
		)
		if target == current_index:
			return
		set_selected(target, true)
	stepped.emit(delta_step)


func _gui_input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	if event.keycode == KEY_LEFT and not prev_button.disabled:
		accept_event()
		step(-1)
	elif event.keycode == KEY_RIGHT and not next_button.disabled:
		accept_event()
		step(1)


func _make_arrow(node_name: String, fallback_label: String) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = fallback_label
	btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	btn.expand_icon = true
	btn.focus_mode = Control.FOCUS_ALL
	btn.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	btn.custom_minimum_size = Vector2(PixelTokens.MIN_TOUCH_PX, PixelTokens.MIN_TOUCH_PX)
	NavigableView.connect_hover_focus(btn)
	return btn


func _apply_styles() -> void:
	var u: int = maxi(1, px_scale)
	var border_w: int = maxi(1, u / 2)
	for btn: Button in [prev_button, next_button]:
		btn.add_theme_font_size_override("font_size", PixelTokens.font_size("body", u))
		btn.add_theme_constant_override("icon_max_width", 8 * u)
		btn.add_theme_stylebox_override(
			"normal", _box(PixelTokens.BG_ELEVATED, PixelTokens.BORDER_METAL, border_w)
		)
		btn.add_theme_stylebox_override(
			"hover", _box(PixelTokens.ROW_HOVER, PixelTokens.BORDER_HIGHLIGHT, border_w)
		)
		btn.add_theme_stylebox_override(
			"pressed", _box(PixelTokens.ROW_PRESSED, PixelTokens.BORDER_GOLD, border_w)
		)
		btn.add_theme_stylebox_override(
			"disabled", _box(PixelTokens.BG_SURFACE, PixelTokens.BORDER_OUTER, border_w)
		)
		btn.add_theme_stylebox_override(
			"focus", _box(PixelTokens.ROW_SELECTED, PixelTokens.BORDER_GOLD, maxi(2, u - 1))
		)
	_sync_buttons()
	_layout()


func _sync_buttons() -> void:
	if options.is_empty():
		return
	var count: int = options.size()
	if count <= 1:
		prev_button.disabled = true
		next_button.disabled = true
		return
	prev_button.disabled = not wrap_around and current_index <= 0
	next_button.disabled = not wrap_around and current_index >= count - 1


func _layout() -> void:
	var u: int = maxi(1, px_scale)
	var btn_w: float = maxf(PixelTokens.MIN_TOUCH_PX, float(16 * u))
	var btn_h: float = maxf(PixelTokens.MIN_TOUCH_PX, size.y)
	var y: float = (size.y - btn_h) * 0.5
	prev_button.position = Vector2(0.0, y)
	prev_button.size = Vector2(btn_w, btn_h)
	next_button.position = Vector2(maxf(0.0, size.x - btn_w), y)
	next_button.size = Vector2(btn_w, btn_h)
	queue_redraw()


func _draw() -> void:
	var u: int = maxi(1, px_scale)
	var gap: float = float(2 * u)
	var capsule_x: float = prev_button.size.x + gap
	var capsule_w: float = maxf(0.0, next_button.position.x - gap - capsule_x)
	if capsule_w <= 2.0:
		return
	var capsule_rect := Rect2(capsule_x, 2.0, capsule_w, maxf(4.0, size.y - 4.0))
	var focused: bool = has_focus() or prev_button.has_focus() or next_button.has_focus()
	draw_rect(capsule_rect, PixelTokens.BORDER_OUTER)
	draw_rect(
		capsule_rect.grow(-1.0), PixelTokens.BORDER_GOLD if focused else PixelTokens.BORDER_METAL
	)
	var fill_rect: Rect2 = capsule_rect.grow(-float(maxi(2, u)))
	if fill_rect.has_area():
		draw_rect(fill_rect, PixelTokens.ROW_SELECTED if focused else PixelTokens.BG_DEEP)
	if value_text.is_empty():
		return
	var font: Font = FONT
	var font_sz: int = PixelTokens.font_size("body", u)
	var baseline: float = (size.y + font.get_ascent(font_sz) - font.get_descent(font_sz)) * 0.5
	var col: Color = PixelTokens.TEXT_FOCUS if focused else PixelTokens.TEXT_PRIMARY
	draw_string(
		font,
		Vector2(capsule_x + 1.0, baseline + 1.0),
		value_text,
		HORIZONTAL_ALIGNMENT_CENTER,
		capsule_w,
		font_sz,
		PixelTokens.TEXT_SHADOW
	)
	draw_string(
		font,
		Vector2(capsule_x, baseline),
		value_text,
		HORIZONTAL_ALIGNMENT_CENTER,
		capsule_w,
		font_sz,
		col
	)


static func _box(bg: Color, border: Color, border_w: int) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = bg
	box.border_color = border
	box.set_border_width_all(border_w)
	box.set_corner_radius_all(0)
	box.anti_aliasing = false
	return box
