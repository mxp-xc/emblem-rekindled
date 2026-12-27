# 独立战斗舞台中的攻防角色运动、受击反馈、HP 步进与地形平台排布计算。
# 全部消费 catalog v2 语义字段（presentationClass / side / originX / floorY 等），
# 公开只读运动状态供特效与防御状态机读取，不访问跨类私有字段。
extends RefCounted

const BOB_OFFSETS: Array[int] = [
	0,
	0,
	0,
	1,
	1,
	1,
	1,
	1,
	1,
	2,
	1,
	1,
	1,
	1,
	1,
	0,
	0,
	0,
	0,
	-1,
	-1,
	-2,
	-2,
	-2,
	-2,
	-2,
	-2,
	-2,
	-2,
	-2,
	-2,
	-2,
	-2,
	-1,
	-1,
	-1
]

const LOGIC_STEP_UNITS: int = 50
const MAGIC_EFFECT_KINDS: Array[int] = [3, 4, 5, 6, 7, 8, 11, 12]

var state: int = 1
var step: int = 0
var frame: int = 0
var position: Vector2i
var position_supported: bool = false
var dodge_started: bool = false
var dodge_ended: bool = false
var impact_started: bool = false
var critical_magic_impact: bool = false
var critical_magic_prehit: bool = false
var critical_magic_jitter: int = 0
var wind_hit_started: bool = false
var wind_critical: bool = false
var special_magic_jitter: int = 0
var critical_preimpact: bool = false
var settled: bool = false
var source_state: int = 1
var source_step: int = 0
var effect_kind: int = -1
var is_miss: bool = false
var _elapsed: int = -50
var _sequence_elapsed: int = 0
var _sequence_duration: int = 0
var _magic: bool = false
var _effect_active: bool = false
var _effect_cycles: int = 0
var _effect_elapsed: int = 0
var _bob_enabled: bool = false
var _bob_phase: int = 0
var _sequences: Array = []
var _sprite_period: int = 100
var _sprite_sequence: int = 0
var _sprite_index: int = 0
var _sprite_elapsed: int = 0
var _sprite_playing: bool = false
var _sprite_cycles: int = 1
var _presentation_class: int = 0
var _side: int = 0
var _critical: bool = false
var _thrown: bool = false
var _lance: bool = false
var _origin: Vector2i = Vector2i.ZERO
var _distance: int = 0
var _critical_distance: int = 0


# 校验动作组是否受当前运行时战斗运动状态机支持。
static func supports(action: Dictionary) -> bool:
	var kind: int = int(action.get("effectKind", -1))
	var cls: int = int(action.get("presentationClass", -1))
	return (
		kind in MAGIC_EFFECT_KINDS
		or (
			kind in [0, 1]
			and cls in [0, 2, 4, 5, 6, 7, 8]
			and (not bool(action.get("thrown", false)) or cls in [0, 2, 4])
		)
	)


# 按攻防双方站位与舞台几何计算战斗地形平台的裁剪区域与切片偏置。
static func calculate_terrain_placement(
	fighter: Dictionary, background: Dictionary, stage: Dictionary
) -> Dictionary:
	var half_width: int = int(stage["viewport"]["width"]) >> 1
	var tile_width: int = int(background["virtualWidth"])
	var frames: Array = background["frames"]
	var tile_count: int = frames.size()
	var side: int = int(fighter["side"])
	var width: int = tile_count * tile_width
	var offset: int = 0
	if width > half_width:
		tile_count = int(ceil(float(half_width) / float(tile_width)))
		width = half_width
		if side == 1:
			offset = half_width - tile_width * tile_count
	var tile_height: int = int(background["virtualHeight"])
	return {
		"x": half_width - width if side == 0 else half_width,
		"y": int(stage["stage"]["top"]) + int(stage["stage"]["height"]) - tile_height,
		"clipWidth": half_width,
		"clipHeight": tile_height,
		"tileCount": tile_count,
		"tileWidth": tile_width,
		"offsetX": offset,
		"markedTile": 2 if side == 0 else 0,
	}


# 根据攻击方动作组、结算结果（hit/miss/critical）与防御方几何初始化运动状态机。
func _init(action: Dictionary, outcome: String = "hit", defender: Dictionary = {}) -> void:
	assert(supports(action))
	effect_kind = int(action["effectKind"])
	_magic = effect_kind in MAGIC_EFFECT_KINDS
	_presentation_class = int(action["presentationClass"])
	_bob_enabled = bool(action.get("floating", false))
	_side = int(action["side"])
	_critical = outcome == "critical"
	is_miss = outcome == "miss"
	_thrown = bool(action["thrown"])
	_lance = bool(action["lance"])
	_sequences = action["sequences"]
	_sprite_period = int(action["framePeriodUnits"])
	frame = int(_sequences[0][0])
	position_supported = _magic or _presentation_class == 5 or _thrown or not defender.is_empty()
	if position_supported:
		_origin = Vector2i(
			int(action["originX"]), int(action["floorY"]) - int(action["bodyHeight"])
		)
		position = _origin
	if not _magic and _presentation_class in [0, 2, 4, 6, 7, 8] and not defender.is_empty():
		_init_melee_distances(action, defender)
	if not _magic:
		_sequence_duration = _sprite_period * _sequences[4 if _thrown else 1].size()
		if _presentation_class == 8:
			_sequence_duration *= 3


# 推进一个逻辑 tick（50 单位），更新帧索引、角色位移及命中/闪避触发标记。
func advance() -> void:
	var previous_state: int = state
	var previous_step: int = step
	source_state = previous_state
	source_step = previous_step
	_reset_step_flags(previous_state, previous_step)
	_tick_effect_and_sprite()
	if (
		not _magic
		and _presentation_class == 8
		and state == 2
		and _sequence_elapsed >= LOGIC_STEP_UNITS
	):
		if position_supported:
			position.x += 1 if _side == 1 else -1
	_step_state_machine()
	if _bob_enabled and state != 3 and position_supported:
		position.y = _origin.y + BOB_OFFSETS[_bob_phase]
		_bob_phase = (_bob_phase + 1) % BOB_OFFSETS.size()
	settled = previous_state != 5 and state == 5
	_update_impact_and_dodge_flags(previous_state, previous_step)


# 在收招等待态（state == 5）同步外部 HP/回复动作消耗的时间，确保收招停顿一致。
func sync_wait_elapsed(elapsed_before_tick: int) -> void:
	if state == 5:
		_elapsed = elapsed_before_tick


func _init_melee_distances(action: Dictionary, defender: Dictionary) -> void:
	var attacker_edge: int = int(action["originX"]) + int(action["frames"][3][0])
	var defender_edge: int = (
		int(defender["originX"]) + int(defender["bodyWidth"]) - int(defender["frames"][0][0]) + 5
	)
	if _side == 1:
		attacker_edge = (
			int(action["originX"]) + int(action["bodyWidth"]) - int(action["frames"][3][0])
		)
		defender_edge = int(defender["originX"]) + int(defender["frames"][0][0]) - 5
	_distance = defender_edge - attacker_edge
	_critical_distance = _distance
	if _presentation_class == 0:
		if _side == 1:
			attacker_edge = (
				int(action["originX"]) + int(action["bodyWidth"]) - int(action["frames"][8][0])
			)
			defender_edge = int(defender["originX"]) + (int(defender["frames"][0][0]) >> 1)
		else:
			attacker_edge = int(action["originX"]) + int(action["frames"][8][0])
			defender_edge = (
				int(defender["originX"])
				+ int(defender["bodyWidth"])
				- (int(defender["frames"][0][0]) >> 1)
			)
		_critical_distance = defender_edge - attacker_edge


func _reset_step_flags(previous_state: int, previous_step: int) -> void:
	dodge_started = false
	dodge_ended = false
	impact_started = false
	settled = false
	critical_preimpact = (
		_critical
		and not _magic
		and not _thrown
		and previous_state == 3
		and (
			(_presentation_class == 0 and previous_step == 2)
			or (_presentation_class == 4 and previous_step == 6)
		)
	)
	critical_magic_prehit = (
		_critical
		and previous_state == 3
		and (
			(effect_kind == 4 and previous_step == 22)
			or (effect_kind in [7, 8] and previous_step == 2)
		)
	)
	critical_magic_jitter = 16 if effect_kind == 8 else (10 if effect_kind == 7 else 8)
	wind_hit_started = (
		not is_miss
		and effect_kind in [5, 6]
		and previous_state == 3
		and previous_step == (2 if effect_kind == 5 else 3)
	)
	wind_critical = _critical and effect_kind in [5, 6]
	special_magic_jitter = 0
	if not is_miss and effect_kind == 11 and previous_state == 3 and previous_step == 1:
		special_magic_jitter = 8
	elif not is_miss and effect_kind == 12 and previous_state == 3 and previous_step == 14:
		special_magic_jitter = 4


func _tick_effect_and_sprite() -> void:
	if _effect_active:
		_effect_elapsed += LOGIC_STEP_UNITS
		if _effect_elapsed >= 200:
			_effect_elapsed = 0
			if _effect_cycles > 0:
				_effect_cycles -= 1
				if _effect_cycles == 0:
					_effect_active = false
	if _sprite_playing:
		_sprite_elapsed += LOGIC_STEP_UNITS
		if _sprite_elapsed >= _sprite_period:
			_sprite_elapsed = 0
			_sprite_index += 1
			if _sprite_index >= _sequences[_sprite_sequence].size():
				_sprite_cycles -= 1
				if _sprite_cycles > 0:
					_sprite_index = 0
				else:
					_sprite_index = _sequences[_sprite_sequence].size() - 1
					_sprite_playing = false
			frame = int(_sequences[_sprite_sequence][_sprite_index])


func _step_state_machine() -> void:
	match state:
		1:
			_elapsed += LOGIC_STEP_UNITS
			if _elapsed >= (100 if _magic else 200):
				if not _magic and not _thrown and _presentation_class in [2, 6, 7]:
					state = 7
				else:
					state = 2
					_sequence_elapsed = 0
					_select_sequence(4 if _thrown else 1)
					if not _magic and _presentation_class == 8:
						_sprite_cycles = 3
		2:
			_sequence_elapsed += LOGIC_STEP_UNITS
			if _sequence_elapsed >= (500 if _magic else _sequence_duration):
				state = 3
				if _magic:
					_select_sequence(2)
		3:
			_step_strike_state()
		4:
			state = 5
			_elapsed = 0
			_select_sequence(0)
			if position_supported:
				position = _origin
		5:
			_elapsed += LOGIC_STEP_UNITS
			if _elapsed >= (500 if _magic else 150):
				state = 0
		7, 9:
			if step == 0:
				_select_sequence(6 if _critical and state == 7 and _presentation_class != 7 else 1)
				if position_supported:
					if _presentation_class == 7:
						position = _origin
					elif state == 9 or not _critical:
						position.x = _origin.x + int(float(_distance) / 3.0)
			step += 1
			var duration: int = 10 if _critical and state == 7 and _presentation_class != 7 else 4
			if step == duration:
				step = 0
				state = 8 if state == 7 else 4
		8, 10:
			if step == 0:
				_select_sequence(3)
				if position_supported:
					if _presentation_class == 7:
						position = Vector2i(_origin.x + (_distance >> 1), position.y - 16)
					elif state == 10 or not _critical:
						position.x = _origin.x + int(float(_distance * 2) / 3.0)
			step += 1
			if step == (2 if _presentation_class == 7 else 4):
				step = 0
				state = 3 if state == 8 else 9


func _step_strike_state() -> void:
	if _magic:
		if effect_kind in [11, 12]:
			if step == 20:
				state = 5
				step = 0
				_elapsed = 0
				_select_sequence(0)
			step += 1
		else:
			_advance_magic_effect()
		return
	if _thrown:
		if step == 7:
			_select_sequence(6 if _lance else 5)
		if step == 16:
			state = 4
			step = 0
		step += 1
		return
	var strike_limit: int = (
		22
		if _critical and _presentation_class == 0
		else (24 if _critical and _presentation_class == 4 else 10)
	)
	if step >= strike_limit:
		step = 0
		state = 10 if _presentation_class in [2, 6, 7] else 4
		_select_sequence(3)
		return
	if _critical and _presentation_class == 0:
		if step == 0:
			_select_sequence(7)
			if position_supported:
				position = _origin + Vector2i(_critical_distance >> 1, -20)
		elif step == 2:
			_select_sequence(8)
			if position_supported:
				position = _origin + Vector2i(_critical_distance, 0)
		elif step == 10:
			_select_sequence(6)
		elif step == 14:
			_select_sequence(2)
	elif _critical and _presentation_class == 4:
		if step == 6:
			_select_sequence(2)
			if position_supported:
				position.x = _origin.x + _distance
		elif step == 14:
			_select_sequence(3)
		elif step == 16:
			_select_sequence(7)
	elif step == 0:
		_select_sequence(2)
		if position_supported:
			if _presentation_class == 0:
				position.x = _origin.x + int(float(_distance) / 2.0)
			elif _presentation_class in [4, 8]:
				position.x = _origin.x + _distance
			elif _presentation_class in [2, 6]:
				position.x = _origin.x + int(float(_distance * 2) / 3.0)
			elif _presentation_class == 7:
				position = _origin + Vector2i(_distance, 0)
	step += 1


func _update_impact_and_dodge_flags(previous_state: int, previous_step: int) -> void:
	if not is_miss and previous_state == 3:
		if _magic:
			impact_started = previous_step == 14 if effect_kind in [11, 12] else settled
		elif _thrown:
			impact_started = previous_step == 1
		elif _critical and _presentation_class == 0:
			impact_started = previous_step == 14
		elif _critical and _presentation_class == 4:
			impact_started = previous_step == 16
		else:
			impact_started = previous_step == 0
	if is_miss:
		if previous_state == 3:
			var dodge_step: int = 0
			if _magic:
				dodge_step = (
					14
					if effect_kind == 12
					else (2 if effect_kind == 5 else (3 if effect_kind == 6 else 1))
				)
			elif _thrown:
				dodge_step = 1
			dodge_started = previous_step == dodge_step
		dodge_ended = (
			(_magic and previous_state == 5 and state == 0)
			or (not _magic and previous_state == 4)
			or (not _magic and previous_state == 10 and previous_step == 0)
		)
	critical_magic_impact = _critical and _magic and effect_kind == 3 and impact_started


func _select_sequence(index: int) -> void:
	_sprite_sequence = index
	_sprite_index = 0
	_sprite_elapsed = 0
	_sprite_cycles = 1
	_sprite_playing = true
	frame = int(_sequences[index][0])


func _advance_magic_effect() -> void:
	if step == 1:
		_effect_active = true
		_effect_elapsed = 0
		_effect_cycles = -1 if effect_kind in [5, 6] or (effect_kind == 3 and _critical) else 3
	if _critical and effect_kind in [4, 8] and step == 2:
		_effect_cycles = 6
	if _critical and effect_kind == 7 and step == 2:
		_effect_cycles = 4
	if _critical and effect_kind in [3, 7] and step == 5:
		_effect_cycles = 2
	if effect_kind in [5, 6] and step == (2 if effect_kind == 5 else 3):
		_effect_cycles = 6 if _critical else 3
	if step > 1 and not _effect_active:
		step = 0
		state = 5
		_elapsed = 0
		_select_sequence(0)
		return
	step += 1


# 防御方站姿浮空、闪避后撤、风系暴击吹飞与受击抖动状态机。
class DefenderMotion:
	extends RefCounted

	var frame: int = 0
	var position: Vector2i = Vector2i.ZERO
	var wind_settle_displaced: bool = false
	var _origin: Vector2i = Vector2i.ZERO
	var _defender: Dictionary
	var _dodging: bool = false
	var _bob_phase: int = 0
	var _bob_offset: int = 0
	var _jitter_ticks: int = 0
	var _wind_offset: int = 0

	# 根据防御方视觉动作组初始化基准站位与待机帧。
	func _init(defender: Dictionary) -> void:
		_defender = defender
		_origin = Vector2i(
			int(defender["originX"]), int(defender["floorY"]) - int(defender["bodyHeight"])
		)
		position = _origin
		frame = int(defender["sequences"][0][0])

	# 跟随攻击方公开运动状态推进一帧，更新浮空、闪避与抖动剩余帧数。
	func advance(motion: RefCounted, source_slot: int = 0) -> void:
		var previous_bob: int = _bob_offset
		if _jitter_ticks > 0:
			_jitter_ticks -= 1
		if bool(_defender.get("floating", false)):
			_bob_offset = BOB_OFFSETS[_bob_phase]
			_bob_phase = (_bob_phase + 1) % BOB_OFFSETS.size()
		if motion.dodge_started:
			_dodging = true
			var seq_idx: int = 1 if int(_defender["presentationClass"]) == 7 else 3
			frame = int(_defender["sequences"][seq_idx][0])
		if motion.dodge_ended:
			_dodging = false
			frame = int(_defender["sequences"][0][0])
		if motion.special_magic_jitter > 0:
			_jitter_ticks = motion.special_magic_jitter
		elif motion.wind_hit_started:
			_jitter_ticks = 20 if motion.wind_critical else 8
		elif motion.impact_started and motion.effect_kind not in [5, 6, 11, 12]:
			_jitter_ticks = 4 if motion.critical_magic_impact else 2
		elif motion.critical_preimpact:
			_jitter_ticks = 4
		elif motion.critical_magic_prehit:
			_jitter_ticks = motion.critical_magic_jitter
		position = _origin + Vector2i(0, _bob_offset)
		wind_settle_displaced = _bob_offset != 0
		if (
			motion.wind_critical
			and motion.effect_kind == 5
			and motion.source_state == 3
			and motion.source_step > 1
		):
			var floating: bool = bool(_defender.get("floating", false))
			var offset: int = (
				(previous_bob if source_slot == 0 else _bob_offset) if floating else _wind_offset
			)
			var age: int = motion.source_step - 1
			if age > 1 and offset > -12:
				offset -= age - 1
			if motion.settled:
				wind_settle_displaced = offset != 0
				offset = _bob_offset if floating and source_slot == 0 else 0
			elif floating and source_slot == 0:
				offset = _bob_offset
			_wind_offset = offset
			position.y = _origin.y + offset
		elif (
			source_slot == 1
			and motion.settled
			and not motion.is_miss
			and motion.effect_kind in [5, 6]
		):
			position.y -= _bob_offset
		if _dodging:
			position += Vector2i(4 if int(_defender["side"]) == 1 else -4, -6)

	# 当前帧是否处于受击抖动期。
	func has_jitter() -> bool:
		return _jitter_ticks > 0

	# 将本帧随机受击偏移叠加到当前绘制坐标。
	func apply_jitter(jitter_offset: Vector2i) -> void:
		if _jitter_ticks > 0:
			position += jitter_offset


# 单次打击期间的 HP 扣减/吸血步进与死亡触发追踪器。
class StrikeHpTracker:
	extends RefCounted

	var tick: int = -1
	var attacker_hp: int = 0
	var defender_hp: int = 0
	var attacker_state: int = 1
	var attacker_step: int = 0
	var last_action_units: int = 0
	var damage_active: bool = false
	var recovery_active: bool = false
	var died_this_tick: bool = false
	var finished: bool = false
	var motion: RefCounted
	var _slot: int = 0
	var _target_hp: int = 0
	var _recovered_hp: int = 0
	var _damage_step: int = 4

	# 初始化单次打击的运动状态机与攻防双方目标 HP。
	func _init(
		motion_script: GDScript,
		action: Dictionary,
		defender: Dictionary,
		outcome: String,
		source_slot: int,
		initial_attacker_hp: int,
		initial_defender_hp: int,
		damage: int,
		recovery: int
	) -> void:
		assert(source_slot in [0, 1])
		motion = motion_script.new(action, outcome, defender)
		_slot = source_slot
		attacker_hp = initial_attacker_hp
		defender_hp = initial_defender_hp
		_target_hp = maxi(0, defender_hp - damage)
		_recovered_hp = attacker_hp + recovery
		_damage_step = 99 if int(action.get("effectKind", -1)) == 11 else 4

	# 推进一帧打击运动与 HP 滚动，标记本帧是否触发阵亡。
	func advance() -> void:
		if finished:
			return
		tick += 1
		died_this_tick = false
		var now: int = tick * LOGIC_STEP_UNITS
		if _slot == 1:
			_step_damage(now)
		if recovery_active:
			attacker_hp = mini(_recovered_hp, attacker_hp + 4)
			recovery_active = attacker_hp < _recovered_hp
			last_action_units = now
		motion.sync_wait_elapsed(now - LOGIC_STEP_UNITS - last_action_units)
		motion.advance()
		attacker_state = motion.state
		attacker_step = motion.step
		if motion.impact_started:
			damage_active = true
			recovery_active = attacker_hp < _recovered_hp
		if motion.settled:
			last_action_units = now
		finished = motion.state == 0
		if _slot == 0:
			_step_damage(now)

	func _step_damage(now: int) -> void:
		if damage_active and defender_hp > _target_hp:
			defender_hp = maxi(_target_hp, defender_hp - _damage_step)
			damage_active = defender_hp > _target_hp
			last_action_units = now
			died_this_tick = defender_hp == 0
