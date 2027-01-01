# 多章图集启动引导节点（project.godot Autoload: ChapterAtlas）。
# 启动时从 chapters.json 发现全部已注册章节并挂载各自的 v2 图集清单（全程零 PNG 解码）。
extends Node

const Loader = preload("res://app/catalog/atlas_texture_loader.gd")
const Registry = preload("res://app/catalog/chapter_registry.gd")
const JsonDocument = preload("res://app/catalog/json_document.gd")

var _loader: RefCounted


# 初始化全局虚拟图集加载器并注册所有已在 chapters.json 登记的章节清单。
func _init() -> void:
	_loader = Loader.new()
	ResourceLoader.add_resource_format_loader(_loader, true)
	for chapter_path: String in Registry.all_chapter_paths():
		var chapter: Variant = JsonDocument.read(chapter_path)
		if chapter is Dictionary and chapter.get("atlas") is String:
			register_manifest_path(chapter["atlas"])


# 按路径读取并注册单个 v2 图集清单，失败时记录错误并返回结构化结果。
func register_manifest_path(path: String) -> Dictionary:
	var manifest: Dictionary = read_manifest(path)
	if not manifest["ok"]:
		push_error(manifest["error"])
		return manifest
	_loader.register_manifest(manifest)
	return {"ok": true}


# 读取并校验 schemaVersion == 2 的图集清单 JSON。
static func read_manifest(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"ok": false, "error": "MISSING_ATLAS_MANIFEST", "path": path}
	var value: Variant = JsonDocument.read(path)
	if (
		not value is Dictionary
		or int(value.get("schemaVersion", 0)) != 2
		or not value.get("textures") is Dictionary
		or not value.get("atlases") is Dictionary
	):
		return {"ok": false, "error": "INVALID_ATLAS_MANIFEST", "path": path}
	return {"ok": true, "textures": value["textures"], "atlases": value["atlases"]}
