# 剧情对话、旁白与战场通知统一消息面板。
# 升级为完整四边闭合五层金属像素框、>= 9:1 高对比度羊皮纸旁白、金属边框说话人名牌徽章、
# 肖像双层金铜外框与右下角等待翻页呼吸三角指示器，同时完整保持既有几何与公开 API 契约。
extends Control

signal completed

const FONT = preload("res://ui/fonts/NotoSansCJKsc-Regular.woff2")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

var native_font_size: int = 13
var full_text: String = ""
var line_index: int = 0
var reading: bool = false
var notice_mode: bool = false
var panel_rect: Rect2 = Rect2()
var portrait: TextureRect
var speaker_label: Label
var heading_label: Label
var _assets: RefCounted
var _clip: Control
var _text: Label
var _lines: PackedStringArray = PackedStringArray()
var _scroll: int = 0
var _tone: String = "ally"
var _frame: Texture2D
var _remaining_units: int = -1
var _portrait_right: bool = false
var _content_area: Rect2 = Rect2()
var _factor: float = 1.0
var _native_width: int = 240
var _indicator_ticks: int = 0


# 初始化节点树并从共享 UiAssets 绑定窗框贴图（零重复贴图解码，支持换关幂等重绑）。
func setup(content: Dictionary, shared_assets: RefCounted = null) -> void:
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.call("bind_content", content)
	_frame = _assets.call("texture", "window_frame")
	if _clip != null:
		_layout()
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_clip = Control.new()
	_clip.clip_contents = true
	_clip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_clip)
	_text = Label.new()
	_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_text.add_theme_font_override("font", FONT)
	_clip.add_child(_text)
	portrait = TextureRect.new()
	portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
	portrait.draw.connect(_on_portrait_draw)
	add_child(portrait)
	speaker_label = Label.new()
	speaker_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	speaker_label.add_theme_font_override("font", FONT)
	add_child(speaker_label)
	heading_label = Label.new()
	heading_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	heading_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	heading_label.add_theme_font_override("font", FONT)
	add_child(heading_label)
	resized.connect(_layout)
	hide()


# 展示底部两行式角色对白或羊皮卷旁白条。
func present(
	text: String,
	face: Texture2D = null,
	speaker: String = "",
	tone: String = "ally",
	portrait_right: bool = false
) -> void:
	full_text = text
	notice_mode = false
	heading_label.hide()
	_tone = tone
	_portrait_right = portrait_right
	line_index = 0
	_scroll = 0
	_indicator_ticks = 0
	reading = true
	portrait.texture = face
	portrait.visible = face != null
	portrait.queue_redraw()
	speaker_label.text = speaker
	speaker_label.visible = face == null and not speaker.is_empty()
	_reflow()
	show()
	_layout()


# 展示屏幕居中的目标提示或定时横幅通知（duration_units >= 0 时由 tick 计时自动关闭）。
func present_notice(text: String, heading: String = "", duration_units: int = -1) -> void:
	full_text = text
	notice_mode = true
	_portrait_right = false
	_tone = "notice"
	heading_label.text = heading
	heading_label.visible = not heading.is_empty()
	_remaining_units = duration_units
	reading = duration_units < 0
	line_index = 0
	_scroll = 0
	_indicator_ticks = 0
	portrait.hide()
	speaker_label.hide()
	show()
	_layout()


# 推进一行对白或确认关闭等待输入中的通知；滚动过渡未结束时忽略输入以防跳行。
func advance() -> void:
	if not reading or _scroll > 0:
		return
	if notice_mode:
		reading = false
		completed.emit()
		return
	if line_index + 2 < _lines.size():
		line_index += 1
		_scroll = 19
		_layout()
	else:
		reading = false
		completed.emit()


# 推进 65ms 演出时钟：更新定时通知倒计时、行间平滑上滚与翻页三角呼吸节拍。
func tick() -> void:
	if notice_mode and _remaining_units >= 0:
		if _remaining_units > 0:
			_remaining_units -= 50
		else:
			_remaining_units = -1
			reading = false
			completed.emit()
		return
	if _scroll > 0:
		_scroll = maxi(0, _scroll - 7)
		_layout()
		return
	if reading and visible:
		_indicator_ticks = (_indicator_ticks + 1) % 12
		if _indicator_ticks % 6 == 0:
			queue_redraw()


# 设置外部渲染地图/安全区有效矩形，使对白条与头像严格贴合地图边缘且不落入黑边。
func set_content_area(area: Rect2) -> void:
	_content_area = area
	_layout()


func _reflow() -> void:
	var area: Rect2 = _content_area if _content_area.has_area() else PixelTheme.portrait_area(size)
	_factor = maxf(0.25, minf(area.size.x / 240.0, area.size.y / 320.0))
	_native_width = maxi(1, floori(area.size.x / _factor))
	var width: int = _native_width - (57 if portrait.visible else 2) - (0 if _portrait_right else 2)
	_lines = PixelTheme.wrap_text(full_text, float(maxi(16, width)), native_font_size)
	_text.text = "\n".join(_lines)
	line_index = mini(line_index, maxi(0, _lines.size() - 2))
	panel_rect = Rect2(area.position.x, area.end.y - 48.0 * _factor, area.size.x, 48.0 * _factor)
	if notice_mode:
		var rows: int = _lines.size() + (1 if heading_label.visible else 0)
		var height: int = 28 if rows == 1 else 10 + rows * 19
		panel_rect.size.y = float(height) * _factor
		panel_rect.position.y = area.position.y + (area.size.y - panel_rect.size.y) * 0.5


func _layout() -> void:
	if _text == null:
		return
	_reflow()
	var factor: float = _factor
	var left_offset: int = (
		57 if portrait.visible and not _portrait_right else (2 if notice_mode else 6)
	)
	var right_margin: int = (
		57 if portrait.visible and _portrait_right else (2 if notice_mode else 6)
	)
	var top: int = 24 if notice_mode and heading_label.visible else 5
	_clip.position = panel_rect.position + Vector2(float(left_offset), float(top)) * factor
	_clip.size = (
		Vector2(
			float(maxi(8, _native_width - left_offset - right_margin)),
			float(_lines.size() * 19 if notice_mode else 38)
		)
		* factor
	)
	_text.horizontal_alignment = (
		HORIZONTAL_ALIGNMENT_CENTER if notice_mode else HORIZONTAL_ALIGNMENT_LEFT
	)
	_text.size.x = _clip.size.x
	_text.position = Vector2(0.0, float(-line_index * 19 + _scroll)) * factor
	var font_size: int = maxi(8, roundi(float(native_font_size) * factor))
	_text.add_theme_font_size_override("font_size", font_size)
	_text.add_theme_constant_override(
		"line_spacing", roundi(19.0 * factor - FONT.get_height(font_size))
	)
	var is_parchment: bool = _tone == "narration"
	_text.add_theme_color_override(
		"font_color", PixelTokens.TEXT_DARK if is_parchment else PixelTokens.TEXT_PRIMARY
	)
	_text.add_theme_color_override(
		"font_shadow_color", PixelTokens.TRANSPARENT if is_parchment else PixelTokens.TEXT_SHADOW
	)
	portrait.position = panel_rect.position - Vector2(0.0, 7.0 * factor)
	if _portrait_right:
		portrait.position.x += float(_native_width - 55) * factor
	portrait.size = Vector2(55.0, 55.0) * factor
	portrait.queue_redraw()
	speaker_label.position = panel_rect.position + Vector2(6.0, -19.0) * factor
	speaker_label.add_theme_font_size_override("font_size", maxi(8, roundi(12.0 * factor)))
	speaker_label.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	speaker_label.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	heading_label.position = panel_rect.position + Vector2(0.0, 5.0) * factor
	heading_label.size = Vector2(panel_rect.size.x, 19.0 * factor)
	heading_label.add_theme_font_size_override("font_size", font_size)
	heading_label.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	heading_label.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	queue_redraw()


func _draw() -> void:
	if panel_rect.size.x <= 0.0 or panel_rect.size.y <= 0.0:
		return
	var factor: float = _factor
	var tone_pair: Array[Color] = _tone_gradient(_tone)
	var top_col: Color = tone_pair[0]
	var bottom_col: Color = tone_pair[1]
	draw_rect(panel_rect, bottom_col)
	var border_px: float = 5.0 * factor
	var inner_h: float = maxf(0.0, panel_rect.size.y - border_px * 2.0)
	var steps: int = mini(12, maxi(1, floori(inner_h / maxf(1.0, factor))))
	for idx: int in range(steps):
		var ratio: float = float(idx) / float(maxi(1, steps - 1))
		var band_h: float = inner_h / float(steps)
		draw_rect(
			Rect2(
				panel_rect.position.x,
				panel_rect.position.y + border_px + float(idx) * band_h,
				panel_rect.size.x,
				band_h + 1.0
			),
			top_col.lerp(bottom_col, ratio)
		)
	_draw_closed_frame(panel_rect, factor)
	if portrait.visible:
		draw_rect(Rect2(portrait.position, portrait.size), PixelTokens.BG_DEEP)
	if speaker_label.visible:
		_draw_speaker_badge(factor)
	if reading and _scroll == 0 and (not notice_mode or _remaining_units < 0):
		_draw_page_indicator(factor)


func _draw_closed_frame(rect: Rect2, factor: float) -> void:
	var b: float = 5.0 * factor
	var mid_w: float = maxf(0.0, rect.size.x - b * 2.0)
	var mid_h: float = maxf(0.0, rect.size.y - b * 2.0)
	if _frame != null:
		if mid_w > 0.0:
			draw_texture_rect_region(
				_frame,
				Rect2(rect.position.x + b, rect.position.y, mid_w, b),
				Rect2(5.0, 0.0, 22.0, 5.0)
			)
			draw_texture_rect_region(
				_frame,
				Rect2(rect.position.x + b, rect.end.y - b, mid_w, b),
				Rect2(5.0, 27.0, 22.0, 5.0)
			)
		if mid_h > 0.0:
			draw_texture_rect_region(
				_frame,
				Rect2(rect.position.x, rect.position.y + b, b, mid_h),
				Rect2(0.0, 5.0, 5.0, 22.0)
			)
			draw_texture_rect_region(
				_frame,
				Rect2(rect.end.x - b, rect.position.y + b, b, mid_h),
				Rect2(27.0, 5.0, 5.0, 22.0)
			)
		draw_texture_rect_region(
			_frame, Rect2(rect.position, Vector2(b, b)), Rect2(0.0, 0.0, 5.0, 5.0)
		)
		draw_texture_rect_region(
			_frame,
			Rect2(Vector2(rect.end.x - b, rect.position.y), Vector2(b, b)),
			Rect2(27.0, 0.0, 5.0, 5.0)
		)
		draw_texture_rect_region(
			_frame,
			Rect2(Vector2(rect.position.x, rect.end.y - b), Vector2(b, b)),
			Rect2(0.0, 27.0, 5.0, 5.0)
		)
		draw_texture_rect_region(
			_frame, Rect2(rect.end - Vector2(b, b), Vector2(b, b)), Rect2(27.0, 27.0, 5.0, 5.0)
		)
		return
	var u: float = maxf(1.0, floorf(factor))
	draw_rect(rect, PixelTokens.BORDER_OUTER, false, u)
	draw_rect(rect.grow(-u), PixelTokens.BORDER_HIGHLIGHT, false, u)
	draw_rect(rect.grow(-u * 2.0), PixelTokens.BORDER_METAL, false, u)


func _draw_speaker_badge(factor: float) -> void:
	var font_sz: int = maxi(8, roundi(12.0 * factor))
	var text_w: float = (
		FONT.get_string_size(speaker_label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_sz).x
	)
	var pad_x: float = 5.0 * factor
	var badge_rect := Rect2(
		panel_rect.position + Vector2(2.0, -21.0) * factor,
		Vector2(text_w + pad_x * 2.0, 21.0 * factor)
	)
	var badge_fill: Color = (
		PixelTokens.TONE_ENEMY_TOP if _tone == "enemy" else PixelTokens.BG_HEADER
	)
	var u: float = maxf(1.0, floorf(factor))
	draw_rect(badge_rect, PixelTokens.BORDER_OUTER)
	draw_rect(badge_rect.grow(-u), PixelTokens.BORDER_GOLD)
	var inner: Rect2 = badge_rect.grow(-u * 2.0)
	if inner.has_area():
		draw_rect(inner, badge_fill)


func _draw_page_indicator(factor: float) -> void:
	var u: float = maxf(1.0, floorf(factor))
	var bob: float = u if _indicator_ticks >= 6 else 0.0
	var right_inset: float = (62.0 if portrait.visible and _portrait_right else 9.0) * factor
	var tip := Vector2(panel_rect.end.x - right_inset, panel_rect.end.y - 7.0 * factor + bob)
	var tri_col: Color = PixelTokens.TEXT_DARK if _tone == "narration" else PixelTokens.TEXT_GOLD
	for row_i: int in range(3):
		var half: int = 2 - row_i
		var bar_w: float = float(half * 2 + 1) * u
		var bar_pos := Vector2(tip.x - float(half) * u, tip.y - float(2 - row_i) * u)
		draw_rect(Rect2(bar_pos + Vector2(u, u), Vector2(bar_w, u)), PixelTokens.BORDER_OUTER)
		draw_rect(Rect2(bar_pos, Vector2(bar_w, u)), tri_col)


func _on_portrait_draw() -> void:
	if not portrait.visible or portrait.size.x <= 4.0:
		return
	var u: float = maxf(1.0, floorf(_factor))
	var box := Rect2(Vector2.ZERO, portrait.size)
	portrait.draw_rect(Rect2(box.position, Vector2(box.size.x, u)), PixelTokens.BORDER_OUTER)
	portrait.draw_rect(
		Rect2(Vector2(box.position.x, box.end.y - u), Vector2(box.size.x, u)),
		PixelTokens.BORDER_OUTER
	)
	portrait.draw_rect(Rect2(box.position, Vector2(u, box.size.y)), PixelTokens.BORDER_OUTER)
	portrait.draw_rect(
		Rect2(Vector2(box.end.x - u, box.position.y), Vector2(u, box.size.y)),
		PixelTokens.BORDER_OUTER
	)
	var gold_box: Rect2 = box.grow(-u)
	portrait.draw_rect(
		Rect2(gold_box.position, Vector2(gold_box.size.x, u)), PixelTokens.BORDER_GOLD
	)
	portrait.draw_rect(
		Rect2(Vector2(gold_box.position.x, gold_box.end.y - u), Vector2(gold_box.size.x, u)),
		PixelTokens.BORDER_GOLD
	)
	portrait.draw_rect(
		Rect2(gold_box.position, Vector2(u, gold_box.size.y)), PixelTokens.BORDER_GOLD
	)
	portrait.draw_rect(
		Rect2(Vector2(gold_box.end.x - u, gold_box.position.y), Vector2(u, gold_box.size.y)),
		PixelTokens.BORDER_GOLD
	)
	var sheen_box: Rect2 = gold_box.grow(-u)
	portrait.draw_rect(Rect2(sheen_box.position, Vector2(u * 2.0, u)), PixelTokens.TEXT_FOCUS)
	portrait.draw_rect(Rect2(sheen_box.position, Vector2(u, u * 2.0)), PixelTokens.TEXT_FOCUS)


static func _tone_gradient(tone: String) -> Array[Color]:
	match tone:
		"enemy":
			return [PixelTokens.TONE_ENEMY_TOP, PixelTokens.TONE_ENEMY_BOTTOM]
		"narration":
			return [PixelTokens.TONE_NARRATION_TOP, PixelTokens.TONE_NARRATION_BOTTOM]
		"notice":
			return [PixelTokens.TONE_NOTICE_TOP, PixelTokens.TONE_NOTICE_BOTTOM]
		_:
			return [PixelTokens.TONE_ALLY_TOP, PixelTokens.TONE_ALLY_BOTTOM]
