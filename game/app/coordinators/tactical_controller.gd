# 战场棋盘交互、单位选中、移动与操作菜单（武器/法杖/物品/交易/目标）协调器。
# 通过强类型 Config 绑定战场视图与宿主窄回调，彻底消除无类型 _shell 引用与跨协调器直连。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const BattleSession = preload("res://gameplay/battle_session.gd")
const MapPresentationDirector = preload("res://features/battle/map_presentation_director.gd")
const ItemActions = preload("res://features/tactical_map/item_actions.gd")
const MapHud = preload("res://features/tactical_map/map_hud.gd")
const TacticalMap = preload("res://features/tactical_map/tactical_map.gd")
const TargetSelection = preload("res://features/tactical_map/target_selection.gd")
const UnitInformation = preload("res://features/tactical_map/unit_information.gd")
const UnitMenu = preload("res://features/tactical_map/unit_menu.gd")
const ExchangeScreen = preload("res://ui/exchange_screen.gd")


# 战场交互协调器强类型装配配置。
class Config:
	var host: Control
	var map: TacticalMap
	var map_hud: MapHud
	var menu_button: Button
	var unit_panel: UnitMenu
	var unit_information: UnitInformation
	var item_actions: ItemActions
	var exchange_screen: ExchangeScreen
	var target_selection: TargetSelection
	var map_presenter: MapPresentationDirector
	# () -> bool：宿主是否处于忙碌锁态
	var is_busy: Callable
	# (bool) -> void：设置宿主忙碌锁态
	var set_busy: Callable
	# () -> bool：当前是否存在模态遮挡或忙碌导致应忽略棋盘悬停
	var is_hover_blocked: Callable
	# async (Array[Dictionary]) -> void：交由 BattleDirector 演出玩家行动（须 await）
	var present_player_action: Callable
	# async () -> void：交由 BattleDirector 收尾胜负或下一阶段（须 await）
	var finish_outcome: Callable
	# () -> void：刷新底层地图遮挡状态
	var sync_map_occlusion: Callable
	# () -> void：触发统一返回导航
	var handle_back: Callable
	# () -> void：刷新全局安全区与浮层排布
	var layout_all: Callable
	# (Dictionary) -> Texture2D：解析单位头像或精灵图标
	var resolve_unit_portrait: Callable


var selected_unit: int = -1
var choosing_destination: bool = false
var trade_partner: int = -1

var _cfg: Config
var _content: Dictionary = {}
var _battle: BattleSession
var _target_item: String = ""
var _target_mode: String = ""


# 绑定强类型战场交互装配配置。
func _init(cfg: Config) -> void:
	_cfg = cfg


# 换关或读档时重绑最新只读关卡内容与战局聚合根。
func rebind(next_content: Dictionary, next_battle: BattleSession) -> void:
	_content = next_content
	_battle = next_battle


# 清空当前选中单位、移动目标与交易/瞄准临时态。
func reset_selection() -> void:
	selected_unit = -1
	choosing_destination = false
	trade_partner = -1
	_target_item = ""
	_target_mode = ""


# 在可见存活单位中查找位于指定棋盘格的单位 ID；空格返回 -1。
func unit_at_cell(cell: Vector2i) -> int:
	for actor: Dictionary in _cfg.map.visible_units():
		if int(actor["hp"]) > 0 and Vector2i(int(actor["x"]), int(actor["y"])) == cell:
			return int(actor["id"])
	return -1


# 鼠标悬停棋盘格时更新底部地形/单位 HUD（已有模态遮罩或忙碌时忽略）。
func on_hover_cell(cell: Vector2i) -> void:
	if cell.x < 0 or bool(_cfg.is_hover_blocked.call()):
		return
	_cfg.map_hud.present(cell, _battle.unit(unit_at_cell(cell)))


# 处理棋盘单击：目标选择、弹窗外部关闭、移动落点确认或选中单位查看移动范围。
func on_cell_selected(cell: Vector2i) -> void:
	if bool(_cfg.is_busy.call()):
		return
	if _cfg.exchange_screen.visible:
		_cfg.exchange_screen.select_target(unit_at_cell(cell))
		return
	if _cfg.item_actions.visible:
		_cfg.item_actions.go_back()
		return
	if _cfg.target_selection.visible:
		_handle_target_cell_click(cell)
		return
	if _cfg.unit_panel.visible:
		if _battle.movement_committed(selected_unit):
			wait_selected()
		_cfg.unit_panel.hide()
		return
	var clicked: int = unit_at_cell(cell)
	if _battle.movement_committed(selected_unit) and clicked != selected_unit:
		cancel_selection()
		return
	if clicked == selected_unit and clicked >= 0:
		if (
			not choosing_destination
			and _cfg.map.movement.is_empty()
			and "cancel_move" not in _battle.actions_for(selected_unit)
		):
			_select_cell_unit(cell, clicked)
		return
	if choosing_destination and clicked < 0:
		await _commit_move(cell)
		return
	if "cancel_move" in _battle.actions_for(selected_unit):
		return
	_select_cell_unit(cell, clicked)


# 处理棋盘双击：快速打开当前格单位的指令菜单。
func on_cell_double_clicked(cell: Vector2i) -> void:
	if (
		bool(_cfg.is_busy.call())
		or _cfg.target_selection.visible
		or _cfg.item_actions.visible
		or _cfg.exchange_screen.visible
	):
		return
	var clicked: int = unit_at_cell(cell)
	if _battle.movement_committed(selected_unit) and clicked != selected_unit:
		cancel_selection()
		if bool(_cfg.is_busy.call()):
			return
	if clicked < 0:
		_cfg.unit_panel.hide()
		return
	if "cancel_move" in _battle.actions_for(selected_unit) and clicked != selected_unit:
		return
	selected_unit = clicked
	_cfg.map.selected = cell
	refresh_selection()
	_cfg.unit_panel.show()
	_cfg.layout_all.call()


# 键盘确认快捷键：打开当前已选中单位的指令菜单（与双击该单位效果一致）。
func open_selected_unit_menu() -> void:
	if (
		bool(_cfg.is_busy.call())
		or selected_unit < 0
		or _cfg.unit_panel.visible
		or _cfg.target_selection.visible
		or _cfg.item_actions.visible
		or _cfg.exchange_screen.visible
	):
		return
	var actor: Dictionary = _battle.unit(selected_unit)
	if actor.is_empty():
		return
	_cfg.map.selected = Vector2i(int(actor["x"]), int(actor["y"]))
	refresh_selection()
	_cfg.unit_panel.show()
	_cfg.layout_all.call()


# 按当前选中单位刷新指令菜单可用项与地图 HUD。
func refresh_selection() -> void:
	var actor: Dictionary = _battle.unit(selected_unit)
	if actor.is_empty():
		_cfg.unit_panel.hide()
		return
	_cfg.unit_panel.present(_battle.actions_for(selected_unit))
	_cfg.map_hud.present(Vector2i(int(actor["x"]), int(actor["y"])), actor)
	_cfg.layout_all.call()


# 处理单位指令弹窗意图（攻击/法杖/状态/物品/交易/开箱/访问/待机/悔步）。
func on_unit_intent(kind: String, _details: Dictionary) -> void:
	if bool(_cfg.is_busy.call()):
		return
	match kind:
		"attack", "heal":
			_open_weapon_or_staff_selection(kind)
		"information":
			show_information()
		"inventory":
			_cfg.unit_panel.hide()
			_cfg.menu_button.disabled = true
			_cfg.item_actions.present(
				_battle.support.item_options(selected_unit), _item_information()
			)
		"trade":
			_choose_trade_partner()
		"open_chest":
			await _cfg.present_player_action.call(_battle.support.open_chest(selected_unit))
		"visit_location":
			await _cfg.present_player_action.call(_battle.support.visit_location(selected_unit))
		"wait":
			await wait_selected()
		"cancel_move":
			cancel_selection()
		"back":
			_cfg.handle_back.call()
	_cfg.layout_all.call()


# 处理物品菜单意图（装备/丢弃/使用/关闭）。
func on_item_intent(kind: String, details: Dictionary) -> void:
	if bool(_cfg.is_busy.call()):
		return
	match kind:
		"equip", "discard":
			var result: Dictionary = (
				_battle.support.equip_unit(selected_unit, details["item"])
				if kind == "equip"
				else _battle.support.discard_item(selected_unit, details["item"])
			)
			if result["ok"]:
				refresh_selection()
				_cfg.item_actions.refresh(
					_battle.support.item_options(selected_unit), _item_information()
				)
		"use":
			await _cfg.present_player_action.call(
				_battle.support.use_item(selected_unit, details["item"])
			)
		"closed":
			_cfg.menu_button.disabled = false
			refresh_selection()
			_cfg.unit_panel.show()


# 处理相邻交易意图（高亮目标、进入双背包交换界面、转移/互换物品、退出交易）。
func on_exchange_intent(kind: String, details: Dictionary) -> void:
	if bool(_cfg.is_busy.call()):
		return
	match kind:
		"target_highlight":
			var target: Dictionary = _battle.unit(int(details["target"]))
			_cfg.map.selected = Vector2i(int(target["x"]), int(target["y"]))
			_cfg.map.view.focus_cell(_cfg.map.selected)
			_cfg.map.queue_redraw()
		"partner_selected":
			trade_partner = int(details["target"])
			if _battle.support.begin_trade(selected_unit, trade_partner)["ok"]:
				_cfg.map.set_movement_field({})
				_cfg.exchange_screen.present(
					_battle.unit(selected_unit), _battle.unit(trade_partner)
				)
				_cfg.sync_map_occlusion.call()
		"trade":
			if (
				_battle
				. support
				. trade_item(selected_unit, trade_partner, details["item"], details["exchange"])["ok"]
			):
				_cfg.exchange_screen.present(
					_battle.unit(selected_unit), _battle.unit(trade_partner)
				)
		"closed":
			_cfg.menu_button.disabled = false
			_cfg.map.set_movement_field({})
			var actor: Dictionary = _battle.unit(selected_unit)
			_cfg.map.selected = Vector2i(int(actor["x"]), int(actor["y"]))
			_cfg.map.queue_redraw()
			_cfg.sync_map_occlusion.call()
			refresh_selection()
			_cfg.unit_panel.show()


# 处理武器/法杖目标选择与预报确认意图。
func on_targeting_intent(kind: String, details: Dictionary) -> void:
	if bool(_cfg.is_busy.call()):
		return
	match kind:
		"item_selected":
			await _handle_target_item_selected(details)
		"target_cancelled":
			_cfg.map.set_movement_field({})
		"secondary_cancelled":
			var targets: Array = _units_by_ids(_battle.staff.targets(selected_unit, _target_item))
			_cfg.map.set_action_field(
				_battle.staff.field(selected_unit, _target_item), targets, "heal"
			)
			var target: Dictionary = _battle.unit(int(details["target"]))
			_cfg.map.selected = Vector2i(int(target["x"]), int(target["y"]))
			_cfg.map.view.focus_cell(_cfg.map.selected)
			_cfg.map.queue_redraw()
		"destination_highlight":
			_select_teleport_destination(details["cell"])
		"target_highlight":
			_handle_target_highlight(details)
		"target_selected":
			await _handle_target_selected(details)
		"repair_confirmed":
			var repaired: Dictionary = _battle.staff.repair(
				selected_unit, int(details["target"]), details["item"], details["targetItem"]
			)
			if repaired["ok"]:
				_cfg.target_selection.hide()
				await _cfg.present_player_action.call(repaired)
			else:
				_cfg.target_selection.show_repair_items(
					_battle.staff.repair_options(
						selected_unit, int(details["target"]), details["item"]
					)
				)
		"teleport_confirmed":
			var transported: Dictionary = _battle.staff.teleport(
				selected_unit, int(details["target"]), details["item"], details["cell"]
			)
			if transported["ok"]:
				_cfg.target_selection.hide()
				await _cfg.present_player_action.call(transported)
			else:
				_cfg.target_selection.show_destination(details["cell"], false)
				_cfg.map.action_hint = "无法传送到这里"
		"attack_confirmed":
			_cfg.target_selection.hide()
			await _cfg.present_player_action.call(
				_battle.combat.attack(selected_unit, int(details["target"]))
			)
		"map_attack_confirmed":
			await _handle_map_attack_confirmed(details)
		"closed":
			_cfg.menu_button.disabled = false
			_cfg.menu_button.show()
			_cfg.map.set_movement_field({})
			var actor: Dictionary = _battle.unit(selected_unit)
			_cfg.map.selected = Vector2i(int(actor["x"]), int(actor["y"]))
			_cfg.map.queue_redraw()
			refresh_selection()
			_cfg.unit_panel.show()


# 打开选中单位的 3 页属性/战斗/装备详情界面并同步遮挡暂停底层地图。
func show_information() -> void:
	_cfg.map.cancel_gesture()
	var actor: Dictionary = _battle.unit(selected_unit)
	if actor.is_empty():
		return
	var portrait: Texture2D = _cfg.resolve_unit_portrait.call(actor)
	_cfg.unit_information.present(actor, _battle.unit_information(selected_unit), portrait)
	_cfg.sync_map_occlusion.call()


# 执行当前选中单位待机（自动结算脚下隐藏拾取点与胜负检查）。
func wait_selected() -> void:
	if bool(_cfg.is_busy.call()):
		return
	var result: Dictionary = _battle.support.wait_unit(selected_unit)
	if not result["ok"]:
		return
	if result.has("location") or result.get("kind") == "open_chest":
		await _cfg.present_player_action.call(result)
		return
	choosing_destination = false
	_cfg.map.set_movement_field({})
	_cfg.map.set_units(_battle.snapshot()["units"])
	_cfg.unit_panel.hide()
	if not _battle.outcome.is_empty():
		await _cfg.finish_outcome.call()


# 取消当前选中或悔步退回出发格。
func cancel_selection() -> void:
	if bool(_cfg.is_busy.call()):
		return
	_cfg.unit_panel.hide()
	_cfg.map.cancel_gesture()
	if _battle.movement_committed(selected_unit):
		wait_selected()
	if "cancel_move" in _battle.actions_for(selected_unit):
		var result: Dictionary = _battle.cancel_move()
		if not result["ok"]:
			return
		_cfg.map.set_units(_battle.snapshot()["units"])
		var actor: Dictionary = _battle.unit(selected_unit)
		_cfg.map.selected = Vector2i(int(actor["x"]), int(actor["y"]))
		_begin_move()
	else:
		choosing_destination = false
		selected_unit = -1
		_cfg.map.selected = Vector2i(-1, -1)
		_cfg.map.set_movement_field({})
		_cfg.map.queue_redraw()
		refresh_selection()


# 从单位指令菜单按返回键退回（若已暂存移动则触发悔步或结算）。
func back_from_unit_menu() -> void:
	_cfg.unit_panel.hide()
	if (
		"cancel_move" in _battle.actions_for(selected_unit)
		or _battle.movement_committed(selected_unit)
	):
		cancel_selection()


func _handle_target_cell_click(cell: Vector2i) -> void:
	if _cfg.target_selection.page == "destination":
		var was_selected: bool = _cfg.map.selected == cell
		_select_teleport_destination(cell)
		if was_selected:
			_cfg.target_selection.confirm_current()
	elif _cfg.target_selection.page == "items":
		_cfg.target_selection.go_back()
	else:
		_cfg.target_selection.select_target(unit_at_cell(cell))


func _commit_move(cell: Vector2i) -> void:
	var moved: Dictionary = _battle.move_unit(selected_unit, cell)
	if not moved["ok"]:
		return
	_cfg.map.selected = cell
	_cfg.set_busy.call(true)
	choosing_destination = false
	_cfg.map.selection_enabled = false
	_cfg.map.cancel_gesture()
	_cfg.map.set_movement_field({})
	_cfg.map.set_units(_battle.snapshot()["units"])
	await _cfg.map.play_move(selected_unit, moved["path"])
	_cfg.set_busy.call(false)
	_cfg.map.selection_enabled = true
	refresh_selection()
	_cfg.unit_panel.show()
	_cfg.layout_all.call()


func _select_cell_unit(cell: Vector2i, clicked: int) -> void:
	_cfg.map_hud.present(cell, _battle.unit(clicked))
	_cfg.map.selected = cell
	selected_unit = clicked
	_cfg.unit_panel.hide()
	choosing_destination = false
	_cfg.map.set_movement_field({})
	if clicked >= 0:
		var faction: int = int(_battle.unit(clicked)["faction"])
		_cfg.map.set_movement_field(
			_battle.movement_field(clicked), "enemy" if faction == Enums.Faction.ENEMY else "move"
		)
		_begin_move()


func _begin_move() -> void:
	if bool(_cfg.is_busy.call()) or "move" not in _battle.actions_for(selected_unit):
		return
	choosing_destination = true
	var actor: Dictionary = _battle.unit(selected_unit)
	_cfg.map_hud.present(Vector2i(int(actor["x"]), int(actor["y"])), actor)
	_cfg.map.set_movement_field(_battle.movement_field(selected_unit))
	_cfg.unit_panel.hide()


func _open_weapon_or_staff_selection(kind: String) -> void:
	var choices: Array = _battle.combat.weapons(selected_unit) if kind == "attack" else []
	var actor: Dictionary = _battle.unit(selected_unit)
	if kind == "heal":
		for held: Dictionary in actor["inventory"]:
			if (
				not _battle.staff.targets(selected_unit, held["id"]).is_empty()
				or _battle.staff.can_summon(selected_unit, held["id"])
			):
				choices.append({"item": held})
	_cfg.unit_panel.hide()
	_cfg.menu_button.disabled = true
	_cfg.menu_button.hide()
	_cfg.map.set_movement_field({})
	var screen: Vector2 = _cfg.map.view.screen_at(
		Vector2(float(actor["x"]) + 0.5, float(actor["y"]) + 0.5)
	)
	_cfg.target_selection.present(choices, kind, screen.x >= _cfg.host.size.x / 2.0)


func _item_information() -> Dictionary:
	var information: Dictionary = {}
	for held: Dictionary in _battle.support.item_options(selected_unit).get("equip", []):
		information[held["id"]] = _battle.unit_information(selected_unit, held["id"])
	return information


func _choose_trade_partner() -> void:
	var targets: Array = _units_by_ids(_battle.support.trade_targets(selected_unit))
	_cfg.unit_panel.hide()
	_cfg.menu_button.disabled = true
	_cfg.map.set_action_field(_battle.support.trade_field(selected_unit), targets, "trade")
	_cfg.exchange_screen.choose_partner(targets)


func _handle_target_item_selected(details: Dictionary) -> void:
	_target_item = details["item"]
	if details["action"] == "heal" and _battle.staff.can_summon(selected_unit, _target_item):
		_cfg.target_selection.hide()
		await _cfg.present_player_action.call(_battle.staff.summon(selected_unit, _target_item))
		return
	_target_mode = (
		_battle.staff.mode(selected_unit, _target_item) if details["action"] == "heal" else "combat"
	)
	if details["action"] == "attack":
		var options: Dictionary = _battle.combat.options(selected_unit, _target_item)
		if not options["ok"] or not options["available"]:
			return
		_target_mode = options["actionMode"]
		if _target_mode == "map_attack":
			if options["selection"] == "none":
				_show_map_forecast(_battle.combat.map_preview(selected_unit, _target_item))
			else:
				var primary_targets: Array = _units_by_ids(options["primaryTargets"])
				_cfg.map.set_action_field(options["rangeCells"], primary_targets, "attack")
				_cfg.map.action_hint = "选择施法目标"
				_cfg.target_selection.show_targets(primary_targets)
			return
		var equipped: Dictionary = _battle.support.equip_unit(selected_unit, details["item"])
		if not equipped["ok"]:
			push_error(str(equipped))
			return
	var ids: Array = (
		_battle.staff.targets(selected_unit, details["item"])
		if details["action"] == "heal"
		else _battle.combat.targets(selected_unit)
	)
	var field: Dictionary = (
		_battle.staff.field(selected_unit, details["item"])
		if details["action"] == "heal"
		else _battle.combat.field(selected_unit)
	)
	var targets: Array = _units_by_ids(ids)
	_cfg.map.set_action_field(field, targets, details["action"])
	_cfg.target_selection.show_targets(targets)


func _handle_target_highlight(details: Dictionary) -> void:
	var target: Dictionary = _battle.unit(int(details["target"]))
	if target.is_empty():
		return
	_cfg.map.selected = Vector2i(int(target["x"]), int(target["y"]))
	_cfg.map.view.focus_cell(_cfg.map.selected)
	if details["action"] == "heal":
		_cfg.map_hud.present(_cfg.map.selected, target)
	elif _target_mode == "map_attack":
		var options: Dictionary = _battle.combat.options(selected_unit, _target_item)
		var primary_targets: Array = _units_by_ids(options.get("primaryTargets", []))
		_cfg.map.set_action_field(options.get("rangeCells", {}), primary_targets, "attack")
		_cfg.map.action_hint = "选择施法目标"
		var area: Dictionary = _battle.combat.map_preview(
			selected_unit, _target_item, int(details["target"])
		)
		_cfg.map.set_affected_cells(area.get("affectedCells", {}) if area["ok"] else {})
	_cfg.map.queue_redraw()


func _handle_target_selected(details: Dictionary) -> void:
	var target_id: int = int(details["target"])
	if details["action"] == "heal":
		if _target_mode == "repair":
			_cfg.target_selection.show_repair_items(
				_battle.staff.repair_options(selected_unit, target_id, details["item"])
			)
			return
		if _target_mode == "teleport":
			var target: Dictionary = _battle.unit(target_id)
			_cfg.map.set_action_field(
				_battle.staff.teleport_field(selected_unit, target_id, details["item"]), [], "heal"
			)
			_cfg.target_selection.show_destination(
				Vector2i(int(target["x"]), int(target["y"])), false
			)
			_cfg.map.action_hint = "选择传送落点"
			return
		_cfg.target_selection.hide()
		await _cfg.present_player_action.call(
			_battle.staff.heal(selected_unit, target_id, details["item"])
		)
		return
	if _target_mode == "map_attack":
		_show_map_forecast(_battle.combat.map_preview(selected_unit, _target_item, target_id))
		return
	var preview: Dictionary = _battle.combat.preview(selected_unit, target_id)
	if preview["ok"]:
		_cfg.target_selection.show_forecast(preview)


func _handle_map_attack_confirmed(details: Dictionary) -> void:
	var target_id: int = int(details["target"])
	var preview: Dictionary = _battle.combat.map_preview(selected_unit, _target_item, target_id)
	if not preview["ok"]:
		return
	var loaded: Dictionary = _cfg.map_presenter.preload_map_effect(preview)
	if not loaded["ok"]:
		push_error(loaded["error"])
		return
	var cast: Dictionary = _battle.combat.cast_map(selected_unit, _target_item, target_id)
	if not cast["ok"]:
		push_error(cast["error"])
		_cfg.target_selection.show_map_forecast(preview)
		return
	_cfg.target_selection.hide()
	await _cfg.present_player_action.call(cast)


func _show_map_forecast(preview: Dictionary) -> void:
	if not preview["ok"]:
		return
	var loaded: Dictionary = _cfg.map_presenter.preload_map_effect(preview)
	if not loaded["ok"]:
		push_error(loaded["error"])
		return
	var affected: Array = _units_by_ids(preview["targetIds"])
	_cfg.map.set_action_field(preview["rangeCells"], affected, "attack")
	_cfg.map.set_affected_cells(preview["affectedCells"])
	_cfg.map.action_hint = "确认施放范围"
	_cfg.target_selection.show_map_forecast(preview)


func _select_teleport_destination(cell: Vector2i) -> void:
	var dimensions: Dictionary = _content["map"]
	var clamped := Vector2i(
		clampi(cell.x, 0, int(dimensions["width"]) - 1),
		clampi(cell.y, 0, int(dimensions["height"]) - 1)
	)
	var valid: bool = (
		_battle
		. staff
		. teleport_field(selected_unit, _cfg.target_selection.target_id, _target_item)
		. has(clamped)
	)
	_cfg.map.selected = clamped
	_cfg.map.view.focus_cell(clamped)
	_cfg.map.action_hint = "确认传送落点" if valid else "无法传送到这里"
	_cfg.target_selection.select_destination(clamped, valid)
	_cfg.map.queue_redraw()


func _units_by_ids(ids: Array) -> Array:
	var result: Array = []
	for id: Variant in ids:
		var actor: Dictionary = _battle.unit(int(id))
		if not actor.is_empty():
			result.append(actor)
	return result
