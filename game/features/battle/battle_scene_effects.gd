# 独立战斗舞台的场景级视觉特效：震屏、全屏/天空闪光、暴击蓄力速度线、
# 暴击火星粒子、咏唱光环程序贴图与运行时阵亡爆点烟雾（替代旧预烘焙 deaths）。
# 全部使用 Godot RandomNumberGenerator，不再维护 48 位 Java LCG 兼容壳。
extends RefCounted

const CAST_RING_PIXELS: Array = [
	[
		".....C....",
		"...CCCCC..",
		"..CCCWCCC.",
		".CCWWWWWCC",
		".CCWWWWWCC",
		"CCWWWWWWCC",
		".CCWWWWWCC",
		".CCWWWWWCC",
		"..CCCCCCC.",
		"...CCCCC..",
	],
	[
		"..........C.........",
		"......CCCCCCCCC.....",
		".....CCCCCCCCCCC....",
		"...CCCCWWWWWWWCCCC..",
		"...CCWWWWWWWWWWWCC..",
		"..CCWWWWWWWWWWWWWCC.",
		".CCCWWWWWWWWWWWWWCCC",
		".CCWWWWWWWWWWWWWWWCC",
		".CCWWWWWWWWWWWWWWWCC",
		".CCWWWWWWWWWWWWWWWCC",
		"CCWWWWWWWWWWWWWWWWCC",
		".CCWWWWWWWWWWWWWWWCC",
		".CCWWWWWWWWWWWWWWWCC",
		".CCWWWWWWWWWWWWWWWCC",
		".CCCWWWWWWWWWWWWWCCC",
		"..CCWWWWWWWWWWWWWCC.",
		"...CCWWWWWWWWWWWCC..",
		"...CCCCWWWWWWWCCCC..",
		".....CCCCCCCCCCC....",
		"......CCCCCCCCCC....",
	],
	[
		".......CCCCCCCCCCC......",
		".....CCCCCCCCCCCCCCC....",
		"....CCCC.........CCCC...",
		"...CCC.............CCC..",
		"..CCC...............CCC.",
		".CCC.................CCC",
		".CC...................CC",
		"CCC...................CC",
		"CC.....................C",
		"CC.....................C",
		"CC.....................C",
		"CC.....................C",
		"C......................C",
		"CC.....................C",
		"CC.....................C",
		"CC.....................C",
		"CC.....................C",
		"CCC...................CC",
		".CC...................CC",
		".CCC.................CCC",
		"..CCC...............CCC.",
		"...CCC.............CCC..",
		"....CCCC.........CCCC...",
		".....CCCCCCC.CCCCCCC....",
	],
]

static var _cast_ring_cache: Array = []

var offset: Vector2i = Vector2i.ZERO
var sky_color: Variant = null
var critical_sky_remaining: int = 0
var flash: Variant = null
var _rng: RandomNumberGenerator
var _action: Dictionary
var _active: bool = false
var _vertical: bool = false
var _started: int = 0
var _duration: int = 0
var _source_slot: int = 0
var _sky_flash_remaining: int = 0
var _critical: bool = false
var _critical_intro_started: bool = false
var _flash_remaining: int = 0


# 返回三帧程序化生成的 24px 咏唱光环帧表，按进程懒加载缓存。
static func cast_ring_frames() -> Array:
	if not _cast_ring_cache.is_empty():
		return _cast_ring_cache
	for rows: Array in CAST_RING_PIXELS:
		var dim: int = rows.size()
		var image: Image = Image.create(dim, dim, false, Image.FORMAT_RGBA8)
		for y: int in range(dim):
			var row: String = rows[y]
			for x: int in range(dim):
				if row[x] == "C":
					image.set_pixel(x, y, Color.CYAN)
				elif row[x] == "W":
					image.set_pixel(x, y, Color.WHITE)
		(
			_cast_ring_cache
			. append(
				{
					"texture": ImageTexture.create_from_image(image),
					"offsetX": -(dim >> 1),
					"offsetY": -(dim >> 1),
					"width": dim,
					"height": dim,
					"empty": false,
				}
			)
		)
	return _cast_ring_cache


# 生成暴击蓄力时的渐变色带与高速横线矩形列表（原画舞台坐标）。
static func critical_sky_rectangles(
	width: int, height: int, remaining: int, shake_offset: Vector2i
) -> Array[Array]:
	var band: int = height / 7
	var x: int = shake_offset.x
	var y: int = shake_offset.y
	var result: Array[Array] = [
		[x, y, width, height, 205],
		[x, y + band, width, height - band * 2, 10233],
		[x, y + band * 2, width, height - band * 4, 33023],
		[x, y + band * 3, width, band, 54783],
	]
	var lines: Array
	var center: int = width / 2
	if remaining in [12, 11, 6, 5]:
		lines = [
			[center + 24, 31, 0, false],
			[12, 66, 1, false],
			[center - 22, 44, 2, false],
			[width - 37, 27, 4, false],
			[12, 26, 4, true],
		]
	elif remaining in [10, 9, 4, 3]:
		lines = [
			[width - 23, 23, 0, false],
			[center - 35, 63, 1, false],
			[width - 44, 44, 2, false],
			[0, 27, 4, false],
			[36, 26, 4, true],
		]
	else:
		lines = [
			[10, 52, 0, false],
			[width - 43, 43, 1, false],
			[0, 27, 2, false],
			[center - 10, 27, 4, false],
			[width - 52, 26, 4, true],
		]
	for line: Array in lines:
		var line_y: int = band * int(line[2]) + (0 if bool(line[3]) else (band >> 1) - 1)
		result.append([x + int(line[0]), y + line_y, int(line[1]), 2, 8773628])
	return result


# 绑定当前攻击动作、随机源与攻击槽位，准备推进震屏与天空闪光状态。
func _init(
	action: Dictionary, rng: RandomNumberGenerator, source_slot: int = 0, outcome: String = "hit"
) -> void:
	_action = action
	_rng = rng
	_source_slot = source_slot
	_critical = outcome == "critical"


# 根据攻防运动状态推进一个 50 逻辑单位 tick，更新震屏偏移、天空色与暴击闪光。
func advance(motion: RefCounted, tick: int, defender: RefCounted = null) -> void:
	var now: int = tick * 50
	if _active and now - _started >= _duration:
		_active = false
	var kind: int = int(_action["effectKind"])
	var cls: int = int(_action["presentationClass"])
	critical_sky_remaining = maxi(0, critical_sky_remaining - 2)
	_flash_remaining = maxi(0, _flash_remaining - 1)
	var intro_time: bool = (
		motion.source_state == 7
		or (
			motion.source_state == 2 and (kind not in [0, 1] or cls != 4 or bool(_action["thrown"]))
		)
		or (
			motion.source_state == 3
			and motion.source_step == 0
			and kind in [0, 1]
			and cls == 4
			and not bool(_action["thrown"])
		)
	)
	if _critical and intro_time and not _critical_intro_started:
		_critical_intro_started = true
		critical_sky_remaining = 12 - (1 if _source_slot == 0 else 0)
	if _critical and motion.impact_started and kind in [0, 1, 3]:
		_flash_remaining = 3
	flash = 0 if _flash_remaining > 0 and _flash_remaining % 2 == 0 else null
	_update_sky_flash(motion, tick, kind)
	_update_shake_trigger(motion, now, kind, cls, defender)
	offset = Vector2i.ZERO
	if _active:
		var shake_x: int = _rng.randi_range(-9, 9)
		var shake_y: int = _rng.randi_range(-2, 2)
		offset = Vector2i(0 if _vertical else shake_x, shake_y)


# 采样受击抖动偏移，供防御方在受击帧叠加像素震动。
func sample_hit_jitter() -> Vector2i:
	return Vector2i(_rng.randi_range(-4, 4), _rng.randi_range(-1, 1))


func _update_sky_flash(motion: RefCounted, tick: int, kind: int) -> void:
	_sky_flash_remaining = maxi(0, _sky_flash_remaining - 2)
	var slot_bias: int = 1 if _source_slot == 0 else 0
	if _critical and kind in [4, 8] and motion.source_state == 3 and motion.source_step == 2:
		_sky_flash_remaining = 34 - slot_bias
	if _critical and kind == 7 and motion.source_state == 3 and motion.source_step == 2:
		_sky_flash_remaining = 22 - slot_bias
	if _critical and kind == 6 and motion.source_state == 3 and motion.source_step == 21:
		_sky_flash_remaining = 9 - slot_bias
	if (
		_critical
		and kind == 11
		and motion.source_state == 3
		and motion.source_step == 1
		and not motion.dodge_started
	):
		_sky_flash_remaining = 18 - slot_bias
	if _critical and kind == 12 and motion.source_state == 3 and motion.source_step == 5:
		_sky_flash_remaining = 18 - slot_bias
	if (
		not _critical
		and kind == 7
		and motion.source_state == 3
		and motion.source_step == 1
		and not motion.dodge_started
	):
		_sky_flash_remaining = 18 - slot_bias
	sky_color = null
	if _sky_flash_remaining > 0:
		sky_color = 0 if ((tick + 1) % 80) % 2 == 0 else 0xffffff


func _update_shake_trigger(
	motion: RefCounted, now: int, kind: int, cls: int, defender: RefCounted
) -> void:
	if kind in [0, 1]:
		if cls == 0 and motion.source_state == 2 and motion.state == 3:
			_start_shake(now, 200, false)
		elif (
			cls in [2, 6]
			and not bool(_action["thrown"])
			and motion.source_state in [7, 8, 9, 10]
			and motion.source_step == 0
			and (not _critical or motion.source_state in [9, 10])
		):
			_start_shake(now, 100, true)
	if motion.impact_started and kind == 12:
		_start_shake(now, 200, false)
	elif motion.impact_started and kind not in [5, 6, 11, 12]:
		_start_shake(now, 200 if _critical and kind in [0, 1, 3] else 100, false)
	elif (
		motion.impact_started
		and kind in [5, 6]
		and defender != null
		and defender.wind_settle_displaced
	):
		_start_shake(now, 200, false)
	elif _critical and kind in [5, 6] and motion.wind_hit_started:
		_start_shake(now, 300, false)
	elif motion.critical_preimpact:
		_start_shake(now, 200, false)
	elif _critical and kind == 4 and motion.source_state == 3 and motion.source_step == 22:
		_start_shake(now, 500, false)
	elif _critical and kind == 8 and motion.source_state == 3 and motion.source_step == 2:
		_start_shake(now, 900, false)
	elif _critical and kind == 7 and motion.source_state == 3 and motion.source_step == 2:
		_start_shake(now, 600, false)
	elif (
		kind == 11
		and motion.source_state == 3
		and motion.source_step == 1
		and not motion.dodge_started
	):
		_start_shake(now, 500, false)
	elif kind == 12 and motion.source_state == 3 and motion.source_step in [5, 7, 10]:
		_start_shake(now, 100, true)


func _start_shake(now: int, duration: int, vertical: bool) -> void:
	_active = true
	_started = now
	_duration = duration
	_vertical = vertical


# 暴击命中的飞溅火星粒子簇（固定重力下坠并由亮金向赤橙衰减）。
class CriticalSparks:
	extends RefCounted

	var color: int = 0xffe000
	var alive: bool = true
	var particles: Array[Array] = []
	var _elapsed: int = 0

	# 生成 20 枚带初速度与像素尺寸的火星粒子。
	func _init(rng: RandomNumberGenerator) -> void:
		for _index: int in range(20):
			var vx: int = rng.randi_range(-4096, 4095)
			var vy: int = rng.randi_range(-2048, 2047)
			var dim: int = rng.randi_range(1, 2)
			particles.append([0, 0, vx, vy, dim])

	# 推进 50 逻辑单位并施加重力与颜色渐变。
	func advance() -> void:
		if not alive:
			return
		_elapsed += 50
		color = maxi(0, color - 263168)
		for particle: Array in particles:
			particle[0] += particle[2]
			particle[1] += particle[3]
			particle[3] += 256
		if _elapsed >= 400:
			alive = false


# 运行时程序化阵亡爆点与上升烟雾（按 clean-cut 取代 31 条预采样 catalog deaths）。
# 变更动机：阵亡演出恒定为防御方脚底中心的 1 轮爆点（period 100）+ 1 轮上升烟雾（period 200），
# 运行时直接按 defenseGroup 坐标生成可省去 100% 预烘焙死数据。
class DeathBurst:
	extends RefCounted

	var unit_id: int = -1
	var tick: int = -1
	var finished: bool = false
	var _bomb: Dictionary
	var _smoke: Dictionary
	var _bomb_origin: Vector2i
	var _smoke_origin: Vector2i

	# 按阵亡单位防御组锚点（centerX / floorY）与全局 bomb/smoke 精灵定义初始化。
	func _init(target_unit_id: int, defense_group: Dictionary, battle_effects: Dictionary) -> void:
		unit_id = target_unit_id
		_bomb = battle_effects["bomb"]
		_smoke = battle_effects["smoke"]
		var center_x: int = int(defense_group["centerX"])
		var floor_y: int = int(defense_group["floorY"])
		_bomb_origin = Vector2i(
			center_x - (int(_bomb["virtualWidth"]) >> 1), floor_y - int(_bomb["virtualHeight"])
		)
		_smoke_origin = Vector2i(
			center_x - (int(_smoke["virtualWidth"]) >> 1), floor_y - int(_smoke["virtualHeight"])
		)

	# 推进一个阵亡帧并返回当前帧可见的爆点/烟雾图层列表。
	func advance_and_layers() -> Array[Dictionary]:
		tick += 1
		var result: Array[Dictionary] = []
		var bomb_index: int = tick >> 1
		if bomb_index < _bomb["frames"].size():
			var bomb_frame: Dictionary = _bomb["frames"][bomb_index]
			(
				result
				. append(
					{
						"textureSource": bomb_frame["texture"],
						"x": _bomb_origin.x + int(bomb_frame["offsetX"]),
						"y": _bomb_origin.y + int(bomb_frame["offsetY"]),
						"instance": 0,
						"foreground": false,
					}
				)
			)
		var smoke_index: int = tick >> 2
		if smoke_index < _smoke["frames"].size():
			var smoke_frame: Dictionary = _smoke["frames"][smoke_index]
			(
				result
				. append(
					{
						"textureSource": smoke_frame["texture"],
						"x": _smoke_origin.x + int(smoke_frame["offsetX"]),
						"y": _smoke_origin.y - tick + int(smoke_frame["offsetY"]),
						"instance": 1,
						"foreground": false,
					}
				)
			)
		finished = result.is_empty()
		return result
