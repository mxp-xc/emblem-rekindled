# 地图范围魔法战前预报面板（展示受影响人数、整次消耗与逐目标命中/伤害/预测剩余 HP 滚动卡片）。
# 接入 PixelSurface 五层金属边框与 PixelTokens 语义阶梯色板，完整保留 MapForecastPanel、
# MapForecastTitle、MapForecastSummary、MapForecastTargets 与 MapTarget_* 语义节点名。
extends Control

const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

var _content: Dictionary = {}
var _assets: RefCounted = null
var _panel: PanelContainer = null
var _surface: Control = null
var _body: VBoxContainer = null
var _title: Label = null
var _summary: Label = null
var _scroll: ScrollContainer = null
var _rows: VBoxContainer = null
var _hint: Label = null
var _px_scale: int = 3


# 初始化或原地重绑范围魔法预报面板节点树与共享 UiAssets。
func setup(content: Dictionary, shared_assets: RefCounted = null) -> void:
	_content = content
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	if _panel != null:
		_surface.bind_assets(_assets)
		_layout()
		return
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_panel = PanelContainer.new()
	_panel.name = "MapForecastPanel"
	add_child(_panel)
	_surface = PixelSurface.new()
	_surface.name = "Surface"
	_surface.set_variant("window")
	_surface.set_show_corners(true)
	_surface.set_show_shadow(true)
	_surface.bind_assets(_assets)
	_surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(_surface)
	_body = VBoxContainer.new()
	_body.name = "ForecastBody"
	_panel.add_child(_body)
	_title = Label.new()
	_title.name = "MapForecastTitle"
	_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_title.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	_title.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	_body.add_child(_title)
	_summary = Label.new()
	_summary.name = "MapForecastSummary"
	_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_summary.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_summary.add_theme_color_override("font_color", PixelTokens.TEXT_SECONDARY)
	_summary.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	_body.add_child(_summary)
	_scroll = ScrollContainer.new()
	_scroll.name = "MapForecastTargets"
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.mouse_filter = Control.MOUSE_FILTER_STOP
	_body.add_child(_scroll)
	_rows = VBoxContainer.new()
	_rows.name = "TargetRows"
	_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.add_child(_rows)
	_hint = Label.new()
	_hint.name = "MapForecastHint"
	_hint.text = "确认施放　返回取消"
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hint.add_theme_color_override("font_color", PixelTokens.TEXT_FOCUS)
	_hint.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	_body.add_child(_hint)
	_panel.minimum_size_changed.connect(_layout)
	resized.connect(_layout)
	hide()


# 填充并显示本次范围魔法预览（武器标题、规则摘要与所有受波及目标的伤害/命中明细行）。
func present(preview: Dictionary) -> void:
	for child: Node in _rows.get_children():
		_rows.remove_child(child)
		child.queue_free()
	var weapon_id: int = int(preview.get("weapon", 0))
	var meta: Dictionary = _assets.item_meta(weapon_id)
	var weapon_name: String = _extract_item_name(meta)
	if weapon_name.is_empty():
		var items_dict: Dictionary = _content.get("interface", {}).get("items", {})
		weapon_name = _extract_item_name(items_dict.get(str(weapon_id), {}))
	_title.text = "%s · 范围预览" % weapon_name
	var targets: Array = preview.get("targetIds", [])
	_summary.text = ("影响 %d 人 · HP为命中时预测\n整次耗1耐久 · 无反击/暴击 · 不收集掉落" % targets.size())
	var primary_id: int = int(preview.get("primary", -1))
	var forecasts: Dictionary = preview.get("forecasts", {})
	for target: Dictionary in preview.get("participants", []):
		var id: int = int(target["id"])
		if not targets.has(id):
			continue
		var forecast: Dictionary = forecasts.get(str(id), {})
		_rows.add_child(_build_target_card(target, forecast, id == primary_id))
	_scroll.scroll_vertical = 0
	show()
	_layout()


# 按方向（+1 向下 / -1 向上）滚动长目标预报列表。
func scroll_targets(direction: int) -> void:
	if _scroll == null:
		return
	_scroll.scroll_vertical += maxi(24, 28 * _px_scale) * direction


func _build_target_card(
	target: Dictionary, forecast: Dictionary, is_primary: bool
) -> PanelContainer:
	var id: int = int(target["id"])
	var current_hp: int = int(target["hp"])
	var damage: int = int(forecast.get("damage", 0))
	var after_hp: int = maxi(0, current_hp - damage)
	var hit_rate: int = int(forecast.get("hit", 0))
	var card := PanelContainer.new()
	card.set_meta("is_primary", is_primary)
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var row := VBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", PixelTokens.SPACE_XS)
	card.add_child(row)
	var identity := HBoxContainer.new()
	identity.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(identity)
	var target_name := Label.new()
	target_name.name = "MapTarget_%d" % id
	target_name.text = str(target["name"])
	target_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	target_name.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	target_name.mouse_filter = Control.MOUSE_FILTER_IGNORE
	target_name.add_theme_color_override(
		"font_color", PixelTokens.TEXT_FOCUS if is_primary else PixelTokens.TEXT_PRIMARY
	)
	target_name.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	identity.add_child(target_name)
	var hp := Label.new()
	hp.name = "MapTargetHp_%d" % id
	hp.text = "%sHP %d → %d" % ["（主目标）" if is_primary else "", current_hp, after_hp]
	hp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hp.add_theme_color_override(
		"font_color", PixelTokens.TEXT_DANGER if after_hp == 0 else PixelTokens.TEXT_SECONDARY
	)
	hp.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	identity.add_child(hp)
	var prediction := Label.new()
	prediction.name = "MapTargetPrediction_%d" % id
	prediction.text = "伤害 %d　命中 %d%%" % [damage, hit_rate]
	prediction.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	prediction.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	prediction.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(prediction)
	return card


func _layout() -> void:
	if _panel == null or size.x <= 0.0 or size.y <= 0.0:
		return
	_px_scale = PixelTokens.integer_scale(Rect2(Vector2.ZERO, size))
	var u: int = maxi(1, _px_scale)
	_surface.set_px_scale(u)
	var pad: float = float(PixelTokens.SPACE_SM * u)
	var margin: int = (PixelSurface.BORDER_LAYERS + 1) * u
	var outer_box := StyleBoxFlat.new()
	outer_box.bg_color = Color.TRANSPARENT
	outer_box.content_margin_left = margin
	outer_box.content_margin_right = margin
	outer_box.content_margin_top = margin
	outer_box.content_margin_bottom = margin
	_panel.add_theme_stylebox_override("panel", outer_box)
	_panel.position = Vector2(pad, pad)
	_panel.size = Vector2(maxf(64.0, size.x - pad * 2.0), maxf(80.0, size.y - pad * 2.0))
	_body.add_theme_constant_override("separation", PixelTokens.SPACE_SM * u)
	_rows.add_theme_constant_override("separation", PixelTokens.SPACE_SM * u)
	var head_sz: int = PixelTokens.font_size("heading", u)
	var body_sz: int = PixelTokens.font_size("body", u)
	var label_sz: int = PixelTokens.font_size("label", u)
	var cap_sz: int = PixelTokens.font_size("caption", u)
	_title.add_theme_font_size_override("font_size", head_sz)
	_summary.add_theme_font_size_override("font_size", label_sz)
	_hint.add_theme_font_size_override("font_size", cap_sz)
	for card_node: Node in _rows.get_children():
		if card_node is PanelContainer:
			var is_primary: bool = bool(card_node.get_meta("is_primary", false))
			var card_box := StyleBoxFlat.new()
			card_box.bg_color = PixelTokens.BG_ELEVATED
			card_box.border_color = (
				PixelTokens.BORDER_GOLD if is_primary else PixelTokens.BORDER_METAL
			)
			card_box.set_border_width_all(maxi(1, u / 2))
			card_box.content_margin_left = 4 * u
			card_box.content_margin_right = 4 * u
			card_box.content_margin_top = 3 * u
			card_box.content_margin_bottom = 3 * u
			(card_node as PanelContainer).add_theme_stylebox_override("panel", card_box)
			for child_lbl: Node in card_node.find_children("*", "Label", true, false):
				if child_lbl is Label:
					var role_sz: int = (
						body_sz if str(child_lbl.name).begins_with("MapTarget_") else label_sz
					)
					(child_lbl as Label).add_theme_font_size_override("font_size", role_sz)


static func _extract_item_name(meta: Dictionary) -> String:
	var raw_name: Variant = meta.get("name", "")
	if raw_name is Dictionary:
		return str(raw_name.get("text", ""))
	return str(raw_name)
