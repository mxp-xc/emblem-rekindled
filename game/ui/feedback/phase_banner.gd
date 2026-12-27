# 我方/友军/敌军回合阶段切换横幅动效控件。
# 绘制阵营纹章渐变色带、金铜边轨与回合数徽章，具备利落“滑入 -> 停顿 -> 滑出”三段节奏；
# 不阻塞输入，结束发出 finished 信号，且仅在动画活跃期间开启 _process。
extends Control

signal finished

const DomainEnums = preload("res://core/domain_enums.gd")
const FONT = preload("res://ui/fonts/NotoSansCJKsc-Regular.woff2")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const ENTER_SEC: float = 0.15
const HOLD_SEC: float = 0.45
const EXIT_SEC: float = 0.14
const TOTAL_SEC: float = ENTER_SEC + HOLD_SEC + EXIT_SEC

var active: bool = false
var safe_area: Rect2 = Rect2()
var _phase: int = DomainEnums.Phase.PLAYER
var _turn_number: int = 0
var _title: String = ""
var _elapsed: float = 0.0
var _assets: RefCounted = null


func _init() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	set_process(false)
	resized.connect(queue_redraw)
	hide()


func _process(delta: float) -> void:
	if not active:
		set_process(false)
		return
	_elapsed += delta
	if _elapsed >= TOTAL_SEC:
		_finish()
		return
	queue_redraw()


# 绑定共享 UiAssets（可选挂载角落纹饰贴图）。
func bind_assets(assets: RefCounted) -> void:
	_assets = assets


# 设置安全区，确保横幅避开状态栏与横竖屏切边。
func set_safe_area(area: Rect2) -> void:
	safe_area = area
	if active:
		queue_redraw()


# 触发指定回合阶段横幅演出；custom_title 为空时按 Phase 枚举自动生成阵营阶段标题。
func present_phase(phase: int, turn_number: int = 0, custom_title: String = "") -> void:
	_phase = phase
	_turn_number = maxi(0, turn_number)
	_title = custom_title if not custom_title.is_empty() else _default_phase_title(phase)
	_elapsed = 0.0
	active = true
	show()
	set_process(true)
	queue_redraw()


# 立即跳过当前阶段横幅动画并发出 finished 信号。
func skip() -> void:
	if not active:
		return
	_finish()


func _finish() -> void:
	active = false
	set_process(false)
	hide()
	finished.emit()


func _draw() -> void:
	if not active or size.x <= 0.0 or size.y <= 0.0:
		return
	var area: Rect2 = (
		safe_area.intersection(Rect2(Vector2.ZERO, size))
		if safe_area.has_area()
		else PixelTheme.portrait_area(size)
	)
	if not area.has_area():
		area = Rect2(Vector2.ZERO, size)
	var u: int = PixelTokens.integer_scale(area)
	var enter_t: float = 1.0
	var exit_t: float = 0.0
	if _elapsed < ENTER_SEC:
		var raw_in: float = clampf(_elapsed / ENTER_SEC, 0.0, 1.0)
		enter_t = 1.0 - pow(1.0 - raw_in, 3.0)
	elif _elapsed > ENTER_SEC + HOLD_SEC:
		var raw_out: float = clampf((_elapsed - ENTER_SEC - HOLD_SEC) / EXIT_SEC, 0.0, 1.0)
		exit_t = raw_out * raw_out
	var alpha: float = clampf(enter_t * (1.0 - exit_t), 0.0, 1.0)
	var band_full_h: float = float(28 * u if _turn_number > 0 else 22 * u)
	var band_h: float = maxf(float(4 * u), band_full_h * (0.35 + 0.65 * alpha))
	var center_y: float = area.position.y + area.size.y * 0.36
	var band_rect := Rect2(area.position.x, center_y - band_h * 0.5, area.size.x, band_h)
	var colors: Array[Color] = _phase_colors(_phase)
	var top_col: Color = colors[0]
	var bot_col: Color = colors[1]
	var crest_col: Color = colors[2]
	top_col.a = 0.94 * alpha
	bot_col.a = 0.94 * alpha
	var steps: int = 8
	var step_h: float = band_rect.size.y / float(steps)
	for idx: int in range(steps):
		draw_rect(
			Rect2(
				band_rect.position.x,
				band_rect.position.y + float(idx) * step_h,
				band_rect.size.x,
				step_h + 1.0
			),
			top_col.lerp(bot_col, float(idx) / float(steps - 1))
		)
	var rail: float = float(maxi(1, u))
	var gold := Color(
		PixelTokens.BORDER_GOLD.r, PixelTokens.BORDER_GOLD.g, PixelTokens.BORDER_GOLD.b, alpha
	)
	var outer := Color(
		PixelTokens.BORDER_OUTER.r, PixelTokens.BORDER_OUTER.g, PixelTokens.BORDER_OUTER.b, alpha
	)
	draw_rect(Rect2(band_rect.position.x, band_rect.position.y, band_rect.size.x, rail), outer)
	draw_rect(
		Rect2(band_rect.position.x, band_rect.position.y + rail, band_rect.size.x, rail), gold
	)
	draw_rect(
		Rect2(band_rect.position.x, band_rect.end.y - rail * 2.0, band_rect.size.x, rail), gold
	)
	draw_rect(Rect2(band_rect.position.x, band_rect.end.y - rail, band_rect.size.x, rail), outer)
	var slide_x: float = (1.0 - enter_t) * -float(24 * u) + exit_t * float(24 * u)
	var crest_sz := Vector2(float(5 * u), float(5 * u))
	var crest := Color(crest_col.r, crest_col.g, crest_col.b, alpha)
	draw_rect(
		Rect2(
			Vector2(band_rect.position.x + float(8 * u) + slide_x, center_y - crest_sz.y * 0.5),
			crest_sz
		),
		crest
	)
	draw_rect(
		Rect2(
			Vector2(
				band_rect.end.x - float(8 * u) - crest_sz.x + slide_x, center_y - crest_sz.y * 0.5
			),
			crest_sz
		),
		crest
	)
	var font: Font = FONT
	var title_sz: int = PixelTokens.font_size("title", u)
	var shadow := Color(
		PixelTokens.TEXT_SHADOW.r,
		PixelTokens.TEXT_SHADOW.g,
		PixelTokens.TEXT_SHADOW.b,
		PixelTokens.TEXT_SHADOW.a * alpha
	)
	var fg := Color(
		PixelTokens.TEXT_PRIMARY.r, PixelTokens.TEXT_PRIMARY.g, PixelTokens.TEXT_PRIMARY.b, alpha
	)
	var title_y: float = (
		center_y
		+ (font.get_ascent(title_sz) - font.get_descent(title_sz)) * 0.5
		- (float(4 * u) if _turn_number > 0 else 0.0)
	)
	draw_string(
		font,
		Vector2(band_rect.position.x + slide_x + float(u), title_y + float(u)),
		_title,
		HORIZONTAL_ALIGNMENT_CENTER,
		band_rect.size.x,
		title_sz,
		shadow
	)
	draw_string(
		font,
		Vector2(band_rect.position.x + slide_x, title_y),
		_title,
		HORIZONTAL_ALIGNMENT_CENTER,
		band_rect.size.x,
		title_sz,
		fg
	)
	if _turn_number > 0:
		var cap_sz: int = PixelTokens.font_size("caption", u)
		var turn_str: String = "第 %d 回合" % _turn_number
		var turn_y: float = band_rect.end.y - float(3 * u)
		var turn_col := Color(
			PixelTokens.TEXT_GOLD.r, PixelTokens.TEXT_GOLD.g, PixelTokens.TEXT_GOLD.b, alpha
		)
		draw_string(
			font,
			Vector2(band_rect.position.x + slide_x + 1.0, turn_y + 1.0),
			turn_str,
			HORIZONTAL_ALIGNMENT_CENTER,
			band_rect.size.x,
			cap_sz,
			shadow
		)
		draw_string(
			font,
			Vector2(band_rect.position.x + slide_x, turn_y),
			turn_str,
			HORIZONTAL_ALIGNMENT_CENTER,
			band_rect.size.x,
			cap_sz,
			turn_col
		)


static func _default_phase_title(phase: int) -> String:
	match phase:
		DomainEnums.Phase.ALLY:
			return "友军阶段"
		DomainEnums.Phase.ENEMY:
			return "敌军阶段"
		_:
			return "我方阶段"


static func _phase_colors(phase: int) -> Array[Color]:
	match phase:
		DomainEnums.Phase.ALLY:
			return [
				PixelTokens.FACTION_ALLY.darkened(0.48),
				PixelTokens.FACTION_ALLY.darkened(0.18),
				PixelTokens.FACTION_ALLY,
			]
		DomainEnums.Phase.ENEMY:
			return [
				PixelTokens.TONE_ENEMY_TOP,
				PixelTokens.TONE_ENEMY_BOTTOM,
				PixelTokens.FACTION_ENEMY,
			]
		_:
			return [
				PixelTokens.TONE_ALLY_TOP,
				PixelTokens.TONE_ALLY_BOTTOM,
				PixelTokens.FACTION_PLAYER,
			]
