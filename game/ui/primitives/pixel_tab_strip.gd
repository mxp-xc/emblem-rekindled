# 像素分页顶栏原语（用于角色资料 3 页、仓库分类与多页说明）。
# 组合左右 side_arrow_0/1 像素箭头按钮（>= 48x48px 热区）、当前页金色标题、"1/3" 页码与可点击像素圆点指示器。
extends Control

signal page_changed(index: int)

const FONT = preload("res://ui/fonts/NotoSansCJKsc-Regular.woff2")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")

var prev_button: Button
var next_button: Button
var titles: PackedStringArray = PackedStringArray()
var current_index: int = 0
var wrap_around: bool = true
var px_scale: int = 3
var _dot_hit_rects: Array[Rect2] = []


func _init() -> void:
	custom_minimum_size = Vector2(float(80 * px_scale), preferred_height(px_scale))
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	prev_button = _make_arrow_button("PrevPage", "<")
	prev_button.pressed.connect(func() -> void: step_page(-1))
	add_child(prev_button)
	next_button = _make_arrow_button("NextPage", ">")
	next_button.pressed.connect(func() -> void: step_page(1))
	add_child(next_button)
	resized.connect(_layout)
	_apply_styles()


# 绑定共享 UiAssets，使用原生 side_arrow_0 / side_arrow_1 贴图替换文本箭头回退。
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


# 返回指定像素倍率下分页顶栏不重叠标题与圆点指示器所需的最小高度。
static func preferred_height(scale: int) -> float:
	var u: int = maxi(1, scale)
	var heading_sz: int = PixelTokens.font_size("heading", u)
	var content_h: float = (
		float(2 * u)
		+ FONT.get_height(heading_sz)
		+ float(2 * u)
		+ float(3 * u)
		+ float(3 * u)
	)
	return maxf(PixelTokens.MIN_TOUCH_PX, ceilf(content_h))


# 更新整数像素倍率，同步热区尺寸与标题字号。
func set_px_scale(scale: int) -> void:
	var clamped: int = maxi(1, scale)
	if px_scale == clamped:
		return
	px_scale = clamped
	custom_minimum_size.y = preferred_height(px_scale)
	_apply_styles()


# 设置全部页签标题与初始页下标（不触发 page_changed 信号）。
func set_pages(page_titles: PackedStringArray, initial_index: int = 0) -> void:
	titles = page_titles
	current_index = clampi(initial_index, 0, maxi(0, titles.size() - 1))
	_sync_arrow_states()
	_layout()


# 切换到指定页下标；emit_signal 为 true 且页码变化时发出 page_changed(index)。
func set_current_page(index: int, emit_signal: bool = false) -> void:
	if titles.is_empty():
		return
	var next_idx: int = clampi(index, 0, titles.size() - 1)
	var changed: bool = next_idx != current_index
	current_index = next_idx
	_sync_arrow_states()
	queue_redraw()
	if changed and emit_signal:
		page_changed.emit(current_index)


# 按方向（-1 上一页 / +1 下一页）步进页签并发出 page_changed(index)。
func step_page(direction: int) -> void:
	var count: int = titles.size()
	if count <= 1:
		return
	var step: int = 1 if direction >= 0 else -1
	var target: int = (
		posmod(current_index + step, count)
		if wrap_around
		else clampi(current_index + step, 0, count - 1)
	)
	set_current_page(target, true)


func _gui_input(event: InputEvent) -> void:
	var click_pos := Vector2(-1.0, -1.0)
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		click_pos = event.position
	elif event is InputEventScreenTouch and event.pressed and not event.canceled:
		click_pos = event.position
	if click_pos.x < 0.0:
		return
	for idx: int in range(_dot_hit_rects.size()):
		if _dot_hit_rects[idx].has_point(click_pos):
			accept_event()
			set_current_page(idx, true)
			return


func _make_arrow_button(node_name: String, fallback_text: String) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = fallback_text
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
		btn.add_theme_font_size_override("font_size", PixelTokens.font_size("heading", u))
		btn.add_theme_constant_override("icon_max_width", 8 * u)
		btn.add_theme_stylebox_override(
			"normal", _arrow_box(PixelTokens.BG_ELEVATED, PixelTokens.BORDER_METAL, border_w)
		)
		btn.add_theme_stylebox_override(
			"hover", _arrow_box(PixelTokens.ROW_HOVER, PixelTokens.BORDER_HIGHLIGHT, border_w)
		)
		btn.add_theme_stylebox_override(
			"pressed", _arrow_box(PixelTokens.ROW_PRESSED, PixelTokens.BORDER_GOLD, border_w)
		)
		btn.add_theme_stylebox_override(
			"disabled", _arrow_box(PixelTokens.BG_SURFACE, PixelTokens.BORDER_OUTER, border_w)
		)
		btn.add_theme_stylebox_override(
			"focus", _arrow_box(PixelTokens.ROW_SELECTED, PixelTokens.BORDER_GOLD, maxi(2, u - 1))
		)
	_sync_arrow_states()
	_layout()


func _sync_arrow_states() -> void:
	var count: int = titles.size()
	if count <= 1:
		prev_button.disabled = true
		next_button.disabled = true
		return
	prev_button.disabled = not wrap_around and current_index <= 0
	next_button.disabled = not wrap_around and current_index >= count - 1


func _layout() -> void:
	var u: int = maxi(1, px_scale)
	var hit_w: float = maxf(PixelTokens.MIN_TOUCH_PX, float(16 * u))
	var hit_h: float = maxf(PixelTokens.MIN_TOUCH_PX, size.y)
	var y: float = (size.y - hit_h) * 0.5
	prev_button.position = Vector2(0.0, y)
	prev_button.size = Vector2(hit_w, hit_h)
	next_button.position = Vector2(maxf(0.0, size.x - hit_w), y)
	next_button.size = Vector2(hit_w, hit_h)
	_rebuild_dot_rects()
	queue_redraw()


func _rebuild_dot_rects() -> void:
	_dot_hit_rects.clear()
	var count: int = titles.size()
	if count <= 0:
		return
	var u: int = maxi(1, px_scale)
	var heading_sz: int = PixelTokens.font_size("heading", u)
	var dot_pitch: float = float(8 * u)
	var total_w: float = float(count) * dot_pitch
	var start_x: float = (size.x - total_w) * 0.5
	var hit_top: float = minf(size.y * 0.65, float(2 * u) + FONT.get_height(heading_sz))
	var hit_h: float = maxf(float(8 * u), size.y - hit_top)
	for idx: int in range(count):
		_dot_hit_rects.append(Rect2(start_x + float(idx) * dot_pitch, hit_top, dot_pitch, hit_h))


func _draw() -> void:
	var u: int = maxi(1, px_scale)
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_HEADER)
	draw_rect(
		Rect2(0.0, size.y - float(maxi(1, u / 2)), size.x, float(maxi(1, u / 2))),
		PixelTokens.BORDER_GOLD
	)
	var count: int = titles.size()
	if count <= 0:
		return
	var font: Font = FONT
	var heading_sz: int = PixelTokens.font_size("heading", u)
	var caption_sz: int = PixelTokens.font_size("caption", u)
	var title_str: String = titles[clampi(current_index, 0, count - 1)]
	var ratio_str: String = "%d/%d" % [current_index + 1, count]
	var center_w: float = maxf(0.0, next_button.position.x - prev_button.size.x - float(4 * u))
	var center_x: float = prev_button.size.x + float(2 * u)
	var title_y: float = float(2 * u) + font.get_ascent(heading_sz)
	draw_string(
		font,
		Vector2(center_x + 1.0, title_y + 1.0),
		title_str,
		HORIZONTAL_ALIGNMENT_CENTER,
		center_w,
		heading_sz,
		PixelTokens.TEXT_SHADOW
	)
	draw_string(
		font,
		Vector2(center_x, title_y),
		title_str,
		HORIZONTAL_ALIGNMENT_CENTER,
		center_w,
		heading_sz,
		PixelTokens.TEXT_GOLD
	)
	draw_string(
		font,
		Vector2(center_x, title_y),
		ratio_str,
		HORIZONTAL_ALIGNMENT_RIGHT,
		center_w - float(2 * u),
		caption_sz,
		PixelTokens.TEXT_SECONDARY
	)
	var dot_sz := Vector2(float(3 * u), float(3 * u))
	var title_bottom: float = float(2 * u) + font.get_height(heading_sz)
	var bottom_border_y: float = size.y - float(maxi(1, u / 2))
	var dot_y: float = maxf(
		title_bottom + float(u),
		title_bottom + (bottom_border_y - title_bottom - dot_sz.y) * 0.5
	)
	for idx: int in range(_dot_hit_rects.size()):
		var cell: Rect2 = _dot_hit_rects[idx]
		var dot_pos := Vector2(cell.position.x + (cell.size.x - dot_sz.x) * 0.5, dot_y)
		var active: bool = idx == current_index
		draw_rect(
			Rect2(dot_pos - Vector2.ONE, dot_sz + Vector2(2.0, 2.0)), PixelTokens.BORDER_OUTER
		)
		draw_rect(
			Rect2(dot_pos, dot_sz), PixelTokens.TEXT_GOLD if active else PixelTokens.BORDER_METAL
		)


static func _arrow_box(bg: Color, border: Color, border_w: int) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = bg
	box.border_color = border
	box.set_border_width_all(border_w)
	box.set_corner_radius_all(0)
	box.anti_aliasing = false
	return box
