# 战场底部实时状态栏 HUD（单位生命/等级/阵营色条 与 TileSet 规则化地形缩略预览）。
# 从 tileset.png + rules.tileTerrain 运行时切图并查询防御/回避加成，接入 PixelSurface、
# PixelHpBar 三段平滑血条与共享 UiAssets 贴图缓存，消除旧 mapTexture / terrain 矩阵依赖与字号层级倒置。
extends Control

const Constants = preload("res://core/domain_constants.gd")
const DomainEnums = preload("res://core/domain_enums.gd")
const PixelHpBar = preload("res://ui/primitives/pixel_hp_bar.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const TOP_BORDER_ONLY_MASK: int = (
	PixelSurface.OMIT_BOTTOM | PixelSurface.OMIT_LEFT | PixelSurface.OMIT_RIGHT
)

var cell: Vector2i = Vector2i(-1, -1)
var actor: Dictionary = {}
var terrain_values: Dictionary = {}

var _content: Dictionary = {}
var _assets: RefCounted = null
var _textures: Dictionary = {}
var _tileset_texture: Texture2D = null
var _tileset_path: String = ""
var _tileset_tile_size: int = Constants.TILE_PIXELS
var _tileset_columns: int = 16
var _name: Label = null
var _hp_bar: Control = null
var _place_name: String = ""
var _last_actor_id: int = -1


# 初始化或原地重绑底部 HUD 数据、共享 UiAssets 与 TileSet 缩略图源。
func setup(data: Dictionary, place_name: String = "", shared_assets: RefCounted = null) -> void:
	_content = data.duplicate()
	_place_name = place_name
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(data)
	_textures = _assets.textures_dictionary()
	_bind_tileset(data)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	if _name == null:
		_name = Label.new()
		_name.name = "NameLabel"
		_name.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_name.add_theme_color_override("font_color", PixelTokens.TEXT_PRIMARY)
		_name.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
		add_child(_name)
		_hp_bar = PixelHpBar.new()
		_hp_bar.name = "HpBar"
		_hp_bar.hide()
		add_child(_hp_bar)
		resized.connect(_layout)
	_last_actor_id = -1
	if not place_name.is_empty():
		present_place(place_name)
	else:
		_name.text = ""
		_hp_bar.hide()
		_layout()
		queue_redraw()


# 同步可变地图网格状态（如开箱后瓦片更新），并刷新当前选中格地形预览。
func set_map_state(state: Dictionary) -> void:
	var map_payload: Variant = state.get("map", state)
	if map_payload is Dictionary:
		_content["map"] = map_payload.duplicate(true)
	if _place_name.is_empty():
		present(cell, actor)


# 展示目标棋盘格上的单位摘要（姓名、等级、平滑血条）或规则化地形防御/回避加成。
func present(selected_cell: Vector2i, selected_actor: Dictionary = {}) -> void:
	_place_name = ""
	cell = selected_cell
	actor = selected_actor
	terrain_values = _compute_terrain_values(selected_cell)
	if not actor.is_empty():
		var uid: int = int(actor.get("id", -1))
		var same_unit: bool = uid >= 0 and uid == _last_actor_id
		_last_actor_id = uid
		_name.text = str(actor.get("name", ""))
		_name.add_theme_color_override("font_color", PixelTokens.TEXT_FOCUS)
		_hp_bar.set_hp(int(actor.get("hp", 0)), int(actor.get("maxHp", 1)), same_unit)
		_hp_bar.show()
	else:
		_last_actor_id = -1
		_name.text = ""
		_hp_bar.hide()
	_layout()
	queue_redraw()


# 展示世界大地图或剧情场景的居中地名标题条。
func present_place(place_name: String) -> void:
	_place_name = place_name
	actor = {}
	terrain_values = {}
	_last_actor_id = -1
	if _hp_bar != null:
		_hp_bar.hide()
	if _name != null:
		_name.text = place_name
		_name.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	_layout()
	queue_redraw()


func _layout() -> void:
	if _name == null or _hp_bar == null or size.y <= 0.0:
		return
	var factor: float = maxf(1.0, size.y / 45.0)
	var u: int = maxi(1, roundi(factor))
	_hp_bar.set_px_scale(u)
	if not _place_name.is_empty():
		var place_sz: int = PixelTokens.font_size("heading", u)
		_name.add_theme_font_size_override("font_size", place_sz)
		_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_name.position = Vector2(0.0, 5.0 * factor)
		_name.size = Vector2(size.x, maxf(0.0, size.y - 5.0 * factor))
	elif not actor.is_empty():
		var name_sz: int = PixelTokens.font_size("body", u)
		_name.add_theme_font_size_override("font_size", name_sz)
		_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		_name.reset_size()
		_name.position = Vector2(14.0 * factor, 6.0 * factor)
		var right_reserve: float = minf(68.0, size.y)
		var hp_x: float = _unit_hp_x(factor)
		var avail_w: float = maxf(
			42.0 * factor, size.x - right_reserve - hp_x * factor - 8.0 * factor
		)
		var bar_w: float = minf(avail_w, 86.0 * factor)
		_hp_bar.position = Vector2(hp_x * factor, 28.0 * factor)
		_hp_bar.size = Vector2(bar_w, maxf(6.0, 6.0 * factor))
	queue_redraw()


func _draw() -> void:
	if size.x <= 0.0 or size.y <= 0.0:
		return
	var factor: float = maxf(1.0, size.y / 45.0)
	var u: int = maxi(1, floori(factor))
	var is_enemy: bool = int(actor.get("faction", -1)) == DomainEnums.Faction.ENEMY
	PixelSurface.draw_surface(
		self,
		Rect2(Vector2.ZERO, size),
		"danger" if is_enemy else "window",
		u,
		_assets,
		false,
		false,
		TOP_BORDER_ONLY_MASK
	)
	_draw_top_corners(factor)
	if not _place_name.is_empty():
		return
	if not actor.is_empty():
		_draw_unit_hud(factor, u)
	elif not terrain_values.is_empty():
		_draw_terrain_hud(factor, u)


func _draw_top_corners(factor: float) -> void:
	for idx: int in range(2):
		var corner: Texture2D = _textures.get("corner_%d" % idx)
		if corner == null:
			continue
		var c_size: Vector2 = corner.get_size() * factor
		var x: float = 0.0 if idx == 0 else size.x - c_size.x
		draw_texture_rect(corner, Rect2(Vector2(x, -c_size.y * 0.5), c_size), false)


func _draw_unit_hud(factor: float, u: int) -> void:
	var top_in: float = float(PixelSurface.BORDER_LAYERS * u)
	var stripe_col: Color = PixelTokens.faction_color(int(actor.get("faction", 0)))
	var stripe_rect := Rect2(
		Vector2(4.0 * factor, top_in + 2.0 * factor),
		Vector2(maxf(3.0, 3.0 * factor), maxf(4.0, size.y - top_in - 5.0 * factor))
	)
	draw_rect(stripe_rect.grow(1.0), PixelTokens.BORDER_OUTER)
	draw_rect(stripe_rect, stripe_col)
	var hud_icons: Dictionary = _content.get("interface", {}).get("mapHud", {}).get("icons", {})
	var hp_x: float = _unit_hp_x(factor)
	var hp_text: String = "%d/%d" % [int(actor.get("hp", 0)), int(actor.get("maxHp", 1))]
	_draw_icon(str(hud_icons.get("hp", "")), Vector2(hp_x, 12.0), factor)
	_draw_number(hp_text, Vector2(hp_x + 28.0, 14.0), factor, u)
	_draw_icon(str(hud_icons.get("level", "")), Vector2(14.0, 29.0), factor)
	_draw_number(str(int(actor.get("level", 1))), Vector2(32.0, 31.0), factor, u)


func _draw_terrain_hud(factor: float, u: int) -> void:
	var thumb_pos := Vector2(10.0 * factor, 13.0 * factor)
	var thumb_size := Vector2(24.0 * factor, 24.0 * factor)
	var thumb_rect := Rect2(thumb_pos, thumb_size)
	draw_rect(thumb_rect.grow(2.0), PixelTokens.BORDER_OUTER)
	draw_rect(thumb_rect.grow(1.0), PixelTokens.BORDER_GOLD)
	draw_rect(thumb_rect, PixelTokens.BG_DEEP)
	var src_rect: Rect2 = _tile_source_rect(cell)
	if _tileset_texture != null and src_rect.has_area():
		draw_texture_rect_region(_tileset_texture, thumb_rect, src_rect)
	var hud_icons: Dictionary = _content.get("interface", {}).get("mapHud", {}).get("icons", {})
	var avoid_str: String = "%+d" % int(terrain_values.get("avoid", 0))
	var def_str: String = "%+d" % int(terrain_values.get("defense", 0))
	_draw_icon(str(hud_icons.get("evasion", "")), Vector2(40.0, 22.0), factor)
	_draw_number(avoid_str, Vector2(66.0, 25.0), factor, u)
	var defense_x: float = 68.0 + float(avoid_str.length() * 8)
	_draw_icon(str(hud_icons.get("defense", "")), Vector2(defense_x, 22.0), factor)
	_draw_number(def_str, Vector2(defense_x + 26.0, 25.0), factor, u)


func _unit_hp_x(factor: float) -> float:
	var name_w: float = _name.get_minimum_size().x / maxf(1.0, factor) if _name != null else 0.0
	return clampf(14.0 + name_w + 8.0, 56.0, 108.0)


func _compute_terrain_values(target_cell: Vector2i) -> Dictionary:
	var map_data: Variant = _content.get("map", {})
	var rules: Variant = _content.get("rules", {})
	if not map_data is Dictionary or not rules is Dictionary:
		return {}
	var width: int = int(map_data.get("width", 0))
	var height: int = int(map_data.get("height", 0))
	if target_cell.x < 0 or target_cell.y < 0 or target_cell.x >= width or target_cell.y >= height:
		return {}
	var tiles: Variant = map_data.get("tiles", [])
	if not tiles is Array or target_cell.y >= tiles.size() or not tiles[target_cell.y] is Array:
		return {}
	var row: Array = tiles[target_cell.y]
	if target_cell.x >= row.size():
		return {}
	var tile_id: int = int(row[target_cell.x])
	var tile_terrain: Variant = rules.get("tileTerrain", [])
	var terrain: int = (
		int(tile_terrain[tile_id])
		if tile_terrain is Array and tile_id >= 0 and tile_id < tile_terrain.size()
		else 0
	)
	var def_list: Variant = rules.get("terrainDefense", [])
	var eva_list: Variant = rules.get("terrainEvasion", [])
	var defense: int = (
		int(def_list[terrain])
		if def_list is Array and terrain >= 0 and terrain < def_list.size()
		else 0
	)
	var avoid: int = (
		int(eva_list[terrain])
		if eva_list is Array and terrain >= 0 and terrain < eva_list.size()
		else 0
	)
	return {"defense": defense, "avoid": avoid}


func _tile_source_rect(target_cell: Vector2i) -> Rect2:
	var map_data: Variant = _content.get("map", {})
	var tileset_data: Variant = _content.get("tileset", {})
	if not map_data is Dictionary or not map_data.get("tiles") is Array:
		return Rect2()
	var rows: Array = map_data["tiles"]
	if target_cell.y < 0 or target_cell.y >= rows.size() or not rows[target_cell.y] is Array:
		return Rect2()
	var row: Array = rows[target_cell.y]
	if target_cell.x < 0 or target_cell.x >= row.size():
		return Rect2()
	var tile_id: int = int(row[target_cell.x])
	var palettes: Dictionary = (
		tileset_data.get("palettes", {}) if tileset_data is Dictionary else {}
	)
	var pal_key: String = str(int(map_data.get("palette", 0)))
	var pal_map: Dictionary = palettes[pal_key] if palettes.get(pal_key) is Dictionary else {}
	var base_map: Dictionary = palettes["0"] if palettes.get("0") is Dictionary else {}
	var key: String = str(tile_id)
	var atlas_idx: int = tile_id
	if pal_map.has(key):
		atlas_idx = int(pal_map[key])
	elif base_map.has(key):
		atlas_idx = int(base_map[key])
	var col: int = atlas_idx % _tileset_columns
	var row_idx: int = atlas_idx / _tileset_columns
	return Rect2(
		float(col * _tileset_tile_size),
		float(row_idx * _tileset_tile_size),
		float(_tileset_tile_size),
		float(_tileset_tile_size)
	)


func _bind_tileset(data: Dictionary) -> void:
	var tileset_data: Variant = data.get("tileset", {})
	if not tileset_data is Dictionary:
		return
	var directory: String = str(data.get("entry", {}).get("resourceDirectory", ""))
	var raw_tex: String = str(tileset_data.get("texture", ""))
	var tex_path: String = _resolve_path(directory, raw_tex)
	if not tex_path.is_empty() and tex_path != _tileset_path and ResourceLoader.exists(tex_path):
		_tileset_texture = load(tex_path) as Texture2D
		_tileset_path = tex_path
	_tileset_tile_size = maxi(1, int(tileset_data.get("tileSize", Constants.TILE_PIXELS)))
	_tileset_columns = maxi(1, int(tileset_data.get("columns", 16)))


func _draw_icon(key: String, pos: Vector2, factor: float) -> void:
	if key.is_empty() or not _textures.has(key):
		return
	var texture: Texture2D = _textures[key]
	if texture != null:
		draw_texture_rect(texture, Rect2(pos * factor, texture.get_size() * factor), false)


func _draw_number(value: String, pos: Vector2, factor: float, u: int) -> void:
	var font_def: Dictionary = _content.get("interface", {}).get("battleHud", {}).get(
		"numberFont", {}
	)
	var glyphs: Variant = font_def.get("glyphs", {})
	if glyphs is Dictionary and not glyphs.is_empty():
		var cursor: Vector2 = pos
		var advance: float = float(int(font_def.get("advance", 7)))
		for ch: String in value:
			if glyphs.has(ch):
				_draw_icon(str(glyphs[ch]), cursor, factor)
			cursor.x += advance
		return
	var num_sz: int = PixelTokens.font_size("number", u)
	var baseline: float = pos.y * factor + PixelTheme.FONT.get_ascent(num_sz) * 0.75
	draw_string(
		PixelTheme.FONT,
		Vector2(pos.x * factor + 1.0, baseline + 1.0),
		value,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1.0,
		num_sz,
		PixelTokens.TEXT_SHADOW
	)
	draw_string(
		PixelTheme.FONT,
		Vector2(pos.x * factor, baseline),
		value,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1.0,
		num_sz,
		PixelTokens.TEXT_GOLD
	)


static func _resolve_path(directory: String, raw_path: String) -> String:
	if raw_path.is_empty() or raw_path.begins_with("res://") or raw_path.begins_with("user://"):
		return raw_path
	if directory.is_empty():
		return "res://" + raw_path.trim_prefix("/")
	return directory.path_join(raw_path)
