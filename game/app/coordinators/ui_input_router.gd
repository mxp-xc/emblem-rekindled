# 全局输入路由、返回键防抖、滚轮节流与底层 TacticalMap 遮挡暂停协调器。
# 通过强类型 Config 绑定界面栈与宿主窄回调，彻底解除对宿主 AppShell 的无类型引用与横向协调器耦合。
extends RefCounted

const ActionFeedback = preload("res://features/battle/action_feedback.gd")
const BattleSceneView = preload("res://features/battle/battle_scene_view.gd")
const MapPresentationDirector = preload("res://features/battle/map_presentation_director.gd")
const CutscenePlayer = preload("res://features/dialogue/cutscene_player.gd")
const CommanderScreen = preload("res://features/menus/commander_screen.gd")
const GameMenu = preload("res://features/menus/game_menu.gd")
const TacticalMap = preload("res://features/tactical_map/tactical_map.gd")
const UnitMenu = preload("res://features/tactical_map/unit_menu.gd")
const ExchangeScreen = preload("res://ui/exchange_screen.gd")

const WHEEL_IDLE_MILLIS: int = 180
const WHEEL_STEP_MILLIS: int = 140
const BACK_DEBOUNCE_MILLIS: int = 100


# 输入路由器强类型装配配置。
class Config:
	var host: Control
	var map: TacticalMap
	var menu_layer: GameMenu
	var opening_commander: CommanderScreen
	var unit_panel: UnitMenu
	var battle_view: BattleSceneView
	var action_feedback: ActionFeedback
	var map_presenter: MapPresentationDirector
	var cutscene_player: CutscenePlayer
	var exchange_screen: ExchangeScreen
	var top_modals: Array[Control] = []
	var mid_modals: Array[Control] = []
	var occlusion_layers: Array[Control] = []
	# () -> bool：宿主是否处于忙碌锁态
	var is_busy: Callable
	# () -> bool：当前是否处于可交互战场态
	var is_battlefield_active: Callable
	# () -> bool：当前是否有已选中单位
	var has_selected_unit: Callable
	# () -> void：关闭系统菜单
	var on_close_menu: Callable
	# () -> void：打开系统菜单
	var on_open_menu: Callable
	# () -> void：从单位行动菜单退回选人态
	var on_unit_menu_back: Callable
	# () -> void：取消当前单位选中态
	var on_cancel_selection: Callable
	# () -> void：对当前已选中单位按确认键打开指令菜单
	var on_confirm_selected_unit: Callable
	# () -> void：循环聚焦下一个未行动我方单位（Tab）
	var on_cycle_ready_unit: Callable
	# () -> void：切换敌方危险区显示（E）
	var on_toggle_danger_zone: Callable


var _cfg: Config
var _pressed_pointers: Dictionary = {}
var _canceled_pointers: Dictionary = {}
var _wheel_owner: Control = null
var _wheel_direction: int = 0
var _wheel_last_event_millis: int = -1000
var _wheel_last_step_millis: int = -1000
var _wheel_distance: float = 0.0
var _last_system_back_millis: int = -1000


# 绑定强类型输入路由装配配置。
func _init(cfg: Config) -> void:
	_cfg = cfg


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
	for screen: Control in _cfg.top_modals:
		if screen != null and screen.is_visible_in_tree():
			return screen
	if _cfg.action_feedback != null and _cfg.action_feedback.playing:
		return _cfg.action_feedback
	if _cfg.map_presenter != null and _cfg.map_presenter.is_blocking_input():
		return _cfg.map_presenter
	for screen: Control in _cfg.mid_modals:
		if screen != null and screen.is_visible_in_tree():
			return screen
	return null


# 根据当前是否存在全屏不透明覆盖层，自动隐藏底层 TacticalMap 并暂停其空转 _process。
func sync_map_occlusion() -> void:
	if _cfg.map == null:
		return
	var occluded: bool = false
	for screen: Control in _cfg.occlusion_layers:
		if screen != null and screen.visible:
			occluded = true
			break
	if (
		not occluded
		and _cfg.exchange_screen != null
		and _cfg.exchange_screen.visible
		and _cfg.exchange_screen.page == "inventories"
	):
		occluded = true
	if (
		not occluded
		and _cfg.cutscene_player != null
		and _cfg.cutscene_player.is_fullscreen_opaque()
	):
		occluded = true
	var should_show: bool = bool(_cfg.is_battlefield_active.call()) and not occluded
	if _cfg.map.visible != should_show:
		_cfg.map.visible = should_show
	_cfg.map.set_process(should_show)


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
			_cfg.host.get_viewport().set_input_as_handled()
		return
	if (
		event is InputEventMouseButton
		and event.pressed
		and not event.is_echo()
		and event.button_index == MOUSE_BUTTON_RIGHT
		and active_target() != null
	):
		handle_back()
		_cfg.host.get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("ui_cancel") and not event.is_echo():
		if OS.get_name() == "Android":
			handle_system_back()
		else:
			handle_back()
		_cfg.host.get_viewport().set_input_as_handled()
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
	if owner == _cfg.menu_layer:
		if not _cfg.menu_layer.go_back():
			_cfg.on_close_menu.call()
		return
	if owner == _cfg.opening_commander:
		_cfg.opening_commander.go_back()
		return
	if owner == _cfg.unit_panel:
		_cfg.on_unit_menu_back.call()
		return
	if owner != null:
		if owner.has_method("go_back"):
			owner.go_back()
		return
	if bool(_cfg.is_busy.call()):
		return
	if bool(_cfg.has_selected_unit.call()):
		_cfg.on_cancel_selection.call()
	else:
		_cfg.on_open_menu.call()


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
		_cfg.host.get_viewport().set_input_as_handled()
		return true
	else:
		_pressed_pointers.erase(pointer)
	return false


func _handle_key(event: InputEventKey) -> void:
	if event.pressed:
		_wheel_owner = null
	var owner: Control = active_target()
	if owner != null and owner.has_method("handle_key"):
		if owner.handle_key(event):
			_cfg.host.get_viewport().set_input_as_handled()
			return
	var busy: bool = bool(_cfg.is_busy.call())
	if (
		owner == null
		and not busy
		and bool(_cfg.is_battlefield_active.call())
		and event.pressed
		and not event.echo
	):
		if event.keycode == KEY_TAB and _cfg.on_cycle_ready_unit.is_valid():
			_cfg.on_cycle_ready_unit.call()
			_cfg.host.get_viewport().set_input_as_handled()
			return
		if event.keycode == KEY_E and _cfg.on_toggle_danger_zone.is_valid():
			_cfg.on_toggle_danger_zone.call()
			_cfg.host.get_viewport().set_input_as_handled()
			return
		if (
			bool(_cfg.has_selected_unit.call())
			and event.keycode in [KEY_SPACE, KEY_ENTER, KEY_KP_ENTER]
		):
			_cfg.on_confirm_selected_unit.call()
			_cfg.host.get_viewport().set_input_as_handled()
			return
	var focused: Control = _cfg.host.get_viewport().gui_get_focus_owner()
	if (
		(owner == null and busy)
		or owner == _cfg.battle_view
		or (
			owner != null
			and (focused == null or (focused != owner and not owner.is_ancestor_of(focused)))
		)
	):
		_cfg.host.get_viewport().set_input_as_handled()


func _wheel_selection(direction: int, factor: float, point: Vector2) -> bool:
	var owner: Control = active_target()
	if owner == null:
		_wheel_owner = null
		return bool(_cfg.is_busy.call())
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
	if owner == _cfg.action_feedback and _cfg.action_feedback.current_step.get("kind") == "summary":
		_cfg.action_feedback.summary.handle_wheel(direction, point)
	elif owner != _cfg.battle_view and owner.has_method("handle_wheel"):
		owner.handle_wheel(direction)
	return true
