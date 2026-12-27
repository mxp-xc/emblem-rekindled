# 全局输入路由、返回键防抖、滚轮节流与底层 TacticalMap 遮挡暂停协调器。
# 将原 main.gd 中的指针取消、滚轮步进、焦点栈查找与全屏遮挡管理解耦为独立模块。
extends RefCounted

const WHEEL_IDLE_MILLIS: int = 180
const WHEEL_STEP_MILLIS: int = 140
const BACK_DEBOUNCE_MILLIS: int = 100

var _shell: Control
var _pressed_pointers: Dictionary = {}
var _canceled_pointers: Dictionary = {}
var _wheel_owner: Control = null
var _wheel_direction: int = 0
var _wheel_last_event_millis: int = -1000
var _wheel_last_step_millis: int = -1000
var _wheel_distance: float = 0.0
var _last_system_back_millis: int = -1000


# 绑定宿主 AppShell 节点以读取当前活动层栈并分发返回与快捷键事件。
func _init(shell: Control) -> void:
	_shell = shell


# 重置滚轮归属与缓存状态（换关或重载界面后调用）。
func reset() -> void:
	_wheel_owner = null
	_wheel_direction = 0
	_wheel_distance = 0.0


# 安全区变化时向当前按下的触点/鼠标注入取消事件，防止原生按钮或地图手势卡死。
func cancel_pressed_pointers() -> void:
	var pressed: Dictionary = _pressed_pointers.duplicate()
	_pressed_pointers.clear()
	for pointer: int in pressed:
		var release: Variant = pressed[pointer].duplicate()
		release.pressed = false
		release.canceled = true
		Input.parse_input_event(release)
		_canceled_pointers[pointer] = true


# 按自顶向下的模态栈顺序解析当前应接管键盘/滚轮/返回键的界面节点。
func active_target() -> Control:
	for screen: Control in [
		_shell.world_inventory_screen,
		_shell.save_slots,
		_shell.menu_layer,
		_shell.opening_commander,
		_shell.cutscene_player,
		_shell.world_map_screen,
		_shell.title_screen,
	]:
		if screen != null and screen.is_visible_in_tree():
			return screen
	if _shell.action_feedback != null and _shell.action_feedback.playing:
		return _shell.action_feedback
	if _shell.map_presenter != null and _shell.map_presenter.is_blocking_input():
		return _shell.map_presenter
	for screen: Control in [
		_shell.battle_view,
		_shell.target_selection,
		_shell.exchange_screen,
		_shell.item_actions,
		_shell.unit_information,
		_shell.unit_panel,
	]:
		if screen != null and screen.is_visible_in_tree():
			return screen
	return null


# 根据当前是否存在全屏不透明覆盖层，自动隐藏底层 TacticalMap 并暂停其空转 _process。
# 变更动机：避免标题、世界大地图、存档、整备、属性详情与独立战斗演出覆盖时仍持续绘制底层棋盘。
func sync_map_occlusion() -> void:
	if _shell.map == null:
		return
	var occluded: bool = (
		(_shell.title_screen != null and _shell.title_screen.visible)
		or (_shell.world_map_screen != null and _shell.world_map_screen.visible)
		or (_shell.world_inventory_screen != null and _shell.world_inventory_screen.visible)
		or (_shell.save_slots != null and _shell.save_slots.visible)
		or (_shell.battle_view != null and _shell.battle_view.visible)
		or (_shell.opening_commander != null and _shell.opening_commander.visible)
		or (_shell.unit_information != null and _shell.unit_information.visible)
		or (
			_shell.exchange_screen != null
			and _shell.exchange_screen.visible
			and _shell.exchange_screen.page == "inventories"
		)
		or (_shell.cutscene_player != null and _shell.cutscene_player.is_fullscreen_opaque())
	)
	var should_show: bool = _shell.battle_field_active and not occluded
	if _shell.map.visible != should_show:
		_shell.map.visible = should_show
	_shell.map.set_process(should_show)


# 统一入口：处理触控指针跟踪、滚轮步进、返回键及当前焦点层的快捷键。
func handle_input(event: InputEvent) -> void:
	if _track_pointer(event):
		return
	if (
		event is InputEventMouseButton
		and event.pressed
		and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]
	):
		var dir: int = -1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1
		if _wheel_selection(dir, event.factor, event.position):
			_shell.get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("ui_cancel") and not event.is_echo():
		if OS.get_name() == "Android":
			handle_system_back()
		else:
			handle_back()
		_shell.get_viewport().set_input_as_handled()
		return
	if event is InputEventKey:
		_handle_key(event)
	elif (event is InputEventMouseButton or event is InputEventScreenTouch) and event.pressed:
		_wheel_owner = null


# Android 系统返回键去抖入口（避免同步写存档后重复触发）。
func handle_system_back() -> void:
	if Time.get_ticks_msec() - _last_system_back_millis < BACK_DEBOUNCE_MILLIS:
		return
	handle_back()
	_last_system_back_millis = Time.get_ticks_msec()


# 将返回意图派发至栈顶界面，或取消战场选中状态 / 唤出系统菜单。
func handle_back() -> void:
	_wheel_owner = null
	var owner: Control = active_target()
	if owner == _shell.menu_layer:
		if not _shell.menu_layer.go_back():
			_shell.set_menu_visible(false)
		return
	if owner == _shell.opening_commander:
		_shell.opening_commander.commit()
		return
	if owner == _shell.unit_panel:
		_shell.tactical.back_from_unit_menu()
		return
	if owner != null:
		if owner != _shell.battle_view and owner.has_method("go_back"):
			owner.go_back()
		return
	if _shell.busy:
		return
	if _shell.tactical.selected_unit >= 0:
		_shell.tactical.cancel_selection()
	else:
		_shell.set_menu_visible(true)


func _track_pointer(event: InputEvent) -> bool:
	if not (
		event is InputEventScreenTouch
		or (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT)
	):
		return false
	var pointer: int = event.index if event is InputEventScreenTouch else -1
	if event.pressed:
		_pressed_pointers[pointer] = event.duplicate()
		_canceled_pointers.erase(pointer)
	elif event.canceled:
		_pressed_pointers.erase(pointer)
	elif _canceled_pointers.has(pointer):
		_canceled_pointers.erase(pointer)
		_shell.get_viewport().set_input_as_handled()
		return true
	else:
		_pressed_pointers.erase(pointer)
	return false


func _handle_key(event: InputEventKey) -> void:
	if event.pressed:
		_wheel_owner = null
	var owner: Control = active_target()
	if owner != null and owner != _shell.battle_view and owner.has_method("handle_key"):
		if owner.handle_key(event):
			_shell.get_viewport().set_input_as_handled()
			return
	if (
		(owner == null or owner == _shell.unit_panel)
		and not _shell.busy
		and _shell.tactical.selected_unit >= 0
		and event.pressed
		and not event.echo
		and (
			event.unicode == 35
			or event.keycode == KEY_NUMBERSIGN
			or (event.keycode == KEY_3 and event.shift_pressed)
		)
	):
		_shell.tactical.show_information()
		_shell.get_viewport().set_input_as_handled()
		return
	var focused: Control = _shell.get_viewport().gui_get_focus_owner()
	if (
		(owner == null and _shell.busy)
		or owner == _shell.battle_view
		or (
			owner != null
			and (focused == null or (focused != owner and not owner.is_ancestor_of(focused)))
		)
	):
		_shell.get_viewport().set_input_as_handled()


func _wheel_selection(direction: int, factor: float, point: Vector2) -> bool:
	var owner: Control = active_target()
	if owner == null:
		_wheel_owner = null
		return _shell.busy
	var now: int = Time.get_ticks_msec()
	var beginning: bool = (
		owner != _wheel_owner
		or direction != _wheel_direction
		or now - _wheel_last_event_millis >= WHEEL_IDLE_MILLIS
	)
	_wheel_owner = owner
	_wheel_direction = direction
	_wheel_last_event_millis = now
	if beginning:
		_wheel_distance = 0.0
	else:
		_wheel_distance = minf(1.0, _wheel_distance + absf(factor))
		if _wheel_distance < 1.0 or now - _wheel_last_step_millis < WHEEL_STEP_MILLIS:
			return true
		_wheel_distance = 0.0
	_wheel_last_step_millis = now
	if (
		owner == _shell.action_feedback
		and _shell.action_feedback.current_step.get("kind") == "summary"
	):
		_shell.action_feedback.summary.handle_wheel(direction, point)
	elif owner != _shell.battle_view and owner.has_method("handle_wheel"):
		owner.handle_wheel(direction)
	return true
