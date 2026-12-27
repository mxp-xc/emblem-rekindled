# 战场棋盘交互、单位选中、移动与操作菜单（武器/法杖/物品/交易/目标）协调器。
# 全部操作经由 v2 BattleSession（combat / staff / support）子服务执行，
# 行动演出交由 BattleDirector 统一编排。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")

var selected_unit: int = -1
var choosing_destination: bool = false
var trade_partner: int = -1
var _shell: Control
var _target_item: String = ""
var _target_mode: String = ""


# 绑定宿主 AppShell，通过公开属性与方法驱动战场视图与 BattleDirector。
func _init(shell: Control) -> void:
	_shell = shell


# 清空当前选中单位、移动目标与交易/瞄准临时态。
func reset_selection() -> void:
	selected_unit = -1
	choosing_destination = false
	trade_partner = -1
	_target_item = ""
	_target_mode = ""


# 在可见存活单位中查找位于指定棋盘格的单位 ID；空格返回 -1。
func unit_at_cell(cell: Vector2i) -> int:
	for actor: Dictionary in _shell.map.visible_units():
		if int(actor["hp"]) > 0 and Vector2i(int(actor["x"]), int(actor["y"])) == cell:
			return int(actor["id"])
	return -1


# 鼠标悬停棋盘格时更新底部地形/单位 HUD（已有模态遮罩或忙碌时忽略）。
func on_hover_cell(cell: Vector2i) -> void:
	if (
		cell.x < 0
		or _shell.busy
		or _shell.cutscene_player.visible
		or _shell.world_map_screen.visible
		or _shell.menu_layer.visible
		or _shell.unit_panel.visible
		or _shell.unit_information.visible
		or _shell.item_actions.visible
		or _shell.exchange_screen.visible
	):
		return
	_shell.map_hud.present(cell, _shell.battle.unit(unit_at_cell(cell)))


# 处理棋盘单击：目标选择、弹窗外部关闭、移动落点确认或选中单位查看移动范围。
func on_cell_selected(cell: Vector2i) -> void:
	if _shell.busy:
		return
	if _shell.exchange_screen.visible:
		_shell.exchange_screen.select_target(unit_at_cell(cell))
		return
	if _shell.item_actions.visible:
		_shell.item_actions.go_back()
		return
	if _shell.target_selection.visible:
		_handle_target_cell_click(cell)
		return
	if _shell.unit_panel.visible:
		if _shell.battle.movement_committed(selected_unit):
			wait_selected()
		_shell.unit_panel.hide()
		return
	var clicked: int = unit_at_cell(cell)
	if _shell.battle.movement_committed(selected_unit) and clicked != selected_unit:
		cancel_selection()
		return
	if clicked == selected_unit and clicked >= 0:
		return
	if choosing_destination and clicked < 0:
		await _commit_move(cell)
		return
	if "cancel_move" in _shell.battle.actions_for(selected_unit):
		return
	_select_cell_unit(cell, clicked)


# 处理棋盘双击：快速打开当前格单位的指令菜单。
func on_cell_double_clicked(cell: Vector2i) -> void:
	if (
		_shell.busy
		or _shell.target_selection.visible
		or _shell.item_actions.visible
		or _shell.exchange_screen.visible
	):
		return
	var clicked: int = unit_at_cell(cell)
	if _shell.battle.movement_committed(selected_unit) and clicked != selected_unit:
		cancel_selection()
		if _shell.busy:
			return
	if clicked < 0:
		_shell.unit_panel.hide()
		return
	if "cancel_move" in _shell.battle.actions_for(selected_unit) and clicked != selected_unit:
		return
	selected_unit = clicked
	_shell.map.selected = cell
	refresh_selection()
	_shell.unit_panel.show()
	_shell.layout_all()


# 按当前选中单位刷新指令菜单可用项与地图 HUD。
func refresh_selection() -> void:
	var actor: Dictionary = _shell.battle.unit(selected_unit)
	if actor.is_empty():
		_shell.unit_panel.hide()
		return
	_shell.unit_panel.present(_shell.battle.actions_for(selected_unit))
	_shell.map_hud.present(Vector2i(int(actor["x"]), int(actor["y"])), actor)
	_shell.layout_all()


# 处理单位指令弹窗意图（攻击/法杖/状态/物品/交易/开箱/访问/待机/悔步）。
func on_unit_intent(kind: String, _details: Dictionary) -> void:
	if _shell.busy:
		return
	match kind:
		"attack", "heal":
			_open_weapon_or_staff_selection(kind)
		"information":
			show_information()
		"inventory":
			_shell.unit_panel.hide()
			_shell.menu_button.disabled = true
			_shell.item_actions.present(
				_shell.battle.support.item_options(selected_unit), _item_information()
			)
		"trade":
			_choose_trade_partner()
		"open_chest":
			await _shell.battle_director.present_player_action(
				_shell.battle.support.open_chest(selected_unit)
			)
		"visit_location":
			await _shell.battle_director.present_player_action(
				_shell.battle.support.visit_location(selected_unit)
			)
		"wait":
			await wait_selected()
		"cancel_move":
			cancel_selection()
		"back":
			_shell.input_router.handle_back()
	_shell.layout_all()


# 处理物品菜单意图（装备/丢弃/使用/关闭）。
func on_item_intent(kind: String, details: Dictionary) -> void:
	if _shell.busy:
		return
	match kind:
		"equip", "discard":
			var result: Dictionary = (
				_shell.battle.support.equip_unit(selected_unit, details["item"])
				if kind == "equip"
				else _shell.battle.support.discard_item(selected_unit, details["item"])
			)
			if result["ok"]:
				refresh_selection()
				_shell.item_actions.refresh(
					_shell.battle.support.item_options(selected_unit), _item_information()
				)
		"use":
			await _shell.battle_director.present_player_action(
				_shell.battle.support.use_item(selected_unit, details["item"])
			)
		"closed":
			_shell.menu_button.disabled = false
			refresh_selection()
			_shell.unit_panel.show()


# 处理相邻交易意图（高亮目标、进入双背包交换界面、转移/互换物品、退出交易）。
func on_exchange_intent(kind: String, details: Dictionary) -> void:
	if _shell.busy:
		return
	match kind:
		"target_highlight":
			var target: Dictionary = _shell.battle.unit(int(details["target"]))
			_shell.map.selected = Vector2i(int(target["x"]), int(target["y"]))
			_shell.map.view.focus_cell(_shell.map.selected)
			_shell.map.queue_redraw()
		"partner_selected":
			trade_partner = int(details["target"])
			if _shell.battle.support.begin_trade(selected_unit, trade_partner)["ok"]:
				_shell.map.set_movement_field({})
				_shell.exchange_screen.present(
					_shell.battle.unit(selected_unit), _shell.battle.unit(trade_partner)
				)
				_shell.input_router.sync_map_occlusion()
		"trade":
			if (
				_shell
				. battle
				. support
				. trade_item(selected_unit, trade_partner, details["item"], details["exchange"])["ok"]
			):
				_shell.exchange_screen.present(
					_shell.battle.unit(selected_unit), _shell.battle.unit(trade_partner)
				)
		"closed":
			_shell.menu_button.disabled = false
			_shell.map.set_movement_field({})
			var actor: Dictionary = _shell.battle.unit(selected_unit)
			_shell.map.selected = Vector2i(int(actor["x"]), int(actor["y"]))
			_shell.map.queue_redraw()
			_shell.input_router.sync_map_occlusion()
			refresh_selection()
			_shell.unit_panel.show()


# 处理武器/法杖目标选择与预报确认意图。
func on_targeting_intent(kind: String, details: Dictionary) -> void:
	if _shell.busy:
		return
	match kind:
		"item_selected":
			await _handle_target_item_selected(details)
		"target_cancelled":
			_shell.map.set_movement_field({})
		"secondary_cancelled":
			var targets: Array = _units_by_ids(
				_shell.battle.staff.targets(selected_unit, _target_item)
			)
			_shell.map.set_action_field(
				_shell.battle.staff.field(selected_unit, _target_item), targets, "heal"
			)
			var target: Dictionary = _shell.battle.unit(int(details["target"]))
			_shell.map.selected = Vector2i(int(target["x"]), int(target["y"]))
			_shell.map.view.focus_cell(_shell.map.selected)
			_shell.map.queue_redraw()
		"destination_highlight":
			_select_teleport_destination(details["cell"])
		"target_highlight":
			_handle_target_highlight(details)
		"target_selected":
			await _handle_target_selected(details)
		"repair_confirmed":
			var repaired: Dictionary = _shell.battle.staff.repair(
				selected_unit, int(details["target"]), details["item"], details["targetItem"]
			)
			if repaired["ok"]:
				_shell.target_selection.hide()
				await _shell.battle_director.present_player_action(repaired)
			else:
				_shell.target_selection.show_repair_items(
					_shell.battle.staff.repair_options(
						selected_unit, int(details["target"]), details["item"]
					)
				)
		"teleport_confirmed":
			var transported: Dictionary = _shell.battle.staff.teleport(
				selected_unit, int(details["target"]), details["item"], details["cell"]
			)
			if transported["ok"]:
				_shell.target_selection.hide()
				await _shell.battle_director.present_player_action(transported)
			else:
				_shell.target_selection.show_destination(details["cell"], false)
				_shell.map.action_hint = "无法传送到这里"
		"attack_confirmed":
			_shell.target_selection.hide()
			await _shell.battle_director.present_player_action(
				_shell.battle.combat.attack(selected_unit, int(details["target"]))
			)
		"map_attack_confirmed":
			await _handle_map_attack_confirmed(details)
		"closed":
			_shell.menu_button.disabled = false
			_shell.menu_button.show()
			_shell.map.set_movement_field({})
			var actor: Dictionary = _shell.battle.unit(selected_unit)
			_shell.map.selected = Vector2i(int(actor["x"]), int(actor["y"]))
			_shell.map.queue_redraw()
			refresh_selection()
			_shell.unit_panel.show()


# 打开选中单位的 3 页属性/战斗/装备详情界面并同步遮挡暂停底层地图。
func show_information() -> void:
	_shell.map.cancel_gesture()
	var actor: Dictionary = _shell.battle.unit(selected_unit)
	if actor.is_empty():
		return
	var portrait: Texture2D = _shell.resolve_unit_portrait(actor)
	_shell.unit_information.present(actor, _shell.battle.unit_information(selected_unit), portrait)
	_shell.input_router.sync_map_occlusion()


# 执行当前选中单位待机（自动结算脚下隐藏拾取点与胜负检查）。
func wait_selected() -> void:
	if _shell.busy:
		return
	var result: Dictionary = _shell.battle.support.wait_unit(selected_unit)
	if not result["ok"]:
		return
	if result.has("location") or result.get("kind") == "open_chest":
		await _shell.battle_director.present_player_action(result)
		return
	choosing_destination = false
	_shell.map.set_movement_field({})
	_shell.map.set_units(_shell.battle.snapshot()["units"])
	_shell.unit_panel.hide()
	if not _shell.battle.outcome.is_empty():
		await _shell.battle_director.finish_outcome()


# 取消当前选中或悔步退回出发格。
func cancel_selection() -> void:
	if _shell.busy:
		return
	_shell.unit_panel.hide()
	_shell.map.cancel_gesture()
	if _shell.battle.movement_committed(selected_unit):
		wait_selected()
	if "cancel_move" in _shell.battle.actions_for(selected_unit):
		var result: Dictionary = _shell.battle.cancel_move()
		if not result["ok"]:
			return
		_shell.map.set_units(_shell.battle.snapshot()["units"])
		var actor: Dictionary = _shell.battle.unit(selected_unit)
		_shell.map.selected = Vector2i(int(actor["x"]), int(actor["y"]))
		_begin_move()
	else:
		choosing_destination = false
		selected_unit = -1
		_shell.map.selected = Vector2i(-1, -1)
		_shell.map.set_movement_field({})
		_shell.map.queue_redraw()
		refresh_selection()


# 从单位指令菜单按返回键退回（若已暂存移动则触发悔步或结算）。
func back_from_unit_menu() -> void:
	_shell.unit_panel.hide()
	if (
		"cancel_move" in _shell.battle.actions_for(selected_unit)
		or _shell.battle.movement_committed(selected_unit)
	):
		cancel_selection()


func _handle_target_cell_click(cell: Vector2i) -> void:
	if _shell.target_selection.page == "destination":
		var was_selected: bool = _shell.map.selected == cell
		_select_teleport_destination(cell)
		if was_selected:
			_shell.target_selection.confirm_current()
	elif _shell.target_selection.page == "items":
		_shell.target_selection.go_back()
	else:
		_shell.target_selection.select_target(unit_at_cell(cell))


func _commit_move(cell: Vector2i) -> void:
	var moved: Dictionary = _shell.battle.move_unit(selected_unit, cell)
	if not moved["ok"]:
		return
	_shell.map.selected = cell
	_shell.busy = true
	choosing_destination = false
	_shell.map.selection_enabled = false
	_shell.map.cancel_gesture()
	_shell.map.set_movement_field({})
	_shell.map.set_units(_shell.battle.snapshot()["units"])
	await _shell.map.play_move(selected_unit, moved["path"])
	_shell.busy = false
	_shell.map.selection_enabled = true
	refresh_selection()
	_shell.unit_panel.show()
	_shell.layout_all()


func _select_cell_unit(cell: Vector2i, clicked: int) -> void:
	_shell.map_hud.present(cell, _shell.battle.unit(clicked))
	_shell.map.selected = cell
	selected_unit = clicked
	_shell.unit_panel.hide()
	choosing_destination = false
	_shell.map.set_movement_field({})
	if clicked >= 0:
		var faction: int = int(_shell.battle.unit(clicked)["faction"])
		_shell.map.set_movement_field(
			_shell.battle.movement_field(clicked),
			"enemy" if faction == Enums.Faction.ENEMY else "move"
		)
		_begin_move()


func _begin_move() -> void:
	if _shell.busy or "move" not in _shell.battle.actions_for(selected_unit):
		return
	choosing_destination = true
	var actor: Dictionary = _shell.battle.unit(selected_unit)
	_shell.map_hud.present(Vector2i(int(actor["x"]), int(actor["y"])), actor)
	_shell.map.set_movement_field(_shell.battle.movement_field(selected_unit))
	_shell.unit_panel.hide()


func _open_weapon_or_staff_selection(kind: String) -> void:
	var choices: Array = _shell.battle.combat.weapons(selected_unit) if kind == "attack" else []
	var actor: Dictionary = _shell.battle.unit(selected_unit)
	if kind == "heal":
		for held: Dictionary in actor["inventory"]:
			if (
				not _shell.battle.staff.targets(selected_unit, held["id"]).is_empty()
				or _shell.battle.staff.can_summon(selected_unit, held["id"])
			):
				choices.append({"item": held})
	_shell.unit_panel.hide()
	_shell.menu_button.disabled = true
	_shell.menu_button.hide()
	_shell.map.set_movement_field({})
	var screen: Vector2 = _shell.map.view.screen_at(
		Vector2(float(actor["x"]) + 0.5, float(actor["y"]) + 0.5)
	)
	_shell.target_selection.present(choices, kind, screen.x >= _shell.size.x / 2.0)


func _item_information() -> Dictionary:
	var information: Dictionary = {}
	for held: Dictionary in _shell.battle.support.item_options(selected_unit).get("equip", []):
		information[held["id"]] = _shell.battle.unit_information(selected_unit, held["id"])
	return information


func _choose_trade_partner() -> void:
	var targets: Array = _units_by_ids(_shell.battle.support.trade_targets(selected_unit))
	_shell.unit_panel.hide()
	_shell.menu_button.disabled = true
	_shell.map.set_action_field(_shell.battle.support.trade_field(selected_unit), targets, "trade")
	_shell.exchange_screen.choose_partner(targets)


func _handle_target_item_selected(details: Dictionary) -> void:
	_target_item = details["item"]
	if details["action"] == "heal" and _shell.battle.staff.can_summon(selected_unit, _target_item):
		_shell.target_selection.hide()
		await _shell.battle_director.present_player_action(
			_shell.battle.staff.summon(selected_unit, _target_item)
		)
		return
	_target_mode = (
		_shell.battle.staff.mode(selected_unit, _target_item)
		if details["action"] == "heal"
		else "combat"
	)
	if details["action"] == "attack":
		var options: Dictionary = _shell.battle.combat.options(selected_unit, _target_item)
		if not options["ok"] or not options["available"]:
			return
		_target_mode = options["actionMode"]
		if _target_mode == "map_attack":
			if options["selection"] == "none":
				_show_map_forecast(_shell.battle.combat.map_preview(selected_unit, _target_item))
			else:
				var primary_targets: Array = _units_by_ids(options["primaryTargets"])
				_shell.map.set_action_field(options["rangeCells"], primary_targets, "attack")
				_shell.map.action_hint = "选择施法目标"
				_shell.target_selection.show_targets(primary_targets)
			return
		var equipped: Dictionary = _shell.battle.support.equip_unit(selected_unit, details["item"])
		if not equipped["ok"]:
			push_error(str(equipped))
			return
	var ids: Array = (
		_shell.battle.staff.targets(selected_unit, details["item"])
		if details["action"] == "heal"
		else _shell.battle.combat.targets(selected_unit)
	)
	var field: Dictionary = (
		_shell.battle.staff.field(selected_unit, details["item"])
		if details["action"] == "heal"
		else _shell.battle.combat.field(selected_unit)
	)
	var targets: Array = _units_by_ids(ids)
	_shell.map.set_action_field(field, targets, details["action"])
	_shell.target_selection.show_targets(targets)


func _handle_target_highlight(details: Dictionary) -> void:
	var target: Dictionary = _shell.battle.unit(int(details["target"]))
	if target.is_empty():
		return
	_shell.map.selected = Vector2i(int(target["x"]), int(target["y"]))
	_shell.map.view.focus_cell(_shell.map.selected)
	if details["action"] == "heal":
		_shell.map_hud.present(_shell.map.selected, target)
	elif _target_mode == "map_attack":
		var options: Dictionary = _shell.battle.combat.options(selected_unit, _target_item)
		var primary_targets: Array = _units_by_ids(options.get("primaryTargets", []))
		_shell.map.set_action_field(options.get("rangeCells", {}), primary_targets, "attack")
		_shell.map.action_hint = "选择施法目标"
		var area: Dictionary = _shell.battle.combat.map_preview(
			selected_unit, _target_item, int(details["target"])
		)
		_shell.map.set_affected_cells(area.get("affectedCells", {}) if area["ok"] else {})
	_shell.map.queue_redraw()


func _handle_target_selected(details: Dictionary) -> void:
	var target_id: int = int(details["target"])
	if details["action"] == "heal":
		if _target_mode == "repair":
			_shell.target_selection.show_repair_items(
				_shell.battle.staff.repair_options(selected_unit, target_id, details["item"])
			)
			return
		if _target_mode == "teleport":
			var target: Dictionary = _shell.battle.unit(target_id)
			_shell.map.set_action_field(
				_shell.battle.staff.teleport_field(selected_unit, target_id, details["item"]),
				[],
				"heal"
			)
			_shell.target_selection.show_destination(
				Vector2i(int(target["x"]), int(target["y"])), false
			)
			_shell.map.action_hint = "选择传送落点"
			return
		_shell.target_selection.hide()
		await _shell.battle_director.present_player_action(
			_shell.battle.staff.heal(selected_unit, target_id, details["item"])
		)
		return
	if _target_mode == "map_attack":
		_show_map_forecast(_shell.battle.combat.map_preview(selected_unit, _target_item, target_id))
		return
	var preview: Dictionary = _shell.battle.combat.preview(selected_unit, target_id)
	if preview["ok"]:
		_shell.target_selection.show_forecast(preview)


func _handle_map_attack_confirmed(details: Dictionary) -> void:
	var target_id: int = int(details["target"])
	var preview: Dictionary = _shell.battle.combat.map_preview(
		selected_unit, _target_item, target_id
	)
	if not preview["ok"]:
		return
	var loaded: Dictionary = _shell.map_presenter.preload_map_effect(preview)
	if not loaded["ok"]:
		push_error(loaded["error"])
		return
	var cast: Dictionary = _shell.battle.combat.cast_map(selected_unit, _target_item, target_id)
	if not cast["ok"]:
		push_error(cast["error"])
		_shell.target_selection.show_map_forecast(preview)
		return
	_shell.target_selection.hide()
	await _shell.battle_director.present_player_action(cast)


func _show_map_forecast(preview: Dictionary) -> void:
	if not preview["ok"]:
		return
	var loaded: Dictionary = _shell.map_presenter.preload_map_effect(preview)
	if not loaded["ok"]:
		push_error(loaded["error"])
		return
	var affected: Array = _units_by_ids(preview["targetIds"])
	_shell.map.set_action_field(preview["rangeCells"], affected, "attack")
	_shell.map.set_affected_cells(preview["affectedCells"])
	_shell.map.action_hint = "确认施放范围"
	_shell.target_selection.show_map_forecast(preview)


func _select_teleport_destination(cell: Vector2i) -> void:
	var dimensions: Dictionary = _shell.content["map"]
	var clamped := Vector2i(
		clampi(cell.x, 0, int(dimensions["width"]) - 1),
		clampi(cell.y, 0, int(dimensions["height"]) - 1)
	)
	var valid: bool = (
		_shell
		. battle
		. staff
		. teleport_field(selected_unit, _shell.target_selection.target_id, _target_item)
		. has(clamped)
	)
	_shell.map.selected = clamped
	_shell.map.view.focus_cell(clamped)
	_shell.map.action_hint = "确认传送落点" if valid else "无法传送到这里"
	_shell.target_selection.select_destination(clamped, valid)
	_shell.map.queue_redraw()


func _units_by_ids(ids: Array) -> Array:
	var result: Array = []
	for id: Variant in ids:
		var actor: Dictionary = _shell.battle.unit(int(id))
		if not actor.is_empty():
			result.append(actor)
	return result
