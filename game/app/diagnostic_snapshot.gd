# 应用只读诊断快照投影模块（供 AppShell.diagnostic_snapshot() 委托）。
# 负责扫描可见交互控件、读取相机/视口参数与当前 UI 模态标志，零私有字段穿透。
extends RefCounted

const BuildIdentity = preload("res://app/build_identity.gd")


# 采集当前 AppShell 的完整只读诊断快照（供 PlaytestProbe 与端到端测试消费）。
static func capture(shell: Control) -> Dictionary:
	var controls: Array = []
	var title_entries: Array[String] = []
	for control: Node in shell.title_screen.options.get_children():
		if control is Button and not control.text.is_empty():
			title_entries.append(control.text)
	for control: Node in shell.find_children("*", "Control", true, false):
		if not control.is_visible_in_tree() or not (control is Button or control is HSlider):
			continue
		var rect: Rect2 = control.get_global_rect()
		var row: Dictionary = {
			"name": "Menu" if control == shell.menu_button else str(control.name),
			"path": str(shell.get_path_to(control)),
			"rect": [rect.position.x, rect.position.y, rect.size.x, rect.size.y],
		}
		if control is Button:
			row["text"] = control.text
			row["enabled"] = not control.disabled
		else:
			row["value"] = control.value
		controls.append(row)
	var viewport: Vector2 = shell.get_viewport_rect().size
	var window: Vector2i = DisplayServer.window_get_size()
	var view: RefCounted = shell.map.view
	var world_nodes: Array = (
		shell.world_map_screen.diagnostic_world_nodes()
		if shell.world_map_screen.world_active
		else []
	)
	var sel: int = shell.tactical.selected_unit
	return {
		"ok": true,
		"speed": Engine.time_scale,
		"build": BuildIdentity.current(),
		"busy": shell.busy,
		"ready": not shell.busy and shell.battle_field_active and shell.battle.can_save(),
		"snapshot":
		{
			"version": 1,
			"chapterId": shell.content["entry"]["id"],
			"battleId": shell.content["entry"]["battleId"],
			"state": shell.battle.snapshot(),
		},
		"world": shell.world.world_progress.duplicate(true),
		"worldEncounter": shell.world.active_encounter_marker(),
		"worldNodes": world_nodes,
		"itemOptions": shell.battle.support.item_options(sel) if sel >= 0 else {},
		"ui":
		{
			"title": shell.title_screen.visible,
			"prologue": shell.title_screen.prologue.visible,
			"titleOptions": shell.title_screen.options.visible,
			"titleEntries": title_entries,
			"story": shell.cutscene_player.visible or shell.world_map_screen.visible,
			"dialogue": shell.cutscene_player.dialogue.visible,
			"commander":
			(
				shell.opening_commander.is_visible_in_tree()
				or (shell.menu_layer.visible and shell.menu_layer.page == "commander")
			),
			"feedback":
			(
				shell.action_feedback.current_step.get("kind", "")
				if shell.action_feedback.visible
				else ""
			),
			"worldReady":
			(
				shell.world_map_screen.visible
				and shell.world_map_screen.world_active
				and shell.world_map_screen.world_ready
			),
			"menu": shell.menu_layer.visible,
			"menuPage": shell.menu_layer.page,
			"unitMenu": shell.unit_panel.visible,
			"selectedUnit": sel,
			"choices":
			shell.cutscene_player.choices.visible or shell.world_map_screen.is_menu_open(),
			"battle": shell.battle_view.playing,
		},
		"map":
		{
			"zoom": view.zoom,
			"center": [view.center.x, view.center.y],
			"origin": [view.viewport_origin.x, view.viewport_origin.y],
			"size": [view.viewport_size.x, view.viewport_size.y],
		},
		"viewport": [viewport.x, viewport.y],
		"window": [window.x, window.y],
		"controls": controls,
	}
