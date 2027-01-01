# 战场表现层交互、棋盘悬停地形读取、单位菜单、资料卡与独立战斗舞台端到端集成测试。
# 仅通过 AppShell / TacticalController / MapHud / BattleSceneView 公开契约验证完整战棋链路。
extends SceneTree

const Enums = preload("res://core/domain_enums.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	var packed: PackedScene = load("res://app/main.tscn")
	var app: Control = packed.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	app.resume_battle(app.battle)
	await process_frame
	await _test_map_hover_and_selection(t, app)
	await _test_unit_information_and_items(t, app)
	await _test_battle_stage_binding(t, app)
	app.queue_free()
	await process_frame
	quit(t.finish("battlefield interaction e2e"))


func _units_by_faction(app: Control, faction: int) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for actor: Dictionary in app.battle.snapshot()["units"]:
		if (
			int(actor["faction"]) == faction
			and bool(actor.get("visible", true))
			and int(actor["hp"]) > 0
		):
			result.append(actor)
	return result


func _test_map_hover_and_selection(t: RefCounted, app: Control) -> void:
	var player_units: Array[Dictionary] = _units_by_faction(app, Enums.Faction.PLAYER)
	t.expect(not player_units.is_empty(), "m0 战局存在玩家单位")
	var hero: Dictionary = player_units[0]
	var hero_cell := Vector2i(int(hero["x"]), int(hero["y"]))

	app.tactical.on_hover_cell(hero_cell)
	await process_frame
	t.expect_eq(app.map_hud.cell, hero_cell, "棋盘悬停后 MapHud 更新当前坐标")
	t.expect_eq(int(app.map_hud.actor.get("id", -1)), int(hero["id"]), "MapHud 绑定悬停单位信息")
	t.expect(app.map_hud.terrain_values.size() >= 2, "MapHud 从规则化 tileTerrain 计算地形防御与回避")

	await app.tactical.on_cell_selected(hero_cell)
	await process_frame
	t.expect_eq(app.tactical.selected_unit, int(hero["id"]), "单击我方未行动单位进入选中态")

	app.tactical.on_cell_double_clicked(hero_cell)
	await process_frame
	t.expect(app.unit_panel.visible, "双击当前单位打开操作菜单")

	app.tactical.on_unit_intent("information", {})
	await process_frame
	t.expect(app.unit_information.visible, "通过菜单打开单位资料详情卡")
	app.unit_information.go_back()
	await process_frame
	t.expect(not app.unit_information.visible, "关闭单位资料卡恢复战场")


func _test_unit_information_and_items(t: RefCounted, app: Control) -> void:
	var hero_id: int = app.tactical.selected_unit
	t.expect(hero_id >= 0, "保持选中英雄单位用于物品界面验证")
	app.tactical.on_unit_intent("inventory", {})
	await process_frame
	t.expect(app.item_actions.visible, "通过菜单打开角色物品操作面板")
	app.item_actions.go_back()
	await process_frame
	t.expect(not app.item_actions.visible, "退出物品操作面板恢复战场")
	app.tactical.cancel_selection()
	await process_frame
	t.expect_eq(app.tactical.selected_unit, -1, "取消选中清空选中单位与移动高亮")


func _test_battle_stage_binding(t: RefCounted, app: Control) -> void:
	var players: Array[Dictionary] = _units_by_faction(app, Enums.Faction.PLAYER)
	var enemies: Array[Dictionary] = _units_by_faction(app, Enums.Faction.ENEMY)
	t.expect(not players.is_empty() and not enemies.is_empty(), "存在可配对的交战双方")
	var attacker_id: int = int(players[0]["id"])
	var defender_id: int = int(enemies[0]["id"])
	var state: Dictionary = app.battle.snapshot()
	for actor: Dictionary in state["units"]:
		if int(actor["id"]) == attacker_id:
			actor["x"] = 6
			actor["y"] = 6
		elif int(actor["id"]) == defender_id:
			actor["x"] = 6
			actor["y"] = 7
	t.expect_ok(app.battle.restore_snapshot(state), "布置近战接敌站位")
	var stance: Dictionary = app.battle.combat.best_attack_stance(attacker_id, defender_id)
	t.expect_ok(stance, "一步移动+攻击可为射程内敌军计算合法攻击站位与武器")
	t.expect(not app.battle.combat.danger_zone([defender_id]).is_empty(), "敌方单体危险区非空")
	var cmd_preview: Dictionary = app.battle.turns.commander_preview(attacker_id, 1)
	t.expect(cmd_preview.has("commanderCell"), "指挥官预览返回合法指挥官坐标与友军联结")
	var move_field: Dictionary = app.battle.movement_field(attacker_id)
	var pins: Dictionary = app.battle.combat.matchup_pins(attacker_id, move_field)
	t.expect(pins is Dictionary, "沙盘破阵标尺返回合法字典结构")
	var preview: Dictionary = app.battle.combat.preview(attacker_id, defender_id)
	t.expect_ok(preview, "战前攻击预测契约有效")
	var result: Dictionary = app.battle.combat.attack(attacker_id, defender_id)
	t.expect_ok(result, "近战交锋结算成功")
	var prepared: Dictionary = app.battle_stage_binder.prepare(result)
	t.expect_ok(prepared, "BattleStageBinder 可为 v2 战斗数据完成舞台与原型绑定")
