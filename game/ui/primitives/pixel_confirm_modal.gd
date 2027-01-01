# 像素二次确认模态弹窗原语。
# 组合半透明暗石板遮罩、居中五层金属边框 PixelSurface、可选标题、正文及大热区确认/取消双按钮，
# 发出 confirmed / cancelled 信号，统一收拢全游戏散落的 5 套确认框实现。
extends Control

signal confirmed
signal cancelled

const NavigableView = preload("res://ui/navigable_view.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")

var surface: Control
var title_label: Label
var body_label: Label
var confirm_button: Button
var cancel_button: Button
var safe_area: Rect2 = Rect2()
var px_scale: int = 3


func _init() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	surface = PixelSurface.new()
	surface.set_show_corners(true)
	surface.set_show_shadow(true)
	add_child(surface)
	title_label = Label.new()
	title_label.name = "Title"
	title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	surface.add_child(title_label)
	body_label = Label.new()
	body_label.name = "Message"
	body_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	body_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	surface.add_child(body_label)
	confirm_button = _make_action_button("Confirm", "确认")
	confirm_button.pressed.connect(confirm)
	surface.add_child(confirm_button)
	cancel_button = _make_action_button("Back", "取消")
	cancel_button.pressed.connect(cancel)
	surface.add_child(cancel_button)
	resized.connect(_layout)
	hide()


# 绑定共享 UiAssets 以在弹窗四角绘制原生雕花金属饰件。
func bind_assets(assets: RefCounted) -> void:
	surface.call("bind_assets", assets)


# 更新安全区约束并重新居中计算模态面板布局。
func set_safe_area(area: Rect2) -> void:
	safe_area = area
	_layout()


# 弹出确认框并自动将焦点移至推荐按钮（破坏性 danger 操作默认聚焦取消按钮以防误触）。
func present(
	body_text: String,
	title_text: String = "",
	confirm_text: String = "确认",
	cancel_text: String = "取消",
	danger: bool = false
) -> void:
	title_label.text = title_text
	title_label.visible = not title_text.is_empty()
	body_label.text = body_text
	confirm_button.text = confirm_text
	cancel_button.text = cancel_text
	surface.call("set_variant", "danger" if danger else "window")
	show()
	_layout()
	var preferred: Button = cancel_button if danger else confirm_button
	if preferred.is_inside_tree():
		preferred.grab_focus()


# 执行确认动作：关闭弹窗并发出 confirmed 信号。
func confirm() -> void:
	hide()
	confirmed.emit()


# 执行取消动作：关闭弹窗并发出 cancelled 信号。
func cancel() -> void:
	hide()
	cancelled.emit()


# 在确认与取消按钮之间循环移动焦点（供统一键盘/滚轮路由调用）。
func step_focus(direction: int) -> void:
	NavigableView.step_buttons([confirm_button, cancel_button], direction)


# 激活当前拥有焦点的弹窗按钮。
func activate_focused() -> bool:
	return NavigableView.activate_focused([confirm_button, cancel_button])


func _make_action_button(node_name: String, label_text: String) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = label_text
	btn.focus_mode = Control.FOCUS_ALL
	btn.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	btn.custom_minimum_size = Vector2(PixelTokens.SOFTKEY_MIN_WIDTH, PixelTokens.MIN_TOUCH_PX)
	NavigableView.connect_hover_focus(btn)
	return btn


func _layout() -> void:
	if surface == null or size.x <= 0.0 or size.y <= 0.0:
		return
	var bounds: Rect2 = (
		safe_area.intersection(Rect2(Vector2.ZERO, size))
		if safe_area.has_area()
		else PixelTheme.portrait_area(size)
	)
	if not bounds.has_area():
		bounds = Rect2(Vector2.ZERO, size)
	px_scale = PixelTokens.integer_scale(bounds)
	var u: int = maxi(1, px_scale)
	surface.call("set_px_scale", u)
	var heading_sz: int = PixelTokens.font_size("heading", u)
	var body_sz: int = PixelTokens.font_size("body", u)
	var label_sz: int = PixelTokens.font_size("label", u)
	title_label.add_theme_font_size_override("font_size", heading_sz)
	title_label.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	body_label.add_theme_font_size_override("font_size", body_sz)
	body_label.add_theme_color_override("font_color", PixelTokens.TEXT_PRIMARY)
	confirm_button.add_theme_font_size_override("font_size", label_sz)
	cancel_button.add_theme_font_size_override("font_size", label_sz)
	var margin_x: float = float(PixelTokens.SPACE_MD * u)
	var panel_w: float = clampf(
		bounds.size.x - margin_x * 2.0,
		maxf(PixelTokens.SOFTKEY_MIN_WIDTH * 2.2, float(180 * u)),
		maxf(PixelTokens.SOFTKEY_MIN_WIDTH * 2.2, bounds.size.x - float(8 * u))
	)
	panel_w = minf(panel_w, bounds.size.x)
	var border_in: float = float(7 * u)
	var content_w: float = maxf(32.0, panel_w - border_in * 2.0)
	var wrapped: PackedStringArray = PixelTheme.wrap_text(body_label.text, content_w, body_sz)
	var line_h: float = float(15 * u)
	var title_h: float = float(16 * u) if title_label.visible else 0.0
	var body_h: float = maxf(line_h * 1.5, float(wrapped.size()) * line_h)
	var btn_h: float = maxf(PixelTokens.MIN_TOUCH_PX, float(16 * u))
	var gap: float = float(PixelTokens.SPACE_SM * u)
	var panel_h: float = minf(
		bounds.size.y,
		border_in * 2.0 + title_h + body_h + btn_h + gap * (3.0 if title_label.visible else 2.0)
	)
	surface.size = Vector2(panel_w, panel_h)
	surface.position = bounds.position + (bounds.size - surface.size) * 0.5
	var cursor_y: float = border_in
	if title_label.visible:
		title_label.position = Vector2(border_in, cursor_y)
		title_label.size = Vector2(content_w, title_h)
		cursor_y += title_h + gap
	body_label.position = Vector2(border_in, cursor_y)
	body_label.size = Vector2(content_w, maxf(line_h, panel_h - cursor_y - border_in - btn_h - gap))
	var btn_gap: float = maxf(16.0, float(6 * u))
	var btn_w: float = maxf(PixelTokens.SOFTKEY_MIN_WIDTH, (content_w - btn_gap) * 0.5)
	btn_w = minf(btn_w, (content_w - btn_gap) * 0.5)
	var btn_y: float = panel_h - border_in - btn_h
	confirm_button.position = Vector2(border_in, btn_y)
	confirm_button.size = Vector2(btn_w, btn_h)
	cancel_button.position = Vector2(panel_w - border_in - btn_w, btn_y)
	cancel_button.size = Vector2(btn_w, btn_h)
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_SCRIM)
