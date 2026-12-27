# 统一键盘/滚轮/悬停焦点导航协议工具（取代旧 menu_navigation.gd）。
# 提供跳过禁用与隐藏项的焦点步进、首项聚焦、鼠标悬停同步焦点及当前焦点安全激活原语。
extends RefCounted

const HOVER_META_KEY: StringName = &"_navigable_hover_bound"


# 判断按钮当前是否可参与键盘/滚轮焦点导航（非空、可见、未禁用且允许获取焦点）。
static func is_navigable(button: BaseButton) -> bool:
	if button == null or not is_instance_valid(button):
		return false
	if button.disabled or button.focus_mode == Control.FOCUS_NONE:
		return false
	if button.is_inside_tree():
		return button.is_visible_in_tree()
	return button.visible


# 过滤按钮列表，按原顺序返回所有当前可导航的按钮。
static func navigable_buttons(rows: Array) -> Array[BaseButton]:
	var active: Array[BaseButton] = []
	for item: Variant in rows:
		if item is BaseButton and is_navigable(item):
			active.append(item)
	return active


# 在可导航按钮间按 direction（+1 下一项 / -1 上一项）循环移动焦点，返回获得焦点的按钮。
static func step_buttons(rows: Array, direction: int) -> BaseButton:
	var active: Array[BaseButton] = navigable_buttons(rows)
	if active.is_empty():
		return null
	var step: int = 1 if direction >= 0 else -1
	var viewport: Viewport = active[0].get_viewport()
	var focused: Control = viewport.gui_get_focus_owner() if viewport != null else null
	var current: int = -1
	for idx: int in range(active.size()):
		if active[idx] == focused:
			current = idx
			break
	var target_index: int = (
		posmod(current + step, active.size())
		if current >= 0
		else (0 if step > 0 else active.size() - 1)
	)
	var target: BaseButton = active[target_index]
	if target.is_inside_tree():
		target.grab_focus()
	return target


# 将焦点赋予列表中第一个可导航按钮并返回；无可用项时返回 null。
static func grab_first_enabled(rows: Array) -> BaseButton:
	var active: Array[BaseButton] = navigable_buttons(rows)
	if active.is_empty():
		return null
	var first: BaseButton = active[0]
	if first.is_inside_tree():
		first.grab_focus()
	return first


# 按指定下标优先聚焦对应按钮；若该项不可导航则回退至首个可用项。
static func focus_index(rows: Array, index: int) -> BaseButton:
	if rows.is_empty():
		return null
	var clamped: int = clampi(index, 0, rows.size() - 1)
	var candidate: Variant = rows[clamped]
	if candidate is BaseButton and is_navigable(candidate):
		if candidate.is_inside_tree():
			candidate.grab_focus()
		return candidate
	return grab_first_enabled(rows)


# 返回当前拥有焦点的按钮在原列表 rows 中的下标；未命中时返回 -1。
static func focused_index(rows: Array) -> int:
	for idx: int in range(rows.size()):
		var item: Variant = rows[idx]
		if item is Control and is_instance_valid(item) and item.has_focus():
			return idx
	return -1


# 为单个按钮绑定鼠标悬停自动同步焦点（幂等防重复连接，禁用或隐藏时不抢焦点）。
static func connect_hover_focus(button: BaseButton) -> void:
	if button == null or not is_instance_valid(button):
		return
	if button.has_meta(HOVER_META_KEY):
		return
	button.set_meta(HOVER_META_KEY, true)
	button.mouse_entered.connect(
		func() -> void:
			if is_navigable(button) and button.is_inside_tree() and not button.has_focus():
				button.grab_focus()
	)


# 批量为一组按钮绑定鼠标悬停自动同步焦点。
static func connect_hover_focus_all(rows: Array) -> void:
	for item: Variant in rows:
		if item is BaseButton:
			connect_hover_focus(item)


# 安全触发 rows 中当前聚焦且未禁用按钮的 pressed 信号；成功触发返回 true。
static func activate_focused(rows: Array) -> bool:
	for item: Variant in rows:
		if item is BaseButton and is_navigable(item) and item.has_focus():
			item.pressed.emit()
			return true
	return false
