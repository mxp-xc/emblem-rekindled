# 原子 JSON 文件读写基础设施。
# 所有 user:// 持久化文件均经此模块写入 .tmp、flush、校验 get_error 后 rename_absolute 覆盖，
# 任一步骤失败均删除临时文件并完整保留原记录。
extends RefCounted

const SchemaChecks = preload("res://core/schema_checks.gd")


# 读取并解析 JSON 字典文件；文件不存在时返回 {ok: false, missing: true, error: "NO_FILE"}。
static func read_json(path: String, label: String = "文件") -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"ok": false, "missing": true, "error": "NO_FILE"}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {
			"ok": false,
			"missing": false,
			"error": "%s读取失败: %s" % [label, error_string(FileAccess.get_open_error())],
		}
	var text: String = file.get_as_text()
	file.close()
	var parser := JSON.new()
	if parser.parse(text) != OK or not parser.data is Dictionary:
		return {"ok": false, "missing": false, "error": "%s已损坏" % label}
	return {"ok": true, "missing": false, "data": parser.data}


# 以临时文件 + flush + 原子重命名方式安全持久化 JSON 字典。
static func write_json(path: String, payload: Dictionary, label: String = "文件") -> Dictionary:
	var temporary: String = path + ".tmp"
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return SchemaChecks.failure(
			"无法写入临时%s: %s" % [label, error_string(FileAccess.get_open_error())]
		)
	file.store_string(JSON.stringify(payload))
	file.flush()
	var write_error: Error = file.get_error()
	file.close()
	if write_error != OK:
		DirAccess.remove_absolute(temporary)
		return SchemaChecks.failure("%s写入失败: %s" % [label, error_string(write_error)])
	var replace_error: Error = DirAccess.rename_absolute(temporary, path)
	if replace_error != OK:
		DirAccess.remove_absolute(temporary)
		return SchemaChecks.failure("无法替换%s，原记录保留: %s" % [label, error_string(replace_error)])
	return {"ok": true}
