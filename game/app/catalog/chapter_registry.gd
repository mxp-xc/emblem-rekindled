# 多章入口注册表（读取 res://content/chapters.json）。
# 集中管理默认章节与 chapterId -> chapter.json 路径映射，消除运行期代码对 chapter_1 的硬编码。
extends RefCounted

const JsonDocument = preload("res://app/catalog/json_document.gd")

const REGISTRY_PATH: String = "res://content/chapters.json"

static var _cached: Dictionary = {}


# 返回默认启动章节 ID（例如 "chapter_1"）。
static func default_chapter_id() -> String:
	return str(_data().get("defaultChapter", ""))


# 返回默认章节的 chapter.json 绝对路径。
static func default_chapter_path() -> String:
	return chapter_path(default_chapter_id())


# 按 chapterId 查询对应 chapter.json 路径；未注册时返回空字符串。
static func chapter_path(chapter_id: String) -> String:
	var chapters: Dictionary = _data().get("chapters", {})
	var path: Variant = chapters.get(chapter_id, "")
	return path if path is String else ""


# 返回所有已注册章节的 chapter.json 路径数组。
static func all_chapter_paths() -> Array[String]:
	var result: Array[String] = []
	var chapters: Dictionary = _data().get("chapters", {})
	for value: Variant in chapters.values():
		if value is String and not value.is_empty():
			result.append(value)
	return result


# 清空进程内注册表缓存（供需要替换测试夹具的测试使用）。
static func clear_cache() -> void:
	_cached.clear()


static func _data() -> Dictionary:
	if _cached.is_empty():
		var parsed: Variant = JsonDocument.read(REGISTRY_PATH)
		if parsed is Dictionary:
			_cached = parsed
	return _cached
