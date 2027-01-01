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
	# 宿主窄回调（忙碌态、悬停拦截、行动演出、胜负收尾、遮挡/返回/排布、头像与状态刷新）
	var is_busy: Callable
	var set_busy: Callable
	var is_hover_blocked: Callable
	var present_player_action: Callable
	var finish_outcome: Callable
	var sync_map_occlusion: Callable
	var handle_back: Callable
	var layout_all: Callable
	var resolve_unit_portrait: Callable
	var on_status_changed: Callable


var selected_unit: int = -1
var choosing_destination: bool = false
var trade_partner: int = -1
var danger_zone_enabled: bool = false

var _cfg: Config
var _content: Dictionary = {}
var _battle: BattleSession
var _target_item: String = ""
var _target_mode: String = ""
var _pre_forecast_weapon: String = ""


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
	_pre_forecast_weapon = ""
	if _cfg != null and _cfg.map != null:
		_cfg.map.preview_route([])
		_cfg.map.set_danger_zone(null, {})


# 切换全局敌方危险区显示并同步更新棋盘与顶栏状态。
func toggle_danger_zone() -> void:
	danger_zone_enabled = not danger_zone_enabled
	refresh_danger_zone()


# 按当前战局单位站位与开关态刷新棋盘敌方危险区。
func refresh_danger_zone(notify: bool = true) -> void:
	if _cfg == null or _cfg.map == null or _battle == null:
		return
	_cfg.map.set_danger_zone(_battle.combat.danger_zone() if danger_zone_enabled else {})
	if notify:
		_notify_status_changed()


# 循环聚焦并选中下一个尚未行动的我方存活单位（供 Tab 快捷键与顶栏状态胶囊调用）。
func cycle_ready_unit() -> bool:
	if (
		bool(_cfg.is_busy.call()) or _battle == null or _has_active_modal()
		or _cfg.unit_panel.visible
		or "cancel_move" in _battle.actions_for(selected_unit)
		or _battle.movement_committed(selected_unit)
	):
		return false
	var ready_ids: Array = _battle.turns.readiness().get("readyIds", [])
	if ready_ids.is_empty():
		return false
	var prev_pos: int = ready_ids.find(selected_unit)
	var next_id: int = int(ready_ids[(prev_pos + 1) % ready_ids.size() if prev_pos >= 0 else 0])
	var actor: Dictionary = _battle.unit(next_id)
	if actor.is_empty():
		return false
	var cell := Vector2i(int(actor["x"]), int(actor["y"]))
	_cfg.map.view.focus_cell(cell)
	_select_cell_unit(cell, next_id)
	_cfg.map.queue_redraw()
	return true


# 在可见存活单位中查找位于指定棋盘格的单位 ID；空格返回 -1。
func unit_at_cell(cell: Vector2i) -> int:
	for actor: Dictionary in _cfg.map.visible_units():
		if int(actor["hp"]) > 0 and Vector2i(int(actor["x"]), int(actor["y"])) == cell:
			return int(actor["id"])
	return -1


# 鼠标悬停棋盘格时更新底部地形/单位 HUD，并在选人移动态实时预览折线路径与终点虚影。
func on_hover_cell(cell: Vector2i) -> void:
	if cell.x < 0 or bool(_cfg.is_hover_blocked.call()):
		if _cfg != null and _cfg.map != null and not _cfg.map.route.is_empty() and choosing_destination:
			_cfg.map.preview_route([])
		return
	_cfg.map_hud.present(cell, _battle.unit(unit_at_cell(cell)))
	if choosing_destination and selected_unit >= 0:
		var preview: Dictionary = _battle.preview_move(selected_unit, cell)
		if preview["ok"] and preview["path"].size() > 1:
			_cfg.map.preview_route(preview["path"], selected_unit)
			return
		var hov_id: int = unit_at_cell(cell)
		if hov_id >= 0 and hov_id != selected_unit:
			var stance: Dictionary = _battle.combat.best_attack_stance(selected_unit, hov_id)
			if stance["ok"]:
				var to_stance: Dictionary = _battle.preview_move(selected_unit, stance["cell"])
				if to_stance["ok"] and to_stance["path"].size() > 1:
					_cfg.map.preview_route(to_stance["path"], selected_unit)
					return
		if not _cfg.map.route.is_empty():
			_cfg.map.preview_route([])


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
	if choosing_destination:
		if clicked < 0 and await _animate_move_and_menu(cell):
			return
		if clicked >= 0 and await _try_quick_attack(clicked):
			return
	if "cancel_move" not in _battle.actions_for(selected_unit):
		_select_cell_unit(cell, clicked)


# 处理棋盘双击：快速打开当前格单位的指令菜单。
func on_cell_double_clicked(cell: Vector2i) -> void:
	if bool(_cfg.is_busy.call()) or _has_active_modal():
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
		bool(_cfg.is_busy.call()) or selected_unit < 0
		or _cfg.unit_panel.visible or _has_active_modal()
	):
		return
	var actor: Dictionary = _battle.unit(selected_unit)
	if not actor.is_empty():
		_cfg.map.selected = Vector2i(int(actor["x"]), int(actor["y"]))
		refresh_selection()
		_cfg.unit_panel.show()
		_cfg.layout_all.call()


func _has_active_modal() -> bool:
	return _cfg.target_selection.visible or _cfg.item_actions.visible or _cfg.exchange_screen.visible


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
			await _open_weapon_or_staff_selection(kind)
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
			var traded: Dictionary = _battle.support.trade_item(
				selected_unit, trade_partner, details["item"], details["exchange"]
			)
			if traded["ok"]:
				_cfg.exchange_screen.present(_battle.unit(selected_unit), _battle.unit(trade_partner))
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
				var repair_opts: Array = _battle.staff.repair_options(
					selected_unit, int(details["target"]), details["item"]
				)
				_cfg.target_selection.show_repair_items(repair_opts)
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
			_pre_forecast_weapon = ""
			_cfg.target_selection.hide()
			_cfg.map_hud.show()
			var atk: Dictionary = _battle.combat.attack(selected_unit, int(details["target"]))
			await _cfg.present_player_action.call(atk)
		"switch_forecast_weapon":
			_switch_forecast_weapon(int(details["target"]), int(details.get("direction", 1)))
		"quick_forecast_cancelled":
			_restore_pre_forecast_weapon()
			_cfg.menu_button.disabled = false
			_cfg.menu_button.show()
			_cfg.map_hud.show()
			cancel_selection()
		"map_attack_confirmed":
			await _handle_map_attack_confirmed(details)
		"closed":
			_restore_pre_forecast_weapon()
			_cfg.menu_button.disabled = false
			_cfg.menu_button.show()
			_cfg.map_hud.show()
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
	_cfg.map.preview_route([])
	_cfg.map.set_movement_field({})
	_cfg.map.set_danger_zone(null, {})
	_cfg.map.set_units(_battle.snapshot()["units"])
	_cfg.unit_panel.hide()
	refresh_danger_zone()
	if not _battle.outcome.is_empty():
		await _cfg.finish_outcome.call()


# 取消当前选中或悔步退回出发格。
func cancel_selection() -> void:
	if bool(_cfg.is_busy.call()):
		return
	_cfg.unit_panel.hide()
	_cfg.map.cancel_gesture()
	if _battle.movement_committed(selected_unit):
		await wait_selected()
		return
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
		_cfg.map.preview_route([])
		_cfg.map.set_movement_field({})
		_cfg.map.set_danger_zone(null, {})
		_cfg.map.queue_redraw()
		refresh_selection()


# 从单位指令菜单按返回键退回（若已暂存移动则触发悔步或结算）。
func back_from_unit_menu() -> void:
	_cfg.unit_panel.hide()
	if "cancel_move" in _battle.actions_for(selected_unit):
		cancel_selection()


func _handle_target_cell_click(cell: Vector2i) -> void:
	if _cfg.target_selection.page == "destination":
		var same: bool = _cfg.map.selected == cell
		_select_teleport_destination(cell)
		if same:
			_cfg.target_selection.confirm_current()
	elif _cfg.target_selection.page == "items":
		_cfg.target_selection.go_back()
	else:
		_cfg.target_selection.select_target(unit_at_cell(cell))


func _animate_move_and_menu(cell: Vector2i) -> bool:
	if not await _animate_move(cell):
		return false
	refresh_selection()
	_cfg.unit_panel.show()
	_cfg.layout_all.call()
	return true


func _animate_move(cell: Vector2i) -> bool:
	var moved: Dictionary = _battle.move_unit(selected_unit, cell)
	if not moved["ok"]:
		return false
	_cfg.map.selected = cell
	_cfg.set_busy.call(true)
	choosing_destination = false
	_cfg.map.selection_enabled = false
	_cfg.map.cancel_gesture()
	_cfg.map.set_movement_field({})
	_cfg.map.set_danger_zone(null, {})
	_cfg.map.set_units(_battle.snapshot()["units"])
	await _cfg.map.play_move(selected_unit, moved["path"])
	_cfg.set_busy.call(false)
	_cfg.map.selection_enabled = true
	return true


func _select_cell_unit(cell: Vector2i, clicked: int) -> void:
	_cfg.map_hud.present(cell, _battle.unit(clicked))
	_cfg.map.selected = cell
	selected_unit = clicked
	_cfg.unit_panel.hide()
	choosing_destination = false
	_cfg.map.set_movement_field({})
	_cfg.map.set_danger_zone(null, {})
	if clicked < 0:
		return
	var is_enemy: bool = int(_battle.unit(clicked)["faction"]) == Enums.Faction.ENEMY
	var field: Dictionary = (
		_battle.combat.danger_zone([clicked]) if is_enemy else _battle.movement_field(clicked)
	)
	_cfg.map.set_movement_field(field, "enemy" if is_enemy else "move")
	_begin_move()


func _notify_status_changed() -> void:
	if _cfg != null and _cfg.on_status_changed.is_valid():
		_cfg.on_status_changed.call()


func _begin_move() -> void:
	if bool(_cfg.is_busy.call()) or "move" not in _battle.actions_for(selected_unit):
		return
	choosing_destination = true
	var actor: Dictionary = _battle.unit(selected_unit)
	_cfg.map_hud.present(Vector2i(int(actor["x"]), int(actor["y"])), actor)
	var move_field: Dictionary = _battle.movement_field(selected_unit)
	var outline: Dictionary = _battle.combat.attack_reach_cells(selected_unit, move_field)
	_cfg.map.set_movement_field(move_field, "move", outline)
	_cfg.map.set_danger_zone(null, _battle.combat.matchup_pins(selected_unit, move_field))
	_cfg.unit_panel.hide()


func _try_quick_attack(target_id: int) -> bool:
	var stance: Dictionary = _battle.combat.best_attack_stance(selected_unit, target_id)
	if not stance["ok"]:
		return false
	var actor: Dictionary = _battle.unit(selected_unit)
	_pre_forecast_weapon = str(actor.get("equippedInstanceId", ""))
	var dest: Vector2i = stance["cell"]
	if dest != Vector2i(int(actor["x"]), int(actor["y"])):
		if not await _animate_move(dest):
			_pre_forecast_weapon = ""
			return false
	else:
		choosing_destination = false
		_cfg.map.preview_route([])
		_cfg.map.set_movement_field({})
		_cfg.map.set_danger_zone(null, {})
	_battle.support.equip_unit(selected_unit, str(stance["itemId"]))
	var preview: Dictionary = _battle.combat.preview(selected_unit, target_id)
	if not preview["ok"]:
		_restore_pre_forecast_weapon()
		refresh_selection()
		_cfg.unit_panel.show()
		return true
	var target: Dictionary = _battle.unit(target_id)
	_cfg.map.selected = Vector2i(int(target["x"]), int(target["y"]))
	_cfg.menu_button.disabled = true
	_cfg.menu_button.hide()
	_cfg.map_hud.hide()
	_cfg.map.action_hint = ""
	var multi: bool = _combat_weapons_for_target(target_id).size() > 1
	_cfg.target_selection.present_quick_forecast(target, preview, multi)
	_cfg.layout_all.call()
	return true


func _combat_weapons_for_target(target_id: int) -> Array[String]:
	var result: Array[String] = []
	for entry: Dictionary in _battle.combat.weapons(selected_unit):
		var item_id: String = str(entry["item"]["id"])
		var opts: Dictionary = _battle.combat.options(selected_unit, item_id)
		if bool(entry.get("available", true)) and opts.get("actionMode") == "combat":
			if target_id in _battle.combat.targets(selected_unit, item_id):
				result.append(item_id)
	return result


func _switch_forecast_weapon(target_id: int, direction: int) -> void:
	var weapons: Array[String] = _combat_weapons_for_target(target_id)
	if weapons.size() <= 1:
		return
	var cur: String = str(_battle.unit(selected_unit).get("equippedInstanceId", ""))
	if _pre_forecast_weapon.is_empty():
		_pre_forecast_weapon = cur
	var next_id: String = weapons[posmod(maxi(0, weapons.find(cur)) + direction, weapons.size())]
	if _battle.support.equip_unit(selected_unit, next_id)["ok"]:
		var preview: Dictionary = _battle.combat.preview(selected_unit, target_id)
		if preview["ok"]:
			_cfg.target_selection.show_forecast(preview, true, _cfg.target_selection.quick_forecast)


func _restore_pre_forecast_weapon() -> void:
	if not _pre_forecast_weapon.is_empty() and selected_unit >= 0:
		_battle.support.equip_unit(selected_unit, _pre_forecast_weapon)
	_pre_forecast_weapon = ""


func _open_weapon_or_staff_selection(kind: String) -> void:
	var choices: Array = _battle.combat.weapons(selected_unit) if kind == "attack" else []
	var actor: Dictionary = _battle.unit(selected_unit)
	if kind == "heal":
		for held: Dictionary in actor["inventory"]:
			var hid: String = str(held["id"])
			var has_t: bool = not _battle.staff.targets(selected_unit, hid).is_empty()
			if has_t or _battle.staff.can_summon(selected_unit, hid):
				choices.append({"item": held})
	_cfg.unit_panel.hide()
	_cfg.menu_button.disabled = true
	_cfg.menu_button.hide()
	_cfg.map.set_movement_field({})
	_cfg.map.set_danger_zone(null, {})
	var pt := Vector2(float(actor["x"]) + 0.5, float(actor["y"]) + 0.5)
	var on_right: bool = _cfg.map.view.screen_at(pt).x >= _cfg.host.size.x * 0.5
	_cfg.target_selection.present(choices, kind, on_right)
	if kind == "attack" and choices.size() == 1 and bool(choices[0].get("available", true)):
		await _handle_target_item_selected({"item": choices[0]["item"]["id"], "action": "attack"})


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
	if details["action"] == "attack" and _target_mode == "combat" and targets.size() == 1:
		var t_id: int = int(targets[0]["id"])
		await _handle_target_selected({"target": t_id, "action": "attack", "item": _target_item})


func _handle_target_highlight(details: Dictionary) -> void:
	var target: Dictionary = _battle.unit(int(details["target"]))
	if target.is_empty():
		return
	_cfg.map.selected = Vector2i(int(target["x"]), int(target["y"]))
	_cfg.map.view.focus_cell(_cfg.map.selected)
	_cfg.map_hud.show()
	_cfg.map_hud.present(_cfg.map.selected, target)
	if details["action"] == "heal":
		return
	if _target_mode == "map_attack":
		var options: Dictionary = _battle.combat.options(selected_unit, _target_item)
		_cfg.map.set_action_field(
			options.get("rangeCells", {}), _units_by_ids(options.get("primaryTargets", [])), "attack"
		)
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
		_cfg.map_hud.hide()
		_cfg.map.action_hint = ""
		var can_sw: bool = _combat_weapons_for_target(target_id).size() > 1
		_cfg.target_selection.show_forecast(preview, can_sw, false)


func _handle_map_attack_confirmed(details: Dictionary) -> void:
	var target_id: int = int(details["target"])
	var preview: Dictionary = _battle.combat.map_preview(selected_unit, _target_item, target_id)
	if not preview["ok"] or not _preload_map_effect_checked(preview):
		return
	var cast: Dictionary = _battle.combat.cast_map(selected_unit, _target_item, target_id)
	if not cast["ok"]:
		push_error(cast["error"])
		_cfg.target_selection.show_map_forecast(preview)
		return
	_cfg.target_selection.hide()
	await _cfg.present_player_action.call(cast)


func _show_map_forecast(preview: Dictionary) -> void:
	if not preview["ok"] or not _preload_map_effect_checked(preview):
		return
	_cfg.map.set_action_field(preview["rangeCells"], _units_by_ids(preview["targetIds"]), "attack")
	_cfg.map.set_affected_cells(preview["affectedCells"])
	_cfg.map.action_hint = "确认施放范围"
	_cfg.target_selection.show_map_forecast(preview)


func _preload_map_effect_checked(preview: Dictionary) -> bool:
	var loaded: Dictionary = _cfg.map_presenter.preload_map_effect(preview)
	if not loaded["ok"]:
		push_error(str(loaded["error"]))
	return bool(loaded["ok"])


func _select_teleport_destination(cell: Vector2i) -> void:
	var dim: Dictionary = _content["map"]
	var clamped := Vector2i(
		clampi(cell.x, 0, int(dim["width"]) - 1), clampi(cell.y, 0, int(dim["height"]) - 1)
	)
	var tid: int = _cfg.target_selection.target_id
	var valid: bool = _battle.staff.teleport_field(selected_unit, tid, _target_item).has(clamped)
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
