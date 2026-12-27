# 底部像素双软键/三软键操作栏原语。
# 承载左侧主确认/菜单键（Confirm）、可选中间次要键（Secondary）与右侧返回键（Back），
# 栏高 >= 52px，单键独立热区 >= 96x48px，字号遵循 label 阶梯不倒置，并保留语义按钮名供自动化探针识别。
extends Control

signal primary_pressed
signal secondary_pressed
signal back_pressed

const NavigableView = preload("res://ui/navigable_view.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")

var primary_button: Button
var secondary_button: Button
var back_button: Button
var px_scale: int = 3
var _assets: RefCounted = null


func _init() -> void:
	custom_minimum_size = Vector2(
		PixelTokens.SOFTKEY_MIN_WIDTH * 2.0, PixelTokens.SOFTKEY_BAR_MIN_HEIGHT
	)
	mouse_filter = Control.MOUSE_FILTER_PASS
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	primary_button = _make_softkey("Confirm", "确认")
	primary_button.pressed.connect(func() -> void: primary_pressed.emit())
	add_child(primary_button)
	secondary_button = _make_softkey("Secondary", "")
	secondary_button.hide()
	secondary_button.pressed.connect(func() -> void: secondary_pressed.emit())
	add_child(secondary_button)
	back_button = _make_softkey("Back", "返回")
	back_button.pressed.connect(func() -> void: back_pressed.emit())
	add_child(back_button)
	resized.connect(_layout)
	_apply_scale_styles()


# 绑定共享 UiAssets，为左/中/右软键挂载原生 button_0 / button_2 / button_1 像素图标。
func bind_assets(assets: RefCounted) -> void:
	_assets = assets
	if _assets != null and _assets.has_method("texture"):
		primary_button.icon = _assets.call("texture", "button_0")
		secondary_button.icon = _assets.call("texture", "button_2")
		back_button.icon = _assets.call("texture", "button_1")
	_apply_scale_styles()


# 更新整数像素倍率，同步按钮字号、图标尺寸与最小触控热区。
func set_px_scale(scale: int) -> void:
	var clamped: int = maxi(1, scale)
	if px_scale == clamped:
		return
	px_scale = clamped
	_apply_scale_styles()


# 配置左侧主确认/菜单软键文案、可见性与可用状态。
func configure_primary(
	label_text: String, visible_state: bool = true, enabled: bool = true
) -> void:
	primary_button.text = label_text
	primary_button.visible = visible_state
	primary_button.disabled = not enabled
	_layout()


# 配置中间可选次要动作软键文案、可见性与可用状态（默认隐藏）。
func configure_secondary(
	label_text: String, visible_state: bool = false, enabled: bool = true
) -> void:
	secondary_button.text = label_text
	secondary_button.visible = visible_state
	secondary_button.disabled = not enabled
	_layout()


# 配置右侧返回/取消软键文案、可见性与可用状态。
func configure_back(label_text: String, visible_state: bool = true, enabled: bool = true) -> void:
	back_button.text = label_text
	back_button.visible = visible_state
	back_button.disabled = not enabled
	_layout()


# 返回当前可见且可交互的软键数组（供键盘焦点循环导航）。
func buttons() -> Array[Button]:
	return [primary_button, secondary_button, back_button]


func _make_softkey(node_name: String, initial_text: String) -> Button:
	var btn := Button.new()
	btn.name = node_name
	btn.text = initial_text
	btn.expand_icon = true
	btn.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	btn.focus_mode = Control.FOCUS_ALL
	btn.custom_minimum_size = Vector2(PixelTokens.SOFTKEY_MIN_WIDTH, PixelTokens.MIN_TOUCH_PX)
	NavigableView.connect_hover_focus(btn)
	return btn


func _apply_scale_styles() -> void:
	var u: int = maxi(1, px_scale)
	custom_minimum_size.y = maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * u))
	var label_sz: int = PixelTokens.font_size("label", u)
	var min_w: float = maxf(PixelTokens.SOFTKEY_MIN_WIDTH, float(34 * u))
	var min_h: float = maxf(PixelTokens.MIN_TOUCH_PX, float(16 * u))
	var border_w: int = maxi(1, u / 2)
	for btn: Button in [primary_button, secondary_button, back_button]:
		btn.custom_minimum_size = Vector2(min_w, min_h)
		btn.add_theme_font_size_override("font_size", label_sz)
		btn.add_theme_constant_override("icon_max_width", 10 * u)
		btn.add_theme_constant_override("h_separation", 3 * u)
		btn.add_theme_stylebox_override(
			"normal", _bevel_box(PixelTokens.BG_ELEVATED, PixelTokens.BORDER_METAL, border_w, u, 0)
		)
		btn.add_theme_stylebox_override(
			"hover", _bevel_box(PixelTokens.ROW_HOVER, PixelTokens.BORDER_HIGHLIGHT, border_w, u, 0)
		)
		btn.add_theme_stylebox_override(
			"pressed", _bevel_box(PixelTokens.ROW_PRESSED, PixelTokens.BORDER_GOLD, border_w, u, 2)
		)
		btn.add_theme_stylebox_override(
			"disabled", _bevel_box(PixelTokens.BG_SURFACE, PixelTokens.BORDER_OUTER, border_w, u, 0)
		)
		btn.add_theme_stylebox_override(
			"focus",
			_bevel_box(PixelTokens.ROW_SELECTED, PixelTokens.BORDER_GOLD, maxi(2, u - 1), u, 0)
		)
		btn.add_theme_color_override("font_color", PixelTokens.TEXT_PRIMARY)
		btn.add_theme_color_override("font_hover_color", PixelTokens.TEXT_FOCUS)
		btn.add_theme_color_override("font_focus_color", PixelTokens.TEXT_FOCUS)
		btn.add_theme_color_override("font_pressed_color", PixelTokens.TEXT_GOLD)
		btn.add_theme_color_override("font_disabled_color", PixelTokens.TEXT_MUTED)
	_layout()
	queue_redraw()


func _layout() -> void:
	var u: int = maxi(1, px_scale)
	var pad_x: float = float(PixelTokens.SPACE_SM * u)
	var btn_h: float = maxf(PixelTokens.MIN_TOUCH_PX, minf(size.y - 4.0, float(16 * u)))
	var y: float = maxf(0.0, (size.y - btn_h) * 0.5)
	var btn_w: float = maxf(
		PixelTokens.SOFTKEY_MIN_WIDTH,
		minf(float(44 * u), maxf(PixelTokens.SOFTKEY_MIN_WIDTH, (size.x - pad_x * 4.0) / 3.0))
	)
	primary_button.position = Vector2(pad_x, y)
	primary_button.size = Vector2(btn_w, btn_h)
	secondary_button.position = Vector2((size.x - btn_w) * 0.5, y)
	secondary_button.size = Vector2(btn_w, btn_h)
	back_button.position = Vector2(maxf(pad_x, size.x - pad_x - btn_w), y)
	back_button.size = Vector2(btn_w, btn_h)
	queue_redraw()


func _draw() -> void:
	var u: int = maxi(1, px_scale)
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_HEADER)
	draw_rect(Rect2(0.0, 0.0, size.x, float(maxi(1, u / 2))), PixelTokens.BORDER_OUTER)
	draw_rect(
		Rect2(0.0, float(maxi(1, u / 2)), size.x, float(maxi(1, u / 2))), PixelTokens.BORDER_METAL
	)


static func _bevel_box(
	bg: Color, border: Color, border_w: int, u: int, sink_px: int
) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = bg
	box.border_color = border
	box.set_border_width_all(border_w)
	box.set_corner_radius_all(0)
	box.anti_aliasing = false
	box.content_margin_left = 4 * u
	box.content_margin_right = 4 * u
	box.content_margin_top = 2 * u + sink_px
	box.content_margin_bottom = maxi(0, 2 * u - sink_px)
	return box
