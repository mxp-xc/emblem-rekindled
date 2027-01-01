# AppShell 协调器依赖注入装配与界面信号连线辅助模块。
# 仅由 game/app/main.gd 调用，集中声明星型拓扑的强类型 Config 注入与 UI 信号绑定，
# 使 AppShell 主脚本聚焦于生命周期与高层流程编排。
extends RefCounted

const BattleDirector = preload("res://app/coordinators/battle_director.gd")
const TacticalController = preload("res://app/coordinators/tactical_controller.gd")
const UiInputRouter = preload("res://app/coordinators/ui_input_router.gd")
const WorldController = preload("res://app/coordinators/world_controller.gd")


# 依据 AppShell 公开节点与回调装配 4 个星型协调器并回填至 shell 字段。
static func build_coordinators(shell: Control) -> void:
	var router_cfg := UiInputRouter.Config.new()
	router_cfg.host = shell
	router_cfg.map = shell.map
	router_cfg.menu_layer = shell.menu_layer
	router_cfg.opening_commander = shell.opening_commander
	router_cfg.unit_panel = shell.unit_panel
	router_cfg.battle_view = shell.battle_view
	router_cfg.action_feedback = shell.action_feedback
	router_cfg.map_presenter = shell.map_presenter
	router_cfg.cutscene_player = shell.cutscene_player
	router_cfg.exchange_screen = shell.exchange_screen
	router_cfg.top_modals = [
		shell.world_inventory_screen,
		shell.save_slots,
		shell.menu_layer,
		shell.opening_commander,
		shell.cutscene_player,
		shell.world_map_screen,
		shell.title_screen,
	]
	router_cfg.mid_modals = [
		shell.battle_view,
		shell.target_selection,
		shell.exchange_screen,
		shell.item_actions,
		shell.unit_information,
		shell.unit_panel,
	]
	router_cfg.occlusion_layers = [
		shell.title_screen,
		shell.world_map_screen,
		shell.world_inventory_screen,
		shell.save_slots,
		shell.battle_view,
		shell.unit_information,
	]
	router_cfg.is_busy = func() -> bool: return shell.busy
	router_cfg.is_battlefield_active = func() -> bool: return shell.battle_field_active
	router_cfg.has_selected_unit = func() -> bool: return shell.tactical.selected_unit >= 0
	router_cfg.on_close_menu = func() -> void: shell.set_menu_visible(false)
	router_cfg.on_open_menu = func() -> void: shell.set_menu_visible(true)
	router_cfg.on_unit_menu_back = func() -> void: shell.tactical.back_from_unit_menu()
	router_cfg.on_cancel_selection = func() -> void: shell.tactical.cancel_selection()
	router_cfg.on_confirm_selected_unit = func() -> void: shell.tactical.open_selected_unit_menu()
	router_cfg.on_cycle_ready_unit = func() -> void: shell.tactical.cycle_ready_unit()
	router_cfg.on_toggle_danger_zone = func() -> void: shell.tactical.toggle_danger_zone()
	shell.input_router = UiInputRouter.new(router_cfg)

	var dir_cfg := BattleDirector.Config.new()
	dir_cfg.host = shell
	dir_cfg.map = shell.map
	dir_cfg.map_hud = shell.map_hud
	dir_cfg.menu_button = shell.menu_button
	dir_cfg.unit_panel = shell.unit_panel
	dir_cfg.item_actions = shell.item_actions
	dir_cfg.cutscene_player = shell.cutscene_player
	dir_cfg.battle_view = shell.battle_view
	dir_cfg.action_feedback = shell.action_feedback
	dir_cfg.map_presenter = shell.map_presenter
	dir_cfg.floating_number = shell.floating_number
	dir_cfg.phase_banner = shell.phase_banner
	dir_cfg.menu_layer = shell.menu_layer
	dir_cfg.stage_binder = shell.battle_stage_binder
	dir_cfg.is_busy = func() -> bool: return shell.busy
	dir_cfg.set_battlefield_locked = shell.set_battlefield_locked
	dir_cfg.change_music = shell.change_music
	dir_cfg.sync_map_state = shell.sync_map_state
	dir_cfg.sync_map_occlusion = shell.input_router.sync_map_occlusion
	dir_cfg.on_victory_completed = shell.handle_battle_outcome
	dir_cfg.show_title = shell.show_title
	dir_cfg.get_tick_seconds = shell.get_tick_seconds
	dir_cfg.is_fast_enemy_turn = func() -> bool:
		return bool(shell.settings.get("fast_enemy_turn", false))
	dir_cfg.get_battle_anim_mode = func() -> String:
		return str(shell.settings.get("battle_animation_mode", "full"))
	dir_cfg.on_status_changed = shell.sync_battle_status
	shell.battle_director = BattleDirector.new(dir_cfg)

	var tac_cfg := TacticalController.Config.new()
	tac_cfg.host = shell
	tac_cfg.map = shell.map
	tac_cfg.map_hud = shell.map_hud
	tac_cfg.menu_button = shell.menu_button
	tac_cfg.unit_panel = shell.unit_panel
	tac_cfg.unit_information = shell.unit_information
	tac_cfg.item_actions = shell.item_actions
	tac_cfg.exchange_screen = shell.exchange_screen
	tac_cfg.target_selection = shell.target_selection
	tac_cfg.map_presenter = shell.map_presenter
	tac_cfg.is_busy = func() -> bool: return shell.busy
	tac_cfg.set_busy = func(v: bool) -> void: shell.busy = v
	tac_cfg.is_hover_blocked = func() -> bool:
		return shell.busy or shell.input_router.active_target() != null
	tac_cfg.present_player_action = shell.battle_director.present_player_action
	tac_cfg.finish_outcome = shell.battle_director.finish_outcome
	tac_cfg.sync_map_occlusion = shell.input_router.sync_map_occlusion
	tac_cfg.handle_back = shell.input_router.handle_back
	tac_cfg.layout_all = shell.layout_all
	tac_cfg.resolve_unit_portrait = shell.resolve_unit_portrait
	tac_cfg.on_status_changed = shell.sync_battle_status
	shell.tactical = TacticalController.new(tac_cfg)

	var world_cfg := WorldController.Config.new()
	world_cfg.world_map_screen = shell.world_map_screen
	world_cfg.world_inventory_screen = shell.world_inventory_screen
	world_cfg.save_slots = shell.save_slots
	world_cfg.cutscene_player = shell.cutscene_player
	world_cfg.title_screen = shell.title_screen
	world_cfg.menu_layer = shell.menu_layer
	world_cfg.map_hud = shell.map_hud
	world_cfg.menu_button = shell.menu_button
	world_cfg.unit_panel = shell.unit_panel
	world_cfg.save_store = shell.save_store
	world_cfg.settings_store = shell.settings_store
	world_cfg.is_busy = func() -> bool: return shell.busy
	world_cfg.set_busy = func(v: bool) -> void: shell.busy = v
	world_cfg.set_battlefield_active = func(v: bool) -> void: shell.battle_field_active = v
	world_cfg.reset_tactical_selection = shell.tactical.reset_selection
	world_cfg.adopt_content = shell.adopt_content
	world_cfg.enter_battle_opening = shell.enter_battle_opening
	world_cfg.resume_battle = shell.resume_battle
	world_cfg.show_title = shell.show_title
	world_cfg.unlock_music = shell.unlock_music
	world_cfg.sync_map_occlusion = shell.input_router.sync_map_occlusion
	world_cfg.get_settings = func() -> Dictionary: return shell.settings
	world_cfg.set_settings = func(updated: Dictionary) -> void: shell.settings = updated
	world_cfg.is_assistance_unlocked = shell.is_assistance_unlocked
	shell.world = WorldController.new(world_cfg)


# 连接持久表现层节点信号与不透明界面遮挡监听。
static func connect_signals(shell: Control, on_menu_intent: Callable) -> void:
	shell.map.cell_selected.connect(shell.tactical.on_cell_selected)
	shell.map.empty_clicked.connect(func() -> void: shell.unit_panel.hide())
	shell.map.right_clicked.connect(shell.input_router.handle_back)
	shell.map.cell_double_clicked.connect(shell.tactical.on_cell_double_clicked)
	shell.map.cell_hovered.connect(shell.tactical.on_hover_cell)
	shell.map.interacted.connect(shell.unlock_music)
	shell.map.view_changed.connect(shell.layout_overlays)
	shell.battle_status_bar.cycle_ready_pressed.connect(shell.tactical.cycle_ready_unit)
	shell.battle_status_bar.end_turn_pressed.connect(shell.battle_director.end_turn)
	shell.map_hud.danger_zone_pressed.connect(shell.tactical.toggle_danger_zone)
	shell.map_hud.visibility_changed.connect(shell.layout_all)
	shell.menu_button.pressed.connect(func() -> void: shell.set_menu_visible(true))
	shell.unit_panel.minimum_size_changed.connect(shell.layout_all)
	shell.unit_panel.intent.connect(shell.tactical.on_unit_intent)
	shell.unit_information.closed.connect(shell.input_router.sync_map_occlusion)
	shell.item_actions.intent.connect(shell.tactical.on_item_intent)
	shell.exchange_screen.intent.connect(shell.tactical.on_exchange_intent)
	shell.target_selection.intent.connect(shell.tactical.on_targeting_intent)
	shell.title_screen.new_game.connect(shell.start_new_game)
	shell.title_screen.continue_game.connect(shell.load_game)
	shell.title_screen.resume_suspend.connect(func() -> void: shell.world.load_continue_game(true))
	shell.title_screen.load_game.connect(func() -> void: shell.world.open_save_slots("load"))
	shell.title_screen.settings_requested.connect(func() -> void: shell.set_menu_visible(true))
	shell.title_screen.help_requested.connect(
		func() -> void:
			shell.set_menu_visible(true)
			shell.menu_layer.show_page("help")
	)
	shell.title_screen.interacted.connect(shell.unlock_music)
	shell.world_map_screen.music_requested.connect(shell.change_music)
	shell.world_map_screen.world_action_requested.connect(shell.world.on_world_action)
	shell.world_map_screen.world_node_requested.connect(shell.world.on_world_node)
	shell.cutscene_player.music_requested.connect(shell.change_music)
	shell.cutscene_player.opaque_state_changed.connect(shell.input_router.sync_map_occlusion)
	shell.cutscene_player.visibility_changed.connect(
		func() -> void:
			if shell.cutscene_player.visible:
				shell.menu_button.hide()
			elif not shell.busy and shell.battle_field_active:
				shell.menu_button.show()
			shell.input_router.sync_map_occlusion()
	)
	shell.menu_layer.intent.connect(on_menu_intent)
	shell.opening_commander.draft_changed.connect(
		func(cfg: Dictionary) -> void: shell.preview_commander_overlay(cfg)
	)
	shell.save_slots.accepted.connect(shell.world.accept_save_slot)
	shell.save_slots.back_requested.connect(shell.input_router.sync_map_occlusion)
	shell.world_inventory_screen.command_requested.connect(shell.world.on_world_inventory_command)
	shell.world_inventory_screen.closed.connect(shell.input_router.sync_map_occlusion)
	for screen: Control in [
		shell.title_screen,
		shell.world_map_screen,
		shell.world_inventory_screen,
		shell.save_slots,
		shell.battle_view,
		shell.opening_commander,
	]:
		screen.visibility_changed.connect(shell.input_router.sync_map_occlusion)
