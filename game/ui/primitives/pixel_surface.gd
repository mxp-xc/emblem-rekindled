# 五层金属/石板/羊皮纸像素边框面板原语。
# 支持 window / card / header / inset / parchment / danger 六种变体、12 阶像素竖向渐变与四角雕花饰件，
# 所有边框厚度严格按整数 px_scale 渲染，消除亚像素糊边与粗细失调。
extends Control

const PixelTokens = preload("res://ui/pixel_tokens.gd")
const GRADIENT_STEPS: int = 12
const BORDER_LAYERS: int = 5
const OMIT_TOP: int = 1
const OMIT_BOTTOM: int = 2
const OMIT_LEFT: int = 4
const OMIT_RIGHT: int = 8

var variant: String = "window"
var px_scale: int = 3
var show_corners: bool = false
var show_shadow: bool = true
var border_omit_mask: int = 0
var _assets: RefCounted = null


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	resized.connect(queue_redraw)


# 绑定共享 UiAssets 以绘制 corner_0..3 原生金属角饰贴图；未绑定时使用纯像素几何铆钉角饰回退。
func bind_assets(assets: RefCounted) -> void:
	_assets = assets
	queue_redraw()


# 设置面板材质变体（"window" | "card" | "header" | "inset" | "parchment" | "danger"）。
func set_variant(next_variant: String) -> void:
	if variant == next_variant:
		return
	variant = next_variant
	queue_redraw()


# 设置整数像素缩放倍率（>= 1），仅当倍率变化时触发重绘。
func set_px_scale(scale: int) -> void:
	var clamped: int = maxi(1, scale)
	if px_scale == clamped:
		return
	px_scale = clamped
	queue_redraw()


# 开关四角金属雕花饰件显示。
func set_show_corners(enabled: bool) -> void:
	if show_corners == enabled:
		return
	show_corners = enabled
	queue_redraw()


# 开关面板外侧像素硬投影。
func set_show_shadow(enabled: bool) -> void:
	if show_shadow == enabled:
		return
	show_shadow = enabled
	queue_redraw()


# 设置忽略绘制的边框位掩码（1=上、2=下、4=左、8=右）。
func set_border_omit_mask(mask: int) -> void:
	if border_omit_mask == mask:
		return
	border_omit_mask = mask
	queue_redraw()


# 返回扣除 5 层整数像素边框后的内部可用内容区域。
func content_rect() -> Rect2:
	var border: float = float(BORDER_LAYERS * px_scale)
	var left: float = 0.0 if (border_omit_mask & OMIT_LEFT) != 0 else border
	var top: float = 0.0 if (border_omit_mask & OMIT_TOP) != 0 else border
	var right: float = 0.0 if (border_omit_mask & OMIT_RIGHT) != 0 else border
	var bottom: float = 0.0 if (border_omit_mask & OMIT_BOTTOM) != 0 else border
	return Rect2(
		Vector2(left, top),
		Vector2(maxf(0.0, size.x - left - right), maxf(0.0, size.y - top - bottom))
	)


# 在任意 CanvasItem 上按统一五层像素边框与 12 阶渐变规范绘制表面（供弹窗、横幅与浮层直接复用）。
static func draw_surface(
	canvas: CanvasItem,
	rect: Rect2,
	surface_variant: String = "window",
	scale: int = 3,
	assets: RefCounted = null,
	corners: bool = false,
	shadow: bool = false,
	omit_mask: int = 0
) -> void:
	if rect.size.x <= 0.0 or rect.size.y <= 0.0:
		return
	var u: int = maxi(1, scale)
	if shadow:
		var offset := Vector2(2 * u, 2 * u)
		canvas.draw_rect(Rect2(rect.position + offset, rect.size), PixelTokens.PANEL_SHADOW)
	var colors: Array[Color] = _palette_for_variant(surface_variant)
	var top_col: Color = colors[0]
	var bottom_col: Color = colors[1]
	canvas.draw_rect(rect, bottom_col)
	var top_inset: float = 0.0 if (omit_mask & OMIT_TOP) != 0 else float(BORDER_LAYERS * u)
	var bottom_inset: float = 0.0 if (omit_mask & OMIT_BOTTOM) != 0 else float(BORDER_LAYERS * u)
	var inner_h: float = maxf(0.0, rect.size.y - top_inset - bottom_inset)
	if inner_h > 0.0:
		var steps: int = mini(GRADIENT_STEPS, maxi(1, floori(inner_h / float(u))))
		var band_h: float = inner_h / float(steps)
		for idx: int in range(steps):
			var ratio: float = float(idx) / float(maxi(1, steps - 1))
			var band_y: float = rect.position.y + top_inset + floorf(float(idx) * band_h)
			var next_y: float = (
				rect.position.y + top_inset + inner_h
				if idx == steps - 1
				else rect.position.y + top_inset + floorf(float(idx + 1) * band_h)
			)
			canvas.draw_rect(
				Rect2(rect.position.x, band_y, rect.size.x, maxf(1.0, next_y - band_y)),
				top_col.lerp(bottom_col, ratio)
			)
	var layers: Array[Color] = _border_layers_for_variant(surface_variant)
	for layer_idx: int in range(BORDER_LAYERS):
		_draw_layer_ring(canvas, rect, layer_idx, u, layers[layer_idx], omit_mask)
	if corners:
		_draw_corners(canvas, rect, u, assets)


func _draw() -> void:
	draw_surface(
		self,
		Rect2(Vector2.ZERO, size),
		variant,
		px_scale,
		_assets,
		show_corners,
		show_shadow,
		border_omit_mask
	)


static func _palette_for_variant(surface_variant: String) -> Array[Color]:
	match surface_variant:
		"card":
			return [PixelTokens.BG_ELEVATED, PixelTokens.BG_SURFACE]
		"header":
			return [PixelTokens.BG_HEADER, PixelTokens.TONE_NOTICE_BOTTOM]
		"inset":
			return [PixelTokens.BG_DEEP, PixelTokens.BG_SURFACE]
		"parchment":
			return [PixelTokens.TONE_NARRATION_TOP, PixelTokens.TONE_NARRATION_BOTTOM]
		"danger":
			return [PixelTokens.TONE_ENEMY_TOP, PixelTokens.TONE_ENEMY_BOTTOM]
		_:
			return [PixelTokens.TONE_ALLY_TOP, PixelTokens.TONE_ALLY_BOTTOM]


static func _border_layers_for_variant(surface_variant: String) -> Array[Color]:
	match surface_variant:
		"inset":
			return [
				PixelTokens.BORDER_OUTER,
				PixelTokens.BG_DEEP,
				PixelTokens.BORDER_METAL,
				PixelTokens.BORDER_HIGHLIGHT,
				PixelTokens.BORDER_OUTER,
			]
		"header", "parchment", "danger":
			return [
				PixelTokens.BORDER_OUTER,
				PixelTokens.TEXT_FOCUS,
				PixelTokens.BORDER_GOLD,
				PixelTokens.BORDER_GOLD.darkened(0.22),
				PixelTokens.BORDER_OUTER,
			]
		_:
			return [
				PixelTokens.BORDER_OUTER,
				PixelTokens.BORDER_HIGHLIGHT,
				PixelTokens.BORDER_METAL,
				PixelTokens.BORDER_HIGHLIGHT.lerp(PixelTokens.BORDER_METAL, 0.35),
				PixelTokens.BORDER_OUTER,
			]


static func _draw_layer_ring(
	canvas: CanvasItem, rect: Rect2, layer_idx: int, u: int, color: Color, omit_mask: int
) -> void:
	var step: float = float(u)
	var offset: float = float(layer_idx * u)
	var left_pad: float = 0.0 if (omit_mask & OMIT_LEFT) != 0 else offset
	var right_pad: float = 0.0 if (omit_mask & OMIT_RIGHT) != 0 else offset
	var top_pad: float = 0.0 if (omit_mask & OMIT_TOP) != 0 else offset
	var bottom_pad: float = 0.0 if (omit_mask & OMIT_BOTTOM) != 0 else offset
	var span_w: float = rect.size.x - left_pad - right_pad
	var span_h: float = rect.size.y - top_pad - bottom_pad
	if span_w <= 0.0 or span_h <= 0.0:
		return
	if (omit_mask & OMIT_TOP) == 0:
		canvas.draw_rect(
			Rect2(rect.position.x + left_pad, rect.position.y + offset, span_w, step), color
		)
	if (omit_mask & OMIT_BOTTOM) == 0:
		canvas.draw_rect(
			Rect2(rect.position.x + left_pad, rect.end.y - offset - step, span_w, step), color
		)
	if (omit_mask & OMIT_LEFT) == 0:
		canvas.draw_rect(
			Rect2(rect.position.x + offset, rect.position.y + top_pad, step, span_h), color
		)
	if (omit_mask & OMIT_RIGHT) == 0:
		canvas.draw_rect(
			Rect2(rect.end.x - offset - step, rect.position.y + top_pad, step, span_h), color
		)


static func _draw_corners(canvas: CanvasItem, rect: Rect2, u: int, assets: RefCounted) -> void:
	if assets != null and assets.has_method("texture"):
		var tl: Texture2D = assets.call("texture", "corner_0")
		var tr: Texture2D = assets.call("texture", "corner_1")
		var bl: Texture2D = assets.call("texture", "corner_2")
		var br: Texture2D = assets.call("texture", "corner_3")
		if tl != null and tr != null and bl != null and br != null:
			var scale_v := float(u)
			canvas.draw_texture_rect(tl, Rect2(rect.position, tl.get_size() * scale_v), false)
			canvas.draw_texture_rect(
				tr,
				Rect2(
					Vector2(rect.end.x - tr.get_width() * scale_v, rect.position.y),
					tr.get_size() * scale_v
				),
				false
			)
			canvas.draw_texture_rect(
				bl,
				Rect2(
					Vector2(rect.position.x, rect.end.y - bl.get_height() * scale_v),
					bl.get_size() * scale_v
				),
				false
			)
			canvas.draw_texture_rect(
				br, Rect2(rect.end - br.get_size() * scale_v, br.get_size() * scale_v), false
			)
			return
	var rivet := Vector2(2 * u, 2 * u)
	var inset := float(2 * u)
	for pos: Vector2 in [
		rect.position + Vector2(inset, inset),
		Vector2(rect.end.x - inset - rivet.x, rect.position.y + inset),
		Vector2(rect.position.x + inset, rect.end.y - inset - rivet.y),
		rect.end - Vector2(inset, inset) - rivet,
	]:
		canvas.draw_rect(Rect2(pos, rivet), PixelTokens.BORDER_GOLD)
