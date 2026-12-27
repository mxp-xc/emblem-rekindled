# 像素战棋全局 Theme 工厂、零 GPU 回读精灵图标裁剪与中文禁则换行工具。
# 按整数像素倍率 px_scale 生成并缓存完整像素风 Theme（覆盖 PanelContainer/Button/CheckButton/HSlider/ScrollBar）。
extends RefCounted

const FONT = preload("res://ui/fonts/NotoSansCJKsc-Regular.woff2")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const KINSOKU_LINE_START: String = "，。！？、：；）】》”’」』"

static var _sprite_icon_cache: Dictionary = {}
static var _theme_cache: Dictionary = {}


# 计算视口内居中的 3:4 竖屏基准区域（兼容既有坐标投影与独立战斗画布）。
static func portrait_area(viewport_size: Vector2) -> Rect2:
	var width: float = minf(viewport_size.x, viewport_size.y * 0.75)
	return Rect2(Vector2((viewport_size.x - width) / 2.0, 0.0), Vector2(width, viewport_size.y))


# 零 GPU 回读紧裁剪精灵图标：优先消费图集加载器注入的 used_rect 元数据并静态缓存 AtlasTexture。
static func sprite_icon(texture: Texture2D) -> Texture2D:
	if texture == null:
		return null
	var cache_key: String = (
		texture.resource_path
		if not texture.resource_path.is_empty()
		else "id:%d" % texture.get_instance_id()
	)
	if _sprite_icon_cache.has(cache_key):
		var cached: Variant = _sprite_icon_cache[cache_key]
		if cached is AtlasTexture and cached.atlas == texture:
			return cached
		if cached == texture:
			return texture
	var used := Rect2i()
	var has_meta_rect: bool = false
	if texture.has_meta("used_rect"):
		var meta_rect: Variant = texture.get_meta("used_rect")
		if meta_rect is Rect2i:
			used = meta_rect
			has_meta_rect = true
		elif meta_rect is Rect2:
			used = Rect2i(meta_rect)
			has_meta_rect = true
	if not has_meta_rect:
		var image: Image = texture.get_image()
		if image != null:
			used = image.get_used_rect()
	if not used.has_area():
		_sprite_icon_cache[cache_key] = texture
		return texture
	var icon := AtlasTexture.new()
	icon.atlas = texture
	icon.region = Rect2(used)
	icon.filter_clip = true
	_sprite_icon_cache[cache_key] = icon
	return icon


# 按像素宽度自动折行：支持显式 \n 分段与中文行首避头标点禁则，防止标点孤立落入行首。
static func wrap_text(
	text: String, width: float, font_size: int, font: Font = FONT
) -> PackedStringArray:
	var active_font: Font = font if font != null else FONT
	var lines := PackedStringArray()
	for paragraph: String in text.split("\n"):
		var line: String = ""
		for character: String in paragraph:
			var candidate: String = line + character
			if (
				not line.is_empty()
				and (
					(
						active_font
						. get_string_size(candidate, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
						. x
					)
					> width
				)
			):
				if KINSOKU_LINE_START.contains(character) and line.length() >= 2:
					var split_at: int = _kinsoku_pull_index(line)
					var pulled: String = line.substr(split_at) + character
					if (
						split_at > 0
						and (
							(
								active_font
								. get_string_size(pulled, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
								. x
							)
							<= width
						)
					):
						lines.append(line.substr(0, split_at))
						line = pulled
						continue
				lines.append(line)
				line = character
			else:
				line = candidate
		lines.append(line)
	return lines


# 清空静态图标与 Theme 缓存。
static func clear_caches() -> void:
	_sprite_icon_cache.clear()
	_theme_cache.clear()


# 按整数像素倍率 px_scale 构建（并缓存复用）完整像素战棋 Theme。
func create(interface_data: Dictionary, directory: String = "", px_scale: int = 3) -> Theme:
	var scale: int = maxi(1, px_scale)
	var frame_path: String = _resolve_window_frame_path(interface_data, directory)
	var cache_key: String = "%s@%d" % [frame_path, scale]
	if not frame_path.is_empty() and _theme_cache.has(cache_key):
		var cached: Variant = _theme_cache[cache_key]
		if cached is Theme:
			return cached
	var result := Theme.new()
	result.default_font = FONT
	result.default_font_size = PixelTokens.font_size("caption", scale)
	_configure_labels(result, scale)
	_configure_panel(result, frame_path, scale)
	_configure_buttons(result, scale)
	_configure_check_controls(result, scale)
	_configure_sliders(result, scale)
	_configure_scrollbars(result, scale)
	if not frame_path.is_empty():
		_theme_cache[cache_key] = result
	return result


static func _kinsoku_pull_index(line: String) -> int:
	var idx: int = line.length() - 1
	while idx > 0 and KINSOKU_LINE_START.contains(line.substr(idx, 1)):
		idx -= 1
	return idx


static func _resolve_window_frame_path(interface_data: Dictionary, directory: String) -> String:
	var textures: Variant = interface_data.get("textures", {})
	if not textures is Dictionary or not textures.get("window_frame") is Dictionary:
		return ""
	var raw: Variant = textures["window_frame"].get("texture")
	if not raw is String or raw.is_empty():
		return ""
	if raw.begins_with("res://") or raw.begins_with("user://"):
		return raw
	if directory.is_empty():
		return "res://" + raw.trim_prefix("/")
	return directory.path_join(raw)


static func _configure_labels(theme: Theme, scale: int) -> void:
	var shadow_offset: int = maxi(1, scale / 2)
	theme.set_color("font_color", "Label", PixelTokens.TEXT_PRIMARY)
	theme.set_color("font_shadow_color", "Label", PixelTokens.TEXT_SHADOW)
	theme.set_constant("shadow_offset_x", "Label", shadow_offset)
	theme.set_constant("shadow_offset_y", "Label", shadow_offset)


static func _configure_panel(theme: Theme, frame_path: String, scale: int) -> void:
	if not frame_path.is_empty() and ResourceLoader.exists(frame_path):
		var loaded: Resource = load(frame_path)
		if loaded is Texture2D:
			var image: Image = loaded.get_image().duplicate()
			image.resize(
				image.get_width() * scale, image.get_height() * scale, Image.INTERPOLATE_NEAREST
			)
			var panel := StyleBoxTexture.new()
			panel.texture = ImageTexture.create_from_image(image)
			panel.set_texture_margin_all(5 * scale)
			panel.content_margin_left = 8 * scale
			panel.content_margin_right = 8 * scale
			panel.content_margin_top = 6 * scale
			panel.content_margin_bottom = 6 * scale
			theme.set_stylebox("panel", "PanelContainer", panel)
			return
	var fallback := _pixel_box(
		PixelTokens.BG_SURFACE, PixelTokens.BORDER_METAL, scale, 8 * scale, 6 * scale
	)
	theme.set_stylebox("panel", "PanelContainer", fallback)


static func _configure_buttons(theme: Theme, scale: int) -> void:
	var pad_x: int = 5 * scale
	var pad_y: int = 3 * scale
	var border_px: int = maxi(1, scale / 2)
	var normal := _pixel_box(
		PixelTokens.BG_ELEVATED, PixelTokens.BORDER_METAL, border_px, pad_x, pad_y
	)
	var hover := _pixel_box(
		PixelTokens.ROW_HOVER, PixelTokens.BORDER_HIGHLIGHT, border_px, pad_x, pad_y
	)
	var pressed := _pixel_box(
		PixelTokens.ROW_PRESSED, PixelTokens.BORDER_GOLD, border_px, pad_x, pad_y
	)
	pressed.content_margin_top = pad_y + maxi(1, scale / 2)
	pressed.content_margin_bottom = maxi(0, pad_y - maxi(1, scale / 2))
	var disabled := _pixel_box(
		PixelTokens.BG_SURFACE, PixelTokens.BORDER_OUTER, border_px, pad_x, pad_y
	)
	var focus := _pixel_box(
		PixelTokens.ROW_SELECTED, PixelTokens.BORDER_GOLD, maxi(2, scale - 1), pad_x, pad_y
	)
	theme.set_stylebox("normal", "Button", normal)
	theme.set_stylebox("hover", "Button", hover)
	theme.set_stylebox("pressed", "Button", pressed)
	theme.set_stylebox("disabled", "Button", disabled)
	theme.set_stylebox("focus", "Button", focus)
	theme.set_color("font_color", "Button", PixelTokens.TEXT_PRIMARY)
	theme.set_color("font_hover_color", "Button", PixelTokens.TEXT_FOCUS)
	theme.set_color("font_focus_color", "Button", PixelTokens.TEXT_FOCUS)
	theme.set_color("font_pressed_color", "Button", PixelTokens.TEXT_GOLD)
	theme.set_color("font_hover_pressed_color", "Button", PixelTokens.TEXT_GOLD)
	theme.set_color("font_disabled_color", "Button", PixelTokens.TEXT_MUTED)


static func _configure_check_controls(theme: Theme, scale: int) -> void:
	var on_tex: Texture2D = _build_toggle_texture(scale, true, false)
	var off_tex: Texture2D = _build_toggle_texture(scale, false, false)
	var on_dis: Texture2D = _build_toggle_texture(scale, true, true)
	var off_dis: Texture2D = _build_toggle_texture(scale, false, true)
	for type_name: String in ["CheckButton", "CheckBox"]:
		theme.set_icon("checked", type_name, on_tex)
		theme.set_icon("unchecked", type_name, off_tex)
		theme.set_icon("checked_disabled", type_name, on_dis)
		theme.set_icon("unchecked_disabled", type_name, off_dis)
		theme.set_icon("checked_mirrored", type_name, on_tex)
		theme.set_icon("unchecked_mirrored", type_name, off_tex)
		theme.set_icon("checked_disabled_mirrored", type_name, on_dis)
		theme.set_icon("unchecked_disabled_mirrored", type_name, off_dis)
		theme.set_color("font_color", type_name, PixelTokens.TEXT_PRIMARY)
		theme.set_color("font_hover_color", type_name, PixelTokens.TEXT_FOCUS)
		theme.set_color("font_focus_color", type_name, PixelTokens.TEXT_FOCUS)
		theme.set_color("font_pressed_color", type_name, PixelTokens.TEXT_GOLD)
		theme.set_color("font_disabled_color", type_name, PixelTokens.TEXT_MUTED)
		theme.set_constant("h_separation", type_name, 4 * scale)


static func _configure_sliders(theme: Theme, scale: int) -> void:
	var border_px: int = maxi(1, scale / 2)
	var track := _pixel_box(
		PixelTokens.BG_DEEP, PixelTokens.BORDER_METAL, border_px, 2 * scale, 3 * scale
	)
	var fill := _pixel_box(
		PixelTokens.TONE_ALLY_BOTTOM, PixelTokens.BORDER_GOLD, border_px, 2 * scale, 3 * scale
	)
	var fill_hi := _pixel_box(
		PixelTokens.BORDER_GOLD, PixelTokens.TEXT_FOCUS, border_px, 2 * scale, 3 * scale
	)
	theme.set_stylebox("slider", "HSlider", track)
	theme.set_stylebox("grabber_area", "HSlider", fill)
	theme.set_stylebox("grabber_area_highlight", "HSlider", fill_hi)
	theme.set_icon("grabber", "HSlider", _build_slider_knob(scale, false, false))
	theme.set_icon("grabber_highlight", "HSlider", _build_slider_knob(scale, true, false))
	theme.set_icon("grabber_disabled", "HSlider", _build_slider_knob(scale, false, true))


static func _configure_scrollbars(theme: Theme, scale: int) -> void:
	var border_px: int = 1
	var v_track := _pixel_box(
		PixelTokens.BG_DEEP, PixelTokens.BORDER_OUTER, border_px, 2 * scale, scale
	)
	var h_track := _pixel_box(
		PixelTokens.BG_DEEP, PixelTokens.BORDER_OUTER, border_px, scale, 2 * scale
	)
	var grab := _pixel_box(PixelTokens.BORDER_METAL, PixelTokens.BORDER_OUTER, border_px, 0, 0)
	var grab_hi := _pixel_box(
		PixelTokens.BORDER_HIGHLIGHT, PixelTokens.BORDER_GOLD, border_px, 0, 0
	)
	var grab_press := _pixel_box(PixelTokens.BORDER_GOLD, PixelTokens.TEXT_FOCUS, border_px, 0, 0)
	theme.set_stylebox("scroll", "VScrollBar", v_track)
	theme.set_stylebox("scroll_focus", "VScrollBar", v_track)
	theme.set_stylebox("scroll", "HScrollBar", h_track)
	theme.set_stylebox("scroll_focus", "HScrollBar", h_track)
	for bar_type: String in ["VScrollBar", "HScrollBar"]:
		theme.set_stylebox("grabber", bar_type, grab)
		theme.set_stylebox("grabber_highlight", bar_type, grab_hi)
		theme.set_stylebox("grabber_pressed", bar_type, grab_press)


# 构造无背景像素边距占位盒，供功能界面统一替代手写 StyleBoxEmpty.new() 与透明 StyleBoxFlat 补丁。
static func empty_box(margin_x: float = 0.0, margin_y: float = 0.0) -> StyleBoxEmpty:
	var box := StyleBoxEmpty.new()
	box.content_margin_left = margin_x
	box.content_margin_right = margin_x
	box.content_margin_top = margin_y
	box.content_margin_bottom = margin_y
	return box


static func _pixel_box(
	bg: Color, border: Color, border_width: int, margin_x: int, margin_y: int
) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = bg
	box.border_color = border
	box.set_border_width_all(border_width)
	box.set_corner_radius_all(0)
	box.anti_aliasing = false
	box.content_margin_left = margin_x
	box.content_margin_right = margin_x
	box.content_margin_top = margin_y
	box.content_margin_bottom = margin_y
	return box


static func _build_toggle_texture(scale: int, checked: bool, disabled: bool) -> ImageTexture:
	var w: int = 20 * scale
	var h: int = 11 * scale
	var img := Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
	img.fill(PixelTokens.BORDER_OUTER)
	var border_col: Color = (
		PixelTokens.BORDER_METAL
		if disabled
		else (PixelTokens.BORDER_GOLD if checked else PixelTokens.BORDER_METAL)
	)
	img.fill_rect(Rect2i(scale, scale, w - 2 * scale, h - 2 * scale), border_col)
	var track_col: Color = (
		PixelTokens.BG_SURFACE
		if disabled
		else (PixelTokens.TONE_ALLY_BOTTOM if checked else PixelTokens.BG_DEEP)
	)
	img.fill_rect(Rect2i(2 * scale, 2 * scale, w - 4 * scale, h - 4 * scale), track_col)
	var knob_x: int = w - 9 * scale if checked else 2 * scale
	var knob_col: Color = (
		PixelTokens.TEXT_MUTED
		if disabled
		else (PixelTokens.TEXT_GOLD if checked else PixelTokens.TEXT_SECONDARY)
	)
	var sheen_col: Color = PixelTokens.TEXT_FOCUS if checked and not disabled else knob_col
	img.fill_rect(Rect2i(knob_x, 2 * scale, 7 * scale, h - 4 * scale), PixelTokens.BORDER_OUTER)
	img.fill_rect(Rect2i(knob_x + scale, 2 * scale, 5 * scale, h - 4 * scale), knob_col)
	img.fill_rect(Rect2i(knob_x + scale, 2 * scale, 5 * scale, scale), sheen_col)
	return ImageTexture.create_from_image(img)


static func _build_slider_knob(scale: int, highlighted: bool, disabled: bool) -> ImageTexture:
	var w: int = 8 * scale
	var h: int = 14 * scale
	var img := Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
	img.fill(PixelTokens.BORDER_OUTER)
	var body: Color = (
		PixelTokens.BORDER_METAL
		if disabled
		else (PixelTokens.TEXT_FOCUS if highlighted else PixelTokens.BORDER_GOLD)
	)
	var inner: Color = (
		PixelTokens.BG_ELEVATED
		if disabled
		else (PixelTokens.TEXT_GOLD if highlighted else PixelTokens.BORDER_HIGHLIGHT)
	)
	img.fill_rect(Rect2i(scale, scale, w - 2 * scale, h - 2 * scale), body)
	img.fill_rect(Rect2i(2 * scale, 2 * scale, w - 4 * scale, h - 4 * scale), inner)
	img.fill_rect(Rect2i(3 * scale, 4 * scale, 2 * scale, h - 8 * scale), PixelTokens.BORDER_OUTER)
	return ImageTexture.create_from_image(img)
