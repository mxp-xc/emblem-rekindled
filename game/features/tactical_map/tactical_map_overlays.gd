# 战术地图叠加渲染辅助模块：敌方危险区外轮廓点阵、悬停路径终点虚影、单位微型血条与首领/掉落徽记。
# 仅消费 PixelTokens 颜色常量与整数倍率像素对齐，保持克制的古典像素兵棋视觉质感。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const Enums = preload("res://core/domain_enums.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")


# 构建低饱和度棋盘格点阵危险区贴图，避免遮盖地形纹理。
static func build_danger_texture() -> ImageTexture:
	var px: int = Constants.TILE_PIXELS
	var col: Color = PixelTokens.FACTION_ENEMY
	var image := Image.create_empty(px, px, false, Image.FORMAT_RGBA8)
	image.fill(PixelTokens.TRANSPARENT)
	for y: int in range(px):
		for x: int in range(px):
			if (x + y) % 4 == 0:
				image.set_pixel(x, y, Color(col, 0.36))
			elif (x + y) % 2 == 0:
				image.set_pixel(x, y, Color(col, 0.14))
	return ImageTexture.create_from_image(image)


# 两遍合批绘制敌方危险区（底层稀疏点阵 + 仅在外边界绘制 1px 暗红描边，内部无杂乱网格线）。
static func draw_danger_zone(
	canvas: CanvasItem,
	cells: Dictionary,
	danger_tex: Texture2D,
	origin: Vector2,
	tile_px: float,
	zoom_f: float
) -> void:
	if cells.is_empty():
		return
	var tile_sz := Vector2(tile_px, tile_px)
	if danger_tex != null:
		for cell: Vector2i in cells:
			canvas.draw_texture_rect(danger_tex, Rect2(origin + Vector2(cell) * tile_px, tile_sz), false)
	var edge_col := Color(PixelTokens.FACTION_ENEMY.lightened(0.22), 0.85)
	var line_w: float = maxf(1.0, zoom_f)
	for cell: Vector2i in cells:
		var top_left: Vector2 = origin + Vector2(cell) * tile_px
		var top_right := Vector2(top_left.x + tile_px, top_left.y)
		var bot_left := Vector2(top_left.x, top_left.y + tile_px)
		var bot_right := Vector2(top_left.x + tile_px, top_left.y + tile_px)
		if not cells.has(cell + Vector2i.UP):
			canvas.draw_line(top_left, top_right, edge_col, line_w)
		if not cells.has(cell + Vector2i.DOWN):
			canvas.draw_line(bot_left, bot_right, edge_col, line_w)
		if not cells.has(cell + Vector2i.LEFT):
			canvas.draw_line(top_left, bot_left, edge_col, line_w)
		if not cells.has(cell + Vector2i.RIGHT):
			canvas.draw_line(top_right, bot_right, edge_col, line_w)


# 绘制移动预览折线与终点格半透明单位虚影。
static func draw_route_preview(
	canvas: CanvasItem,
	route: Array,
	preview_tex: Texture2D,
	preview_box: Rect2,
	origin: Vector2,
	tile_px: float,
	zoom_f: float,
	screen_at: Callable
) -> void:
	if route.size() <= 1:
		return
	var points := PackedVector2Array()
	for cell: Vector2i in route:
		points.append(screen_at.call(Vector2(cell) + Vector2(0.5, 0.5)))
	canvas.draw_polyline(points, PixelTokens.BORDER_OUTER, 6.0 * zoom_f)
	canvas.draw_polyline(points, PixelTokens.TEXT_GOLD, 3.0 * zoom_f)
	if preview_tex != null and preview_box.has_area():
		var dest: Vector2i = route[-1]
		var draw_pos: Vector2 = origin + Vector2(dest) * tile_px + preview_box.position * zoom_f
		canvas.draw_texture_rect(
			preview_tex,
			Rect2(draw_pos, preview_box.size * zoom_f),
			false,
			Color(PixelTokens.TEXT_PRIMARY, 0.52)
		)


# 在单位格内绘制克制的微型血条（仅受伤单位显示）与首领/掉落像素微标。
static func draw_unit_indicators(
	layer: CanvasItem,
	unit: Dictionary,
	world_pos: Vector2,
	origin: Vector2,
	tile_px: float,
	zoom_f: float,
	named_boss_ids: Dictionary
) -> void:
	var cell_pos: Vector2 = origin + world_pos * tile_px
	var hp: int = int(unit.get("hp", 0))
	var max_hp: int = maxi(1, int(unit.get("maxHp", 1)))
	if hp > 0 and hp < max_hp:
		var bar_w: float = tile_px - 4.0 * zoom_f
		var bar_h: float = maxf(2.0, 2.0 * zoom_f)
		var bar_pos := Vector2(cell_pos.x + 2.0 * zoom_f, cell_pos.y + tile_px - bar_h - zoom_f)
		var ratio: float = clampf(float(hp) / float(max_hp), 0.0, 1.0)
		var fill_col: Color = (
			PixelTokens.HP_LOW
			if ratio <= 0.3
			else (PixelTokens.HP_MID if ratio <= 0.6 else PixelTokens.HP_HIGH)
		)
		var bar_rect := Rect2(bar_pos, Vector2(bar_w, bar_h))
		layer.draw_rect(bar_rect.grow(maxf(1.0, zoom_f * 0.5)), PixelTokens.BORDER_OUTER)
		layer.draw_rect(bar_rect, PixelTokens.HP_TRACK)
		layer.draw_rect(Rect2(bar_pos, Vector2(maxf(1.0, bar_w * ratio), bar_h)), fill_col)
	if int(unit.get("faction", -1)) != Enums.Faction.ENEMY:
		return
	var badge_sz: float = maxf(3.0, 3.0 * zoom_f)
	var border_pad: float = maxf(1.0, zoom_f * 0.5)
	var uid: int = int(unit.get("id", -1))
	var src_id: int = int(unit.get("sourceId", uid))
	if bool(unit.get("isBoss", false)) or named_boss_ids.has(uid) or named_boss_ids.has(src_id):
		var boss_rect := Rect2(
			Vector2(cell_pos.x + tile_px - badge_sz - zoom_f, cell_pos.y + zoom_f),
			Vector2.ONE * badge_sz
		)
		layer.draw_rect(boss_rect.grow(border_pad), PixelTokens.BORDER_OUTER)
		layer.draw_rect(boss_rect, PixelTokens.TEXT_GOLD)
	if int(unit.get("dropTemplateId", 0)) > 0:
		var drop_rect := Rect2(
			Vector2(cell_pos.x + zoom_f, cell_pos.y + zoom_f), Vector2.ONE * badge_sz
		)
		layer.draw_rect(drop_rect.grow(border_pad), PixelTokens.BORDER_OUTER)
		layer.draw_rect(drop_rect, PixelTokens.TEXT_POSITIVE)


# 绘制“沙盘破阵标尺”：在可打击敌军右上角以像素几何绘制相克箭头（绿上/红下）与特攻金感叹号。
static func draw_matchup_pins(
	layer: CanvasItem, pins: Dictionary, origin: Vector2, tile_px: float, zoom_f: float
) -> void:
	if pins.is_empty():
		return
	var z: float = maxf(1.0, zoom_f)
	for pin: Dictionary in pins.values():
		var cell: Vector2i = pin["cell"]
		var adv: int = int(pin.get("advantage", 0))
		var eff: bool = bool(pin.get("effective", false))
		var right_x: float = origin.x + float(cell.x) * tile_px + tile_px - z
		var top_y: float = origin.y + float(cell.y) * tile_px + z
		if adv != 0:
			var tri_w: float = 6.0 * z
			var tri_h: float = 5.0 * z
			var tx: float = right_x - tri_w
			var ty: float = top_y
			var col: Color = PixelTokens.TEXT_POSITIVE if adv > 0 else PixelTokens.TEXT_DANGER
			var pts: PackedVector2Array = (
				PackedVector2Array([
					Vector2(tx + tri_w * 0.5, ty),
					Vector2(tx + tri_w, ty + tri_h),
					Vector2(tx, ty + tri_h),
				])
				if adv > 0
				else PackedVector2Array([
					Vector2(tx, ty),
					Vector2(tx + tri_w, ty),
					Vector2(tx + tri_w * 0.5, ty + tri_h),
				])
			)
			layer.draw_rect(
				Rect2(Vector2(tx - z * 0.5, ty - z * 0.5), Vector2(tri_w + z, tri_h + z)),
				PixelTokens.BORDER_OUTER
			)
			layer.draw_colored_polygon(pts, col)
			right_x = tx - z * 1.5
		if eff:
			var bw: float = 2.0 * z
			var bx: float = right_x - bw - z
			layer.draw_rect(
				Rect2(Vector2(bx - z * 0.5, top_y - z * 0.5), Vector2(bw + z, 7.0 * z)),
				PixelTokens.BORDER_OUTER
			)
			layer.draw_rect(Rect2(Vector2(bx, top_y), Vector2(bw, 3.5 * z)), PixelTokens.TEXT_GOLD)
			layer.draw_rect(
				Rect2(Vector2(bx, top_y + 4.5 * z), Vector2(bw, 1.5 * z)), PixelTokens.TEXT_GOLD
			)


# 绘制“统帅战旗与阵线联结”：指挥官金铜小旗与连向友军的像素点线。
static func draw_commander_links(
	layer: CanvasItem, overlay: Dictionary, origin: Vector2, tile_px: float, zoom_f: float
) -> void:
	if overlay.is_empty() or not overlay.has("commanderCell"):
		return
	var z: float = maxf(1.0, zoom_f)
	var leader_cell: Vector2i = overlay["commanderCell"]
	var leader_pt: Vector2 = origin + (Vector2(leader_cell) + Vector2(0.5, 0.5)) * tile_px
	for ally: Dictionary in overlay.get("allies", []):
		var ally_cell: Vector2i = ally["cell"]
		var ally_pt: Vector2 = origin + (Vector2(ally_cell) + Vector2(0.5, 0.5)) * tile_px
		_draw_dashed(layer, leader_pt, ally_pt, PixelTokens.BORDER_GOLD, maxf(2.0, z), z)
	var flag_origin: Vector2 = (
		origin + Vector2(leader_cell) * tile_px + Vector2(tile_px - 8.0 * z, -2.0 * z)
	)
	var pole_h: float = 11.0 * z
	layer.draw_line(
		flag_origin,
		flag_origin + Vector2(0.0, pole_h),
		PixelTokens.BORDER_OUTER,
		maxf(2.0, 2.0 * z)
	)
	layer.draw_line(
		flag_origin,
		flag_origin + Vector2(0.0, pole_h),
		PixelTokens.TEXT_PRIMARY,
		maxf(1.0, z)
	)
	var banner := Rect2(flag_origin + Vector2(z, 0.0), Vector2(7.0 * z, 5.0 * z))
	layer.draw_rect(banner.grow(maxf(1.0, z * 0.5)), PixelTokens.BORDER_OUTER)
	layer.draw_rect(banner, PixelTokens.TEXT_GOLD)


static func _draw_dashed(
	canvas: CanvasItem, from_pt: Vector2, to_pt: Vector2, color: Color, width: float, zoom_f: float
) -> void:
	var delta: Vector2 = to_pt - from_pt
	var length: float = delta.length()
	if length <= 1.0:
		return
	var step: float = maxf(4.0, 4.0 * zoom_f)
	var dir: Vector2 = delta / length
	var dist: float = 0.0
	while dist < length:
		var seg_end: float = minf(length, dist + step * 0.55)
		canvas.draw_line(from_pt + dir * dist, from_pt + dir * seg_end, color, width)
		dist += step
