# 章节 authored 图片替换表校验与应用模块（v2 资源契约）。
# 在 ChapterCatalog 首次加载时校验一次并缓存，支持 tileset 与全章节已绝对化的贴图路径。
extends RefCounted

const SchemaChecks = preload("res://core/schema_checks.gd")

const RESOURCE_FIELDS: Array[String] = ["texture", "sprite"]


# 读取并校验章入口声明的 textureOverrides 替换计划；表为空时零 IO 快速返回。
static func read_plan(
	chapter: Dictionary, catalog_abs: Dictionary, tileset: Dictionary, read_json: Callable
) -> Dictionary:
	if not chapter.has("textureOverrides"):
		return {"ok": true, "overrides": {}}
	var path: Variant = chapter["textureOverrides"]
	if (
		not path is String
		or not path.begins_with("res://")
		or path.simplify_path() != path
		or path.get_extension() != "json"
		or not path.contains("/authored/")
	):
		return SchemaChecks.failure("INVALID_OVERRIDE_TABLE_PATH", {"path": str(path)})
	var overrides: Variant = read_json.call(path)
	if not overrides is Dictionary:
		return SchemaChecks.failure("UNREADABLE_OVERRIDE_TABLE", {"path": path})
	if overrides.is_empty():
		return {"ok": true, "overrides": {}}
	var referenced: Dictionary = {}
	_collect(catalog_abs, referenced)
	_collect(tileset, referenced)
	if not chapter.get("battles") is Dictionary:
		return SchemaChecks.failure("INVALID_OVERRIDE_CHAPTER_BATTLES")
	for battle_id: Variant in chapter["battles"]:
		var def_path: Variant = chapter["battles"][battle_id]
		if not def_path is String:
			return SchemaChecks.failure("INVALID_OVERRIDE_BATTLE_REF", {"battleId": str(battle_id)})
		var definition: Variant = read_json.call(def_path)
		if (
			not definition is Dictionary
			or definition.get("battleId") != battle_id
			or not definition.get("story") is String
		):
			return SchemaChecks.failure("INVALID_OVERRIDE_BATTLE_REF", {"battleId": str(battle_id)})
		var story: Variant = read_json.call(definition.get("story", ""))
		if not story is Dictionary:
			return SchemaChecks.failure("INVALID_OVERRIDE_BATTLE_REF", {"battleId": str(battle_id)})
		_collect(story, referenced)
	var directory: String = path.get_base_dir() + "/"
	for source: Variant in overrides:
		var target: Variant = overrides[source]
		if not _png_path(source) or not _png_path(target):
			return SchemaChecks.failure("INVALID_OVERRIDE_TEXTURE_PATH")
		if not referenced.has(source):
			return SchemaChecks.failure("UNREFERENCED_OVERRIDE_SOURCE", {"source": source})
		if not target.begins_with(directory):
			return SchemaChecks.failure("OVERRIDE_TARGET_OUTSIDE_AUTHORED", {"target": target})
		var source_size: Vector2i = _size(source)
		var target_size: Vector2i = _size(target)
		if source_size == Vector2i.ZERO or target_size == Vector2i.ZERO:
			return SchemaChecks.failure(
				"MISSING_OVERRIDE_TEXTURE", {"source": source, "target": target}
			)
		if source_size != target_size:
			return SchemaChecks.failure(
				"OVERRIDE_DIMENSION_MISMATCH", {"source": source, "target": target}
			)
	return {"ok": true, "overrides": overrides.duplicate(true)}


# 单次非递归链式替换目标结构中所有命中的绝对纹理路径。
static func apply(view: Variant, overrides: Dictionary) -> Variant:
	if overrides.is_empty():
		return view
	if view is Dictionary:
		var result: Dictionary = view.duplicate()
		for key: Variant in view:
			var value: Variant = view[key]
			if (
				key is String
				and key in RESOURCE_FIELDS
				and value is String
				and overrides.has(value)
			):
				result[key] = overrides[value]
			else:
				result[key] = apply(value, overrides)
		return result
	if view is Array:
		var result: Array = view.duplicate()
		for index: int in range(view.size()):
			result[index] = apply(view[index], overrides)
		return result
	return view


static func _collect(value: Variant, referenced: Dictionary) -> void:
	if value is Dictionary:
		for key: Variant in value:
			if key is String and key in RESOURCE_FIELDS and _png_path(value[key]):
				referenced[value[key]] = true
			else:
				_collect(value[key], referenced)
	elif value is Array:
		for item: Variant in value:
			_collect(item, referenced)


static func _png_path(path: Variant) -> bool:
	return (
		path is String
		and path.begins_with("res://")
		and path.simplify_path() == path
		and path.get_extension().to_lower() == "png"
	)


static func _size(path: String) -> Vector2i:
	if not ResourceLoader.exists(path, "Texture2D"):
		return Vector2i.ZERO
	var texture: Resource = ResourceLoader.load(path, "Texture2D")
	return Vector2i(texture.get_size()) if texture is Texture2D else Vector2i.ZERO
