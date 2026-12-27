# 黑盒测试公共断言与确定性夹具辅助模块（供 game/tests/test_*.gd 复用）。
# 提供轻量断言计数、确定性 RNG 序列发生器及隔离的 user:// 临时目录生命周期管理。
extends RefCounted

const ChapterSession = preload("res://app/catalog/chapter_session.gd")

const CHAPTER_1: String = "res://content/chapter_1/chapter.json"

var failures: Array[String] = []
var checks: int = 0
var _temp_dirs: Array[String] = []


# 断言布尔条件成立；失败时记录错误说明并输出 push_error。
func expect(condition: bool, message: String) -> bool:
	checks += 1
	if not condition:
		failures.append(message)
		push_error("ASSERT FAILED: " + message)
	return condition


# 断言两个值相等（自动附带实际值与期望值上下文）。
func expect_eq(actual: Variant, expected: Variant, message: String) -> bool:
	return expect(
		actual == expected, "%s (expected=%s, actual=%s)" % [message, str(expected), str(actual)]
	)


# 断言领域结果字典返回 ok = true。
func expect_ok(result: Dictionary, message: String) -> bool:
	return expect(
		bool(result.get("ok", false)), "%s (error=%s)" % [message, str(result.get("error", result))]
	)


# 断言领域结果字典返回 ok = false；可选核对具体错误码。
func expect_fail(result: Dictionary, message: String, expected_error: String = "") -> bool:
	if bool(result.get("ok", false)):
		return expect(false, "%s (unexpected ok=true)" % message)
	if not expected_error.is_empty():
		return expect_eq(str(result.get("error", "")), expected_error, message)
	return expect(true, message)


# 创建固定序列的确定性随机源（耗尽后循环最后一个值并按 limit 取模）。
static func fixed_rng(values: Array[int]) -> Callable:
	var cursor: Array[int] = [0]
	return func(limit: int) -> int:
		if limit <= 1:
			return 0
		if values.is_empty():
			return 0
		var idx: int = mini(cursor[0], values.size() - 1)
		cursor[0] += 1
		return posmod(values[idx], limit)


# 打开第一章指定关卡的全新测试会话（默认固定返回 0 的确定性 RNG）。
func open_chapter_battle(
	battle_id: String = "", source: Dictionary = {"new": true}, rng: Callable = Callable()
) -> Dictionary:
	var roll: Callable = rng if rng.is_valid() else fixed_rng([0])
	return ChapterSession.new().open(CHAPTER_1, battle_id, source, roll)


# 在 user:// 下分配独立隔离的临时测试目录，测试结束由 cleanup() 递归删除。
func make_temp_dir(prefix: String) -> String:
	var dir_path: String = "user://%s_%d_%d" % [prefix, OS.get_process_id(), Time.get_ticks_usec()]
	if DirAccess.make_dir_recursive_absolute(dir_path) != OK:
		expect(false, "无法创建临时测试目录: " + dir_path)
		return ""
	_temp_dirs.append(dir_path)
	return dir_path


# 递归清理所有通过 make_temp_dir() 创建的临时测试目录。
func cleanup() -> void:
	for dir_path: String in _temp_dirs:
		_remove_tree(dir_path)
	_temp_dirs.clear()


# 打印统一 PASS/FAIL 汇总并返回 SceneTree 退出码（0 通过，1 失败）。
func finish(suite_name: String) -> int:
	cleanup()
	if failures.is_empty():
		print("PASS %s (%d assertions)" % [suite_name, checks])
		return 0
	push_error("FAIL %s: %d failure(s)" % [suite_name, failures.size()])
	return 1


func _remove_tree(dir_path: String) -> void:
	var dir: DirAccess = DirAccess.open(dir_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry: String = dir.get_next()
	while not entry.is_empty():
		if entry != "." and entry != "..":
			var full: String = dir_path.path_join(entry)
			if dir.current_is_dir():
				_remove_tree(full)
			else:
				DirAccess.remove_absolute(full)
		entry = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(dir_path)
