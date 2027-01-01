# 进程内共享 UI 贴图与表现元数据缓存。
# 整个会话按规范路径仅加载一次 interface.textures 与 story.images，消除多界面重复解码 74 张贴图。
extends RefCounted

const PixelTheme = preload("res://ui/pixel_theme.gd")

static var _texture_by_path: Dictionary = {}

var _interface: Dictionary = {}
var _story: Dictionary = {}
var _story_common: Dictionary = {}
var _bound_textures: Dictionary = {}
var _units_by_id: Dictionary = {}
var _templates_by_id: Dictionary = {}
var _resource_dir: String = ""
var _sprite_dir: String = ""


# 绑定当前章节/战局投影 content，复用进程内已缓存的 Texture2D，仅增量加载新路径。
func bind_content(content: Dictionary) -> void:
	var entry: Variant = content.get("entry", {})
	_resource_dir = str(entry.get("resourceDirectory", "")) if entry is Dictionary else ""
	_sprite_dir = str(entry.get("spriteDirectory", "")) if entry is Dictionary else ""
	var iface: Variant = content.get("interface", {})
	_interface = iface if iface is Dictionary else {}
	var story_data: Variant = content.get("story", {})
	_story = story_data if story_data is Dictionary else {}
	var common_data: Variant = content.get("storyCommon", {})
	_story_common = common_data if common_data is Dictionary else {}
	_units_by_id.clear()
	var units: Variant = content.get("units", [])
	if units is Array:
		for actor: Variant in units:
			if actor is Dictionary and actor.has("id"):
				_units_by_id[int(actor["id"])] = actor
	_templates_by_id.clear()
	var rules: Variant = content.get("rules", {})
	if rules is Dictionary and rules.get("itemTemplates") is Array:
		for definition: Variant in rules["itemTemplates"]:
			if definition is Dictionary and definition.has("id"):
				_templates_by_id[int(definition["id"])] = definition
	_bound_textures.clear()
	var raw_textures: Variant = _interface.get("textures", {})
	if raw_textures is Dictionary:
		for key: Variant in raw_textures:
			var key_str: String = str(key)
			var tex: Texture2D = _resolve_interface_texture(key_str)
			if tex != null:
				_bound_textures[key_str] = tex


# 按键名获取已缓存的 interface.textures 贴图；未登记时返回 null。
func texture(key: String) -> Texture2D:
	if key.is_empty():
		return null
	if _bound_textures.has(key):
		var cached: Variant = _bound_textures[key]
		if cached is Texture2D:
			return cached
	var loaded: Texture2D = _resolve_interface_texture(key)
	if loaded != null:
		_bound_textures[key] = loaded
	return loaded


# 返回当前已绑定 interface.textures 的只读贴图映射表（供 HUD 等高频绘制直接索引）。
func textures_dictionary() -> Dictionary:
	return _bound_textures


# 按武器分类位掩码返回对应的图标标识与绝对贴图路径。
static func equip_mask_icon_entry(interface: Dictionary, mask_bit: int) -> Dictionary:
	var icon_id: String = str(interface["equipMaskIcons"][str(mask_bit)])
	var texture: String = str(interface["textures"][icon_id]["texture"])
	return {"id": icon_id, "texture": "res://" + texture.trim_prefix("res://")}


# 返回 interface.textures[key] 声明的原生绘制偏移（originalOffset），缺省为 Vector2.ZERO。
func texture_offset(key: String) -> Vector2:
	var raw_textures: Variant = _interface.get("textures", {})
	if not raw_textures is Dictionary or not raw_textures.has(key):
		return Vector2.ZERO
	var entry: Variant = raw_textures[key]
	if not entry is Dictionary:
		return Vector2.ZERO
	var offsets: Variant = entry.get("originalOffset", [0, 0])
	if offsets is Array and offsets.size() >= 2:
		return Vector2(float(offsets[0]), float(offsets[1]))
	return Vector2.ZERO


# 按物品模板 ID 读取实时 UI 元数据（兼容 rules.itemTemplates 基础数值字段）。
func item_meta(template_id: int) -> Dictionary:
	var items: Variant = _interface.get("items", {})
	var key: String = str(template_id)
	if items is Dictionary and items.get(key) is Dictionary:
		var meta: Dictionary = items[key]
		if _templates_by_id.has(template_id) and not meta.has("defaultDurability"):
			var merged: Dictionary = _templates_by_id[template_id].duplicate(false)
			merged.merge(meta, true)
			return merged
		return meta
	if _templates_by_id.has(template_id):
		return _templates_by_id[template_id]
	return {}


# 按物品模板 ID 返回对应的图标贴图；无图标定义时返回 null。
func item_icon(template_id: int) -> Texture2D:
	var meta: Dictionary = item_meta(template_id)
	var icon_key: Variant = meta.get("icon")
	if icon_key is String and not icon_key.is_empty():
		return texture(icon_key)
	return null


# 解析单位头像贴图：支持指挥官动态头像覆盖、portraitByUnitId 专属贴图、剧情肖像与地图精灵紧裁剪回退。
func portrait_for_unit(unit_id: int, commander_id: int = -1) -> Texture2D:
	var portraits: Variant = _interface.get("portraitByUnitId", {})
	if portraits is Dictionary and portraits.get(str(unit_id)) is Dictionary:
		var entry: Dictionary = portraits[str(unit_id)]
		if bool(entry.get("usesCommanderPortrait", false)) and commander_id >= 0:
			var cmd_tex: Texture2D = _commander_portrait(commander_id, portraits)
			if cmd_tex != null:
				return cmd_tex
		var tex_key: Variant = entry.get("texture")
		if tex_key is String and not tex_key.is_empty():
			var unit_tex: Texture2D = texture(tex_key)
			if unit_tex != null:
				return unit_tex
		var portrait_id: Variant = entry.get("portraitId")
		if portrait_id is int or portrait_id is float:
			var story_face: Texture2D = story_image("portraits_%02d" % int(portrait_id))
			if story_face != null:
				return story_face
	var fallback_story: Texture2D = story_image("portraits_%02d" % unit_id)
	if fallback_story != null:
		return fallback_story
	if _units_by_id.has(unit_id):
		var actor: Dictionary = _units_by_id[unit_id]
		var sprite_raw: Variant = actor.get("sprite")
		if sprite_raw is String and not sprite_raw.is_empty():
			var base_dir: String = _sprite_dir if not _sprite_dir.is_empty() else _resource_dir
			var sprite_tex: Texture2D = _load_cached(_resolve_path(base_dir, sprite_raw))
			if sprite_tex != null:
				return PixelTheme.sprite_icon(sprite_tex)
	return null


# 按键名加载并缓存 story.images（或 storyCommon.images）中的剧情图片/头像。
func story_image(key: String) -> Texture2D:
	if key.is_empty():
		return null
	for container: Dictionary in [_story, _story_common]:
		var images: Variant = container.get("images", {})
		if images is Dictionary and images.get(key) is Dictionary:
			var raw_path: Variant = images[key].get("texture")
			if raw_path is String and not raw_path.is_empty():
				return _load_cached(_resolve_path(_resource_dir, raw_path))
	return null


# 按单个武器装备分类掩码位（1/2/4/8/16/32）返回对应的武器分类小图标。
func equip_mask_icon(mask: int) -> Texture2D:
	var icons: Variant = _interface.get("equipMaskIcons", {})
	if not icons is Dictionary:
		return null
	var ref: Variant = icons.get(str(mask))
	if ref is String and not ref.is_empty():
		return texture(ref)
	return null


# 清空进程级与当前实例缓存，供测试隔离或显存主动回收使用。
func clear_cache() -> void:
	_texture_by_path.clear()
	_bound_textures.clear()
	_units_by_id.clear()
	_templates_by_id.clear()


func _commander_portrait(commander_id: int, portraits: Dictionary) -> Texture2D:
	var story_face: Texture2D = story_image("portraits_%02d" % commander_id)
	if story_face != null:
		return story_face
	if portraits.get(str(commander_id)) is Dictionary:
		var cmd_entry: Dictionary = portraits[str(commander_id)]
		var cmd_key: Variant = cmd_entry.get("texture")
		if cmd_key is String and not cmd_key.is_empty():
			return texture(cmd_key)
	return null


func _resolve_interface_texture(key: String) -> Texture2D:
	var raw_textures: Variant = _interface.get("textures", {})
	if not raw_textures is Dictionary or not raw_textures.get(key) is Dictionary:
		return null
	var raw_path: Variant = raw_textures[key].get("texture")
	if not raw_path is String or raw_path.is_empty():
		return null
	return _load_cached(_resolve_path(_resource_dir, raw_path))


static func _resolve_path(directory: String, raw_path: String) -> String:
	if raw_path.is_empty() or raw_path.begins_with("res://") or raw_path.begins_with("user://"):
		return raw_path
	if directory.is_empty():
		return "res://" + raw_path.trim_prefix("/")
	return directory.path_join(raw_path)


static func _load_cached(resolved_path: String) -> Texture2D:
	if resolved_path.is_empty():
		return null
	if _texture_by_path.has(resolved_path):
		var hit: Variant = _texture_by_path[resolved_path]
		if hit is Texture2D:
			return hit
	if not ResourceLoader.exists(resolved_path):
		return null
	var loaded: Resource = load(resolved_path)
	if loaded is Texture2D:
		_texture_by_path[resolved_path] = loaded
		return loaded
	return null
