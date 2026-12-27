# 三段语义配色像素血条原语。
# 高血量（>50%）翠绿 #48c774、中血量（25%~50%）金琥珀 #f0b429、低血量（<=25%）警报红 #e5484d；
# 支持平滑插值过渡与治疗预览脉冲高亮，严格遵循脏帧原则：仅在插值或脉冲步进变化时 queue_redraw，静止即停用 _process。
extends Control

const PixelTokens = preload("res://ui/pixel_tokens.gd")
const INTERP_SPEED: float = 2.6
const PULSE_PERIOD_SEC: float = 0.72
const PULSE_STEPS: int = 6

var current_hp: int = 0
var max_hp: int = 1
var preview_heal_hp: int = 0
var px_scale: int = 3
var _display_ratio: float = 0.0
var _target_ratio: float = 0.0
var _heal_ratio: float = 0.0
var _pulse_time: float = 0.0
var _pulse_step: int = 0


func _init() -> void:
	custom_minimum_size = Vector2(float(40 * px_scale), float(4 * px_scale))
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	set_process(false)
	resized.connect(queue_redraw)


func _process(delta: float) -> void:
	var dirty: bool = false
	if not is_equal_approx(_display_ratio, _target_ratio):
		var next_ratio: float = move_toward(_display_ratio, _target_ratio, delta * INTERP_SPEED)
		if absf(next_ratio - _target_ratio) < 0.002:
			next_ratio = _target_ratio
		if not is_equal_approx(next_ratio, _display_ratio):
			_display_ratio = next_ratio
			dirty = true
	var has_heal_pulse: bool = _heal_ratio > _target_ratio + 0.001
	if has_heal_pulse:
		_pulse_time = fmod(_pulse_time + delta, PULSE_PERIOD_SEC)
		var next_step: int = int(floorf((_pulse_time / PULSE_PERIOD_SEC) * float(PULSE_STEPS)))
		if next_step != _pulse_step:
			_pulse_step = next_step
			dirty = true
	if dirty:
		queue_redraw()
	if is_equal_approx(_display_ratio, _target_ratio) and not has_heal_pulse:
		set_process(false)


# 按剩余生命比例返回三段语义血条颜色（> 0.5 翠绿、> 0.25 金琥珀、<= 0.25 警报红）。
static func color_for_ratio(ratio: float) -> Color:
	if ratio > 0.5:
		return PixelTokens.HP_HIGH
	if ratio > 0.25:
		return PixelTokens.HP_MID
	return PixelTokens.HP_LOW


# 更新整数像素倍率，同步血条最小高度并重绘。
func set_px_scale(scale: int) -> void:
	var clamped: int = maxi(1, scale)
	if px_scale == clamped:
		return
	px_scale = clamped
	custom_minimum_size.y = float(4 * px_scale)
	queue_redraw()


# 设置当前与最大生命值；animate 为 true 且在场景树中时平滑插值过渡，否则立即就位。
func set_hp(current: int, maximum: int, animate: bool = true) -> void:
	max_hp = maxi(1, maximum)
	current_hp = clampi(current, 0, max_hp)
	_target_ratio = clampf(float(current_hp) / float(max_hp), 0.0, 1.0)
	_heal_ratio = clampf(float(maxi(current_hp, preview_heal_hp)) / float(max_hp), 0.0, 1.0)
	if not animate or not is_inside_tree():
		var changed: bool = not is_equal_approx(_display_ratio, _target_ratio)
		_display_ratio = _target_ratio
		if changed:
			queue_redraw()
	_update_process_state()


# 设置治疗预览目标生命值（传入 <= current_hp 时关闭治疗脉冲预览）。
func set_heal_preview(target_hp: int) -> void:
	preview_heal_hp = clampi(target_hp, 0, max_hp)
	var next_heal_ratio: float = clampf(
		float(maxi(current_hp, preview_heal_hp)) / float(max_hp), 0.0, 1.0
	)
	if not is_equal_approx(next_heal_ratio, _heal_ratio):
		_heal_ratio = next_heal_ratio
		_pulse_time = 0.0
		_pulse_step = 0
		queue_redraw()
	_update_process_state()


func _update_process_state() -> void:
	var needs_tick: bool = (
		not is_equal_approx(_display_ratio, _target_ratio) or _heal_ratio > _target_ratio + 0.001
	)
	set_process(needs_tick)


func _draw() -> void:
	if size.x <= 2.0 or size.y <= 2.0:
		return
	var border: float = float(maxi(1, px_scale / 2))
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BORDER_OUTER)
	var frame_rect: Rect2 = Rect2(Vector2.ZERO, size).grow(-border)
	if not frame_rect.has_area():
		return
	draw_rect(frame_rect, PixelTokens.BORDER_METAL)
	var track_rect: Rect2 = frame_rect.grow(-border)
	if not track_rect.has_area():
		return
	draw_rect(track_rect, PixelTokens.HP_TRACK)
	if _heal_ratio > _display_ratio + 0.001:
		var pulse_wave: float = absf(float(_pulse_step) / float(maxi(1, PULSE_STEPS / 2)) - 1.0)
		var pulse_col: Color = PixelTokens.HP_HEAL_PULSE.lerp(
			PixelTokens.TEXT_FOCUS, 0.35 * pulse_wave
		)
		pulse_col.a = 0.55 + 0.35 * pulse_wave
		var heal_w: float = floorf(track_rect.size.x * _heal_ratio)
		if heal_w > 0.0:
			draw_rect(Rect2(track_rect.position, Vector2(heal_w, track_rect.size.y)), pulse_col)
	var fill_w: float = floorf(track_rect.size.x * _display_ratio)
	if fill_w <= 0.0:
		return
	var fill_col: Color = color_for_ratio(_display_ratio)
	var fill_rect := Rect2(track_rect.position, Vector2(fill_w, track_rect.size.y))
	draw_rect(fill_rect, fill_col)
	var sheen_h: float = maxf(1.0, floorf(track_rect.size.y * 0.3))
	draw_rect(Rect2(fill_rect.position, Vector2(fill_w, sheen_h)), fill_col.lightened(0.28))
