# 世界大地图流程、整备商店、遭遇战、跨章存档槽位与章节通关结算协调器。
# 消费 WorldSession 领域规则、SaveStore.list_slot_summaries() 毫秒级摘要头与 ChapterSession 水合入口，
# 使 WorldMapScreen / WorldInventoryScreen / CutscenePlayer 完全不反向依赖 gameplay/。
extends RefCounted

const ChapterCatalog = preload("res://app/catalog/chapter_catalog.gd")
const ChapterSession = preload("res://app/catalog/chapter_session.gd")
const Enums = preload("res://core/domain_enums.gd")
const ChapterStatistics = preload("res://gameplay/chapter_statistics.gd")
const DeploymentContext = preload("res://gameplay/deployment_context.gd")
const WorldSession = preload("res://gameplay/world_session.gd")

var world_progress: Dictionary = {}
var world_session: RefCounted
var _shell: Control
var _deployment_context: Variant = null
var _slot_operation: String = "load"
var _played_seconds: float = -1.0
var _world_transitioning: bool = false
var _world_encounter: Dictionary = {}
var _world_encounter_rng := RandomNumberGenerator.new()


# 绑定宿主 AppShell 并按当前章节规则构建 WorldSession。
func _init(shell: Control) -> void:
	_shell = shell
	_world_encounter_rng.randomize()


# 切换章节/关卡后重新绑定当前章节规则对应的 WorldSession。
func rebind_rules(rules: Dictionary) -> void:
	world_session = WorldSession.new(rules)


# 累计正式队伍跨关部署上下文（保留未上场/已培养角色的持久化属性）。
func accumulate_deployment_context(party: Array) -> void:
	_deployment_context = DeploymentContext.accumulate(_deployment_context, party)


# 返回当前会话记录的部署上下文（用于新开局或下一关开局传入 ChapterSession.open）。
func deployment_context() -> Variant:
	return _deployment_context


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
	if _played_seconds >= 0 and not app_paused and not _shell.title_screen.visible:
		_played_seconds += delta / Engine.time_scale
	if (
		not _world_encounter.is_empty()
		and not app_paused
		and not _world_transitioning
		and _shell.world_map_screen.world_active
		and _shell.world_map_screen.world_ready
		and not _shell.world_map_screen.is_menu_open()
		and not _shell.cutscene_player.visible
		and not _shell.save_slots.visible
		and not _shell.world_inventory_screen.visible
	):
		_update_world_encounter(Time.get_ticks_msec())


# 展示关卡胜利后的世界大地图状态并初始化遭遇计时。
func show_completed_progress(progress: Dictionary, guidance: bool = false) -> void:
	_shell.busy = true
	_shell.battle_field_active = false
	_shell.tactical.reset_selection()
	world_progress = progress.duplicate(true)
	_shell.save_slots.hide()
	_shell.world_inventory_screen.hide()
	_shell.title_screen.hide()
	_shell.menu_layer.hide()
	_shell.unit_panel.hide()
	_shell.map_hud.hide()
	_shell.menu_button.hide()
	var bonus_info: Dictionary = world_session.bonus_battle_status(
		progress, bool(_shell.settings.get("bonus_battle_used", false))
	)
	var bonus_ok: bool = (
		bool(bonus_info["available"])
		and _shell.content["entry"].get("battles", {}).has(bonus_info["battleId"])
	)
	await _shell.world_map_screen.show_world(progress, guidance, bonus_ok)
	_shell.input_router.sync_map_occlusion()
	_world_encounter = {"lastCheckMs": Time.get_ticks_msec(), "marker": null}
	_shell.world_map_screen.set_world_encounter(null, {})


# 为 CutscenePlayer 生成纯文本章节通关统计与评定序列，避免 dialogue 层依赖 gameplay/。
func present_chapter_result(progress: Dictionary, full: bool = true) -> void:
	var summary_steps: Array[Dictionary] = _build_chapter_result_steps(progress)
	if full:
		var end_seq_name: String = str(_shell.content["story"]["chapterEnd"]["sequence"])
		var raw_sequence: Array = _shell.content["story"]["sequences"][end_seq_name]
		var expanded: Array[Dictionary] = []
		for step: Dictionary in raw_sequence:
			if step["kind"] in ["chapterParty", "chapterSummary", "chapterRating"]:
				expanded.append_array(_steps_for_chapter_kind(step["kind"], progress))
			else:
				expanded.append(step)
		await _shell.cutscene_player.play(expanded, {}, true)
	else:
		await _shell.cutscene_player.play(summary_steps, {}, true)


# 处理世界地图指令栏操作（整备/特典关卡/存读档/金币福利/查看通关记录/回标题）。
func on_world_action(kind: String) -> void:
	if (
		not _shell.world_map_screen.world_active
		or not _shell.world_map_screen.world_ready
		or _shell.cutscene_player.visible
		or _shell.save_slots.visible
		or world_progress.is_empty()
	):
		return
	if kind in ["save", "load"]:
		open_save_slots(kind)
	elif kind == "inventory":
		_shell.world_map_screen.close_menu()
		_present_world_inventory(world_progress)
	elif kind == "chapter_record" and bool(world_progress.get("chapterCompleted", false)):
		await present_chapter_result(world_progress, false)
		await show_completed_progress(world_progress, false)
	elif kind == "bonus":
		var bonus_info: Dictionary = world_session.bonus_battle_status(
			world_progress, bool(_shell.settings.get("bonus_battle_used", false))
		)
		if (
			bool(bonus_info["available"])
			and _shell.content["entry"].get("battles", {}).has(bonus_info["battleId"])
		):
			_world_transitioning = true
			if await _shell.world_map_screen.confirm_bonus_battle():
				await _open_world_battle(
					bonus_info["battleId"], world_progress.duplicate(true), true
				)
			_world_transitioning = false
	elif kind == "gold":
		var granted: Dictionary = world_session.grant_gold_benefit(world_progress)
		var received: int = int(granted["credited"])
		if received == 0:
			await _shell.world_map_screen.show_world_notice("资金已达到上限。")
			return
		_commit_world_progress(granted["progress"])
		await _shell.world_map_screen.show_world_notice(
			"获得%d金币。现有资金：%d。" % [received, int(world_progress["gold"])]
		)
	elif kind == "title":
		_shell.show_title()


# 处理玩家在世界大地图上选择并确认前往指定节点。
func on_world_node(node_id: int) -> void:
	if (
		_world_transitioning
		or world_progress.is_empty()
		or not _shell.world_map_screen.world_ready
		or _shell.save_slots.visible
		or _shell.world_inventory_screen.visible
	):
		return
	var route: Array = _shell.content["story"]["world"]["routes"][int(world_progress["route"])]
	var step: int = int(world_progress.get("worldStep", 1))
	var current: int = int(world_progress.get("worldLocation", world_progress["worldNode"]))
	var travel_path: Variant = WorldSession.travel_nodes(route, current, node_id)
	if not travel_path is Array:
		await _shell.world_map_screen.show_world_notice("地点无法到达，当前进度已保留。")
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
		await _shell.world_map_screen.show_world_notice("请选择路线中亮起的下一目标。")
		return
	if stop_node >= 0:
		_world_transitioning = true
		if await _shell.world_map_screen.confirm_travel(node_id):
			var travel: Dictionary = await _shell.world_map_screen.travel_along(
				travel_path, true, stop_node
			)
			if travel["ok"] and travel["interrupted"]:
				var visited: Dictionary = world_progress.duplicate(true)
				visited["worldLocation"] = int(travel["node"])
				_commit_world_progress(visited)
				await _enter_world_encounter(int(travel["node"]), int(marker["classId"]))
			else:
				await _shell.world_map_screen.show_world_notice("地点无法到达，当前进度已保留。")
		_world_transitioning = false
		return
	await _enter_next_story_battle(node_id, travel_path)


# 处理世界整备界面命令（商店开店/买卖、仓库存取、队伍交换与退出整理）。
func on_world_inventory_command(operation: String, details: Dictionary) -> void:
	if not _shell.world_inventory_screen.visible or not _shell.world_map_screen.world_active:
		return
	var result: Dictionary = world_session.apply_inventory(world_progress, operation, details)
	if result["ok"] and result["progress"] != world_progress:
		_commit_world_progress(result["progress"])
	_shell.world_inventory_screen.complete(
		result, world_progress, _inventory_view_meta(world_progress)
	)


# 保存当前进行中的战局中断进度（写入带 summary 头的原子 JSON，不重开 Session）。
func save_battle() -> bool:
	if _shell.busy:
		return false
	var battle_name: String = str(_shell.content["story"].get("battleName", {}).get("text", ""))
	var result: Dictionary = _shell.save_store.write_battle(
		_shell.battle, battle_name, play_minutes()
	)
	if not result["ok"]:
		push_error(result["error"])
		_shell.menu_layer.set_notice("当前进度无法保存，请完成行动后重试。")
		return false
	_shell.menu_layer.set_notice("进度已保存。", true)
	return true


# 从中断续玩存档恢复战局或世界进度（经 SaveStore.read_raw + ChapterSession.hydrate_save）。
func load_continue_game() -> void:
	if not _shell.title_screen.visible or _shell.title_screen.prologue.visible:
		return
	_shell.unlock_music()
	var envelope: Dictionary = _shell.save_store.read_raw()
	var result: Dictionary = ChapterSession.new().hydrate_save(envelope)
	if result["ok"]:
		_shell.adopt_content(result["content"], result.get("battle"))
		if result.has("progress"):
			accumulate_deployment_context(result["progress"]["party"])
			_played_seconds = float(result["progress"].get("elapsedMinutes", -1)) * 60.0
			await show_completed_progress(result["progress"])
		else:
			_played_seconds = float(result.get("elapsedMinutes", -1)) * 60.0
			_shell.resume_battle(result["battle"])
	else:
		push_error(str(result.get("error", "LOAD_FAILED")))
		_shell.title_screen.show_message("存档无法读取，原记录已保留。")


# 打开 4 槽位存/读档界面，使用 SaveStore.list_slot_summaries() 毫秒级渲染摘要，零全章重演。
func open_save_slots(operation: String) -> void:
	if operation == "save" and world_progress.is_empty():
		return
	_slot_operation = operation
	_shell.save_slots.present(operation, describe_save_slots())
	_shell.input_router.sync_map_occlusion()


# 将 SaveStore 轻量摘要头格式化为 SaveSlotScreen 展示卡片数据（<1ms）。
func describe_save_slots() -> Array[Dictionary]:
	var records: Array[Dictionary] = []
	var nodes: Array = _shell.content["story"]["world"]["nodes"]
	for entry: Dictionary in _shell.save_store.list_slot_summaries():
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
		var nodes: Array = _shell.content["story"]["world"]["nodes"]
		var loc_idx: int = int(progress.get("worldLocation", progress["worldNode"]))
		var loc_name: String = str(nodes[loc_idx]["name"]) if loc_idx < nodes.size() else ""
		var written: Dictionary = _shell.save_store.write_slot(
			slot, progress, {"locationName": loc_name}
		)
		if not written["ok"]:
			push_warning(str(written))
			_shell.save_slots.show_error("存档无法写入，原记录已保留。")
			return
		world_progress = progress
		_shell.save_slots.refresh(describe_save_slots())
		return
	var envelope: Dictionary = _shell.save_store.read_slot_raw(slot)
	var result: Dictionary = ChapterSession.new().hydrate_save(envelope)
	if not result["ok"]:
		push_warning(str(result))
		_shell.save_slots.show_error("存档无法读取，原记录已保留。")
		return
	_played_seconds = float(result["progress"].get("elapsedMinutes", -1)) * 60.0
	_shell.adopt_content(result["content"])
	accumulate_deployment_context(result["progress"]["party"])
	await show_completed_progress(result["progress"])


func _present_world_inventory(progress: Dictionary) -> void:
	_shell.world_inventory_screen.present(progress, _inventory_view_meta(progress))
	_shell.input_router.sync_map_occlusion()


func _inventory_view_meta(progress: Dictionary) -> Dictionary:
	var equip_map: Dictionary = {}
	var sale_prices: Dictionary = {}
	var stock_normal: Array[Dictionary] = world_session.shop_stock(progress, false)
	var stock_special: Array[Dictionary] = world_session.shop_stock(progress, true)
	for member: Dictionary in progress.get("party", []):
		var uid: String = str(int(member["id"]))
		var member_equip: Dictionary = {}
		for held: Dictionary in member.get("inventory", []):
			member_equip[str(held["id"])] = world_session.can_equip(member, held)
			sale_prices[str(held["id"])] = world_session.sale_price(held)
		for held: Dictionary in progress.get("warehouse", []):
			member_equip[str(held["id"])] = world_session.can_equip(member, held)
		for stock_list: Array in [stock_normal, stock_special]:
			for item: Dictionary in stock_list:
				var tid_key: String = "tpl:" + str(int(item["templateId"]))
				member_equip[tid_key] = world_session.can_equip(member, item)
		equip_map[uid] = member_equip
	return {
		"shopStockNormal": stock_normal,
		"shopStockSpecial": stock_special,
		"canEquip": equip_map,
		"salePrices": sale_prices,
	}


func _travel_to_visited_node(travel_path: Array, stop_node: int, marker: Variant) -> void:
	_world_transitioning = true
	var travel: Dictionary = await _shell.world_map_screen.travel_along(
		travel_path, false, stop_node
	)
	if travel["ok"]:
		var visited: Dictionary = world_progress.duplicate(true)
		visited["worldLocation"] = int(travel["node"])
		_commit_world_progress(visited)
		if travel["interrupted"] and marker is Dictionary:
			await _enter_world_encounter(int(travel["node"]), int(marker["classId"]))
	else:
		push_error(str(travel))
		await _shell.world_map_screen.show_world_notice("地点无法保存，当前进度已保留。")
	_world_transitioning = false


func _enter_next_story_battle(node_id: int, travel_path: Array) -> void:
	var next_id: String = world_session.battle_id_for_node(node_id)
	if not _shell.content["entry"].get("battles", {}).has(next_id):
		await _shell.world_map_screen.show_world_notice("这一关卡内容尚在制作，当前进度已保留。")
		return
	var opened: Dictionary = ChapterSession.new().open(
		_shell.content["entry"]["chapterPath"],
		next_id,
		{"progress": world_progress},
		Callable(),
		_deployment_context
	)
	if not opened["ok"]:
		push_error(str(opened))
		await _shell.world_map_screen.show_world_notice("关卡数据无法加载，当前进度已保留。")
		return
	_world_transitioning = true
	if not await _shell.world_map_screen.confirm_travel(node_id):
		_world_transitioning = false
		return
	await _shell.world_map_screen.travel_along(travel_path, true)
	_shell.adopt_content(opened["content"], opened["battle"])
	_shell.busy = true
	_shell.battle_field_active = true
	_shell.title_screen.hide()
	_shell.world_map_screen.leave_world()
	_shell.map.set_units(_shell.battle.snapshot()["units"])
	_shell.map.prepare_opening(_shell.content["story"]["initialBattlePresentation"])
	_shell.map_hud.hide()
	_shell.menu_button.hide()
	_shell.input_router.sync_map_occlusion()
	if not await _shell.battle_director.play_opening():
		_world_transitioning = false
		return
	world_progress = {}
	_world_transitioning = false
	_shell.resume_battle(_shell.battle)


func _enter_world_encounter(node: int, class_id: int) -> void:
	var battle_id: String = world_session.encounter_battle_id(class_id)
	if battle_id.is_empty():
		push_error("Invalid world encounter class: %d" % class_id)
		await _shell.world_map_screen.show_world_notice("遭遇战无法加载，当前进度已保留。")
		return
	var progress: Dictionary = world_progress.duplicate(true)
	progress["worldLocation"] = node
	await _open_world_battle(battle_id, progress, false)


func _open_world_battle(battle_id: String, progress: Dictionary, bonus: bool) -> void:
	var opened: Dictionary = ChapterSession.new().open(
		_shell.content["entry"]["chapterPath"],
		battle_id,
		{"encounter": progress},
		Callable(),
		_deployment_context
	)
	if not opened["ok"]:
		push_error(str(opened))
		await _shell.world_map_screen.show_world_notice("遭遇战无法加载，当前进度已保留。")
		return
	if bonus:
		var updated: Dictionary = _shell.settings.duplicate(true)
		updated["bonus_battle_used"] = true
		var saved: Dictionary = _shell.settings_store.write(updated)
		if not saved["ok"]:
			push_error(str(saved))
			await _shell.world_map_screen.show_world_notice("奖励关卡状态无法保存，当前进度已保留。")
			return
		_shell.settings = updated
	_world_encounter.clear()
	_shell.adopt_content(opened["content"], opened["battle"])
	_shell.busy = true
	_shell.battle_field_active = true
	_shell.title_screen.hide()
	_shell.world_map_screen.leave_world()
	_shell.map.set_units(_shell.battle.snapshot()["units"])
	_shell.map.prepare_opening(_shell.content["story"]["initialBattlePresentation"])
	_shell.map_hud.hide()
	_shell.menu_button.hide()
	_shell.input_router.sync_map_occlusion()
	if not await _shell.battle_director.play_opening():
		return
	world_progress = {}
	_shell.resume_battle(_shell.battle)


func _update_world_encounter(now: int) -> void:
	var route: Array = _shell.content["story"]["world"]["routes"][int(world_progress["route"])]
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
		_shell.world_map_screen.set_world_encounter(marker, anim)


func _encounter_animation(class_id: int) -> Dictionary:
	var loaded: Dictionary = ChapterCatalog.load_or_get(_shell.content["entry"]["chapterPath"])
	if not loaded["ok"]:
		return {}
	var catalog_obj: RefCounted = loaded["catalog"]
	var map_pool: Dictionary = catalog_obj.catalog.get("mapAnimationPool", {})
	for profile: Dictionary in catalog_obj.profiles.values():
		var unit_def: Dictionary = profile.get("unit", {})
		if (
			int(unit_def.get("classId", -1)) == class_id
			and int(unit_def.get("faction", -1)) == Enums.Faction.ENEMY
		):
			var anim_key: String = str(profile.get("mapAnimation", ""))
			if not anim_key.is_empty():
				return map_pool.get(anim_key, {})
	return {}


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
		for actor: Dictionary in progress.get("party", _shell.content["units"]):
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
