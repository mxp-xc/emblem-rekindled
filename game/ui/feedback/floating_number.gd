# 战场飘字与状态浮标反馈控件。
# 支持暴击金字、常规伤害红字、治疗绿字、MISS 银灰白字与状态琥珀提示，带 1px 暗框描边确保浅色地形清晰可读；
# 平滑抛物线上浮并淡出后自动清空队列并停止 _process，空闲态零开销。
extends Control

signal all_finished

# 飘字视觉语义分类，决定颜色、字号层级与跳跃弧度。
enum Kind {
	# 0: 常规受击伤害数值（警报红）。
	DAMAGE = 0,
	# 1: 必杀/暴击高额伤害数值（王室金，字号放大一档）。
	CRITICAL = 1,
	# 2: 生命回复数值（翡翠绿）。
	HEAL = 2,
	# 3: 攻击落空提示（次要灰白）。
	MISS = 3,
	# 4: 增益/状态变更短提示（琥珀警告色）。
	STATUS = 4,
}

const FONT = preload("res://ui/fonts/NotoSansCJKsc-Regular.woff2")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const DURATION_SEC: float = 0.56
const FADE_START_RATIO: float = 0.62

var px_scale: int = 3
var _entries: Array[Dictionary] = []


func _init() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	set_process(false)


func _process(delta: float) -> void:
	if _entries.is_empty():
		set_process(false)
		return
	var idx: int = _entries.size() - 1
	while idx >= 0:
		var item: Dictionary = _entries[idx]
		var next_t: float = float(item["elapsed"]) + delta
		if next_t >= float(item["duration"]):
			_entries.remove_at(idx)
		else:
			item["elapsed"] = next_t
		idx -= 1
	queue_redraw()
	if _entries.is_empty():
		set_process(false)
		all_finished.emit()


# 设置整数像素倍率，决定飘字字号与抛物线跳跃高度。
func set_px_scale(scale: int) -> void:
	px_scale = maxi(1, scale)


# 在指定屏幕坐标生成任意文本飘字并启动抛物线上浮时钟。
func spawn(text_value: String, screen_pos: Vector2, kind: int = Kind.DAMAGE) -> void:
	if text_value.is_empty():
		return
	(
		_entries
		. append(
			{
				"text": text_value,
				"origin": screen_pos,
				"kind": kind,
				"elapsed": 0.0,
				"duration": DURATION_SEC,
			}
		)
	)
	show()
	set_process(true)
	queue_redraw()


# 在指定屏幕坐标生成伤害数值飘字（is_critical 为 true 时使用金字暴击样式）。
func spawn_damage(amount: int, screen_pos: Vector2, is_critical: bool = false) -> void:
	var kind: int = Kind.CRITICAL if is_critical else Kind.DAMAGE
	var label: String = ("暴击 %d" % maxi(0, amount)) if is_critical else str(maxi(0, amount))
	spawn(label, screen_pos, kind)


# 在指定屏幕坐标生成治疗回复绿字（带 "+" 前缀）。
func spawn_heal(amount: int, screen_pos: Vector2) -> void:
	spawn("+%d" % maxi(0, amount), screen_pos, Kind.HEAL)


# 在指定屏幕坐标生成未命中 "MISS" 提示。
func spawn_miss(screen_pos: Vector2) -> void:
	spawn("MISS", screen_pos, Kind.MISS)


# 立即清空全部活跃飘字并停用 _process。
func clear() -> void:
	if _entries.is_empty():
		set_process(false)
		return
	_entries.clear()
	set_process(false)
	queue_redraw()


# 返回当前是否仍有尚未消散的飘字。
func is_active() -> bool:
	return not _entries.is_empty()


func _draw() -> void:
	if _entries.is_empty():
		return
	var u: int = maxi(1, px_scale)
	var font: Font = FONT
	for item: Dictionary in _entries:
		var ratio: float = clampf(float(item["elapsed"]) / float(item["duration"]), 0.0, 1.0)
		var kind: int = int(item["kind"])
		var arc_h: float = float((14 if kind == Kind.CRITICAL else 10) * u)
		var parabola: float = sin(minf(1.0, ratio * 1.25) * PI * 0.68)
		var drift_y: float = -arc_h * parabola - float(4 * u) * ratio
		var alpha: float = (
			1.0
			if ratio < FADE_START_RATIO
			else clampf(1.0 - (ratio - FADE_START_RATIO) / (1.0 - FADE_START_RATIO), 0.0, 1.0)
		)
		var role: String = "heading" if kind == Kind.CRITICAL else "number"
		var font_sz: int = PixelTokens.font_size(role, u)
		var content_str: String = str(item["text"])
		var text_w: float = (
			font.get_string_size(content_str, HORIZONTAL_ALIGNMENT_LEFT, -1, font_sz).x
		)
		var draw_pos := Vector2(
			float(item["origin"].x) - text_w * 0.5, float(item["origin"].y) + drift_y
		)
		var fg: Color = _color_for_kind(kind)
		fg.a = alpha
		var outline := Color(
			PixelTokens.BORDER_OUTER.r,
			PixelTokens.BORDER_OUTER.g,
			PixelTokens.BORDER_OUTER.b,
			alpha
		)
		var step: float = float(maxi(1, u / 2))
		for offset: Vector2 in [
			Vector2(-step, 0.0),
			Vector2(step, 0.0),
			Vector2(0.0, -step),
			Vector2(0.0, step),
			Vector2(step, step),
		]:
			draw_string(
				font,
				draw_pos + offset,
				content_str,
				HORIZONTAL_ALIGNMENT_LEFT,
				-1.0,
				font_sz,
				outline
			)
		draw_string(font, draw_pos, content_str, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_sz, fg)


static func _color_for_kind(kind: int) -> Color:
	match kind:
		Kind.CRITICAL:
			return PixelTokens.TEXT_GOLD
		Kind.HEAL:
			return PixelTokens.TEXT_POSITIVE
		Kind.MISS:
			return PixelTokens.TEXT_SECONDARY
		Kind.STATUS:
			return PixelTokens.TEXT_WARNING
		_:
			return PixelTokens.TEXT_DANGER
