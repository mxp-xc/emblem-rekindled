# 统一安全区与主画布布局容器。
# 供全屏界面与浮层复用，负责安全区裁剪、竖屏 3:4 居中或横屏自适应主内容区计算及整数像素倍率推导。
extends Control

signal safe_area_changed(area: Rect2)

const PixelTokens = preload("res://ui/pixel_tokens.gd")
const PORTRAIT_ASPECT: float = 0.75
const DEFAULT_LANDSCAPE_MAX_ASPECT: float = 1.35

var safe_area: Rect2 = Rect2()
var landscape_adaptive: bool = true
var max_landscape_aspect: float = DEFAULT_LANDSCAPE_MAX_ASPECT


func _init() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_PASS
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	resized.connect(_on_resized)


# 更新系统安全区（刘海/挖孔/手势内缩矩形），并触发安全区变更信号与重绘。
func set_safe_area(area: Rect2) -> void:
	if safe_area == area:
		return
	safe_area = area
	safe_area_changed.emit(effective_safe_area())
	queue_redraw()


# 返回裁剪到当前视口尺寸内的有效安全区；未显式注入安全区时回退到自身完整区域。
func effective_safe_area() -> Rect2:
	var viewport_bounds := Rect2(Vector2.ZERO, size)
	if not safe_area.has_area():
		return viewport_bounds
	if not viewport_bounds.has_area():
		return safe_area
	var clipped: Rect2 = safe_area.intersection(viewport_bounds)
	return clipped if clipped.has_area() else safe_area


# 返回安全区内的主画布区域：竖屏保持 3:4 居中，横屏按开关自适应扩展安全区宽度。
func content_area() -> Rect2:
	var bounds: Rect2 = effective_safe_area()
	if not bounds.has_area():
		return bounds
	var aspect_cap: float = (
		max_landscape_aspect
		if (landscape_adaptive and bounds.size.x > bounds.size.y)
		else PORTRAIT_ASPECT
	)
	var target_width: float = minf(bounds.size.x, bounds.size.y * aspect_cap)
	var origin_x: float = bounds.position.x + (bounds.size.x - target_width) * 0.5
	return Rect2(Vector2(origin_x, bounds.position.y), Vector2(target_width, bounds.size.y))


# 返回当前主画布区域对应的整数像素缩放倍率（最小为 1）。
func px_scale() -> int:
	return PixelTokens.integer_scale(content_area())


func _on_resized() -> void:
	safe_area_changed.emit(effective_safe_area())
	queue_redraw()
