# 战场单位浮动上下文指令菜单（攻击/杖/交换/物品/开箱/访问/待机/状态/取消移动）。
# 接入 PixelSurface 五层金属边框、PixelRowButton 呼吸手指列表行、NavigableView 统一导航与共享 UiAssets，
# 完整保留 Status/Actions 节点层级与语义按钮节点名供自动化与协调器索引。
extends PanelContainer

signal intent(kind: String, details: Dictionary)

const NavigableView = preload("res://ui/navigable_view.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const ACTION_ENTRIES: Array = [
	["Information", "状态", "information"],
	["Attack", "攻击", "attack"],
	["Heal", "杖", "heal"],
	["Trade", "交换", "trade"],
	["Inventory", "物品", "inventory"],
	["OpenChest", "打开宝箱", "open_chest"],
	["Visit", "访问", "visit_location"],
	["Wait", "待机", "wait"],
	["Cancel", "取消移动", "cancel_move"],
]

const FOCUS_PRIORITY: Array[String] = [
	"visit_location",
	"open_chest",
	"attack",
	"heal",
	"trade",
	"inventory",
	"wait",
	"information",
	"cancel_move",
]

var _assets: RefCounted = null
var _finger: Texture2D = null
var _surface: Control = null
var _actions: VBoxContainer = null
var _buttons: Dictionary = {}
var _px_scale: int = 3


# 初始化或原地重绑指令菜单按钮与共享 UiAssets，保留 Status/Actions 子树不重建。
func setup(data: Dictionary, shared_assets: RefCounted = null) -> void:
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(data)
	_finger = _assets.texture("finger")
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	if _actions != null:
		_surface.bind_assets(_assets)
		for kind_key: String in _buttons:
			var existing: Button = _buttons[kind_key]
			existing.bind_assets(_assets)
			if existing.has_focus():
				existing.icon = _finger
		_apply_scale(_px_scale)
		return
	_surface = PixelSurface.new()
	_surface.name = "Surface"
	_surface.set_variant("window")
	_surface.set_show_corners(true)
	_surface.set_show_shadow(true)
	_surface.bind_assets(_assets)
	_surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_surface)
	var margin_box := MarginContainer.new()
	margin_box.name = "ContentMargin"
	add_child(margin_box)
	var status := VBoxContainer.new()
	status.name = "Status"
	status.add_theme_constant_override("separation", 0)
	margin_box.add_child(status)
	_actions = VBoxContainer.new()
	_actions.name = "Actions"
	_actions.add_theme_constant_override("separation", PixelTokens.SPACE_SM)
	status.add_child(_actions)
	for entry: Array in ACTION_ENTRIES:
		var button: Button = _create_action_button(str(entry[0]), str(entry[1]), str(entry[2]))
		_buttons[str(entry[2])] = button
		_actions.add_child(button)
	_apply_scale(_px_scale)
	visibility_changed.connect(_focus_current)
	hide()


# 根据当前单位可执行动作列表过滤可见指令行（“状态”始终可检视）。
func present(available: Array) -> void:
	for kind: String in _buttons:
		var btn: Button = _buttons[kind]
		btn.visible = kind == "information" or kind in available
	_actions.show()
	if visible:
		_focus_current()


# 将浮动指令面板紧贴目标棋盘格侧边或上下侧放置，避免遮挡当前单位并钳位于可见地图区内。
func place_near(cell: Rect2, bounds: Rect2) -> void:
	if bounds.size.x <= 0.0 or bounds.size.y <= 0.0:
		return
	var target_scale: int = maxi(2, PixelTokens.integer_scale(bounds))
	_apply_scale(target_scale)
	var minimum: Vector2 = get_combined_minimum_size()
	var factor: float = minf(
		1.0, minf(bounds.size.y / maxf(1.0, minimum.y), bounds.size.x / maxf(1.0, minimum.x))
	)
	scale = Vector2.ONE * factor
	var target_w: float = maxf(164.0, float(84 * _px_scale))
	size = Vector2(minf(target_w, bounds.size.x / maxf(0.01, factor)), minimum.y)
	var extent: Vector2 = size * factor
	var gap: float = float(PixelTokens.SPACE_MD)
	var point := Vector2(cell.end.x + gap, cell.get_center().y - extent.y * 0.5)
	if point.x + extent.x > bounds.end.x:
		point.x = cell.position.x - extent.x - gap
	if point.x < bounds.position.x:
		point = Vector2(cell.get_center().x - extent.x * 0.5, cell.end.y + gap)
		if point.y + extent.y > bounds.end.y:
			point.y = cell.position.y - extent.y - gap
	position = Vector2(
		clampf(point.x, bounds.position.x, maxf(bounds.position.x, bounds.end.x - extent.x)),
		clampf(point.y, bounds.position.y, maxf(bounds.position.y, bounds.end.y - extent.y))
	)


# 处理上下方向键循环步进与回车/空格触发当前聚焦指令。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo or _actions == null:
		return false
	if event.keycode in [KEY_UP, KEY_DOWN]:
		NavigableView.step_buttons(_actions.get_children(), -1 if event.keycode == KEY_UP else 1)
		return true
	if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
		return NavigableView.activate_focused(_actions.get_children())
	return false


# 处理鼠标滚轮在当前可见的可用指令之间循环移动焦点。
func handle_wheel(direction: int) -> void:
	if _actions == null:
		return
	NavigableView.step_buttons(_actions.get_children(), direction)


func _apply_scale(next_scale: int) -> void:
	_px_scale = maxi(1, next_scale)
	if _surface != null:
		_surface.set_px_scale(_px_scale)
	var margin: int = maxi(10, 4 * _px_scale)
	add_theme_stylebox_override("panel", PixelTheme.empty_box(0.0, 0.0))
	var cm: MarginContainer = get_node_or_null("ContentMargin") as MarginContainer
	if cm != null:
		cm.add_theme_constant_override("margin_left", margin)
		cm.add_theme_constant_override("margin_right", margin)
		cm.add_theme_constant_override("margin_top", margin)
		cm.add_theme_constant_override("margin_bottom", margin)
	for kind_key: String in _buttons:
		var btn: Button = _buttons[kind_key]
		btn.set_px_scale(_px_scale)
		btn.custom_minimum_size = Vector2(
			maxf(148.0, float(72 * _px_scale)), maxf(52.0, float(20 * _px_scale))
		)


func _focus_current() -> void:
	if not visible:
		return
	for kind: String in FOCUS_PRIORITY:
		if _buttons.has(kind):
			var button: Button = _buttons[kind]
			if button.visible and not button.disabled:
				if button.is_inside_tree():
					button.grab_focus()
				return


func _create_action_button(node_name: String, label_text: String, kind: String) -> Button:
	var button := PixelRowButton.new()
	button.name = node_name
	button.bind_assets(_assets)
	button.set_px_scale(_px_scale)
	button.configure(label_text, "", null, true)
	button.expand_icon = true
	button.add_theme_constant_override("icon_max_width", 1)
	for icon_color_key: String in [
		"icon_normal_color",
		"icon_focus_color",
		"icon_hover_color",
		"icon_pressed_color",
		"icon_hover_pressed_color",
		"icon_disabled_color",
	]:
		button.add_theme_color_override(icon_color_key, Color.TRANSPARENT)
	button.focus_entered.connect(func() -> void: button.icon = _finger)
	button.focus_exited.connect(func() -> void: button.icon = null)
	button.pressed.connect(func() -> void: intent.emit(kind, {}))
	return button
