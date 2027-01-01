# 战局领域聚合根与公开命令/查询门面（替代原 2036 行 battle_state.gd）。
# 将战斗（combat）、法杖（staff）、后勤交互（support）与回合流转（turns）委托给高内聚子服务，
# 自身负责生命周期、快照存取、移动寻路与指挥官配置，零 gdlint 豁免。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const BattleContext = preload("res://gameplay/battle_context.gd")
const BattleMap = preload("res://gameplay/battle_map.gd")
const Pathfinder = preload("res://gameplay/pathfinder.gd")
const CombatRules = preload("res://gameplay/combat_rules.gd")
const CombatResolution = preload("res://gameplay/combat_resolution.gd")
const ItemRules = preload("res://gameplay/item_and_staff_rules.gd")
const Progression = preload("res://gameplay/unit_progression.gd")
const MapAttack = preload("res://gameplay/map_attack.gd")
const BattleEvents = preload("res://gameplay/battle_events.gd")
const TacticalAI = preload("res://gameplay/tactical_ai.gd")
const Clones = preload("res://gameplay/battle_clones.gd")
const Summons = preload("res://gameplay/battle_summons.gd")
const Spawner = preload("res://gameplay/battle_spawner.gd")
const UnitRecord = preload("res://gameplay/unit_record.gd")
const CampaignRules = preload("res://gameplay/campaign_rules.gd")
const Rewards = preload("res://gameplay/battle_rewards.gd")
const SnapshotCodec = preload("res://gameplay/battle_snapshot_codec.gd")
const CombatActions = preload("res://gameplay/battle_combat_actions.gd")
const StaffActions = preload("res://gameplay/battle_staff_actions.gd")
const SupportActions = preload("res://gameplay/battle_support_actions.gd")
const TurnFlow = preload("res://gameplay/battle_turn_flow.gd")

const MAX_GOLD: int = Constants.MAX_GOLD

var combat: RefCounted
var staff: RefCounted
var support: RefCounted
var turns: RefCounted

var phase: int:
	get:
		return _ctx.phase

var round_number: int:
	get:
		return _ctx.round_number

var commander_id: int:
	get:
		return _ctx.commander_id

var command_policy: int:
	get:
		return _ctx.command_policy

var chapter_stats: Dictionary:
	get:
		return _ctx.chapter_stats

var gold: int:
	get:
		return _ctx.gold

var outcome: Dictionary:
	get:
		return _ctx.outcome

var battle_id: String:
	get:
		return _ctx.battle_id

var chapter_id: String:
	get:
		return _ctx.chapter_id

var share_experience: bool:
	get:
		return _ctx.share_experience
	set(value):
		_ctx.share_experience = value

var full_growth: bool:
	get:
		return _ctx.full_growth
	set(value):
		_ctx.full_growth = value

var infinite_action: bool:
	get:
		return _ctx.infinite_action
	set(value):
		_ctx.infinite_action = value
		if value and can_save():
			turns.restore_actions_with_assistance()

var battle_map: RefCounted:
	get:
		return _ctx.battle_map

var _ctx: RefCounted


# 根据关卡投影内容初始化唯一权威 BattleMap、各领域规则服务及初始在场单位。
func _init(
	content: Dictionary,
	random_source: Callable = Callable(),
	initialize: bool = true,
	initialization_context: Variant = null
) -> void:
	_ctx = BattleContext.new(random_source)
	_ctx.chapter_id = content["entry"]["id"]
	_ctx.battle_id = content["entry"]["battleId"]
	for step: Dictionary in content["story"]["sequences"]["opening"]:
		if step["kind"] == "commanderSetup":
			_ctx.commander_id = int(step["defaultCommanderId"])
			break
	_ctx.initial_gold = int(content["rules"]["initialGold"])
	_ctx.gold = _ctx.initial_gold
	_ctx.alliances = content["rules"]["alliances"].duplicate()
	_ctx.battle_map = BattleMap.new(content["map"], content["rules"])
	_ctx.combat_rules = CombatRules.new(content["rules"], _ctx.battle_map)
	_ctx.progression = Progression.new(content["rules"])
	_ctx.item_rules = ItemRules.new(_ctx.combat_rules, _ctx.roll, _ctx.progression)
	_ctx.resolution = CombatResolution.new(_ctx.combat_rules, _ctx.item_rules, _ctx.roll)
	_ctx.clone_policy = content["story"].get("periodicClones")
	_ctx.clone_records = content.get("deployments", [])
	_ctx.summon_state = content.get("context", {}).get("summonState", {}).duplicate(true)
	if _ctx.clone_policy != null:
		_ctx.clone_state = (
			content
			. get("context", {})
			. get("cloneState", {"nextGeneration": 1, "bindings": []})
			. duplicate(true)
		)
	_ctx.stat_caps = content["rules"]["statCaps"].duplicate(true)
	for row: Dictionary in content["rules"]["growthRates"]:
		_ctx.growth_rates[int(row["id"])] = row.duplicate(true)
	_ctx.rewards = Rewards.new(_ctx)
	combat = CombatActions.new(_ctx)
	staff = StaffActions.new(_ctx)
	support = SupportActions.new(_ctx)
	turns = TurnFlow.new(_ctx, self)
	_bind_content(content)
	if initialize:
		var initial: Dictionary = (
			Spawner
			. new(content, _ctx.combat_rules, _ctx.item_rules, _ctx.roll, initialization_context)
			. create()
		)
		_ctx.units = initial["units"]
		_ctx.definitions = initial["definitions"]
		_ctx.required_ids = initial["requiredIds"]
		_ctx.deployment_bindings = initial["bindings"]
	_ctx.reorder_units()
	refresh_records()


# 在可选部署落地后重新绑定衍生内容（不重置状态、不触发随机抽取）。
func adopt_content(content: Dictionary) -> void:
	_bind_content(content)
	refresh_records()


# 同步单位蓝图与战役记录校验器（召唤或克隆新增动态蓝图后由子服务调用）。
func refresh_records() -> void:
	_ctx.record_content["units"] = _ctx.definitions.values()
	_ctx.unit_records = UnitRecord.new(_ctx.record_content, _ctx.combat_rules)
	_ctx.campaign_rules = CampaignRules.new(
		_ctx.record_content, _ctx.unit_records, Constants.MAX_GOLD, _ctx.combat_rules
	)


# 按单位 ID 查询单个单位的只读深拷贝；不存在返回空字典。
func unit(id: int) -> Dictionary:
	return _ctx.units.get(id, {}).duplicate(true)


# 返回按原始部署顺序排列的全部单位快照列表。
func units() -> Array:
	return _ctx.units_snapshot()


# 查询单位在默认装备或试装指定武器下的完整属性与战斗面板数据。
func unit_information(id: int, instance_id: String = "") -> Dictionary:
	var actor: Dictionary = _ctx.units.get(id, {}).duplicate(true)
	if actor.is_empty():
		return {}
	if not instance_id.is_empty() and not _ctx.item_rules.equip(actor, instance_id)["ok"]:
		return {}
	return _ctx.combat_rules.information(actor, _ctx.commander())


# 导出可持久化的完整战局快照字典。
func snapshot() -> Dictionary:
	return SnapshotCodec.encode(_ctx)


# 依据上一关或世界进度初始化本场战局的正式队伍、仓库、金钱与战役上下文。
func begin_from_progress(progress: Dictionary) -> Dictionary:
	if not _ctx.campaign.is_empty():
		return SchemaChecks.failure("CAMPAIGN_ALREADY_ENTERED")
	var prepared: Dictionary = _ctx.campaign_rules.prepare(progress, _ctx.units)
	if not prepared["ok"]:
		return prepared
	_ctx.units = prepared["units"]
	_ctx.warehouse = prepared["warehouse"]
	_ctx.gold = int(prepared["gold"])
	_ctx.campaign = prepared["campaign"]
	_ctx.events = prepared["events"]
	_ctx.chapter_stats = prepared["chapterStats"]
	_ctx.commander_id = int(prepared.get("commander", _ctx.commander_id))
	_ctx.command_policy = int(prepared.get("commandPolicy", _ctx.command_policy))
	return {"ok": true}


# 判断当前战局是否处于允许保存的稳定玩家阶段。
func can_save() -> bool:
	return (
		_ctx.phase == Enums.Phase.PLAYER
		and _ctx.pending_move.is_empty()
		and _ctx.outcome.is_empty()
		and _ctx.campaign_rules.valid_context(_ctx.campaign)
	)


# 查询或标记战局内已触发的事件键（如 opening / location:* / level_tutorial）。
func event_completed(event_id: String) -> bool:
	return bool(_ctx.events.get(event_id, false))


# 标记指定战局事件为已完成。
func complete_event(event_id: String) -> void:
	_ctx.events[event_id] = true


# 严格校验并从战局快照恢复完整战场状态（原地重置共享 BattleMap 并重放已开宝箱）。
func restore_snapshot(state: Dictionary) -> Dictionary:
	return SnapshotCodec.restore(_ctx, state)


# 导出当前瓦片地图状态副本（含已开宝箱更新后的 tiles 网格），供表现层渲染。
func map_state() -> Dictionary:
	return {"map": _ctx.battle_map.export_state()}


# 列出当前单位在操作菜单中可用的全部动作键。
func actions_for(id: int) -> Array[String]:
	if not _ctx.action_error(id).is_empty():
		return []
	var actions: Array[String] = ["wait"]
	var actor: Dictionary = _ctx.units[id]
	var cell := Vector2i(int(actor["x"]), int(actor["y"]))
	if _ctx.phase == Enums.Phase.PLAYER:
		if not _ctx.battle_map.pending_location_at(cell, "chest", _ctx.events).is_empty():
			actions.push_front("open_chest")
		if not _ctx.battle_map.pending_location_at(cell, "visit", _ctx.events).is_empty():
			actions.push_front("visit_location")
	if _ctx.pending_move.is_empty():
		actions.push_front("move")
	elif not movement_committed(id):
		actions.append("cancel_move")
	for held: Dictionary in actor["inventory"]:
		if not staff.targets(id, held["id"]).is_empty() or staff.can_summon(id, held["id"]):
			actions.append("heal")
			break
	if not support.trade_targets(id).is_empty():
		actions.append("trade")
	if not combat.weapons(id).is_empty():
		actions.append("attack")
	if not support.item_options(id).is_empty():
		actions.append("inventory")
	return actions


# 计算指定单位的可移动范围高亮字典（{Vector2i: remaining_budget}）。
func movement_field(id: int) -> Dictionary:
	if not _ctx.units.has(id) or not _ctx.alive(_ctx.units[id]):
		return {}
	return (
		Pathfinder
		. compute_reach(_ctx.units[id], _ctx.battle_map, _ctx.units.values(), _ctx.alliances)["remaining"]
	)


# 预览单位移动到目标格子的最短路径与移动力消耗（无副作用）。
func preview_move(id: int, destination: Vector2i) -> Dictionary:
	if not _ctx.can_act(id):
		return SchemaChecks.failure("UNIT_NOT_READY")
	var occupant: Dictionary = BattleMap.unit_at(_ctx.units.values(), destination)
	if not occupant.is_empty() and int(occupant["id"]) != id:
		return SchemaChecks.failure("DESTINATION_OCCUPIED")
	var actor: Dictionary = _ctx.units[id]
	var reach: Dictionary = Pathfinder.compute_reach(
		actor, _ctx.battle_map, _ctx.units.values(), _ctx.alliances
	)
	if not reach["cost"].has(destination):
		return SchemaChecks.failure("OUT_OF_RANGE")
	var origin := Vector2i(int(actor["x"]), int(actor["y"]))
	var path: Array[Vector2i] = Pathfinder.reconstruct_path(reach, origin, destination)
	if path.is_empty():
		return SchemaChecks.failure("NO_PATH")
	return {"ok": true, "path": path, "cost": int(reach["cost"][destination])}


# 暂存移动单位至目标格子（在执行后续提交动作前允许 cancel_move 悔步）。
func move_unit(id: int, destination: Vector2i) -> Dictionary:
	if not _ctx.pending_move.is_empty():
		return SchemaChecks.failure("ACTION_PENDING")
	var preview: Dictionary = preview_move(id, destination)
	if not preview["ok"]:
		return preview
	var actor: Dictionary = _ctx.units[id]
	_ctx.pending_move = {"id": id, "origin": Vector2i(int(actor["x"]), int(actor["y"]))}
	actor["x"] = destination.x
	actor["y"] = destination.y
	return {"ok": true, "kind": "move", "unit": id, "path": preview["path"]}


# 撤销未锁定的暂存移动，将单位退回出发格。
func cancel_move() -> Dictionary:
	if _ctx.pending_move.is_empty():
		return SchemaChecks.failure("NO_ACTION_PENDING")
	var id: int = int(_ctx.pending_move["id"])
	if movement_committed(id):
		return SchemaChecks.failure("MOVEMENT_COMMITTED")
	var actor: Dictionary = _ctx.units[id]
	var origin: Vector2i = _ctx.pending_move["origin"]
	actor["x"] = origin.x
	actor["y"] = origin.y
	_ctx.pending_move.clear()
	return {"ok": true, "kind": "cancel", "unit": id}


# 判断指定单位当前暂存移动是否已被交易等操作锁定不可撤销。
func movement_committed(id: int) -> bool:
	return (
		int(_ctx.pending_move.get("id", -1)) == id
		and bool(_ctx.pending_move.get("committed", false))
	)


# 查询当前指挥官配置与全部在场存活的正式候选人。
func command_configuration() -> Dictionary:
	var candidates: Array[Dictionary] = []
	var ids: Array = _ctx.units.keys() if event_completed("opening") else _ctx.commander_candidates
	for id: int in ids:
		var actor: Dictionary = _ctx.units.get(id, {})
		if (
			actor.get("formal", false)
			and int(actor["faction"]) == Enums.Faction.PLAYER
			and _ctx.alive(actor)
		):
			candidates.append({"id": id, "name": actor["name"]})
	return {
		"commander": _ctx.commander_id,
		"policy": _ctx.command_policy,
		"candidates": candidates,
	}


# 修改当前指挥官人选与友军跟随/防守方针。
func configure_commander(id: int, follow: bool, defend: bool) -> Dictionary:
	if (
		not _ctx.outcome.is_empty()
		or _ctx.phase != Enums.Phase.PLAYER
		or not _ctx.pending_move.is_empty()
		or not command_configuration()["candidates"].any(
			func(candidate: Dictionary) -> bool: return int(candidate["id"]) == id
		)
	):
		return SchemaChecks.failure("INVALID_COMMANDER")
	_ctx.commander_id = id
	_ctx.command_policy = (
		(Enums.CommandPolicy.FOLLOW if follow else 0)
		| (Enums.CommandPolicy.DEFEND if defend else 0)
	)
	return {"ok": true}


func _bind_content(content: Dictionary) -> void:
	_ctx.promotion_targets = content.get("promotionTargets", {})
	_ctx.promotion_errors = content.get("promotionErrors", {})
	_ctx.definitions.clear()
	_ctx.required_ids.clear()
	_ctx.map_attack = MapAttack.new(
		_ctx.combat_rules,
		_ctx.item_rules,
		_ctx.resolution,
		_ctx.battle_map,
		_ctx.alliances,
		content.get("mapEffects")
	)
	var optional_ids: Array = content.get("optionalIds", [])
	for definition: Dictionary in content["units"]:
		var identity: int = int(definition["id"])
		_ctx.definitions[identity] = definition.duplicate(true)
		if identity not in optional_ids:
			_ctx.required_ids.append(identity)
	_ctx.deployment_order.clear()
	for identity: Variant in content["unitOrder"]:
		_ctx.deployment_order.append(int(identity))
	_ctx.reorder_units()
	_ctx.commander_candidates.clear()
	for step: Dictionary in content["story"]["sequences"]["opening"]:
		if step["kind"] == "commanderSetup":
			for identity: Variant in step["candidates"]:
				_ctx.commander_candidates.append(int(identity))
			break
	_ctx.routes.clear()
	for route: Dictionary in content["story"]["routeChoices"]:
		_ctx.routes[int(route["routeIndex"])] = route
	_ctx.record_content = content.duplicate()
	_ctx.location_events = content["story"].get("locationEvents", []).duplicate(true)
	_ctx.battle_events = BattleEvents.new(content["story"], _ctx.battle_map)
	# 动机：TacticalAI 直接共享 _ctx.battle_map 与 _ctx.combat_rules，修复开箱后地形陈旧缺陷。
	_ctx.ai = TacticalAI.new(content["rules"], _ctx.battle_map, _ctx.combat_rules)
	_ctx.clones = Clones.new(content, _ctx.combat_rules, _ctx.item_rules, _ctx.roll)
	_ctx.summons = Summons.new(
		content, _ctx.battle_map, _ctx.combat_rules, _ctx.item_rules, _ctx.roll
	)
