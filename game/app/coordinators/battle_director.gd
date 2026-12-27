# 战局演出与回合流程导演（独立战斗演出、地图退场/传送/地图魔法、AI 自动行动与胜负收尾）。
# 直接消费 BattleSession 返回的 preCombatUnits / preRetirementUnits / finalUnits 权威快照，
# 动态单位重投影直接调用进程缓存 ChapterCatalog.reproject()，彻底消除对旧 chapter_content.gd 的依赖。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const ChapterCatalog = preload("res://app/catalog/chapter_catalog.gd")
const ChapterSession = preload("res://app/catalog/chapter_session.gd")
const DeploymentContext = preload("res://gameplay/deployment_context.gd")

var _shell: Control


# 绑定宿主 AppShell。
func _init(shell: Control) -> void:
	_shell = shell


# 播放关卡开场剧情并在需要时完成初始指挥官配置。
func play_opening() -> bool:
	await _shell.cutscene_player.play(
		_shell.content["story"]["sequences"]["opening"], _shell.battle.command_configuration()
	)
	if _shell.content["story"].get("commanderMode", "selection") != "none":
		if not await _commit_opening_commander():
			return false
	_shell.battle.complete_event("opening")
	return true


# 播放玩家任意提交行动（攻击/法杖/使用/开箱/访村/待机）的完整演出并检查胜负。
func present_player_action(result: Dictionary) -> void:
	if not result["ok"]:
		return
	_shell.busy = true
	_shell.menu_button.disabled = true
	_shell.map.selection_enabled = false
	_shell.tactical.choosing_destination = false
	_shell.unit_panel.hide()
	_shell.item_actions.hide()
	_shell.map.set_movement_field({})
	if result.has("locationEvent"):
		for arrival: Dictionary in result["locationEvent"]["arrivals"]:
			_shell.map.presentation_hidden_ids.append(int(arrival["unit"]))
	_shell.sync_map_state()
	if result.get("kind") != "summon":
		_shell.map.set_units(_shell.battle.snapshot()["units"])
	await present_action_visuals(result)
	_shell.busy = false
	_shell.menu_button.disabled = false
	_shell.menu_button.show()
	_shell.map.selection_enabled = true
	if not _shell.battle.outcome.is_empty():
		await finish_outcome()


# 按行动类型依次播放伏兵剧情、召唤、单挑演出、退场/复活、地图魔法、传送、转职重绑与战后反馈。
func present_action_visuals(result: Dictionary) -> void:
	if result.has("locationEvent"):
		await _play_location_event(result["locationEvent"])
	match result.get("kind"):
		"summon":
			if not await _play_summon(result):
				return
		"combat":
			await _play_combat(result)
		"map_attack":
			var played: Dictionary = await _shell.map_presenter.play_map_attack(
				result, result.get("finalUnits", _shell.battle.snapshot()["units"])
			)
			if not played["ok"]:
				push_error(played["error"])
				await _shell.cutscene_player.show_notice("法术演出无法播放，结算结果已保留。", "继续")
		"teleport":
			var played: Dictionary = await _shell.map_presenter.play_teleport(result)
			if not played["ok"]:
				push_error(played["error"])
				await _shell.cutscene_player.show_notice("传送演出无法播放，结算结果已保留。", "继续")
	await _play_revivals(result.get("revivals", []))
	if not await _rebind_promotions(result):
		return
	if await _shell.action_feedback.play(
		result,
		_shell.battle.snapshot()["units"],
		_shell.battle.event_completed("level_tutorial"),
		_shell.battle.phase == Enums.Phase.PLAYER
	):
		_shell.battle.complete_event("level_tutorial")
	_shell.map.set_units(_shell.battle.snapshot()["units"])
	if not _shell.map_hud.actor.is_empty():
		var actor: Dictionary = _shell.battle.unit(int(_shell.map_hud.actor["id"]))
		if not actor.is_empty():
			_shell.map_hud.present(Vector2i(int(actor["x"]), int(actor["y"])), actor)


# 结束当前玩家阶段，依次驱动友军/敌军自动行动阶段、回合事件与下一玩家回合切入。
func end_turn() -> void:
	if _shell.busy:
		return
	var advanced: Dictionary = _shell.battle.turns.end_phase()
	if not advanced["ok"]:
		_shell.menu_layer.set_notice("请先完成或取消当前行动。")
		return
	_shell.busy = true
	_shell.menu_button.disabled = true
	_shell.map.selection_enabled = false
	_shell.map.cancel_gesture()
	_shell.menu_layer.hide()
	_shell.unit_panel.hide()
	_shell.map.set_movement_field({})
	_shell.tactical.reset_selection()
	if not await _present_phase_events(advanced["events"]):
		return
	var tick_seconds: float = _shell.get_tick_seconds()
	while _shell.battle.phase != Enums.Phase.PLAYER and _shell.battle.outcome.is_empty():
		var banner_title: String = "友军行动" if _shell.battle.phase == Enums.Phase.ALLY else "敌军行动"
		await _show_phase_banner(_shell.battle.phase, 0, banner_title)
		while _shell.battle.turns.automatic_actor() >= 0 and _shell.battle.outcome.is_empty():
			if not await _run_single_automatic_turn(tick_seconds):
				return
		if not _shell.battle.outcome.is_empty():
			break
		advanced = _shell.battle.turns.end_phase()
		if not advanced["ok"]:
			await _automatic_error(advanced)
			return
		if not await _present_phase_events(advanced["events"]):
			return
	if not _shell.battle.outcome.is_empty():
		await finish_outcome()
		return
	await _show_phase_banner(Enums.Phase.PLAYER, _shell.battle.round_number, "我方阶段")
	_shell.busy = false
	_shell.menu_button.disabled = false
	_shell.menu_button.show()
	_shell.map.selection_enabled = true
	_shell.map.selected = Vector2i(-1, -1)
	_shell.map.set_units(_shell.battle.snapshot()["units"])
	var hero_id: int = _shell.map.focus_hero(false)
	var hero: Dictionary = _shell.battle.unit(hero_id)
	if not hero.is_empty():
		_shell.map_hud.present(Vector2i(int(hero["x"]), int(hero["y"])), hero)


# 结算战局胜负：播放胜利/败北剧情、提交通关进度与章节评定，并切换至世界大地图或标题页。
func finish_outcome() -> void:
	_shell.busy = true
	_shell.unit_panel.hide()
	_shell.menu_layer.hide()
	_shell.map.set_movement_field({})
	_shell.map.set_units(_shell.battle.snapshot()["units"])
	_shell.map_hud.hide()
	_shell.menu_button.hide()
	if _shell.battle.outcome.get("kind") != "victory":
		await _shell.cutscene_player.play(_shell.content["story"]["sequences"]["defeat"])
		_shell.show_title()
		return
	await _shell.cutscene_player.play(_shell.content["story"]["sequences"]["victory"])
	var routes: Array = _shell.content["story"]["routeChoices"]
	var route: int
	if routes.is_empty():
		route = int(_shell.battle.snapshot()["campaign"]["route"])
	else:
		route = (
			int(routes[0]["routeIndex"])
			if routes.size() == 1
			else _shell.cutscene_player.selected_route
		)
	var completed: Dictionary = _shell.battle.turns.complete_victory(route)
	if not completed["ok"]:
		push_error(completed["error"])
		await _shell.cutscene_player.show_notice("关卡结算失败，原存档已保留。", "回到标题")
		_shell.show_title()
		return
	var progress: Dictionary = completed["progress"].duplicate(true)
	var encounter: bool = _shell.content["story"].get("encounter", false) == true
	var minutes: int = _shell.world.play_minutes()
	if minutes >= 0:
		progress["elapsedMinutes"] = minutes
	if not completed.get("alreadyComplete", false):
		_shell.world.accumulate_deployment_context(progress["party"])
	if progress.get("chapterCompleted", false) and not encounter:
		_shell.battle_field_active = false
		_shell.input_router.sync_map_occlusion()
		await _shell.world.present_chapter_result(progress, true)
	if encounter:
		var previous: Dictionary = ChapterSession.new().completed_content(
			_shell.content["entry"]["chapterPath"], progress
		)
		if not previous["ok"]:
			push_error(str(previous))
			await _shell.cutscene_player.show_notice("遭遇战结算无法加载世界，原存档已保留。", "回到标题")
			_shell.show_title()
			return
		_shell.adopt_content(previous["content"])
	await _shell.world.show_completed_progress(progress, not encounter)


func _commit_opening_commander() -> bool:
	while true:
		var configured: Dictionary = _shell.battle.configure_commander(
			_shell.cutscene_player.selected_commander,
			bool(_shell.cutscene_player.selected_policy & Enums.CommandPolicy.FOLLOW),
			bool(_shell.cutscene_player.selected_policy & Enums.CommandPolicy.DEFEND)
		)
		if configured["ok"]:
			return true
		push_warning("Commander setup rejected: " + str(configured["error"]))
		var configuration: Dictionary = _shell.battle.command_configuration()
		if configuration["candidates"].is_empty():
			await _shell.cutscene_player.show_notice("当前没有可用指挥官，原进度已保留。", "回到标题")
			_shell.show_title()
			return false
		await _shell.cutscene_player.show_notice("当前选择无法配置，请重新选择指挥官。", "重新配置")
		var selected: Dictionary = await _shell.cutscene_player.choose_commander(configuration)
		if not selected["ok"]:
			_shell.show_title()
			return false
	return false


func _play_location_event(event: Dictionary) -> void:
	var focus: Vector2i = event["focus"]
	var entrances: Array[Dictionary] = []
	for arrival: Dictionary in event["arrivals"]:
		var origin: Vector2i = arrival["from"]
		var destination: Vector2i = arrival["to"]
		(
			entrances
			. append(
				{
					"kind": "unitEntrance",
					"unitId": arrival["unit"],
					"from": [origin.x, origin.y],
					"to": [destination.x, destination.y],
				}
			)
		)
	if entrances.is_empty():
		await _shell.cutscene_player.play([{"kind": "focus", "cell": [focus.x, focus.y]}])
	else:
		await _shell.cutscene_player.play(
			[{"kind": "parallelEntrances", "focus": [focus.x, focus.y], "units": entrances}]
		)
	_shell.map.clear_presentation()
	if not event["sequence"].is_empty():
		await _shell.cutscene_player.play(_shell.content["story"]["sequences"][event["sequence"]])


func _play_summon(result: Dictionary) -> bool:
	var rebound: Dictionary = _bind_runtime_units(result["births"])
	if not rebound["ok"]:
		await _automatic_error(rebound)
		return false
	for birth: Dictionary in result["births"]:
		_shell.map.presentation_hidden_ids.append(int(birth["unit"]))
	_shell.map.set_units(_shell.battle.snapshot()["units"])
	await _shell.action_feedback.play(
		{"kind": "summon_notice", "actor": result["actor"]},
		_shell.battle.snapshot()["units"],
		true,
		_shell.battle.phase == Enums.Phase.PLAYER
	)
	for birth: Dictionary in result["births"]:
		var identity: int = int(birth["unit"])
		_shell.map.presentation_positions[identity] = Vector2(birth["from"])
		_shell.map.presentation_hidden_ids.erase(identity)
		_shell.map.queue_redraw()
		await _shell.map.play_move(identity, [birth["from"], birth["to"]])
		_shell.map.presentation_positions.erase(identity)
	_shell.map.clear_presentation()
	return true


func _play_combat(result: Dictionary) -> void:
	for retirement: Dictionary in result.get("retirements", []):
		for arrival: Dictionary in retirement.get("arrivalQueue", []):
			var identity: int = int(arrival["unit"])
			if arrival["revealed"] and identity not in _shell.map.presentation_hidden_ids:
				_shell.map.presentation_hidden_ids.append(identity)
	if not result.get("storyBefore", []).is_empty():
		_shell.map.set_units(result.get("preCombatUnits", _shell.battle.snapshot()["units"]))
		for sequence: String in result["storyBefore"]:
			await _shell.cutscene_player.play(_shell.content["story"]["sequences"][sequence])
		_shell.map.set_units(result.get("finalUnits", _shell.battle.snapshot()["units"]))
	_shell.change_music("battleMusic")
	var played: Dictionary = await _shell.battle_view.play(result)
	_shell.change_music("music")
	_shell.input_router.sync_map_occlusion()
	if not played["ok"]:
		push_error(played["error"])
		await _shell.cutscene_player.show_notice("战斗演出无法播放，结算结果已保留。", "继续")
	await _present_retirements(result.get("retirements", []), result.get("preRetirementUnits", []))


func _present_retirements(retirements: Array, pre_retirement_units: Array) -> void:
	if retirements.is_empty():
		return
	var displayed: Array = (
		pre_retirement_units.duplicate(true)
		if not pre_retirement_units.is_empty()
		else _shell.battle.snapshot()["units"]
	)
	for retirement: Dictionary in retirements:
		for actor: Dictionary in displayed:
			if int(actor["id"]) == int(retirement["unitId"]):
				actor["visible"] = true
				actor["flags"] = int(actor["flags"]) & ~Enums.UnitFlag.HIDDEN
	_shell.map.set_units(displayed)
	for retirement: Dictionary in retirements:
		for sequence: String in retirement["beforeRetirement"]:
			await _shell.cutscene_player.play(_shell.content["story"]["sequences"][sequence])
		await _shell.cutscene_player.play([{"kind": "focus", "unitId": retirement["unitId"]}])
		var played: Dictionary = await _shell.map_presenter.play_retirement(
			_shell.battle.unit(int(retirement["unitId"]))
		)
		if not played["ok"]:
			push_error(played["error"])
			await _shell.cutscene_player.show_notice("退场演出无法播放，结算结果已保留。", "继续")
		await _shell.cutscene_player.play_unit_arrivals(retirement.get("arrivalQueue", []))
		for sequence: String in retirement["afterRetirement"]:
			await _shell.cutscene_player.play(_shell.content["story"]["sequences"][sequence])
	_shell.map.set_units(_shell.battle.snapshot()["units"])


func _play_revivals(revivals: Array) -> void:
	if revivals.is_empty():
		return
	var knocked_down: Array = _shell.battle.snapshot()["units"]
	for revival: Dictionary in revivals:
		for actor: Dictionary in knocked_down:
			if int(actor["id"]) == int(revival["unit"]):
				actor["hp"] = int(revival["hpBefore"])
	_shell.map.set_units(knocked_down)
	for revival: Dictionary in revivals:
		await _shell.cutscene_player.play([{"kind": "focus", "unitId": revival["unit"]}])
		var played: Dictionary = await _shell.map_presenter.play_revival(
			_shell.battle.unit(int(revival["unit"])), revival
		)
		if not played["ok"]:
			push_error(played["error"])
			await _shell.cutscene_player.show_notice("复活演出无法播放，结算结果已保留。", "继续")


func _rebind_promotions(result: Dictionary) -> bool:
	var promoted: Array = []
	if not result.get("promotion", {}).is_empty():
		promoted.append(result["promotion"])
	var experience: Dictionary = result.get("rewards", {}).get("experience", {})
	for award: Dictionary in [experience] + experience.get("shared", []):
		if not award.get("promotion", {}).is_empty():
			promoted.append(award["promotion"])
	if promoted.is_empty():
		return true
	var rebound: Dictionary = _bind_runtime_units(promoted)
	if not rebound["ok"]:
		await _automatic_error(rebound)
		return false
	return true


func _run_single_automatic_turn(tick_seconds: float) -> bool:
	var id: int = _shell.battle.turns.automatic_actor()
	var actor: Dictionary = _shell.battle.unit(id)
	_shell.map.selected = Vector2i(int(actor["x"]), int(actor["y"]))
	_shell.map.view.focus_cell(_shell.map.selected)
	_shell.map_hud.present(_shell.map.selected, actor)
	await _shell.get_tree().create_timer(2.0 * tick_seconds).timeout
	_shell.map.set_movement_field(
		_shell.battle.movement_field(id),
		"enemy" if _shell.battle.phase == Enums.Phase.ENEMY else "move"
	)
	await _shell.get_tree().create_timer(4.0 * tick_seconds).timeout
	var began: Dictionary = _shell.battle.turns.begin_automatic_action(id)
	if not began["ok"]:
		await _automatic_error(began)
		return false
	_shell.map.set_units(_shell.battle.snapshot()["units"])
	_shell.map.presentation_positions[id] = Vector2(began["path"][0])
	_shell.map.selected = began["path"][-1]
	_shell.map.preview_route(began["path"])
	await _shell.get_tree().create_timer(4.0 * tick_seconds).timeout
	await _shell.map.play_move(id, began["path"])
	_shell.map.presentation_positions.erase(id)
	_shell.map.set_movement_field({})
	var plan: Dictionary = began["plan"]
	if plan.get("actionMode") == "map_attack":
		return await _run_automatic_map_attack(id, plan, tick_seconds)
	var target_id: int = int(plan["attackTarget"])
	if target_id < 0:
		target_id = int(plan["healTarget"])
	if target_id >= 0:
		var target: Dictionary = _shell.battle.unit(target_id)
		var healing: bool = int(plan["healTarget"]) >= 0
		_shell.map.set_action_field(
			(
				_shell.battle.staff.field(id, plan["healItem"])
				if healing
				else _shell.battle.combat.field(id)
			),
			[target],
			"heal" if healing else "attack"
		)
		_shell.map.action_hint = (
			"友军治疗" if healing else ("敌军攻击" if _shell.battle.phase == Enums.Phase.ENEMY else "友军攻击")
		)
		_shell.map.selected = Vector2i(int(target["x"]), int(target["y"]))
		_shell.map.view.focus_cell(_shell.map.selected)
		await _shell.get_tree().create_timer(10.0 * tick_seconds).timeout
	_shell.map.set_movement_field({})
	var result: Dictionary
	if int(plan["attackTarget"]) >= 0:
		result = _shell.battle.combat.attack(id, int(plan["attackTarget"]))
	elif plan.get("actionMode") == "summon":
		result = _shell.battle.staff.summon(id, plan["summonItem"])
	elif int(plan["healTarget"]) >= 0:
		result = _shell.battle.staff.heal(id, int(plan["healTarget"]), plan["healItem"])
	else:
		result = _shell.battle.support.wait_unit(id)
	if not result["ok"]:
		await _automatic_error(result)
		return false
	await present_action_visuals(result)
	if target_id >= 0:
		await _shell.get_tree().create_timer(6.0 * tick_seconds).timeout
	return true


func _run_automatic_map_attack(id: int, plan: Dictionary, tick_seconds: float) -> bool:
	var preview: Dictionary = _shell.battle.combat.map_preview(
		id, plan["mapItem"], int(plan["mapPrimary"])
	)
	if not preview["ok"]:
		await _automatic_error(preview)
		return false
	var loaded: Dictionary = _shell.map_presenter.preload_map_effect(preview)
	if not loaded["ok"]:
		await _automatic_error(loaded)
		return false
	var targets: Array = []
	for tid: Variant in preview["targetIds"]:
		targets.append(_shell.battle.unit(int(tid)))
	_shell.map.set_action_field(preview["rangeCells"], targets, "attack")
	_shell.map.set_affected_cells(preview["affectedCells"])
	_shell.map.action_hint = "敌军施法" if _shell.battle.phase == Enums.Phase.ENEMY else "友军施法"
	await _shell.get_tree().create_timer(10.0 * tick_seconds).timeout
	_shell.map.set_movement_field({})
	var cast: Dictionary = _shell.battle.combat.cast_map(
		id, plan["mapItem"], int(plan["mapPrimary"])
	)
	if not cast["ok"]:
		await _automatic_error(cast)
		return false
	await present_action_visuals(cast)
	await _shell.get_tree().create_timer(6.0 * tick_seconds).timeout
	return true


func _present_phase_events(events: Array) -> bool:
	var births_to_bind: Array = []
	var pending_arrivals: Array[int] = []
	for event: Dictionary in events:
		if event["kind"] == "clones":
			births_to_bind.append_array(event["births"])
		for arrival: Dictionary in event.get("births", event.get("arrivals", [])):
			var identity: int = int(arrival["unit"])
			if identity not in pending_arrivals:
				pending_arrivals.append(identity)
	if not births_to_bind.is_empty():
		var rebound: Dictionary = _bind_runtime_units(births_to_bind)
		if not rebound["ok"]:
			await _automatic_error(rebound)
			return false
	for identity: int in pending_arrivals:
		if identity not in _shell.map.presentation_hidden_ids:
			_shell.map.presentation_hidden_ids.append(identity)
	for event: Dictionary in events:
		for arrival: Dictionary in event.get("births", event.get("arrivals", [])):
			pending_arrivals.erase(int(arrival["unit"]))
		if event["kind"] == "withdrawal":
			await _play_withdrawal_event(event)
		elif event["kind"] == "clones":
			if not event["births"].is_empty():
				_shell.map.set_units(_shell.battle.snapshot()["units"])
				await _shell.cutscene_player.play_unit_arrivals(event["births"])
				_shell.map.clear_presentation()
				_shell.map.presentation_hidden_ids.append_array(pending_arrivals)
		elif event["kind"] == "reinforcements":
			await _play_reinforcement_event(event, pending_arrivals)
	return true


func _play_withdrawal_event(event: Dictionary) -> void:
	var units: Array = _shell.battle.snapshot()["units"]
	for index: int in range(units.size()):
		if int(units[index]["id"]) == int(event["unit"]["id"]):
			units[index] = event["unit"].duplicate(true)
			break
	_shell.map.set_units(units)
	if not event.get("sequence", "").is_empty():
		await _shell.cutscene_player.play(_shell.content["story"]["sequences"][event["sequence"]])
	_shell.map.set_units(_shell.battle.snapshot()["units"])


func _play_reinforcement_event(event: Dictionary, pending_arrivals: Array[int]) -> void:
	if event.get("arrivalMode") == "nativeQueue":
		_shell.map.set_units(_shell.battle.snapshot()["units"])
		await _shell.cutscene_player.play_unit_arrivals(event["arrivalQueue"])
		if not event.get("sequence", "").is_empty():
			await _shell.cutscene_player.play(
				_shell.content["story"]["sequences"][event["sequence"]]
			)
		_shell.map.clear_presentation()
		_shell.map.presentation_hidden_ids.append_array(pending_arrivals)
		return
	if event.get("sequence", "").is_empty():
		for arrival: Dictionary in event["arrivals"]:
			_shell.map.presentation_hidden_ids.erase(int(arrival["unit"]))
		_shell.map.set_units(_shell.battle.snapshot()["units"])
		return
	var sequence: Array = _shell.content["story"]["sequences"][event["sequence"]].duplicate(true)
	var arrivals: Dictionary = {}
	for arrival: Dictionary in event["arrivals"]:
		arrivals[int(arrival["unit"])] = arrival
	for step: Dictionary in sequence:
		if step["kind"] != "parallelEntrances":
			continue
		var entrances: Array = []
		for entrance: Dictionary in step["units"]:
			var id: int = int(entrance["unitId"])
			if not arrivals.has(id):
				continue
			var destination: Vector2i = arrivals[id]["to"]
			var origin := Vector2i(int(entrance["from"][0]), int(entrance["from"][1]))
			var previous := Vector2i(int(entrance["to"][0]), int(entrance["to"][1]))
			origin += destination - previous
			entrance["from"] = [origin.x, origin.y]
			entrance["to"] = [destination.x, destination.y]
			entrances.append(entrance)
		step["units"] = entrances
	_shell.map.set_units(_shell.battle.snapshot()["units"])
	await _shell.cutscene_player.play(sequence)
	_shell.map.clear_presentation()
	_shell.map.presentation_hidden_ids.append_array(pending_arrivals)


func _bind_runtime_units(births: Array) -> Dictionary:
	var loaded: Dictionary = ChapterCatalog.load_or_get(_shell.content["entry"]["chapterPath"])
	if not loaded["ok"]:
		return loaded
	var state: Dictionary = _shell.battle.snapshot()
	var projected: Dictionary = loaded["catalog"].reproject(
		_shell.content, state["units"], state.get("cloneState", {}), state.get("summonState", {})
	)
	if not projected["ok"]:
		return projected
	var changed: Array[int] = []
	for birth: Dictionary in births:
		changed.append(int(birth["unit"]))
	var rebound: Dictionary = _shell.map.rebind_units(projected, changed)
	if not rebound["ok"]:
		return rebound
	_shell.content.merge(projected, true)
	_shell.battle.adopt_content(_shell.content)
	_shell.battle_stage_binder.rebind(_shell.content, _shell.battle.battle_map)
	_shell.sync_map_state()
	return {"ok": true}


func _show_phase_banner(phase: int, turn_number: int, text: String) -> void:
	if _shell.phase_banner != null and _shell.phase_banner.has_method("present_phase"):
		_shell.phase_banner.present_phase(phase, turn_number, text)
		await _shell.phase_banner.finished
	else:
		await _shell.get_tree().create_timer(0.55).timeout


func _automatic_error(result: Dictionary) -> void:
	push_error("Automatic action failed: " + str(result))
	await _shell.cutscene_player.show_notice("行动无法继续，已保留上次存档。", "回到标题")
	_shell.show_title()
