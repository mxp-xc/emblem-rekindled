# 开场与章间滚屏序章演出视图（由 features/dialogue/prologue.gd 迁入共享设计系统）。
# 统一消费 UiAssets 贴图缓存、PixelTheme 中文禁则换行与 PixelTokens 语义色，为滚屏正文增加 1px 暗影以强化暗底可读性。
extends Control

signal completed

const FONT = preload("res://ui/fonts/NotoSansCJKsc-Regular.woff2")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

var safe_area: Rect2 = Rect2()
var _assets: RefCounted
var _images: Dictionary = {}
var _lines: PackedStringArray = PackedStringArray()
var _scroll_y: int = 0
var _first_line: int = 0
var _fade: int = 0
var _ending: bool = false
var _finished: bool = false
var _scene_x: int = 0
var _scene_scroll: int = 0
var _intro_image: Texture2D


# 绑定共享剧情插画贴图，可选自动载入并展示默认 boot 序章段落（支持换关幂等重绑）。
func setup(
	content: Dictionary, shared_assets: RefCounted = null, auto_present_boot: bool = true
) -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.call("bind_content", content)
	_images.clear()
	for key: String in ["intro0", "scene0", "scene1", "scene2"]:
		var tex: Texture2D = _assets.call("story_image", key)
		if tex != null:
			_images[key] = tex
	if not resized.is_connected(queue_redraw):
		resized.connect(queue_redraw)
	if auto_present_boot:
		var story: Variant = content.get("story", {})
		if story is Dictionary and story.get("sequences") is Dictionary:
			var boot: Variant = story["sequences"].get("boot", [])
			if boot is Array and not boot.is_empty() and boot[0] is Dictionary:
				var boot_text: String = str(boot[0].get("text", {}).get("text", ""))
				present(boot_text, _images.get("intro0"))
		show()
	else:
		hide()


# 设置可选安全区，未指定时使用标准竖屏 3:4 居中区域。
func set_safe_area(area: Rect2) -> void:
	safe_area = area
	queue_redraw()


# 展示一段滚屏序言文本与顶部过场插画。
func present(text: String, image: Texture2D = null) -> void:
	_intro_image = image
	_lines = PixelTheme.wrap_text(text, 240.0, 13)
	var area: Rect2 = _display_area()
	var factor: float = maxf(0.25, area.size.x / 240.0)
	_scroll_y = floori(area.size.y / factor) - 19
	_first_line = 0
	_fade = 0
	_ending = false
	_finished = false
	_scene_x = 0
	_scene_scroll = 0
	show()
	queue_redraw()


# 触发 6 帧原版淡出跳过过渡。
func skip() -> void:
	if not _ending:
		_ending = true
		_fade = 6


# 推进一帧序章逻辑时钟（顶部背景层视差滚动、文字上移与渐隐退出）。
func tick() -> void:
	if _finished:
		return
	if _scene_x < 138:
		_scene_x += 1
		_scene_scroll = (_scene_scroll + 1) % 80
	if _ending:
		_fade -= 1
		if _fade < 0:
			_finished = true
			completed.emit()
	elif _fade < 6:
		_fade += 1
	else:
		_scroll_y -= 1
		if _scroll_y < 70:
			_scroll_y += 19
			_first_line += 1
		if _first_line >= _lines.size():
			skip()
	queue_redraw()


func _display_area() -> Rect2:
	if safe_area.has_area():
		var clipped: Rect2 = safe_area.intersection(Rect2(Vector2.ZERO, size))
		if clipped.has_area():
			return (
				PixelTheme.portrait_area(clipped.size)
				if clipped.position == Vector2.ZERO
				else Rect2(
					Vector2(
						(
							clipped.position.x
							+ (clipped.size.x - minf(clipped.size.x, clipped.size.y * 0.75)) * 0.5
						),
						clipped.position.y
					),
					Vector2(minf(clipped.size.x, clipped.size.y * 0.75), clipped.size.y)
				)
			)
	return PixelTheme.portrait_area(size)


func _draw() -> void:
	if _images.is_empty():
		return
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BORDER_OUTER)
	var area: Rect2 = _display_area()
	var factor: float = maxf(0.25, area.size.x / 240.0)
	var height: float = area.size.y / factor
	if _intro_image != null:
		draw_rect(
			Rect2(area.position, Vector2(240.0, 70.0) * factor), PixelTokens.PROLOGUE_CRIMSON_DARK
		)
		draw_rect(
			Rect2(area.position, Vector2(240.0, 35.0) * factor), PixelTokens.PROLOGUE_CRIMSON_LIGHT
		)
		for x: int in range(-_scene_scroll, 240, 81):
			_draw_art("scene0", Vector2(float(x), 0.0), area.position, factor)
		for x: int in range(_scene_scroll - 81, 240, 81):
			_draw_art("scene2", Vector2(float(x), 51.0), area.position, factor)
		_draw_art("scene1", Vector2(float(_scene_x - 138), 0.0), area.position, factor)
		draw_texture_rect(
			_intro_image,
			Rect2(area.position + Vector2(63.0, 0.0) * factor, _intro_image.get_size() * factor),
			false
		)
	var darkness: float = 1.0 - clampf(float(_fade) / 6.0, 0.0, 1.0)
	var veil := Color(
		PixelTokens.BORDER_OUTER.r, PixelTokens.BORDER_OUTER.g, PixelTokens.BORDER_OUTER.b, darkness
	)
	draw_rect(Rect2(area.position, Vector2(240.0, height if _ending else 70.0) * factor), veil)
	var y: int = _scroll_y
	var font_size: int = maxi(8, roundi(13.0 * factor))
	var shadow_px: float = maxf(1.0, floorf(factor))
	for index: int in range(_first_line, _lines.size()):
		if float(y) >= height - 19.0:
			break
		var opacity: float = clampf(minf(float(y - 70), height - 19.0 - float(y)) / 19.0, 0.0, 1.0)
		if _ending:
			opacity *= clampf(float(_fade) / 6.0, 0.0, 1.0)
		var baseline_pos: Vector2 = (
			area.position
			+ Vector2(0.0, float(y + 3)) * factor
			+ Vector2(0.0, FONT.get_ascent(font_size))
		)
		var shadow_col := Color(
			PixelTokens.TEXT_SHADOW.r,
			PixelTokens.TEXT_SHADOW.g,
			PixelTokens.TEXT_SHADOW.b,
			PixelTokens.TEXT_SHADOW.a * opacity
		)
		var fg_col := Color(
			PixelTokens.TEXT_PRIMARY.r,
			PixelTokens.TEXT_PRIMARY.g,
			PixelTokens.TEXT_PRIMARY.b,
			opacity
		)
		draw_string(
			FONT,
			baseline_pos + Vector2(shadow_px, shadow_px),
			_lines[index],
			HORIZONTAL_ALIGNMENT_CENTER,
			area.size.x,
			font_size,
			shadow_col
		)
		draw_string(
			FONT,
			baseline_pos,
			_lines[index],
			HORIZONTAL_ALIGNMENT_CENTER,
			area.size.x,
			font_size,
			fg_col
		)
		y += 19
	if area.position.x > 0.0:
		draw_rect(Rect2(0.0, 0.0, area.position.x, size.y), PixelTokens.BORDER_OUTER)
		draw_rect(
			Rect2(area.end.x, 0.0, maxf(0.0, size.x - area.end.x), size.y), PixelTokens.BORDER_OUTER
		)


func _draw_art(key: String, pos: Vector2, origin: Vector2, factor: float) -> void:
	if not _images.has(key):
		return
	var texture: Texture2D = _images[key]
	draw_texture_rect(texture, Rect2(origin + pos * factor, texture.get_size() * factor), false)
