# 世界大地图流程、整备商店、遭遇战、跨章存档槽位与章节通关结算协调器。
# 通过强类型 Config 绑定世界/存档界面与宿主窄回调，彻底消除无类型 _shell 引用与跨协调器直连。
extends RefCounted

const ChapterCatalog = preload("res://app/catalog/chapter_catalog.gd")
const ChapterSession = preload("res://app/catalog/chapter_session.gd")
const BattleSession = preload("res://gameplay/battle_session.gd")
const ChapterStatistics = preload("res://gameplay/chapter_statistics.gd")
const WorldSession = preload("res://gameplay/world_session.gd")
const SaveStore = preload("res://persistence/save_store.gd")
const SettingsStore = preload("res://persistence/settings_store.gd")
const CutscenePlayer = preload("res://features/dialogue/cutscene_player.gd")
const GameMenu = preload("res://features/menus/game_menu.gd")
const SaveSlotScreen = preload("res://features/menus/save_slot_screen.gd")
const TitleScreen = preload("res://features/menus/title_screen.gd")
const MapHud = preload("res://features/tactical_map/map_hud.gd")
const UnitMenu = preload("res://features/tactical_map/unit_menu.gd")
const WorldInventoryScreen = preload("res://features/world/inventory_screen.gd")
const WorldMapScreen = preload("res://features/world/world_map_screen.gd")


# 世界与存档协调器强类型装配配置。
class Config:
	var world_map_screen: WorldMapScreen
	var world_inventory_screen: WorldInventoryScreen
	var save_slots: SaveSlotScreen
	var cutscene_player: CutscenePlayer
	var title_screen: TitleScreen
	var menu_layer: GameMenu
	var map_hud: MapHud
	var menu_button: Button
	var unit_panel: UnitMenu
	var save_store: SaveStore
	var settings_store: SettingsStore
	# () -> bool：宿主是否处于忙碌锁态
	var is_busy: Callable
	# (bool) -> void：设置宿主忙碌锁态
	var set_busy: Callable
	# (bool) -> void：设置战场是否激活
	var set_battlefield_active: Callable
	# () -> void：清空战场选中与目标临时态
	var reset_tactical_selection: Callable
	# (next_content: Dictionary, next_battle: BattleSession = null) -> void：换关原地重绑
	var adopt_content: Callable
	# async (opened: Dictionary, initial_zoom: bool, intro: bool) -> bool：开场编排（须 await）
	var enter_battle_opening: Callable
	# (restored_battle: BattleSession) -> void：切入可操作战局态
	var resume_battle: Callable
	# () -> void：切回标题页
	var show_title: Callable
	# () -> void：解锁并播放背景音乐
	var unlock_music: Callable
	# () -> void：刷新底层地图遮挡状态
	var sync_map_occlusion: Callable
	# () -> Dictionary：读取当前设置字典
	var get_settings: Callable
	# (Dictionary) -> void：回写更新后的设置字典
	var set_settings: Callable
	# () -> bool：查询辅助功能是否已解锁（含调试环境覆盖）
	var is_assistance_unlocked: Callable


var world_progress: Dictionary = {}
var world_session: WorldSession

var _cfg: Config
var _content: Dictionary = {}
var _battle: BattleSession
var _slot_operation: String = "load"
var _played_seconds: float = -1.0
var _world_transitioning: bool = false
var _world_encounter: Dictionary = {}
var _world_encounter_rng := RandomNumberGenerator.new()


# 绑定强类型世界协调器装配配置。
func _init(cfg: Config) -> void:
	_cfg = cfg
	_world_encounter_rng.randomize()


# 切换章节/关卡后重绑最新只读内容、战局引用与 WorldSession。
func rebind(next_content: Dictionary, next_battle: BattleSession) -> void:
	_content = next_content
	_battle = next_battle
	world_session = WorldSession.new(next_content["rules"])


# 设置当前游玩计时（秒，负数表示未记录）。
func set_played_seconds(seconds: float) -> void:
	_played_seconds = seconds


# 清空世界进度与遭遇状态（回标题页或开始新游戏时调用）。
func clear_world_state() -> void:
	world_progress = {}
	_world_encounter.clear()
	_world_transitioning = false


# 返回当前游玩时长（整数分钟，未记录返回 -1）。
func play_minutes() -> int:
	return -1 if _played_seconds < 0 else floori(_played_seconds / 60.0)


# 返回当前世界遭遇战标记快照（供 PlaytestProbe 诊断读取）。
func active_encounter_marker() -> Variant:
	return _world_encounter.get("marker")


# 每帧推进游玩计时与世界大地图定时遭遇刷新。
func tick(delta: float, app_paused: bool) -> void:
	if _played_seconds >= 0 and not app_paused and not _cfg.title_screen.visible:
		_played_seconds += delta / Engine.time_scale
	if (
		not _world_encounter.is_empty()
		and not app_paused
		and not _world_transitioning
		and _cfg.world_map_screen.world_active
		and _cfg.world_map_screen.world_ready
		and not _cfg.world_map_screen.is_menu_open()
		and not _cfg.cutscene_player.visible
		and not _cfg.save_slots.visible
		and not _cfg.world_inventory_screen.visible
	):
		_update_world_encounter(Time.get_ticks_msec())


# 展示关卡胜利后的世界大地图状态并初始化遭遇计时。
func show_completed_progress(progress: Dictionary, guidance: bool = false) -> void:
	_cfg.set_busy.call(true)
	_cfg.set_battlefield_active.call(false)
	_cfg.reset_tactical_selection.call()
	world_progress = progress.duplicate(true)
	_cfg.save_slots.hide()
	_cfg.world_inventory_screen.hide()
	_cfg.title_screen.hide()
	_cfg.menu_layer.hide()
	_cfg.unit_panel.hide()
	_cfg.map_hud.hide()
	_cfg.menu_button.hide()
	var current_settings: Dictionary = _cfg.get_settings.call()
	var bonus_info: Dictionary = world_session.bonus_battle_status(
		progress, bool(current_settings.get("bonus_battle_used", false))
	)
	var bonus_ok: bool = (
		bool(bonus_info["available"])
		and _content["entry"].get("battles", {}).has(bonus_info["battleId"])
	)
	await _cfg.world_map_screen.show_world(progress, guidance, bonus_ok, _is_assistance_unlocked())
	_cfg.sync_map_occlusion.call()
	_world_encounter = {"lastCheckMs": Time.get_ticks_msec(), "marker": null}
	_cfg.world_map_screen.set_world_encounter(null, {})


# 为 CutscenePlayer 生成纯文本章节通关统计与评定序列，避免 dialogue 层依赖 gameplay/。
func present_chapter_result(progress: Dictionary, full: bool = true) -> void:
	var summary_steps: Array[Dictionary] = _build_chapter_result_steps(progress)
	if full:
		var end_seq_name: String = str(_content["story"]["chapterEnd"]["sequence"])
		var raw_sequence: Array = _content["story"]["sequences"][end_seq_name]
		var expanded: Array[Dictionary] = []
		for step: Dictionary in raw_sequence:
			if step["kind"] in ["chapterParty", "chapterSummary", "chapterRating"]:
				expanded.append_array(_steps_for_chapter_kind(step["kind"], progress))
			else:
				expanded.append(step)
		await _cfg.cutscene_player.play(expanded, {}, true)
	else:
		await _cfg.cutscene_player.play(summary_steps, {}, true)


# 处理世界地图指令栏操作（整备/奖励关卡/存读档/金币福利/查看通关记录/回标题）。
func on_world_action(kind: String) -> void:
	if (
		not _cfg.world_map_screen.world_active
		or not _cfg.world_map_screen.world_ready
		or _cfg.cutscene_player.visible
		or _cfg.save_slots.visible
		or world_progress.is_empty()
	):
		return
	if kind in ["save", "load"]:
		open_save_slots(kind)
	elif kind == "inventory":
		_cfg.world_map_screen.close_menu()
		_present_world_inventory(world_progress)
	elif kind == "chapter_record" and bool(world_progress.get("chapterCompleted", false)):
		await present_chapter_result(world_progress, false)
		await show_completed_progress(world_progress, false)
	elif kind == "bonus":
		var current_settings: Dictionary = _cfg.get_settings.call()
		var bonus_info: Dictionary = world_session.bonus_battle_status(
			world_progress, bool(current_settings.get("bonus_battle_used", false))
		)
		if (
			bool(bonus_info["available"])
			and _content["entry"].get("battles", {}).has(bonus_info["battleId"])
		):
			_world_transitioning = true
			if await _cfg.world_map_screen.confirm_bonus_battle():
				await _open_world_battle(
					bonus_info["battleId"], world_progress.duplicate(true), true
				)
			_world_transitioning = false
	elif kind == "gold":
		if not _is_assistance_unlocked():
			return
		var granted: Dictionary = world_session.grant_gold_benefit(world_progress)
		var received: int = int(granted["credited"])
		if received == 0:
			await _cfg.world_map_screen.show_world_notice("资金已达到上限。")
			return
		_commit_world_progress(granted["progress"])
		await _cfg.world_map_screen.show_world_notice(
			"获得%d金币。现有资金：%d。" % [received, int(world_progress["gold"])]
		)
	elif kind == "title":
		_cfg.show_title.call()


func _is_assistance_unlocked() -> bool:
	if _cfg.is_assistance_unlocked.is_valid():
		return bool(_cfg.is_assistance_unlocked.call())
	var current_settings: Dictionary = _cfg.get_settings.call()
	return bool(current_settings.get("assist_unlocked", false))


# 处理玩家在世界大地图上选择并确认前往指定节点。
func on_world_node(node_id: int) -> void:
	if (
		_world_transitioning
		or world_progress.is_empty()
		or not _cfg.world_map_screen.world_ready
		or _cfg.save_slots.visible
		or _cfg.world_inventory_screen.visible
	):
		return
	var route: Array = _content["story"]["world"]["routes"][int(world_progress["route"])]
	var step: int = int(world_progress.get("worldStep", 1))
	var current: int = int(world_progress.get("worldLocation", world_progress["worldNode"]))
	var travel_path: Variant = WorldSession.travel_nodes(route, current, node_id)
	if not travel_path is Array:
		await _cfg.world_map_screen.show_world_notice("地点无法到达，当前进度已保留。")
		return
	var stop_node: int = -1
	var marker: Variant = _world_encounter.get("marker")
	if marker is Dictionary and int(marker["node"]) in travel_path:
		stop_node = int(marker["node"])
	var visited_already: bool = route.slice(0, step).any(
		func(id: Variant) -> bool: return int(id) == node_id
	)
	if visited_already:
		await _travel_to_visited_node(travel_path, stop_node, marker)
		return
	if step >= route.size() or int(route[step]) != node_id:
		await _cfg.world_map_screen.show_world_notice("请选择路线中亮起的下一目标。")
		return
	if stop_node >= 0:
		_world_transitioning = true
		if await _cfg.world_map_screen.confirm_travel(node_id):
			var travel: Dictionary = await _cfg.world_map_screen.travel_along(
				travel_path, true, stop_node
			)
			if travel["ok"] and travel["interrupted"]:
				var visited: Dictionary = world_progress.duplicate(true)
				visited["worldLocation"] = int(travel["node"])
				_commit_world_progress(visited)
				await _enter_world_encounter(int(travel["node"]), int(marker["classId"]))
			else:
				await _cfg.world_map_screen.show_world_notice("地点无法到达，当前进度已保留。")
		_world_transitioning = false
		return
	await _enter_next_story_battle(node_id, travel_path)


# 处理世界整备界面命令（商店开店/买卖、仓库存取、队伍交换与退出整理）。
func on_world_inventory_command(operation: String, details: Dictionary) -> void:
	if not _cfg.world_inventory_screen.visible or not _cfg.world_map_screen.world_active:
		return
	var result: Dictionary = world_session.apply_inventory(world_progress, operation, details)
	if result["ok"] and result["progress"] != world_progress:
		_commit_world_progress(result["progress"])
	_cfg.world_inventory_screen.complete(
		result, world_progress, world_session.build_inventory_view_meta(world_progress)
	)


# 保存当前进行中的战局中断进度（写入带 summary 头的原子 JSON，不重开 Session）。
func save_battle() -> bool:
	if bool(_cfg.is_busy.call()):
		return false
	var battle_name: String = str(_content["story"].get("battleName", {}).get("text", ""))
	var result: Dictionary = _cfg.save_store.write_battle(_battle, battle_name, play_minutes())
	if not result["ok"]:
		push_error(result["error"])
		_cfg.menu_layer.set_notice("当前进度无法保存，请完成行动后重试。")
		return false
	_cfg.menu_layer.set_load_available(true)
	_cfg.menu_layer.set_notice("进度已保存。", true)
	return true


# 从战场系统菜单读取当前中断续玩存档，恢复对应战局或世界大地图进度。
func load_saved_progress() -> void:
	if bool(_cfg.is_busy.call()):
		return
	var envelope: Dictionary = _cfg.save_store.read_raw()
	var result: Dictionary = ChapterSession.new().hydrate_save(envelope)
	if result["ok"]:
		_cfg.menu_layer.hide()
		_cfg.adopt_content.call(result["content"], result.get("battle"))
		if result.has("progress"):
			_played_seconds = float(result["progress"].get("elapsedMinutes", -1)) * 60.0
			await show_completed_progress(result["progress"])
		else:
			_played_seconds = float(result.get("elapsedMinutes", -1)) * 60.0
			_cfg.resume_battle.call(result["battle"])
	else:
		push_error(str(result.get("error", "LOAD_FAILED")))
		_cfg.menu_layer.set_notice("存档无法读取，当前进度已保留。")


# 从手动续玩存档（battle_save.json）或独立中断续玩槽（battle_save_suspend.json）恢复战局。
func load_continue_game(from_suspend: bool = false) -> void:
	if not _cfg.title_screen.visible or _cfg.title_screen.prologue.visible:
		return
	_cfg.unlock_music.call()
	var envelope: Dictionary = (
		_cfg.save_store.read_suspend_raw() if from_suspend else _cfg.save_store.read_raw()
	)
	var result: Dictionary = ChapterSession.new().hydrate_save(envelope)
	if result["ok"]:
		_cfg.adopt_content.call(result["content"], result.get("battle"))
		if result.has("progress"):
			_played_seconds = float(result["progress"].get("elapsedMinutes", -1)) * 60.0
			await show_completed_progress(result["progress"])
		else:
			_played_seconds = float(result.get("elapsedMinutes", -1)) * 60.0
			_cfg.resume_battle.call(result["battle"])
	else:
		push_error(str(result.get("error", "LOAD_FAILED")))
		_cfg.title_screen.show_message(
			"上次战局无法恢复，原手动存档未受影响。" if from_suspend else "存档无法读取，原记录已保留。"
		)


# 打开 4 槽位存/读档界面，使用 SaveStore.list_slot_summaries() 毫秒级渲染摘要，零全章重演。
func open_save_slots(operation: String) -> void:
	if operation == "save" and world_progress.is_empty():
		return
	_slot_operation = operation
	_cfg.save_slots.present(operation, describe_save_slots())
	_cfg.sync_map_occlusion.call()


# 将 SaveStore 轻量摘要头格式化为 SaveSlotScreen 展示卡片数据（<1ms）。
func describe_save_slots() -> Array[Dictionary]:
	var records: Array[Dictionary] = []
	var nodes: Array = _content["story"]["world"]["nodes"]
	for entry: Dictionary in _cfg.save_store.list_slot_summaries():
		var status: String = str(entry["status"])
		if status == "empty":
			records.append({"status": "empty"})
		elif status != "ok":
			records.append({"status": "invalid"})
		else:
			var summary: Dictionary = entry["summary"]
			var minutes: int = int(summary.get("elapsedMinutes", -1))
			var duration: String = (
				"—:—" if minutes < 0 else "%d:%02d" % [minutes / 60, minutes % 60]
			)
			var loc_idx: int = int(summary.get("worldLocation", summary.get("worldNode", 0)))
			var loc_name: String = str(summary.get("locationName", ""))
			if loc_name.is_empty() and loc_idx >= 0 and loc_idx < nodes.size():
				loc_name = str(nodes[loc_idx]["name"])
			var step_label: String = (
				"通关"
				if bool(summary.get("chapterCompleted", false))
				else "第%d战" % int(summary.get("worldStep", 1))
			)
			(
				records
				. append(
					{
						"status": "world",
						"summary": summary,
						"description": "%s\n%s\n%s" % [step_label, loc_name, duration],
						"stepLabel": step_label,
						"locationName": loc_name,
						"duration": duration,
					}
				)
			)
	return records


# 确认写入或读取指定存档槽位（0..3）。
func accept_save_slot(slot: int) -> void:
	if _slot_operation == "save":
		var progress: Dictionary = _world_snapshot()
		var nodes: Array = _content["story"]["world"]["nodes"]
		var loc_idx: int = int(progress.get("worldLocation", progress["worldNode"]))
		var loc_name: String = str(nodes[loc_idx]["name"]) if loc_idx < nodes.size() else ""
		var written: Dictionary = _cfg.save_store.write_slot(
			slot, progress, {"locationName": loc_name}
		)
		if not written["ok"]:
			push_warning(str(written))
			_cfg.save_slots.show_error("存档无法写入，原记录已保留。")
			return
		world_progress = progress
		_cfg.save_slots.refresh(describe_save_slots())
		return
	var envelope: Dictionary = _cfg.save_store.read_slot_raw(slot)
	var result: Dictionary = ChapterSession.new().hydrate_save(envelope)
	if not result["ok"]:
		push_warning(str(result))
		_cfg.save_slots.show_error("存档无法读取，原记录已保留。")
		return
	_played_seconds = float(result["progress"].get("elapsedMinutes", -1)) * 60.0
	_cfg.adopt_content.call(result["content"], null)
	await show_completed_progress(result["progress"])


func _present_world_inventory(progress: Dictionary) -> void:
	_cfg.world_inventory_screen.present(progress, world_session.build_inventory_view_meta(progress))
	_cfg.sync_map_occlusion.call()


func _travel_to_visited_node(travel_path: Array, stop_node: int, marker: Variant) -> void:
	_world_transitioning = true
	var travel: Dictionary = await _cfg.world_map_screen.travel_along(travel_path, false, stop_node)
	if travel["ok"]:
		var visited: Dictionary = world_progress.duplicate(true)
		visited["worldLocation"] = int(travel["node"])
		_commit_world_progress(visited)
		if travel["interrupted"] and marker is Dictionary:
			await _enter_world_encounter(int(travel["node"]), int(marker["classId"]))
	else:
		push_error(str(travel))
		await _cfg.world_map_screen.show_world_notice("地点无法保存，当前进度已保留。")
	_world_transitioning = false


func _enter_next_story_battle(node_id: int, travel_path: Array) -> void:
	var next_id: String = world_session.battle_id_for_node(node_id)
	if not _content["entry"].get("battles", {}).has(next_id):
		await _cfg.world_map_screen.show_world_notice("这一关卡内容尚在制作，当前进度已保留。")
		return
	var opened: Dictionary = ChapterSession.new().open(
		_content["entry"]["chapterPath"], next_id, {"progress": world_progress}
	)
	if not opened["ok"]:
		push_error(str(opened))
		await _cfg.world_map_screen.show_world_notice("关卡数据无法加载，当前进度已保留。")
		return
	_world_transitioning = true
	if not await _cfg.world_map_screen.confirm_travel(node_id):
		_world_transitioning = false
		return
	await _cfg.world_map_screen.travel_along(travel_path, true)
	var entered: bool = await _cfg.enter_battle_opening.call(opened, false, false)
	if not entered:
		_world_transitioning = false
		return
	world_progress = {}
	_world_transitioning = false
	_cfg.resume_battle.call(_battle)


func _enter_world_encounter(node: int, class_id: int) -> void:
	var battle_id: String = world_session.encounter_battle_id(class_id)
	if battle_id.is_empty():
		push_error("Invalid world encounter class: %d" % class_id)
		await _cfg.world_map_screen.show_world_notice("遭遇战无法加载，当前进度已保留。")
		return
	var progress: Dictionary = world_progress.duplicate(true)
	progress["worldLocation"] = node
	await _open_world_battle(battle_id, progress, false)


func _open_world_battle(battle_id: String, progress: Dictionary, bonus: bool) -> void:
	var opened: Dictionary = ChapterSession.new().open(
		_content["entry"]["chapterPath"], battle_id, {"encounter": progress}
	)
	if not opened["ok"]:
		push_error(str(opened))
		await _cfg.world_map_screen.show_world_notice("遭遇战无法加载，当前进度已保留。")
		return
	if bonus:
		var updated: Dictionary = _cfg.get_settings.call().duplicate(true)
		updated["bonus_battle_used"] = true
		var saved: Dictionary = _cfg.settings_store.write(updated)
		if not saved["ok"]:
			push_error(str(saved))
			await _cfg.world_map_screen.show_world_notice("奖励关卡状态无法保存，当前进度已保留。")
			return
		_cfg.set_settings.call(updated)
	_world_encounter.clear()
	var entered: bool = await _cfg.enter_battle_opening.call(opened, false, false)
	if not entered:
		return
	world_progress = {}
	_cfg.resume_battle.call(_battle)


func _update_world_encounter(now: int) -> void:
	var route: Array = _content["story"]["world"]["routes"][int(world_progress["route"])]
	var step: int = int(world_progress["worldStep"])
	var current: int = int(world_progress.get("worldLocation", world_progress["worldNode"]))
	var advanced: Dictionary = world_session.advance_encounter(
		_world_encounter,
		step,
		false,
		now,
		route.slice(0, step),
		current,
		func(limit: int) -> int: return _world_encounter_rng.randi_range(0, limit - 1)
	)
	if not advanced["ok"]:
		push_error(str(advanced))
		return
	if advanced["state"] != _world_encounter:
		_world_encounter = advanced["state"]
		var marker: Variant = _world_encounter["marker"]
		var anim: Dictionary = (
			_encounter_animation(int(marker["classId"])) if marker is Dictionary else {}
		)
		_cfg.world_map_screen.set_world_encounter(marker, anim)


func _encounter_animation(class_id: int) -> Dictionary:
	var loaded: Dictionary = ChapterCatalog.load_or_get(_content["entry"]["chapterPath"])
	if not loaded["ok"]:
		return {}
	var catalog_obj: RefCounted = loaded["catalog"]
	return catalog_obj.enemy_map_animation(class_id)


func _commit_world_progress(candidate: Dictionary) -> void:
	var progress: Dictionary = candidate.duplicate(true)
	var minutes: int = play_minutes()
	if minutes >= 0:
		progress["elapsedMinutes"] = minutes
	world_progress = progress


func _world_snapshot() -> Dictionary:
	var progress: Dictionary = world_progress.duplicate(true)
	var minutes: int = play_minutes()
	if minutes >= 0:
		progress["elapsedMinutes"] = minutes
	return progress


func _build_chapter_result_steps(progress: Dictionary) -> Array[Dictionary]:
	var steps: Array[Dictionary] = []
	for kind: String in ["chapterParty", "chapterSummary", "chapterRating"]:
		steps.append_array(_steps_for_chapter_kind(kind, progress))
	return steps


func _steps_for_chapter_kind(kind: String, progress: Dictionary) -> Array[Dictionary]:
	var result: Dictionary = progress.get("chapterResult", {})
	if result.is_empty():
		return []
	var steps: Array[Dictionary] = []
	if kind == "chapterParty":
		var names: Dictionary = {}
		for actor: Dictionary in progress.get("party", _content["units"]):
			names[int(actor["id"])] = str(actor["name"])
		for actor: Dictionary in result["party"]:
			(
				steps
				. append(
					{
						"kind": "notice",
						"heading": names.get(int(actor["id"]), ""),
						"text":
						{
							"sourceTextIndex": -1,
							"text": "Lv %d\n战斗力 %d" % [actor["level"], actor["power"]]
						},
					}
				)
			)
	elif kind == "chapterSummary":
		var stats: Dictionary = result["chapterStats"]
		var ability: Variant = ChapterStatistics.command_ability(stats)
		(
			steps
			. append(
				{
					"kind": "notice",
					"heading": "本章统计",
					"text":
					{
						"sourceTextIndex": -1,
						"text":
						(
							"总资金 %d\n指挥能力 %s\n总战斗力 %d\n总回合 %s"
							% [
								result["gold"],
								"未记录" if ability == null else str(ability),
								result["totalPower"],
								"未记录" if stats["rounds"] == null else str(int(stats["rounds"])),
							]
						),
					},
				}
			)
		)
	elif kind == "chapterRating":
		var rating: String = ChapterStatistics.rating(
			result["chapterStats"], int(result["totalPower"])
		)
		(
			steps
			. append(
				{
					"kind": "notice",
					"heading": "本章评价",
					"text":
					{
						"sourceTextIndex": -1,
						"text": "无法评定（旧记录缺少累计数据）" if rating.is_empty() else rating,
					},
				}
			)
		)
	return steps
