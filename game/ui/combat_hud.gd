# 战前攻击预测与独立战斗双态 HUD（由 features/battle/combat_hud.gd 迁入共享设计系统）。
# 改用进程级共享 UiAssets 缓存（不再私建 74 张贴图副本），支持 set_safe_area 安全区适配并保持抖动与位图数字精度。
extends Control

const DomainEnums = preload("res://core/domain_enums.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")
const SHAKE_INSET: float = 9.0

var independent: bool = false
var hp: Dictionary = {}
var shake := Vector2.ZERO
var safe_area: Rect2 = Rect2()
var bottom_inset: float = 0.0
var _assets: UiAssets
var _units: Array = []
var _forecasts: Dictionary = {}
var _interface: Dictionary = {}
var _metadata: Dictionary = {}
var _textures: Dictionary = {}


# 绑定共享 UiAssets 贴图字典与战斗 HUD 布局元数据（零重复纹理加载，支持换关幂等重绑）。
func setup(content: Dictionary, shared_assets: UiAssets = null) -> void:
	_interface = content["interface"]
	_metadata = _interface["battleHud"]
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	_textures = _assets.textures_dictionary()
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if not resized.is_connected(queue_redraw):
		resized.connect(queue_redraw)
	queue_redraw()


# 设置安全区矩形，确保地图攻击预测顶底面板避开挖孔屏与底部系统手势区。
func set_safe_area(area: Rect2) -> void:
	if safe_area == area:
		return
	safe_area = area
	queue_redraw()


# 绑定交战双方预测数据与显示模式（battle_mode 为 true 时进入独立战斗分段血条模式）。
func present(preview: Dictionary, battle_mode: bool) -> void:
	_units = preview["participants"].duplicate()
	if not _units.is_empty() and int(_units[0]["faction"]) == DomainEnums.Faction.ENEMY:
		_units.reverse()
	_forecasts = preview["forecasts"]
	independent = battle_mode
	hp.clear()
	for actor: Dictionary in _units:
		hp[int(actor["id"])] = int(actor["hp"])
	shake = Vector2.ZERO
	queue_redraw()


# 更新独立战斗帧中的实时生命值与受击横向震屏偏移。
func set_display(state: Dictionary) -> void:
	hp = state["hp"]
	var bg_offset: Array = state["backgroundOffset"]
	shake = Vector2(float(bg_offset[0]), float(bg_offset[1]))
	queue_redraw()


func _effective_area() -> Rect2:
	if safe_area.has_area():
		var clipped: Rect2 = safe_area.intersection(Rect2(Vector2.ZERO, size))
		if clipped.has_area():
			var w: float = minf(clipped.size.x, clipped.size.y * 0.75)
			return Rect2(
				Vector2(clipped.position.x + (clipped.size.x - w) * 0.5, clipped.position.y),
				Vector2(w, clipped.size.y)
			)
	return PixelTheme.portrait_area(size)


func _draw() -> void:
	if _units.is_empty() or _metadata.is_empty():
		return
	var area: Rect2 = _effective_area()
	if area.size.x <= 0.0 or area.size.y <= 0.0:
		return
	if not independent:
		_draw_modern_forecast(area)
		return
	var factor: float = area.size.x / 240.0
	var reference: Dictionary = _metadata["nativeReferenceLayout"]
	var origin := Vector2(area.position.x, area.position.y + (area.size.y - 320.0 * factor) * 0.5)
	var content_origin: Vector2 = origin + Vector2(SHAKE_INSET * factor, 0.0)
	for side: int in range(mini(2, _units.size())):
		var actor: Dictionary = _units[side]
		var position_arr: Array = reference["topRect" if side == 0 else "bottomRect"]
		var rect := Rect2(
			Vector2(float(position_arr[0]), float(position_arr[1])),
			Vector2(float(position_arr[2]), float(position_arr[3]))
		)
		var style: String = "battle_hud_" + ("top" if side == 0 else "bottom")
		if _textures.has(style):
			draw_texture_rect(
				_textures[style], Rect2(origin + rect.position * factor, rect.size * factor), false
			)
		var prediction_y: float = float(
			_metadata["predictionRow"]["topY" if side == 0 else "bottomY"]
		)
		var forecast: Dictionary = _forecasts[str(int(actor["id"]))]
		for column: Dictionary in _metadata["forecastColumns"]:
			var start: Vector2 = Vector2(float(column["nativeX"]), prediction_y) + shake
			_draw_icon(str(column["icon"]), content_origin + start * factor, factor)
			var field: String = "damage" if column["id"] == "attack" else str(column["id"])
			var value: String = str(int(forecast[field])) if bool(forecast["canAttack"]) else "--"
			_draw_number(
				value, content_origin + (start + Vector2(26.0, 6.0)) * factor, factor, true
			)
		var current: int = int(hp[int(actor["id"])])
		var point: Array = _metadata["currentHp"]["textOriginTop" if side == 0 else "textOriginBottom"]
		_draw_number(
			str(current),
			content_origin + (Vector2(float(point[0]), float(point[1])) + shake) * factor,
			factor,
			true
		)
		_draw_segments(side, current, int(actor["maxHp"]), content_origin, factor)


func _draw_modern_forecast(area: Rect2) -> void:
	var u: int = PixelTokens.integer_scale(area)
	var bar_h: float = maxf(68.0, float(28 * u))
	var font: Font = PixelTheme.FONT
	var body_sz: int = PixelTokens.font_size("body", u)
	var label_sz: int = PixelTokens.font_size("label", u)
	for side: int in range(mini(2, _units.size())):
		var actor: Dictionary = _units[side]
		var forecast: Dictionary = _forecasts[str(int(actor["id"]))]
		var is_enemy: bool = int(actor.get("faction", 0)) == DomainEnums.Faction.ENEMY
		var y0: float = area.position.y if side == 0 else area.end.y - bottom_inset - bar_h
		var bar := Rect2(area.position.x, y0, area.size.x, bar_h)
		draw_rect(bar, PixelTokens.BG_HEADER)
		var edge_y: float = bar.end.y - 1.0 if side == 0 else bar.position.y
		draw_rect(
			Rect2(bar.position.x, edge_y, bar.size.x, 2.0 if is_enemy else 1.0),
			PixelTokens.FACTION_ENEMY if is_enemy else PixelTokens.BORDER_METAL
		)
		draw_rect(
			Rect2(bar.position.x, bar.position.y, 3.0, bar.size.y),
			PixelTokens.faction_color(int(actor.get("faction", 0)))
		)
		var pad_x: float = 12.0
		var row1_y: float = bar.position.y + bar_h * 0.34 + font.get_ascent(body_sz) * 0.35
		var row2_y: float = bar.position.y + bar_h * 0.78 + font.get_ascent(label_sz) * 0.35
		var cursor_x: float = bar.position.x + pad_x
		var weapon_id: int = int(forecast.get("weapon", 0))
		var w_name: String = str(actor.get("name", ""))
		if weapon_id > 0 and _interface["items"].has(str(weapon_id)):
			var meta: Dictionary = _interface["items"][str(weapon_id)]
			var icon_key: Variant = meta.get("icon")
			if icon_key is String and _textures.has(icon_key):
				var icon_sz: float = maxf(16.0, float(8 * u))
				draw_texture_rect(
					_textures[icon_key],
					Rect2(cursor_x, bar.position.y + (bar_h * 0.5 - icon_sz) * 0.5, icon_sz, icon_sz),
					false
				)
				cursor_x += icon_sz + 6.0
			w_name = str(meta.get("name", {}).get("text", w_name))
		draw_string(font, Vector2(cursor_x, row1_y), w_name, 0, -1.0, body_sz, PixelTokens.TEXT_PRIMARY)
		cursor_x += font.get_string_size(w_name, 0, -1, body_sz).x + 6.0
		if bool(forecast.get("canAttack", false)):
			var adv: int = int(forecast.get("advantage", 0))
			if adv != 0:
				var adv_col: Color = PixelTokens.TEXT_POSITIVE if adv > 0 else PixelTokens.TEXT_DANGER
				draw_string(font, Vector2(cursor_x, row1_y), "↑" if adv > 0 else "↓", 0, -1.0, body_sz, adv_col)
				cursor_x += float(body_sz) * 0.75
			if bool(forecast.get("double", false)):
				draw_string(font, Vector2(cursor_x, row1_y), "×2", 0, -1.0, body_sz, PixelTokens.TEXT_GOLD)
		var cur_hp: int = int(hp.get(int(actor["id"]), int(actor["hp"])))
		var hp_str: String = "HP %d/%d" % [cur_hp, int(actor["maxHp"])]
		var hp_w: float = font.get_string_size(hp_str, 0, -1, body_sz).x
		draw_string(
			font, Vector2(bar.end.x - pad_x - hp_w, row1_y), hp_str, 0, -1.0, body_sz, PixelTokens.TEXT_FOCUS
		)
		var can_atk: bool = bool(forecast.get("canAttack", false))
		var stats: Array[Array] = [
			["威力", str(int(forecast["damage"])) if can_atk else "--"],
			["命中", ("%d%%" % int(forecast["hit"])) if can_atk else "--"],
			["必杀", ("%d%%" % int(forecast["critical"])) if can_atk else "--"],
		]
		var col_w: float = (bar.size.x - pad_x * 2.0) / 3.0
		for ci: int in range(3):
			var cx: float = bar.position.x + pad_x + float(ci) * col_w
			var lbl: String = str(stats[ci][0]) + " "
			draw_string(font, Vector2(cx, row2_y), lbl, 0, -1.0, label_sz, PixelTokens.TEXT_SECONDARY)
			var lw: float = font.get_string_size(lbl, 0, -1, label_sz).x
			draw_string(
				font, Vector2(cx + lw, row2_y), str(stats[ci][1]), 0, -1.0, label_sz, PixelTokens.TEXT_PRIMARY
			)


func _draw_forecast_details(
	actor: Dictionary, forecast: Dictionary, current: int, y: float, origin: Vector2, factor: float
) -> void:
	var row: float = y + 13.0
	var weapon: int = int(forecast["weapon"])
	if weapon > 0 and _interface["items"].has(str(weapon)):
		var icon_key: Variant = _interface["items"][str(weapon)].get("icon")
		if icon_key is String and _textures.has(icon_key):
			var weapon_tex: Texture2D = _textures[icon_key]
			_draw_icon(
				icon_key, origin + Vector2(26.0 - weapon_tex.get_width(), row) * factor, factor
			)
	if bool(forecast["canAttack"]):
		var advantage: int = int(forecast["advantage"])
		if advantage != 0:
			var arrow: String = str(
				_metadata["forecast"]["advantageUp" if advantage > 0 else "advantageDown"]
			)
			if _textures.has(arrow):
				var arrow_tex: Texture2D = _textures[arrow]
				_draw_icon(
					arrow, origin + Vector2(13.0 - arrow_tex.get_width(), row) * factor, factor
				)
		if bool(forecast["double"]):
			_draw_number("*2", origin + Vector2(26.0, row) * factor, factor, false)
	var bar := Rect2(origin + Vector2(80.0, row + 2.0) * factor, Vector2(80.0, 6.0) * factor)
	var empty: Texture2D = _textures.get("map_hud_hp_empty")
	var full: Texture2D = _textures.get("map_hud_hp_full")
	if empty != null:
		draw_texture_rect(empty, bar, false)
	var max_hp: int = maxi(1, int(actor["maxHp"]))
	var ratio: float = clampf(float(current) / float(max_hp), 0.0, 1.0)
	if ratio > 0.0 and full != null:
		draw_texture_rect_region(
			full,
			Rect2(bar.position, Vector2(bar.size.x * ratio, bar.size.y)),
			Rect2(0.0, 0.0, full.get_width() * ratio, full.get_height())
		)
	_draw_number(
		"%d/%d" % [current, int(actor["maxHp"])],
		origin + Vector2(160.0, row) * factor,
		factor,
		false
	)


func _draw_segments(side: int, current: int, maximum: int, origin: Vector2, factor: float) -> void:
	var definition: Dictionary = _metadata["segmentedHpBar"]
	var point: Array = definition["topOrigin" if side == 0 else "bottomOrigin"]
	var start: Vector2 = Vector2(float(point[0]), float(point[1])) + shake
	for state: Array in [
		[maximum, str(definition["emptyTexture"])],
		[current, str(definition["fullTexture"])],
	]:
		var tex_key: String = str(state[1])
		if not _textures.has(tex_key):
			continue
		var seg_tex: Texture2D = _textures[tex_key]
		var pixels: int = int(state[0]) * int(definition["pixelsPerHp"])
		var width: int = int(definition["segmentWidth"])
		var height: int = int(definition["segmentHeight"])
		var index: int = 0
		while pixels > 0:
			var count: int = mini(width, pixels)
			var column: int = index if index < 2 else index - 2
			var row: int = 0 if index < 2 else 1
			var cut: int = int(definition["firstSegmentClipLeftPixels"]) if column == 0 else 0
			if count > cut:
				var seg_pos: Vector2 = (
					origin
					+ (
						(start + Vector2(float(column * width + cut), float(row * (height + 2))))
						* factor
					)
				)
				draw_texture_rect_region(
					seg_tex,
					Rect2(seg_pos, Vector2(float(count - cut), float(height)) * factor),
					Rect2(float(cut), 0.0, float(count - cut), float(height))
				)
			pixels -= count
			index += 1


func _draw_corners(side: int, panel: Rect2, factor: float) -> void:
	var left_key: String = "corner_2" if side == 0 else "corner_0"
	var right_key: String = "corner_3" if side == 0 else "corner_1"
	if not _textures.has(left_key) or not _textures.has(right_key):
		return
	var left: Texture2D = _textures[left_key]
	var right: Texture2D = _textures[right_key]
	var y: float = panel.end.y if side == 0 else panel.position.y - left.get_height() * factor
	_draw_icon(left_key, Vector2(panel.position.x, y), factor)
	_draw_icon(right_key, Vector2(panel.end.x - right.get_width() * factor, y), factor)


func _draw_icon(key: String, pos: Vector2, factor: float) -> void:
	if not _textures.has(key):
		return
	var texture: Texture2D = _textures[key]
	var offset: Vector2 = _assets.texture_offset(key)
	draw_texture_rect(texture, Rect2(pos + offset * factor, texture.get_size() * factor), false)


func _draw_number(value: String, pos: Vector2, factor: float, centered: bool) -> void:
	var font_def: Dictionary = _metadata["numberFont"]
	var glyphs: Dictionary = font_def["glyphs"]
	var start: Vector2 = pos
	if centered:
		start.y -= floorf(float(font_def["height"]) * 0.5) * factor
	var advance_px: float = float(int(font_def["advance"])) * factor
	for character: String in value:
		if glyphs.has(character):
			_draw_icon(str(glyphs[character]), start, factor)
		start.x += advance_px
