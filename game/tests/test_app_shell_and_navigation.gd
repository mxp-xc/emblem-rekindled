# AppShell 端到端装配、全屏遮挡休眠、换关原地重绑与多界面流转集成测试。
# 通过 main.tscn 公开属性与方法验证标题、系统菜单、四槽存档、世界大地图、8 人整备界面与换关零节点泄漏。
extends SceneTree

const ChapterCatalog = preload("res://app/catalog/chapter_catalog.gd")
const ChapterRegistry = preload("res://app/catalog/chapter_registry.gd")
const ChapterSession = preload("res://app/catalog/chapter_session.gd")
const Enums = preload("res://core/domain_enums.gd")
const Harness = preload("res://tests/support/test_harness.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	var packed: PackedScene = load("res://app/main.tscn")
	t.expect(packed != null, "主场景 main.tscn 可正常加载")
	var app: Control = packed.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	await _test_boot_and_occlusion(t, app)
	await _test_new_game_world_opening(t, app)
	var progress: Dictionary = await _test_menus_and_world_screens(t, app)
	await _test_battle_rebind_idempotency(t, app, progress)
	await _test_assistance_menu_actions(t, app)
	app.queue_free()
	await process_frame
	quit(t.finish("app shell and navigation e2e"))


func _test_boot_and_occlusion(t: RefCounted, app: Control) -> void:
	t.expect(app.title_screen.visible, "启动后默认展示标题页")
	t.expect(not app.map.visible, "标题页全屏覆盖时底层 TacticalMap 自动遮挡隐藏")
	var diag: Dictionary = app.diagnostic_snapshot()
	t.expect_eq(str(diag["snapshot"]["battleId"]), "m0", "初始默认装配 m0 关卡")
	t.expect(bool(diag["ui"]["title"]), "诊断快照准确反映标题页可见态")


func _test_new_game_world_opening(t: RefCounted, app: Control) -> void:
	app.battle_field_active = true
	app.title_screen.hide()
	app.input_router.sync_map_occlusion()
	var seq: Array = app.content["story"]["sequences"]["newGame"]
	app.cutscene_player.play(seq)
	await process_frame
	var ws_narration: Dictionary = app.cutscene_player.world_scene_state()
	t.expect(bool(ws_narration["active"]), "开场 worldNarration 激活世界大地图过场")
	t.expect(0 in ws_narration["visibleNodes"], "开场世界大地图渲染初始可见据点 0")
	t.expect_eq(int(ws_narration["focusNode"]), 0, "开场世界大地图聚焦据点 0")
	t.expect(bool(ws_narration["hasLeaderSprite"]), "开场世界大地图绑定领队待机精灵")
	t.expect(not app.map.visible, "开场世界大地图全屏覆盖时底层棋盘保持隐藏")

	var guard: int = 0
	while app.cutscene_player.dialogue.visible and guard < 20:
		app.cutscene_player.advance()
		if app.cutscene_player.dialogue.visible:
			for _i: int in range(10):
				app.cutscene_player.tick()
		await process_frame
		guard += 1

	var ws_marker: Dictionary = app.cutscene_player.world_scene_state()
	t.expect(bool(ws_marker["active"]), "worldMarker 阶段继续展示世界大地图而非空白")
	t.expect_eq(int(ws_marker["markerNode"]), 0, "worldMarker 阶段点亮目标据点 0")
	t.expect_eq(int(ws_marker["markerPhase"]), 0, "worldMarker 阶段初始进入解锁光环 phase 0")

	var seen_phases: Dictionary = {int(ws_marker["markerPhase"]): true}
	var tick_guard: int = 0
	while app.cutscene_player.visible and tick_guard < 30:
		app.cutscene_player.tick()
		var cur_state: Dictionary = app.cutscene_player.world_scene_state()
		if bool(cur_state["active"]):
			seen_phases[int(cur_state["markerPhase"])] = true
		await process_frame
		tick_guard += 1
	t.expect(seen_phases.has(1) and seen_phases.has(2), "worldMarker 阶段完整推进解锁光环 phase 0/1/2")
	var ws_after: Dictionary = app.cutscene_player.world_scene_state()
	t.expect(not bool(ws_after["active"]), "enterBattle 结束后清空世界大地图过场态")
	t.expect(app.map.visible, "enterBattle 结束后底层战术棋盘恢复可见")
	app.show_title()
	await process_frame


func _test_menus_and_world_screens(t: RefCounted, app: Control) -> Dictionary:
	app.set_menu_visible(true)
	await process_frame
	t.expect(app.menu_layer.visible, "系统菜单可正常打开")
	app.menu_layer.show_page("help")
	await process_frame
	app.set_menu_visible(false)
	await process_frame
	t.expect(not app.menu_layer.visible, "系统菜单可正常关闭")

	app.world.open_save_slots("load")
	await process_frame
	t.expect(app.save_slots.visible, "四槽存档界面可正常打开")
	t.expect(not app.map.visible, "存档界面全屏覆盖时底层棋盘保持隐藏")
	app.save_slots.hide()
	await process_frame

	# 通关 m0 获得真实世界大地图进度，验证世界地图与 8 人正式队伍整备界面
	var opened_m0: Dictionary = t.open_chapter_battle("m0")
	t.expect_ok(opened_m0, "开启独立 m0 会话生成合法世界进度")
	var m0_battle: RefCounted = opened_m0["battle"]
	t.expect_ok(m0_battle.turns.win_with_assistance(), "辅助胜利结算 m0")
	var settled: Dictionary = m0_battle.turns.complete_victory(0)
	t.expect_ok(settled, "生成通关后世界大地图进度")
	var progress: Dictionary = settled["progress"]

	app.title_screen.hide()
	app.world_map_screen.show_world(progress, false)
	await process_frame
	t.expect(app.world_map_screen.visible, "世界大地图界面可正常展示")
	t.expect(app.world_map_screen.world_active, "世界大地图处于活跃态")
	t.expect(not app.map.visible, "世界大地图打开时底层棋盘保持隐藏")
	var world_hud_u: int = maxi(1, int(app.world_map_screen.get("_px_scale")))
	var world_hud_rect: Rect2 = app.world_map_screen.get("_hud_rect")
	var min_world_hud_h: float = (
		float(10 * world_hud_u)
		+ PixelTheme.FONT.get_height(PixelTokens.font_size("caption", world_hud_u))
		+ float(2 * world_hud_u)
		+ PixelTheme.FONT.get_height(PixelTokens.font_size("heading", world_hud_u))
	)
	t.expect(
		world_hud_rect.size.y >= min_world_hud_h - 0.5,
		"世界大地图底部据点信息栏高度足以容纳状态标签与地名而不重叠"
	)
	t.expect(
		app.world_map_screen.find_children("*", "PixelSoftkeyBar", true, false).is_empty(),
		"世界大地图不再显示底部确认/返回软键栏"
	)
	t.expect_eq(
		app.player.stream,
		load(str(app.content["entry"]["worldMusic"])),
		"进入世界大地图时切换为世界音乐"
	)

	var party_progress: Dictionary = progress.duplicate(true)
	var party: Array = party_progress.get("party", [])
	while party.size() < 8 and not party.is_empty():
		var extra: Dictionary = party[0].duplicate(true)
		extra["id"] = 100 + party.size()
		extra["name"] = "测试队员%d" % party.size()
		party.append(extra)
	party_progress["party"] = party
	app.world.world_progress = party_progress
	app.world.on_world_action("inventory")
	await process_frame
	t.expect(app.world_inventory_screen.visible, "世界队伍整备界面可承载 8 人正式队伍")
	t.expect(not app.map.visible, "世界整备界面打开时底层棋盘保持隐藏")
	app.world_inventory_screen.hide()
	app.world_map_screen.hide()
	await process_frame
	return progress


func _test_battle_rebind_idempotency(t: RefCounted, app: Control, progress: Dictionary) -> void:
	var child_count_before: int = app.get_child_count()
	var hud_children_before: int = app.map_hud.get_child_count()
	var menu_children_before: int = app.menu_layer.get_child_count()
	var battle_view_children_before: int = app.battle_view.get_child_count()

	var opened: Dictionary = ChapterSession.new().open(
		ChapterRegistry.default_chapter_path(), "m1", {"progress": progress}, Harness.fixed_rng([0])
	)
	t.expect_ok(opened, "以真实世界进度加载 m1 关卡用于原地重绑验证")
	var opening_check_content: Dictionary = opened["content"].duplicate(true)
	opening_check_content["story"]["sequences"]["opening"] = []
	opening_check_content["story"]["commanderMode"] = "none"
	app.change_music("worldMusic")
	t.expect_eq(
		app.player.stream,
		load(str(opening_check_content["entry"]["worldMusic"])),
		"进入战局开场剧情前当前为世界地图音乐"
	)
	var entered: bool = await app.enter_battle_opening(
		{"content": opening_check_content, "battle": opened["battle"]}, false, false
	)
	t.expect(entered, "从世界地图进入战局开场流程成功完成")
	t.expect_eq(
		app.player.stream,
		load(str(opening_check_content["entry"]["music"])),
		"从世界地图进入战局开场剧情时切换为战场音乐"
	)
	app.adopt_content(opened["content"], opened["battle"])
	await process_frame

	t.expect_eq(app.battle.battle_id, "m1", "adopt_content 切换战局为 m1")
	t.expect(not app.cutscene_player.prologue.visible, "换关重绑后 CutscenePlayer.prologue 保持隐藏不遮挡画面")
	t.expect_eq(app.get_child_count(), child_count_before, "换关不增删 AppShell 顶层 UI 子树")
	t.expect_eq(app.map_hud.get_child_count(), hud_children_before, "换关不重复创建 MapHud 子节点")
	t.expect_eq(app.menu_layer.get_child_count(), menu_children_before, "换关不重复创建 GameMenu 子节点")
	t.expect_eq(
		app.battle_view.get_child_count(),
		battle_view_children_before,
		"换关不重复创建 BattleSceneView 子节点"
	)

	app.battle_field_active = true
	app.input_router.sync_map_occlusion()
	app.map_hud.show()
	app.layout_all()
	await process_frame
	t.expect(app.map.visible, "进入战场后棋盘自动恢复可见")
	t.expect(app.map.visible_units().size() > 0, "棋盘正确挂载 m1 存活单位列表")

	# 回归校验：全屏指挥官配置页与过场不透明态切换均须自动遮挡底层棋盘
	app.opening_commander.show()
	await process_frame
	t.expect(not app.map.visible, "全屏指挥官配置页打开时底层棋盘自动遮挡隐藏")
	app.opening_commander.hide()
	await process_frame
	t.expect(app.map.visible, "关闭指挥官配置页后底层棋盘恢复可见")

	app.cutscene_player.show()
	app.cutscene_player.prologue.show()
	app.cutscene_player.opaque_state_changed.emit()
	await process_frame
	t.expect(not app.map.visible, "过场中途切入序章不透明态时底层棋盘自动遮挡隐藏")
	app.cutscene_player.prologue.hide()
	app.cutscene_player.hide()
	app.cutscene_player.opaque_state_changed.emit()
	await process_frame
	t.expect(app.map.visible, "过场不透明态结束后底层棋盘恢复可见")

	# 回归校验：展开后的 ChapterCatalog.profiles 可为世界遭遇战敌军解析非空 mapAnimation
	var loaded_cat: Dictionary = ChapterCatalog.load_or_get(ChapterRegistry.default_chapter_path())
	t.expect_ok(loaded_cat, "读取缓存 ChapterCatalog 校验遭遇战动画展开")
	var cat_obj: RefCounted = loaded_cat["catalog"]
	var map_pool: Dictionary = cat_obj.catalog.get("mapAnimationPool", {})
	var found_enemy_anim: bool = false
	for profile: Dictionary in cat_obj.profiles.values():
		var udef: Dictionary = profile.get("unit", {})
		if int(udef.get("faction", -1)) == Enums.Faction.ENEMY:
			var akey: String = str(profile.get("mapAnimation", ""))
			if not akey.is_empty() and map_pool.has(akey):
				found_enemy_anim = true
				break
	t.expect(found_enemy_anim, "展开后的 catalog.profiles 可解析敌军世界遭遇战地图动画")


func _test_assistance_menu_actions(t: RefCounted, app: Control) -> void:
	app.world.clear_world_state()
	app.title_screen.hide()
	app.world_map_screen.hide()
	app.cutscene_player.hide()
	app.set_battlefield_locked(false, true)
	app.battle_field_active = true
	var actor_id: int = -1
	for u: Dictionary in app.battle.units():
		if int(u["faction"]) == Enums.Faction.PLAYER and bool(u["visible"]):
			actor_id = int(u["id"])
			break
	t.expect(actor_id >= 0, "当前战局存在存活我方单位")

	# 待机后通过辅助菜单“恢复行动”恢复可行动状态
	t.expect_ok(app.battle.support.wait_unit(actor_id), "我方单位进入待机")
	t.expect_eq(int(app.battle.unit(actor_id)["action"]), Enums.ActionState.ACTED, "单位已待机")
	app.set_menu_visible(true)
	app.menu_layer.show_page("assistance")
	await process_frame
	var restore_btn: Button = app.menu_layer.find_child("RestoreActions", true, false)
	var infinite_btn: Button = app.menu_layer.find_child("infinite_action", true, false)
	var assisted_btn: Button = app.menu_layer.find_child("AssistedVictory", true, false)
	var load_btn: Button = app.menu_layer.find_child("LoadProgress", true, false)
	t.expect(restore_btn != null and not restore_btn.disabled, "辅助菜单显示可用的恢复行动按钮")
	t.expect(infinite_btn != null and not infinite_btn.disabled, "辅助菜单显示可用的无限行动开关")
	t.expect(
		assisted_btn != null and not assisted_btn.toggle_mode,
		"辅助菜单“直接通关”使用普通按钮而非开关"
	)
	t.expect(load_btn != null, "战场系统菜单包含“读取进度”按钮")
	restore_btn.pressed.emit()
	await process_frame
	t.expect_eq(int(app.battle.unit(actor_id)["action"]), Enums.ActionState.READY, "点击恢复行动后单位恢复可行动")
	t.expect(not app.menu_layer.visible, "成功恢复行动后自动关闭菜单回到战场")

	# 通过辅助菜单开启“无限行动”开关：已待机单位立即恢复，后续待机不再进入待机
	t.expect_ok(app.battle.support.wait_unit(actor_id), "开启无限行动前让单位待机")
	t.expect_eq(int(app.battle.unit(actor_id)["action"]), Enums.ActionState.ACTED, "开启前单位为 ACTED")
	app.set_menu_visible(true)
	var height_before_notice: float = app.menu_layer.panel.size.y
	app.menu_layer.set_notice("进度已保存。", true)
	await process_frame
	t.expect_eq(app.menu_layer.panel.size.y, height_before_notice, "显示独立悬浮保存提示时不改变主菜单高度")
	var notice_panel: Control = app.menu_layer.find_child("NoticePanel", false, false)
	t.expect(notice_panel != null and notice_panel.visible, "独立悬浮提示框可见")
	app.menu_layer.show_page("assistance")
	await process_frame
	infinite_btn.button_pressed = true
	infinite_btn.pressed.emit()
	await process_frame
	t.expect(app.battle.infinite_action, "开启无限行动开关后同步到 BattleSession")
	t.expect_eq(
		int(app.battle.unit(actor_id)["action"]), Enums.ActionState.READY, "开启无限行动后已待机单位恢复 READY"
	)
	t.expect_ok(app.battle.support.wait_unit(actor_id), "开启无限行动后执行待机")
	t.expect_eq(int(app.battle.unit(actor_id)["action"]), Enums.ActionState.READY, "开启无限行动后不进入待机")
	app.set_menu_visible(false)
	var actor: Dictionary = app.battle.unit(actor_id)
	var actor_cell := Vector2i(int(actor["x"]), int(actor["y"]))
	app.tactical.on_cell_selected(actor_cell)
	await process_frame
	await app.tactical.wait_selected()
	t.expect(app.map.movement.is_empty(), "待机后清空移动高亮")
	app.tactical.on_cell_selected(actor_cell)
	await process_frame
	t.expect(app.tactical.choosing_destination, "无限行动模式下待机后再次点击同一单位恢复可移动选择态")
	t.expect(not app.map.movement.is_empty(), "无限行动模式下待机后再次点击同一单位重新显示蓝色可移动范围")
	app.tactical.cancel_selection()
	# 清理开关
	app.set_menu_visible(true)
	app.menu_layer.show_page("assistance")
	await process_frame
	infinite_btn.button_pressed = false
	infinite_btn.pressed.emit()
	await process_frame
	t.expect(not app.battle.infinite_action, "关闭无限行动开关后同步关闭")
	app.set_menu_visible(false)

	# 选中我方单位后按空格键直接打开单位指令菜单
	actor = app.battle.unit(actor_id)
	app.tactical.on_cell_selected(Vector2i(int(actor["x"]), int(actor["y"])))
	await process_frame
	t.expect_eq(app.tactical.selected_unit, actor_id, "单击选中我方单位")
	t.expect(not app.unit_panel.visible, "单击选中时暂不弹出单位指令菜单")
	var space_evt := InputEventKey.new()
	space_evt.keycode = KEY_SPACE
	space_evt.pressed = true
	app.input_router.handle_input(space_evt)
	await process_frame
	t.expect(app.unit_panel.visible, "选中单位后按空格打开单位指令菜单")
	app.tactical.cancel_selection()
