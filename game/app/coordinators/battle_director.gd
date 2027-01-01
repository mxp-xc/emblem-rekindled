# 战局演出与回合流程导演（独立战斗演出、地图退场/传送/地图魔法、AI 自动行动与胜负收尾）。
# 通过强类型 Config 绑定演出控件与宿主窄回调，彻底消除无类型 _shell 引用与跨协调器直连。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const BattleStageBinder = preload("res://app/catalog/battle_stage_binder.gd")
const ChapterCatalog = preload("res://app/catalog/chapter_catalog.gd")
const BattleSession = preload("res://gameplay/battle_session.gd")
const ActionFeedback = preload("res://features/battle/action_feedback.gd")
const BattleSceneView = preload("res://features/battle/battle_scene_view.gd")
const MapPresentationDirector = preload("res://features/battle/map_presentation_director.gd")
const CutscenePlayer = preload("res://features/dialogue/cutscene_player.gd")
const GameMenu = preload("res://features/menus/game_menu.gd")
const ItemActions = preload("res://features/tactical_map/item_actions.gd")
const MapHud = preload("res://features/tactical_map/map_hud.gd")
const TacticalMap = preload("res://features/tactical_map/tactical_map.gd")
const UnitMenu = preload("res://features/tactical_map/unit_menu.gd")
const PhaseBanner = preload("res://ui/feedback/phase_banner.gd")


# 战局演出导演强类型装配配置。
class Config:
	var host: Control
	var map: TacticalMap
	var map_hud: MapHud
	var menu_button: Button
	var unit_panel: UnitMenu
	var item_actions: ItemActions
	var cutscene_player: CutscenePlayer
	var battle_view: BattleSceneView
	var action_feedback: ActionFeedback
	var map_presenter: MapPresentationDirector
	var phase_banner: PhaseBanner
	var menu_layer: GameMenu
	var stage_binder: BattleStageBinder
	# () -> bool：宿主是否处于忙碌锁态
	var is_busy: Callable
	# (locked: bool, reset_selection: bool = false) -> void：统一锁定/解锁战场交互
	var set_battlefield_locked: Callable
	# (kind: String) -> void：切换背景音乐曲目
	var change_music: Callable
	# () -> void：将最新地图瓦片状态同步至 TacticalMap 与 MapHud
	var sync_map_state: Callable
	# () -> void：刷新底层地图遮挡状态
	var sync_map_occlusion: Callable
	# async (completed: Dictionary, encounter: bool) -> void：胜利结算切换至世界图（须 await）
	var on_victory_completed: Callable
	# () -> void：切回标题页
	var show_title: Callable
	# () -> float：返回当前关卡逻辑帧时长（秒）
	var get_tick_seconds: Callable


var _cfg: Config
var _content: Dictionary = {}
var _battle: BattleSession


# 绑定强类型战局演出装配配置。
func _init(cfg: Config) -> void:
	_cfg = cfg


# 换关或读档时重绑最新只读关卡内容与战局聚合根。
func rebind(next_content: Dictionary, next_battle: BattleSession) -> void:
	_content = next_content
	_battle = next_battle


# 播放关卡开场剧情并在需要时完成初始指挥官配置。
func play_opening() -> bool:
	await _cfg.cutscene_player.play(
		_content["story"]["sequences"]["opening"], _battle.command_configuration()
	)
	if _content["story"].get("commanderMode", "selection") != "none":
		if not await _commit_opening_commander():
			return false
	_battle.complete_event("opening")
	return true


# 播放玩家任意提交行动（攻击/法杖/使用/开箱/访村/待机）的完整演出并检查胜负。
func present_player_action(result: Dictionary) -> void:
	if not result["ok"]:
		return
	_cfg.set_battlefield_locked.call(true, false)
	_cfg.unit_panel.hide()
	_cfg.item_actions.hide()
	_cfg.map.set_movement_field({})
	if result.has("locationEvent"):
		for arrival: Dictionary in result["locationEvent"]["arrivals"]:
			_cfg.map.presentation_hidden_ids.append(int(arrival["unit"]))
	_cfg.sync_map_state.call()
	if result.get("kind") != "summon":
		_cfg.map.set_units(_battle.snapshot()["units"])
	await present_action_visuals(result)
	_cfg.set_battlefield_locked.call(false, false)
	_cfg.menu_button.show()
	if not _battle.outcome.is_empty():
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
			var played: Dictionary = await _cfg.map_presenter.play_map_attack(
				result, result.get("finalUnits", _battle.snapshot()["units"])
			)
			if not played["ok"]:
				push_error(played["error"])
				await _cfg.cutscene_player.show_notice("法术演出无法播放，结算结果已保留。", "继续")
		"teleport":
			var played: Dictionary = await _cfg.map_presenter.play_teleport(result)
			if not played["ok"]:
				push_error(played["error"])
				await _cfg.cutscene_player.show_notice("传送演出无法播放，结算结果已保留。", "继续")
	await _play_revivals(result.get("revivals", []))
	if not await _rebind_promotions(result):
		return
	if await _cfg.action_feedback.play(
		result,
		_battle.snapshot()["units"],
		_battle.event_completed("level_tutorial"),
		_battle.phase == Enums.Phase.PLAYER
	):
		_battle.complete_event("level_tutorial")
	_cfg.map.set_units(_battle.snapshot()["units"])
	if not _cfg.map_hud.actor.is_empty():
		var actor: Dictionary = _battle.unit(int(_cfg.map_hud.actor["id"]))
		if not actor.is_empty():
			_cfg.map_hud.present(Vector2i(int(actor["x"]), int(actor["y"])), actor)


# 结束当前玩家阶段，依次驱动友军/敌军自动行动阶段、回合事件与下一玩家回合切入。
func end_turn() -> void:
	if bool(_cfg.is_busy.call()):
		return
	var advanced: Dictionary = _battle.turns.end_phase()
	if not advanced["ok"]:
		_cfg.menu_layer.set_notice("请先完成或取消当前行动。")
		return
	_cfg.set_battlefield_locked.call(true, true)
	_cfg.menu_layer.hide()
	_cfg.unit_panel.hide()
	_cfg.map.set_movement_field({})
	if not await _present_phase_events(advanced["events"]):
		return
	var tick_seconds: float = float(_cfg.get_tick_seconds.call())
	while _battle.phase != Enums.Phase.PLAYER and _battle.outcome.is_empty():
		var banner_title: String = "友军行动" if _battle.phase == Enums.Phase.ALLY else "敌军行动"
		await _show_phase_banner(_battle.phase, 0, banner_title)
		while _battle.turns.automatic_actor() >= 0 and _battle.outcome.is_empty():
			if not await _run_single_automatic_turn(tick_seconds):
				return
		if not _battle.outcome.is_empty():
			break
		advanced = _battle.turns.end_phase()
		if not advanced["ok"]:
			await _automatic_error(advanced)
			return
		if not await _present_phase_events(advanced["events"]):
			return
	if not _battle.outcome.is_empty():
		await finish_outcome()
		return
	await _show_phase_banner(Enums.Phase.PLAYER, _battle.round_number, "我方阶段")
	_cfg.set_battlefield_locked.call(false, false)
	_cfg.menu_button.show()
	_cfg.map.selected = Vector2i(-1, -1)
	_cfg.map.set_units(_battle.snapshot()["units"])
	var hero_id: int = _cfg.map.focus_hero(false)
	var hero: Dictionary = _battle.unit(hero_id)
	if not hero.is_empty():
		_cfg.map_hud.present(Vector2i(int(hero["x"]), int(hero["y"])), hero)


# 结算战局胜负：播放胜利/败北剧情、提交胜利进度并移交 AppShell 完成世界或标题切换。
func finish_outcome() -> void:
	_cfg.set_battlefield_locked.call(true, false)
	_cfg.unit_panel.hide()
	_cfg.menu_layer.hide()
	_cfg.map.set_movement_field({})
	_cfg.map.set_units(_battle.snapshot()["units"])
	_cfg.map_hud.hide()
	_cfg.menu_button.hide()
	if _battle.outcome.get("kind") != "victory":
		await _cfg.cutscene_player.play(_content["story"]["sequences"]["defeat"])
		_cfg.show_title.call()
		return
	await _cfg.cutscene_player.play(_content["story"]["sequences"]["victory"])
	var routes: Array = _content["story"]["routeChoices"]
	var route: int
	if routes.is_empty():
		route = int(_battle.snapshot()["campaign"]["route"])
	else:
		route = (
			int(routes[0]["routeIndex"])
			if routes.size() == 1
			else _cfg.cutscene_player.selected_route
		)
	var completed: Dictionary = _battle.turns.complete_victory(route)
	if not completed["ok"]:
		push_error(completed["error"])
		await _cfg.cutscene_player.show_notice("关卡结算失败，原存档已保留。", "回到标题")
		_cfg.show_title.call()
		return
	var encounter: bool = _content["story"].get("encounter", false) == true
	await _cfg.on_victory_completed.call(completed, encounter)


func _commit_opening_commander() -> bool:
	while true:
		var configured: Dictionary = _battle.configure_commander(
			_cfg.cutscene_player.selected_commander,
			bool(_cfg.cutscene_player.selected_policy & Enums.CommandPolicy.FOLLOW),
			bool(_cfg.cutscene_player.selected_policy & Enums.CommandPolicy.DEFEND)
		)
		if configured["ok"]:
			return true
		push_warning("Commander setup rejected: " + str(configured["error"]))
		var configuration: Dictionary = _battle.command_configuration()
		if configuration["candidates"].is_empty():
			await _cfg.cutscene_player.show_notice("当前没有可用指挥官，原进度已保留。", "回到标题")
			_cfg.show_title.call()
			return false
		await _cfg.cutscene_player.show_notice("当前选择无法配置，请重新选择指挥官。", "重新配置")
		var selected: Dictionary = await _cfg.cutscene_player.choose_commander(configuration)
		if not selected["ok"]:
			_cfg.show_title.call()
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
		await _cfg.cutscene_player.play([{"kind": "focus", "cell": [focus.x, focus.y]}])
	else:
		await _cfg.cutscene_player.play(
			[{"kind": "parallelEntrances", "focus": [focus.x, focus.y], "units": entrances}]
		)
	_cfg.map.clear_presentation()
	if not event["sequence"].is_empty():
		await _cfg.cutscene_player.play(_content["story"]["sequences"][event["sequence"]])


func _play_summon(result: Dictionary) -> bool:
	var rebound: Dictionary = _bind_runtime_units(result["births"])
	if not rebound["ok"]:
		await _automatic_error(rebound)
		return false
	for birth: Dictionary in result["births"]:
		_cfg.map.presentation_hidden_ids.append(int(birth["unit"]))
	_cfg.map.set_units(_battle.snapshot()["units"])
	await _cfg.action_feedback.play(
		{"kind": "summon_notice", "actor": result["actor"]},
		_battle.snapshot()["units"],
		true,
		_battle.phase == Enums.Phase.PLAYER
	)
	for birth: Dictionary in result["births"]:
		var identity: int = int(birth["unit"])
		_cfg.map.presentation_positions[identity] = Vector2(birth["from"])
		_cfg.map.presentation_hidden_ids.erase(identity)
		_cfg.map.queue_redraw()
		await _cfg.map.play_move(identity, [birth["from"], birth["to"]])
		_cfg.map.presentation_positions.erase(identity)
	_cfg.map.clear_presentation()
	return true


func _play_combat(result: Dictionary) -> void:
	for retirement: Dictionary in result.get("retirements", []):
		for arrival: Dictionary in retirement.get("arrivalQueue", []):
			var identity: int = int(arrival["unit"])
			if arrival["revealed"] and identity not in _cfg.map.presentation_hidden_ids:
				_cfg.map.presentation_hidden_ids.append(identity)
	if not result.get("storyBefore", []).is_empty():
		_cfg.map.set_units(result.get("preCombatUnits", _battle.snapshot()["units"]))
		for sequence: String in result["storyBefore"]:
			await _cfg.cutscene_player.play(_content["story"]["sequences"][sequence])
		_cfg.map.set_units(result.get("finalUnits", _battle.snapshot()["units"]))
	_cfg.change_music.call("battleMusic")
	var played: Dictionary = await _cfg.battle_view.play(result)
	_cfg.change_music.call("music")
	_cfg.sync_map_occlusion.call()
	if not played["ok"]:
		push_error(played["error"])
		await _cfg.cutscene_player.show_notice("战斗演出无法播放，结算结果已保留。", "继续")
	await _present_retirements(result.get("retirements", []), result.get("preRetirementUnits", []))


func _present_retirements(retirements: Array, pre_retirement_units: Array) -> void:
	if retirements.is_empty():
		return
	var displayed: Array = (
		pre_retirement_units.duplicate(true)
		if not pre_retirement_units.is_empty()
		else _battle.snapshot()["units"]
	)
	for retirement: Dictionary in retirements:
		for actor: Dictionary in displayed:
			if int(actor["id"]) == int(retirement["unitId"]):
				actor["visible"] = true
				actor["flags"] = int(actor["flags"]) & ~Enums.UnitFlag.HIDDEN
	_cfg.map.set_units(displayed)
	for retirement: Dictionary in retirements:
		for sequence: String in retirement["beforeRetirement"]:
			await _cfg.cutscene_player.play(_content["story"]["sequences"][sequence])
		await _cfg.cutscene_player.play([{"kind": "focus", "unitId": retirement["unitId"]}])
		var played: Dictionary = await _cfg.map_presenter.play_retirement(
			_battle.unit(int(retirement["unitId"]))
		)
		if not played["ok"]:
			push_error(played["error"])
			await _cfg.cutscene_player.show_notice("退场演出无法播放，结算结果已保留。", "继续")
		await _cfg.cutscene_player.play_unit_arrivals(retirement.get("arrivalQueue", []))
		for sequence: String in retirement["afterRetirement"]:
			await _cfg.cutscene_player.play(_content["story"]["sequences"][sequence])
	_cfg.map.set_units(_battle.snapshot()["units"])


func _play_revivals(revivals: Array) -> void:
	if revivals.is_empty():
		return
	var knocked_down: Array = _battle.snapshot()["units"]
	for revival: Dictionary in revivals:
		for actor: Dictionary in knocked_down:
			if int(actor["id"]) == int(revival["unit"]):
				actor["hp"] = int(revival["hpBefore"])
	_cfg.map.set_units(knocked_down)
	for revival: Dictionary in revivals:
		await _cfg.cutscene_player.play([{"kind": "focus", "unitId": revival["unit"]}])
		var played: Dictionary = await _cfg.map_presenter.play_revival(
			_battle.unit(int(revival["unit"])), revival
		)
		if not played["ok"]:
			push_error(played["error"])
			await _cfg.cutscene_player.show_notice("复活演出无法播放，结算结果已保留。", "继续")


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
	var id: int = _battle.turns.automatic_actor()
	var actor: Dictionary = _battle.unit(id)
	_cfg.map.selected = Vector2i(int(actor["x"]), int(actor["y"]))
	_cfg.map.view.focus_cell(_cfg.map.selected)
	_cfg.map_hud.present(_cfg.map.selected, actor)
	await _cfg.host.get_tree().create_timer(2.0 * tick_seconds).timeout
	_cfg.map.set_movement_field(
		_battle.movement_field(id), "enemy" if _battle.phase == Enums.Phase.ENEMY else "move"
	)
	await _cfg.host.get_tree().create_timer(4.0 * tick_seconds).timeout
	var began: Dictionary = _battle.turns.begin_automatic_action(id)
	if not began["ok"]:
		await _automatic_error(began)
		return false
	_cfg.map.set_units(_battle.snapshot()["units"])
	_cfg.map.presentation_positions[id] = Vector2(began["path"][0])
	_cfg.map.selected = began["path"][-1]
	_cfg.map.preview_route(began["path"])
	await _cfg.host.get_tree().create_timer(4.0 * tick_seconds).timeout
	await _cfg.map.play_move(id, began["path"])
	_cfg.map.presentation_positions.erase(id)
	_cfg.map.set_movement_field({})
	var plan: Dictionary = began["plan"]
	if plan.get("actionMode") == "map_attack":
		return await _run_automatic_map_attack(id, plan, tick_seconds)
	var target_id: int = int(plan["attackTarget"])
	if target_id < 0:
		target_id = int(plan["healTarget"])
	if target_id >= 0:
		var target: Dictionary = _battle.unit(target_id)
		var healing: bool = int(plan["healTarget"]) >= 0
		_cfg.map.set_action_field(
			_battle.staff.field(id, plan["healItem"]) if healing else _battle.combat.field(id),
			[target],
			"heal" if healing else "attack"
		)
		_cfg.map.action_hint = (
			"友军治疗" if healing else ("敌军攻击" if _battle.phase == Enums.Phase.ENEMY else "友军攻击")
		)
		_cfg.map.selected = Vector2i(int(target["x"]), int(target["y"]))
		_cfg.map.view.focus_cell(_cfg.map.selected)
		await _cfg.host.get_tree().create_timer(10.0 * tick_seconds).timeout
	_cfg.map.set_movement_field({})
	var result: Dictionary
	if int(plan["attackTarget"]) >= 0:
		result = _battle.combat.attack(id, int(plan["attackTarget"]))
	elif plan.get("actionMode") == "summon":
		result = _battle.staff.summon(id, plan["summonItem"])
	elif int(plan["healTarget"]) >= 0:
		result = _battle.staff.heal(id, int(plan["healTarget"]), plan["healItem"])
	else:
		result = _battle.support.wait_unit(id)
	if not result["ok"]:
		await _automatic_error(result)
		return false
	await present_action_visuals(result)
	if target_id >= 0:
		await _cfg.host.get_tree().create_timer(6.0 * tick_seconds).timeout
	return true


func _run_automatic_map_attack(id: int, plan: Dictionary, tick_seconds: float) -> bool:
	var preview: Dictionary = _battle.combat.map_preview(
		id, plan["mapItem"], int(plan["mapPrimary"])
	)
	if not preview["ok"]:
		await _automatic_error(preview)
		return false
	var loaded: Dictionary = _cfg.map_presenter.preload_map_effect(preview)
	if not loaded["ok"]:
		await _automatic_error(loaded)
		return false
	var targets: Array = []
	for tid: Variant in preview["targetIds"]:
		targets.append(_battle.unit(int(tid)))
	_cfg.map.set_action_field(preview["rangeCells"], targets, "attack")
	_cfg.map.set_affected_cells(preview["affectedCells"])
	_cfg.map.action_hint = "敌军施法" if _battle.phase == Enums.Phase.ENEMY else "友军施法"
	await _cfg.host.get_tree().create_timer(10.0 * tick_seconds).timeout
	_cfg.map.set_movement_field({})
	var cast: Dictionary = _battle.combat.cast_map(id, plan["mapItem"], int(plan["mapPrimary"]))
	if not cast["ok"]:
		await _automatic_error(cast)
		return false
	await present_action_visuals(cast)
	await _cfg.host.get_tree().create_timer(6.0 * tick_seconds).timeout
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
		if identity not in _cfg.map.presentation_hidden_ids:
			_cfg.map.presentation_hidden_ids.append(identity)
	for event: Dictionary in events:
		for arrival: Dictionary in event.get("births", event.get("arrivals", [])):
			pending_arrivals.erase(int(arrival["unit"]))
		if event["kind"] == "withdrawal":
			await _play_withdrawal_event(event)
		elif event["kind"] == "clones":
			if not event["births"].is_empty():
				_cfg.map.set_units(_battle.snapshot()["units"])
				await _cfg.cutscene_player.play_unit_arrivals(event["births"])
				_cfg.map.clear_presentation()
				_cfg.map.presentation_hidden_ids.append_array(pending_arrivals)
		elif event["kind"] == "reinforcements":
			await _play_reinforcement_event(event, pending_arrivals)
	return true


func _play_withdrawal_event(event: Dictionary) -> void:
	var units: Array = _battle.snapshot()["units"]
	for index: int in range(units.size()):
		if int(units[index]["id"]) == int(event["unit"]["id"]):
			units[index] = event["unit"].duplicate(true)
			break
	_cfg.map.set_units(units)
	if not event.get("sequence", "").is_empty():
		await _cfg.cutscene_player.play(_content["story"]["sequences"][event["sequence"]])
	_cfg.map.set_units(_battle.snapshot()["units"])


func _play_reinforcement_event(event: Dictionary, pending_arrivals: Array[int]) -> void:
	if event.get("arrivalMode") == "nativeQueue":
		_cfg.map.set_units(_battle.snapshot()["units"])
		await _cfg.cutscene_player.play_unit_arrivals(event["arrivalQueue"])
		if not event.get("sequence", "").is_empty():
			await _cfg.cutscene_player.play(_content["story"]["sequences"][event["sequence"]])
		_cfg.map.clear_presentation()
		_cfg.map.presentation_hidden_ids.append_array(pending_arrivals)
		return
	if event.get("sequence", "").is_empty():
		for arrival: Dictionary in event["arrivals"]:
			_cfg.map.presentation_hidden_ids.erase(int(arrival["unit"]))
		_cfg.map.set_units(_battle.snapshot()["units"])
		return
	var sequence: Array = _content["story"]["sequences"][event["sequence"]].duplicate(true)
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
	_cfg.map.set_units(_battle.snapshot()["units"])
	await _cfg.cutscene_player.play(sequence)
	_cfg.map.clear_presentation()
	_cfg.map.presentation_hidden_ids.append_array(pending_arrivals)


func _bind_runtime_units(births: Array) -> Dictionary:
	var loaded: Dictionary = ChapterCatalog.load_or_get(_content["entry"]["chapterPath"])
	if not loaded["ok"]:
		return loaded
	var state: Dictionary = _battle.snapshot()
	var projected: Dictionary = loaded["catalog"].reproject(
		_content, state["units"], state.get("cloneState", {}), state.get("summonState", {})
	)
	if not projected["ok"]:
		return projected
	var changed: Array[int] = []
	for birth: Dictionary in births:
		changed.append(int(birth["unit"]))
	var rebound: Dictionary = _cfg.map.rebind_units(projected, changed)
	if not rebound["ok"]:
		return rebound
	_content.merge(projected, true)
	_battle.adopt_content(_content)
	_cfg.stage_binder.rebind(_content, _battle.battle_map)
	_cfg.sync_map_state.call()
	return {"ok": true}


func _show_phase_banner(phase: int, turn_number: int, text: String) -> void:
	if _cfg.phase_banner != null and _cfg.phase_banner.has_method("present_phase"):
		_cfg.phase_banner.present_phase(phase, turn_number, text)
		await _cfg.phase_banner.finished
	else:
		await _cfg.host.get_tree().create_timer(0.55).timeout


func _automatic_error(result: Dictionary) -> void:
	push_error("Automatic action failed: " + str(result))
	await _cfg.cutscene_player.show_notice("行动无法继续，已保留上次存档。", "回到标题")
	_cfg.show_title.call()
