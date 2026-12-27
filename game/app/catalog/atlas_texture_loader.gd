# 零首帧 IO 的虚拟图集纹理加载器（ResourceFormatLoader）。
# 动机：旧实现启动期同步 load 全部物理图集仅取 .get_size() 后立即释放，造成双倍显存解码与 315 进程测试雪崩。
# v2 清单直接内嵌每个物理图集的尺寸（atlases）与裁剪实像素包围盒（usedRect），启动期仅做纯内存边界校验与
# ResourceLoader.exists() 检查，并把 used_rect 元数据附着在返回的 AtlasTexture 上供 UI 零 GPU 回读裁剪图标。
extends ResourceFormatLoader

const SchemaChecks = preload("res://core/schema_checks.gd")

var _textures: Dictionary = {}
var _available: Dictionary = {}


# 可传入初始 manifest（含 atlases 与 textures）注册首章图集；后续章节可调用 register_manifest 增量挂载。
func _init(textures: Dictionary = {}, atlases: Dictionary = {}) -> void:
	if not textures.is_empty():
		register_manifest({"textures": textures, "atlases": atlases})


# 增量注册一个章节的 v2 图集清单，全程零 PNG 解码。
func register_manifest(manifest: Dictionary) -> void:
	var textures: Variant = manifest.get("textures")
	if not textures is Dictionary:
		return
	var atlases: Dictionary = (
		manifest.get("atlases", {}) if manifest.get("atlases") is Dictionary else {}
	)
	var atlas_exists: Dictionary = {}
	for path: Variant in textures:
		if not path is String:
			continue
		var entry: Variant = textures[path]
		if not entry is Dictionary:
			continue
		var target: Variant = entry.get("texture")
		if not target is String or textures.has(target) or not _valid_region(entry.get("region")):
			continue
		if not atlas_exists.has(target):
			atlas_exists[target] = ResourceLoader.exists(target, "Texture2D")
		if not atlas_exists[target]:
			continue
		var region: Array = entry["region"]
		if atlases.has(target):
			var dim: Variant = atlases[target]
			if (
				not dim is Array
				or dim.size() != 2
				or not SchemaChecks.positive_int(dim[0])
				or not SchemaChecks.positive_int(dim[1])
				or int(region[0]) + int(region[2]) > int(dim[0])
				or int(region[1]) + int(region[3]) > int(dim[1])
			):
				continue
		_textures[path] = entry
		_available[path] = true


# 查询逻辑纹理在图集中预计算的实像素紧包围盒（无 GPU 回读）；未登记时返回空 Rect2i。
func used_rect(path: String) -> Rect2i:
	var entry: Variant = _textures.get(path)
	if not entry is Dictionary:
		return Rect2i()
	var rect: Variant = entry.get("usedRect")
	if rect is Array and rect.size() == 4:
		return Rect2i(int(rect[0]), int(rect[1]), int(rect[2]), int(rect[3]))
	var region: Variant = entry.get("region")
	if region is Array and region.size() == 4:
		return Rect2i(0, 0, int(region[2]), int(region[3]))
	return Rect2i()


func _get_recognized_extensions() -> PackedStringArray:
	return PackedStringArray(["png"])


func _handles_type(type: StringName) -> bool:
	return type in ["", "Resource", "Texture", "Texture2D", "AtlasTexture"]


func _recognize_path(path: String, _type: StringName) -> bool:
	return _textures.has(path)


func _get_resource_type(path: String) -> String:
	return "AtlasTexture" if _textures.has(path) else ""


func _exists(path: String) -> bool:
	return _available.has(path)


func _load(path: String, _original: String, _threads: bool, _mode: int) -> Variant:
	if not _exists(path):
		return ERR_FILE_NOT_FOUND
	var entry: Dictionary = _textures[path]
	var region: Array = entry["region"]
	var atlas: Resource = ResourceLoader.load(entry["texture"], "Texture2D")
	if not atlas is Texture2D:
		return ERR_FILE_CORRUPT
	if (
		int(region[0]) + int(region[2]) > atlas.get_width()
		or int(region[1]) + int(region[3]) > atlas.get_height()
	):
		return ERR_FILE_CORRUPT
	var texture := AtlasTexture.new()
	texture.atlas = atlas
	texture.region = Rect2(int(region[0]), int(region[1]), int(region[2]), int(region[3]))
	texture.filter_clip = true
	var ur: Variant = entry.get("usedRect")
	if ur is Array and ur.size() == 4:
		texture.set_meta("used_rect", Rect2i(int(ur[0]), int(ur[1]), int(ur[2]), int(ur[3])))
	return texture


func _valid_region(region: Variant) -> bool:
	if not region is Array or region.size() != 4:
		return false
	for value: Variant in region:
		if not SchemaChecks.nonnegative_int(value):
			return false
	return int(region[2]) > 0 and int(region[3]) > 0
