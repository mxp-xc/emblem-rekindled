# 战局内部共享上下文（供 gameplay 同层子服务协作）。
# 集中保存单场战局的唯一权威可变状态与共享规则实例，避免各子服务互相循环依赖或暴露内部方法到外部 Facade。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const Statistics = preload("res://gameplay/chapter_statistics.gd")

var chapter_id: String = ""
var battle_id: String = ""
var initial_gold: int = 0
var phase: int = Enums.Phase.PLAYER
var round_number: int = 1
var commander_id: int = -1
var command_policy: int = Enums.CommandPolicy.NONE
var chapter_stats: Dictionary = Statistics.fresh()
var gold: int = 0
var outcome: Dictionary = {}
var share_experience: bool = false
var full_growth: bool = false
var infinite_action: bool = false
var next_action_id: int = 1

var units: Dictionary = {}
var definitions: Dictionary = {}
var required_ids: Array[int] = []
var deployment_bindings: Dictionary = {}
var deployment_order: Array[int] = []
var commander_candidates: Array[int] = []
var routes: Dictionary = {}
var warehouse: Array = []
var events: Dictionary = {}
var pending_move: Dictionary = {}
var campaign: Dictionary = {}
var completion: Dictionary = {}
var automatic_queue: Array[int] = []
var assignments: Dictionary = {}
var location_events: Array = []
var promotion_targets: Dictionary = {}
var promotion_errors: Dictionary = {}
var growth_rates: Dictionary = {}
var stat_caps: Dictionary = {}
var clone_policy: Variant = null
var clone_records: Array = []
var clone_state: Dictionary = {}
var summon_state: Dictionary = {}
var record_content: Dictionary = {}
var alliances: Array = []

var battle_map: RefCounted
var combat_rules: RefCounted
var item_rules: RefCounted
var progression: RefCounted
var resolution: RefCounted
var map_attack: RefCounted
var battle_events: RefCounted
var ai: RefCounted
var clones: RefCounted
var summons: RefCounted
var unit_records: RefCounted
var campaign_rules: RefCounted
var rewards: RefCounted

var _random_source: Callable
var _rng := RandomNumberGenerator.new()


# 初始化上下文随机源；未注入确定性随机源时自动 randomize。
func _init(random_source: Callable = Callable()) -> void:
	_random_source = random_source
	_rng.randomize()


# 在 [0, limit - 1] 范围内抽取均匀随机整数（优先走注入随机源）。
func roll(limit: int) -> int:
	if _random_source.is_valid():
		var value: int = int(_random_source.call(limit))
		assert(
			value >= 0 and value < limit,
			"Random source must return a value inside its requested range"
		)
		return value
	return _rng.randi_range(0, limit - 1)


# 校验注入随机源是否存在（用于需要检测非法随机返回值的访村/宝箱校验路径）。
func raw_random_draw(limit: int) -> Variant:
	if _random_source.is_valid():
		return _random_source.call(limit)
	return _rng.randi_range(0, limit - 1)


# 判断单位当前是否在场且存活。
func alive(actor: Dictionary) -> bool:
	return actor["visible"] and int(actor["hp"]) > 0


# 判断单位当前是否可于本阶段执行操作。
func can_act(id: int) -> bool:
	return (
		outcome.is_empty()
		and units.has(id)
		and alive(units[id])
		and int(units[id]["faction"]) == phase
		and int(units[id]["action"]) == Enums.ActionState.READY
	)


# 统一的单位行动前置门禁错误码查询；允许行动时返回空字符串。
func action_error(id: int) -> String:
	if not can_act(id):
		return "UNIT_NOT_READY"
	if not pending_move.is_empty() and int(pending_move["id"]) != id:
		return "ACTION_PENDING"
	return ""


# 返回当前在场且存活的指挥官单位字典；无有效指挥官时返回空字典。
func commander() -> Dictionary:
	if units.has(commander_id) and alive(units[commander_id]):
		return units[commander_id]
	return {}


# 锁定当前单位的移动落点（交易或部分不可撤销操作后禁止悔步）。
func commit_position(id: int) -> void:
	if pending_move.is_empty():
		pending_move = {"id": id, "origin": Vector2i(int(units[id]["x"]), int(units[id]["y"]))}
	pending_move["committed"] = true


# 分配递增的战局动作流水号。
func take_action_id() -> int:
	var current: int = next_action_id
	next_action_id += 1
	return current


# 返回指定单位完成行动或同阶段复活后的行动状态（开启无限行动时我方不进入待机）。
func acted_state_for(actor: Dictionary) -> int:
	if infinite_action and int(actor["faction"]) == Enums.Faction.PLAYER:
		return Enums.ActionState.READY
	return Enums.ActionState.ACTED


# 结束单位本回合行动、清空暂存移动并检查胜负；
# 先置为 ACTED 以满足依赖待机状态的撤离判定，再按无限行动开关复位。
func finish_unit_action(actor: Dictionary) -> void:
	actor["action"] = Enums.ActionState.ACTED
	pending_move.clear()
	check_outcome()
	if outcome.is_empty() and alive(actor):
		actor["action"] = acted_state_for(actor)


# 在尚无胜负结果时重新评估当前战场胜负条件。
func check_outcome() -> void:
	if outcome.is_empty():
		outcome = battle_events.outcome(units.values(), round_number)


# 按关卡原始部署顺序重排 units 字典键序，保证范围结算与存档序列化顺序确定。
func reorder_units() -> void:
	var ordered: Dictionary = {}
	for identity: int in deployment_order:
		if units.has(identity):
			ordered[identity] = units[identity]
	units = ordered


# 返回当前全部单位的深拷贝数组，用于向表现层提供只读阶段快照。
func units_snapshot() -> Array:
	return units.values().duplicate(true)
