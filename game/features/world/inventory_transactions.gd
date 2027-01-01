# 世界整备界面交易与列表视图模型（纯无状态辅助，供 InventoryScreen 组合）。
# 负责标签页物品集解析、装备资格与出售折价查询、交易预检与确认/提示文案映射，零节点树依赖。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")

const NOTICE_TEXTS: Dictionary = {
	"WAREHOUSE_FULL": "仓库已满",
	"INVENTORY_FULL": "人物携带已满",
	"INSUFFICIENT_GOLD": "你的钱不够。",
	"PURCHASE_TO_WAREHOUSE": "人物携带已满\n存入仓库",
	"SAVE_FAILED": "保存未完成，物品和资金未改变，请重试。",
}


# 按错误码返回展示给玩家的中文提示文案。
static func notice_text(code: String) -> String:
	return str(NOTICE_TEXTS.get(code, "操作未完成，请重试。"))


# 查询指定标签页应展示的物品列表（仓库 / 商店库存 / 当前角色背包）。
static func tab_items(
	page: String,
	tab_index: int,
	progress: Dictionary,
	member_index: int,
	view_meta: Dictionary,
	shop_special: bool
) -> Array:
	if page == "warehouse":
		return (
			progress["warehouse"]
			if tab_index == 0
			else progress["party"][member_index]["inventory"]
		)
	if page == "shop" and tab_index == 0:
		var stock: Variant = view_meta.get(
			"shopStockSpecial" if shop_special else "shopStockNormal", []
		)
		return stock if stock is Array else []
	return progress["party"][member_index]["inventory"]


# 从 WorldSession 注入的 view_meta 中读取角色对指定物品的装备/使用资格。
static func can_member_equip(view_meta: Dictionary, member: Dictionary, held: Dictionary) -> bool:
	var equip_map: Variant = view_meta.get("canEquip", {})
	var uid_key := str(int(member["id"]))
	if equip_map is Dictionary and equip_map.get(uid_key) is Dictionary:
		var item_key: String = (
			str(held["id"]) if held.has("id") else "tpl:%d" % int(held["templateId"])
		)
		if equip_map[uid_key].has(item_key):
			return bool(equip_map[uid_key][item_key])
	return true


# 从 WorldSession 注入的 view_meta 中读取持有物品的出售折价。
static func sale_price_for(view_meta: Dictionary, held: Dictionary) -> int:
	var prices: Variant = view_meta.get("salePrices", {})
	var item_id := str(held.get("id", ""))
	if prices is Dictionary and prices.has(item_id):
		return int(prices[item_id])
	return 1


# 在弹出二次确认前预检背包/仓库容量与资金约束，通过返回空串，否则返回大写错误码。
static func preflight_error(
	operation: String, item: Dictionary, progress: Dictionary, member_index: int
) -> String:
	var bag_full: bool = (
		progress["party"][member_index]["inventory"].size() >= Constants.BAG_CAPACITY
	)
	var wh_full: bool = progress["warehouse"].size() >= Constants.WAREHOUSE_CAPACITY
	if operation == "take" and bag_full:
		return "INVENTORY_FULL"
	if operation == "deposit" and wh_full:
		return "WAREHOUSE_FULL"
	if operation == "buy":
		if int(progress.get("gold", 0)) < int(item.get("price", 0)):
			return "INSUFFICIENT_GOLD"
		if bag_full and wh_full:
			return "WAREHOUSE_FULL"
	return ""


# 生成仓库存取或商店买卖的二次确认操作名、载荷字典与确认文案。
static func build_transaction_request(
	page: String,
	tab_index: int,
	item: Dictionary,
	progress: Dictionary,
	member_index: int,
	view_meta: Dictionary,
	shop_special: bool,
	assets: RefCounted
) -> Dictionary:
	var op: String = (
		("take" if tab_index == 0 else "deposit")
		if page == "warehouse"
		else ("buy" if tab_index == 0 else "sell")
	)
	var details: Dictionary = {"unit": progress["party"][member_index]["id"]}
	if op == "buy":
		details["template"] = int(item["templateId"])
		details["special"] = shop_special
	else:
		details["item"] = item["id"]
	var error_code: String = preflight_error(op, item, progress, member_index)
	if not error_code.is_empty():
		return {"ok": false, "error": error_code, "details": details}
	var meta: Dictionary = assets.item_meta(int(item["templateId"]))
	var item_name := str(meta.get("name", {}).get("text", meta.get("name", "")))
	var prompt: String
	if page == "warehouse":
		prompt = "确认要%s%s吗？" % ["取出" if tab_index == 0 else "放回仓库：", item_name]
	elif tab_index == 0:
		prompt = "%s %d金，确认购买吗？" % [item_name, int(item["price"])]
	else:
		prompt = "确认要卖出%s（%d金）吗？" % [item_name, sale_price_for(view_meta, item)]
	return {"ok": true, "operation": op, "details": details, "prompt": prompt}


# 构建单行物品展示视图模型（标题、右侧数值、颜色、是否已装备）。
static func item_row_model(
	page: String,
	tab_index: int,
	owner: Dictionary,
	owner_bag: bool,
	held: Dictionary,
	progress: Dictionary,
	view_meta: Dictionary,
	assets: RefCounted
) -> Dictionary:
	var tid: int = int(held["templateId"])
	var meta: Dictionary = assets.item_meta(tid)
	var item_name := str(meta.get("name", {}).get("text", meta.get("name", "")))
	var equip_ok: bool = can_member_equip(view_meta, owner, held)
	var title_str: String = item_name if equip_ok else "%s (不可装)" % item_name
	var dur: int = int(held.get("durability", 0))
	var dur_str: String = "-" if dur <= 0 else str(dur)
	var right_str: String = dur_str
	var right_col: Color = PixelTokens.TEXT_GOLD if equip_ok else PixelTokens.TEXT_MUTED
	if page == "shop":
		var price_val: int = (
			int(held["price"]) if tab_index == 0 else sale_price_for(view_meta, held)
		)
		right_str = "%s · %dG" % [dur_str, price_val]
		if tab_index == 0 and int(progress.get("gold", 0)) < price_val:
			right_col = PixelTokens.TEXT_DANGER
	var equipped_id: String = str(owner.get("equippedInstanceId", "")) if owner_bag else ""
	return {
		"templateId": tid,
		"title": title_str,
		"rightText": right_str,
		"rightColor": right_col,
		"equipped":
		owner_bag and not equipped_id.is_empty() and str(held.get("id", "")) == equipped_id,
	}


# 解析整备页面顶部标题与标签页双按钮文本。
static func header_and_tabs(
	page: String,
	owner: Dictionary,
	source_member: Dictionary,
	progress: Dictionary,
	shop_special: bool
) -> Dictionary:
	var heading: String = (
		"%s ↔ %s" % [source_member["name"], owner["name"]]
		if page == "partner"
		else "%s (%d/%d)" % [owner["name"], owner["inventory"].size(), Constants.BAG_CAPACITY]
	)
	var tabs: Array[String] = ["", ""]
	if page == "warehouse":
		tabs = [
			"仓库 (%d/%d)" % [progress["warehouse"].size(), Constants.WAREHOUSE_CAPACITY],
			"%s (%d/%d)" % [owner["name"], owner["inventory"].size(), Constants.BAG_CAPACITY],
		]
	elif page == "shop":
		tabs = ["隐藏商店" if shop_special else "购买商品", "卖出持有"]
	return {"heading": heading, "tabs": tabs}


# 在正式队伍列表中按单位 ID 查找交换伙伴。
static func find_partner(progress: Dictionary, partner_id: int) -> Dictionary:
	for member: Dictionary in progress.get("party", []):
		if int(member["id"]) == partner_id:
			return member
	return {}


# 查询当前角色试装指定物品后的属性面板与当前装备基线（供底部详情条展示 Δ 差值）。
static func preview_comparison(
	view_meta: Dictionary, owner_id: int, item: Dictionary
) -> Dictionary:
	var uid: String = str(owner_id)
	var item_key: String = (
		str(item["id"]) if item.has("id") else "tpl:" + str(int(item["templateId"]))
	)
	return {
		"derived": view_meta.get("previewStats", {}).get(uid, {}).get(item_key, {}),
		"baseline": view_meta.get("baselines", {}).get(uid, {}),
	}


# 为正式队伍成员解析待机精灵小图标，缺失时回退至角色头像。
static func resolve_member_icon(content: Dictionary, assets: RefCounted, unit_id: int) -> Texture2D:
	var anim: Variant = content.get("mapAnimations", {}).get("units", {}).get(str(unit_id), {})
	if anim is Dictionary and anim.get("frames") is Array and not anim["frames"].is_empty():
		var raw := str(anim["frames"][0].get("texture", ""))
		var entry: Dictionary = (
			content.get("entry", {}) if content.get("entry") is Dictionary else {}
		)
		var base := str(entry.get("spriteDirectory", entry.get("resourceDirectory", "")))
		var path: String = (
			raw
			if raw.begins_with("res://")
			else ("res://" + raw.trim_prefix("/") if base.is_empty() else base.path_join(raw))
		)
		if ResourceLoader.exists(path):
			return PixelTheme.sprite_icon(load(path) as Texture2D)
	return assets.portrait_for_unit(unit_id)


# 构建像素风无圆角纯色边框样式盒（用于队伍头像条与标签选中态）。
static func flat_box(bg: Color, border: Color, border_w: int) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = bg
	box.border_color = border
	box.set_border_width_all(border_w)
	box.set_corner_radius_all(0)
	box.anti_aliasing = false
	return box


# 统一为队伍头像条与双标签页按钮应用当前整数倍率下的高亮/锁定/常规像素框样式。
static func style_party_and_tabs(
	party: HBoxContainer,
	tabs: HBoxContainer,
	page: String,
	selected_index: int,
	source_index: int,
	active_tab: int,
	area_width: float,
	tab_h: float,
	u: int,
	body_sz: int
) -> void:
	var party_sz := Vector2(maxf(72.0, float(28 * u)), maxf(72.0, float(28 * u)))
	var hi_box := flat_box(PixelTokens.ROW_SELECTED, PixelTokens.BORDER_GOLD, maxi(2, u - 1))
	var lock_box := flat_box(PixelTokens.ROW_LOCKED, PixelTokens.BORDER_GOLD, maxi(2, u - 1))
	var norm_box := flat_box(PixelTokens.BG_ELEVATED, PixelTokens.BORDER_METAL, maxi(1, u / 2))
	for idx: int in range(party.get_child_count()):
		var btn := party.get_child(idx) as Button
		btn.custom_minimum_size = party_sz
		btn.add_theme_constant_override("icon_max_width", maxi(52, 22 * u))
		var p_box: StyleBoxFlat = (
			lock_box
			if (page == "partner" and idx == source_index)
			else (hi_box if idx == selected_index else norm_box)
		)
		for st: String in ["normal", "hover", "pressed", "focus", "disabled"]:
			btn.add_theme_stylebox_override(st, p_box)
	for t_idx: int in range(tabs.get_child_count()):
		var tab_btn := tabs.get_child(t_idx) as Button
		tab_btn.custom_minimum_size = Vector2(maxf(48.0, (area_width - 2.0) * 0.5), tab_h)
		tab_btn.add_theme_font_size_override("font_size", body_sz)
		for st: String in ["normal", "hover", "pressed", "focus", "disabled"]:
			tab_btn.add_theme_stylebox_override(st, hi_box if t_idx == active_tab else norm_box)
		tab_btn.add_theme_color_override(
			"font_color",
			PixelTokens.TEXT_FOCUS if t_idx == active_tab else PixelTokens.TEXT_SECONDARY
		)
