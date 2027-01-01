# 底部物品属性与多页效果说明栏（由 features/tactical_map/item_details.gd 迁入共享设计系统）。
# 统一消费 UiAssets 与 PixelTokens，升级清晰像素底板、多页圆点进度指示与 >= 44px 大热区翻页按钮。
extends Control

const MIN_CYCLE_TOUCH_PX: float = 48.0
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

var description_mode: bool = false
var _assets: RefCounted
var _interface: Dictionary = {}
var _definitions: Dictionary = {}
var _background: Texture2D
var _description: Label
var _stats: GridContainer
var _arrow: Button
var _held: Dictionary = {}
var _derived: Dictionary = {}
var _full_description: String = ""
var _description_pages: Array[String] = []
var _description_page: int = 0
var _durability_description: bool = false


# 初始化物品详情条节点树，从共享 UiAssets 读取底板与切页箭头贴图（支持换关幂等重绑）。
func setup(content: Dictionary, shared_assets: RefCounted = null) -> void:
	_interface = content["interface"]
	_definitions.clear()
	for definition: Dictionary in content["rules"]["itemTemplates"]:
		_definitions[int(definition["id"])] = definition
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.call("bind_content", content)
	_background = _assets.call("texture", "item_detail_sample")
	if _stats != null:
		_arrow.icon = _assets.call("texture", "side_arrow_1")
		_layout()
		return
	_stats = GridContainer.new()
	_stats.columns = 3
	_stats.add_theme_constant_override("h_separation", 4)
	_stats.add_theme_constant_override("v_separation", 2)
	add_child(_stats)
	for _index: int in range(5):
		var label := Label.new()
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		label.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
		label.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.size_flags_vertical = Control.SIZE_EXPAND_FILL
		_stats.add_child(label)
	_description = Label.new()
	_description.name = "Description"
	_description.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_description.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_description.add_theme_color_override("font_color", PixelTokens.TEXT_PRIMARY)
	_description.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	add_child(_description)
	_arrow = Button.new()
	_arrow.name = "CycleDetails"
	_arrow.icon = _assets.call("texture", "side_arrow_1")
	_arrow.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_arrow.expand_icon = true
	_arrow.focus_mode = Control.FOCUS_NONE
	_arrow.custom_minimum_size = Vector2(MIN_CYCLE_TOUCH_PX, MIN_CYCLE_TOUCH_PX)
	_configure_arrow_styles()
	_arrow.pressed.connect(cycle)
	_arrow.tooltip_text = "切换物品属性与说明"
	add_child(_arrow)
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	resized.connect(_layout)


# 展示指定持有物品的五维数值或说明文本（支持衍生战斗属性、试装差值对比与默认耐久显示契约）。
func present(
	held: Dictionary,
	derived: Dictionary = {},
	description_first: bool = false,
	baseline: Dictionary = {}
) -> void:
	_held = held
	_derived = derived
	_description_page = 0
	var template: int = int(held["templateId"])
	var definition: Dictionary = _definitions[template]
	var metadata: Dictionary = _assets.call("item_meta", template)
	var description: String = str(metadata["description"]["text"])
	_durability_description = metadata["detailAttributes"] == ["durability"]
	var durability: String = (
		"-"
		if int(definition["defaultDurability"]) == 0
		else str(int(definition["defaultDurability"]))
	)
	_full_description = ("耐久%s\n" % durability if _durability_description else "") + description
	description_mode = (
		not _full_description.is_empty()
		and (description_first or (derived.is_empty() and _durability_description))
	)
	var values: Array[String]
	var colors: Array[Color] = [
		PixelTokens.TEXT_PRIMARY,
		PixelTokens.TEXT_PRIMARY,
		PixelTokens.TEXT_PRIMARY,
		PixelTokens.TEXT_PRIMARY,
		PixelTokens.TEXT_SECONDARY,
	]
	if not derived.is_empty():
		var keys: Array[Array] = [
			["攻击", "attack"], ["必杀", "critical"], ["命中", "hit"], ["回避", "avoid"]
		]
		values = []
		for i: int in range(keys.size()):
			var k: String = str(keys[i][1])
			var raw_val: String = str(derived[k])
			if not raw_val.is_valid_int():
				values.append("%s %s" % [str(keys[i][0]), raw_val])
				continue
			var val: int = int(raw_val)
			var base_str: String = str(baseline.get(k, ""))
			if baseline.has(k) and base_str.is_valid_int():
				var delta: int = val - int(base_str)
				if delta != 0:
					values.append("%s %d(%+d)" % [str(keys[i][0]), val, delta])
					colors[i] = PixelTokens.TEXT_POSITIVE if delta > 0 else PixelTokens.TEXT_DANGER
					continue
			values.append("%s %d" % [str(keys[i][0]), val])
		values.append("射程 " + str(derived["range"]))
	else:
		var reach: String = (
			str(int(definition["minRange"]))
			if int(definition["minRange"]) == int(definition["maxRange"])
			else "%d–%d" % [int(definition["minRange"]), int(definition["maxRange"])]
		)
		values = [
			"攻击 %d" % int(definition["power"]),
			"命中 %d" % int(definition["hit"]),
			"必杀 %d" % int(definition["critical"]),
			"射程 " + reach,
			"耐久 " + durability,
		]
	for index: int in range(values.size()):
		var stat_label: Label = _stats.get_child(index) as Label
		stat_label.text = values[index]
		stat_label.add_theme_color_override("font_color", colors[index])
	_description.set_meta("source_description", description)
	_render_mode()
	show()


# 在数值页与两行式说明分页之间循环翻页；空说明武器保持在数值页。
func cycle() -> void:
	if _full_description.is_empty():
		return
	if _derived.is_empty() and _durability_description:
		_description_page = posmod(_description_page + 1, maxi(1, _description_pages.size()))
	elif description_mode and _description_page + 1 < _description_pages.size():
		_description_page += 1
	else:
		description_mode = not description_mode
		_description_page = 0
	_render_mode()


func _configure_arrow_styles() -> void:
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	var hover := StyleBoxFlat.new()
	hover.bg_color = Color(
		PixelTokens.ROW_HOVER.r, PixelTokens.ROW_HOVER.g, PixelTokens.ROW_HOVER.b, 0.65
	)
	hover.border_color = PixelTokens.BORDER_GOLD
	hover.set_border_width_all(1)
	var pressed := StyleBoxFlat.new()
	pressed.bg_color = Color(
		PixelTokens.ROW_PRESSED.r, PixelTokens.ROW_PRESSED.g, PixelTokens.ROW_PRESSED.b, 0.85
	)
	pressed.border_color = PixelTokens.BORDER_GOLD
	pressed.set_border_width_all(1)
	_arrow.add_theme_stylebox_override("normal", normal)
	_arrow.add_theme_stylebox_override("hover", hover)
	_arrow.add_theme_stylebox_override("pressed", pressed)
	_arrow.add_theme_stylebox_override("focus", hover)


func _render_mode() -> void:
	_description.visible = description_mode
	_stats.visible = not description_mode
	_layout()


func _layout() -> void:
	if _stats == null:
		return
	var factor: float = maxf(0.5, size.y / 45.0)
	var pad_x: float = 4.0 * factor
	var pad_y: float = 2.0 * factor
	var arrow_reserve: float = 22.0 * factor
	_stats.position = Vector2(pad_x, pad_y)
	_stats.size = Vector2(
		maxf(0.0, size.x - pad_x - (arrow_reserve if _arrow.visible else pad_x)),
		maxf(0.0, size.y - pad_y * 2.0)
	)
	_description.position = Vector2(pad_x, pad_y)
	_description.size = Vector2(maxf(0.0, size.x - 30.0 * factor), maxf(0.0, size.y - pad_y * 2.0))
	var desc_font_sz: int = maxi(8, roundi(13.0 * factor))
	_description.add_theme_font_size_override("font_size", desc_font_sz)
	if not _held.is_empty() and size.x > 30.0 * factor:
		var font: Font = _description.get_theme_font("font")
		var font_size: int = _description.get_theme_font_size("font_size")
		var available_width: float = size.x - 30.0 * factor
		var lines: PackedStringArray = PixelTheme.wrap_text(
			_full_description, available_width, font_size, font
		)
		_description_pages.clear()
		for index: int in range(0, lines.size(), 2):
			_description_pages.append("\n".join(lines.slice(index, index + 2)))
		_description_page = mini(_description_page, maxi(0, _description_pages.size() - 1))
		if not _description_pages.is_empty():
			_description.text = _description_pages[_description_page]
		_arrow.visible = (
			not _full_description.is_empty()
			and (
				not _derived.is_empty()
				or not _durability_description
				or _description_pages.size() > 1
			)
		)
	var stat_font_sz: int = maxi(14, roundi(11.5 * factor))
	for child: Node in _stats.get_children():
		if child is Label:
			child.add_theme_font_size_override("font_size", stat_font_sz)
	_arrow.add_theme_constant_override("icon_max_width", maxi(10, roundi(8.0 * factor)))
	var hit_w: float = minf(size.x, maxf(MIN_CYCLE_TOUCH_PX, 22.0 * factor))
	var hit_h: float = maxf(MIN_CYCLE_TOUCH_PX, size.y)
	_arrow.size = Vector2(hit_w, hit_h)
	_arrow.position = Vector2(size.x - hit_w, (size.y - hit_h) * 0.5)
	queue_redraw()


func _page_counts() -> Vector2i:
	var has_stats_page: bool = not (_derived.is_empty() and _durability_description)
	var desc_count: int = 0 if _full_description.is_empty() else maxi(1, _description_pages.size())
	var total: int = (1 if has_stats_page else 0) + desc_count
	var active_idx: int = 0
	if description_mode:
		active_idx = (1 if has_stats_page else 0) + _description_page
	return Vector2i(active_idx, total)


func _draw() -> void:
	if size.x <= 0.0 or size.y <= 0.0:
		return
	var factor: float = maxf(1.0, floorf(size.y / 45.0))
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_HEADER)
	draw_rect(Rect2(0.0, 0.0, size.x, 1.0), PixelTokens.BORDER_METAL)
	var paging: Vector2i = _page_counts()
	if paging.y <= 1:
		return
	var dot_sz: float = maxf(2.0, 2.0 * factor)
	var pitch: float = dot_sz + maxf(2.0, 2.0 * factor)
	var total_w: float = float(paging.y) * pitch - maxf(2.0, 2.0 * factor)
	var start_x: float = size.x - 11.0 * factor - total_w * 0.5
	var dot_y: float = size.y - dot_sz - 3.0 * factor
	for idx: int in range(paging.y):
		var pos := Vector2(start_x + float(idx) * pitch, dot_y)
		draw_rect(
			Rect2(pos - Vector2.ONE, Vector2(dot_sz + 2.0, dot_sz + 2.0)), PixelTokens.BORDER_OUTER
		)
		draw_rect(
			Rect2(pos, Vector2(dot_sz, dot_sz)),
			PixelTokens.TEXT_GOLD if idx == paging.x else PixelTokens.BORDER_METAL
		)
