# 纯存储层战局与槽位存档读写器（替代原 battle_store.gd）。
# 彻底解除对 app/ 层的反向依赖：只负责原子 JSON 信封读写、基础格式校验与 <1ms 轻量 summary 摘要读取；
# 完整领域水合与校验由 app/ChapterSession 使用进程内缓存的 ChapterCatalog 完成，写入时不再重开 Session。
extends RefCounted

const Constants = preload("res://core/domain_constants.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const AtomicJson = preload("res://persistence/atomic_json_file.gd")

const SAVE_VERSION: int = 1
const SLOT_COUNT: int = Constants.SAVE_SLOT_COUNT

var path: String


# 绑定中断战局主存档路径，进度槽位自动派生为 <basename>_slot_<1..4>.<ext>。
func _init(save_path: String = "user://battle_save.json") -> void:
	path = save_path


# 检查中断续玩存档文件是否存在。
func has_save() -> bool:
	return FileAccess.file_exists(path)


# 计算独立自动中断续玩槽路径（与手动保存进度与 4 个档槽隔离，绝不覆盖用户手动进度）。
func suspend_path() -> String:
	var extension: String = path.get_extension()
	return path.get_basename() + "_suspend" + ("." + extension if extension else "")


# 检查独立中断续玩槽是否存在。
func has_suspend() -> bool:
	return FileAccess.file_exists(suspend_path())


# 静默写入独立中断续玩槽（仅在战局处于可保存稳定态时生效，不触碰手动进度文件）。
func write_suspend(
	battle: RefCounted, battle_name: String = "", elapsed_minutes: int = -1
) -> Dictionary:
	var encoded: Dictionary = encode_battle(battle, battle_name, elapsed_minutes)
	if not encoded["ok"]:
		return encoded
	return AtomicJson.write_json(suspend_path(), encoded["record"], "中断续玩")


# 读取独立中断续玩槽的原始已验信封。
func read_suspend_raw() -> Dictionary:
	return _read_envelope(suspend_path())


# 清理独立中断续玩槽（关卡结算后调用，不影响任何手动存档）。
func clear_suspend() -> void:
	var target: String = suspend_path()
	if FileAccess.file_exists(target):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(target))


# 计算指定槽位（0..3）的持久化路径。
func slot_path(slot: int) -> String:
	var extension: String = path.get_extension()
	return path.get_basename() + "_slot_%d" % (slot + 1) + ("." + extension if extension else "")


# 构造并原子写入中断战局记录（附带 summary 摘要头，供标题/槽位菜单毫秒级读取）。
func write_battle(
	battle: RefCounted, battle_name: String = "", elapsed_minutes: int = -1
) -> Dictionary:
	var encoded: Dictionary = encode_battle(battle, battle_name, elapsed_minutes)
	if not encoded["ok"]:
		return encoded
	return AtomicJson.write_json(path, encoded["record"], "战局")


# 将已校验的世界进度快照原子写入指定槽位（0..3），附带 summary 摘要头。
func write_slot(slot: int, progress: Dictionary, summary_extra: Dictionary = {}) -> Dictionary:
	if slot < 0 or slot >= SLOT_COUNT:
		return SchemaChecks.failure("INVALID_SAVE_SLOT")
	var encoded: Dictionary = encode_progress(progress, summary_extra)
	if not encoded["ok"]:
		return encoded
	return AtomicJson.write_json(slot_path(slot), encoded["record"], "记录")


# 读取中断续玩存档的原始已验信封（不触发章节资产加载）。
func read_raw() -> Dictionary:
	return _read_envelope(path)


# 读取指定槽位的原始已验世界进度信封。
func read_slot_raw(slot: int) -> Dictionary:
	if slot < 0 or slot >= SLOT_COUNT:
		return SchemaChecks.failure("INVALID_SAVE_SLOT")
	var envelope: Dictionary = _read_envelope(slot_path(slot))
	if not envelope["ok"]:
		return envelope
	if envelope["kind"] != "world":
		return SchemaChecks.failure("INVALID_WORLD_SAVE")
	return envelope


# 毫秒级读取指定槽位的展示摘要头（兼容无 summary 字段的已有存档，自动从 progress 轻量提取）。
func read_slot_summary(slot: int) -> Dictionary:
	if slot < 0 or slot >= SLOT_COUNT:
		return SchemaChecks.failure("INVALID_SAVE_SLOT")
	var envelope: Dictionary = read_slot_raw(slot)
	if not envelope["ok"]:
		return envelope
	return {"ok": true, "summary": envelope["summary"]}


# 毫秒级读取全部 4 个进度槽位的状态与摘要列表（供 SaveSlotScreen 零卡顿首帧渲染）。
func list_slot_summaries() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	for slot: int in range(SLOT_COUNT):
		var envelope: Dictionary = read_slot_raw(slot)
		if envelope["ok"]:
			entries.append({"slot": slot, "status": "ok", "summary": envelope["summary"]})
		elif envelope.get("missing", false):
			entries.append({"slot": slot, "status": "empty", "summary": {}})
		else:
			entries.append(
				{"slot": slot, "status": "error", "error": envelope.get("error", ""), "summary": {}}
			)
	return entries


# 编码战局快照信封（纯内存校验，不重开 ChapterSession）。
func encode_battle(
	battle: RefCounted, battle_name: String = "", elapsed_minutes: int = -1
) -> Dictionary:
	if not battle.can_save():
		return SchemaChecks.failure("BATTLE_NOT_STABLE")
	if elapsed_minutes < -1 or elapsed_minutes > Constants.MAX_INT32:
		return SchemaChecks.failure("INVALID_SAVE_TIME")
	var state: Dictionary = battle.snapshot()
	var record: Dictionary = {
		"version": SAVE_VERSION,
		"chapterId": battle.chapter_id,
		"battleId": battle.battle_id,
		"summary":
		_summary_from_battle(
			battle.chapter_id, battle.battle_id, battle_name, state, elapsed_minutes
		),
		"state": state,
	}
	if elapsed_minutes >= 0:
		record["elapsedMinutes"] = elapsed_minutes
	return {"ok": true, "record": record}


# 编码世界进度信封并生成轻量展示摘要头。
func encode_progress(progress: Dictionary, summary_extra: Dictionary = {}) -> Dictionary:
	if (
		not SchemaChecks.non_empty_string(progress.get("chapterId"))
		or not SchemaChecks.non_empty_string(progress.get("completedBattle"))
	):
		return SchemaChecks.failure("INVALID_SAVE_PROGRESS")
	var summary: Dictionary = _summary_from_progress(progress, summary_extra)
	var record: Dictionary = {
		"version": SAVE_VERSION,
		"chapterId": progress["chapterId"],
		"battleId": progress["completedBattle"],
		"summary": summary,
		"progress": progress.duplicate(true),
	}
	return {"ok": true, "record": record}


# 校验 JSON 顶层信封结构并返回统一解码结果，供上层按 chapterId 路由到对应 ChapterCatalog 水合。
func parse_envelope(record: Dictionary) -> Dictionary:
	var version: Variant = record.get("version")
	if not SchemaChecks.is_int(version) or int(version) != SAVE_VERSION:
		return SchemaChecks.failure("UNSUPPORTED_SAVE_VERSION")
	if (
		not SchemaChecks.non_empty_string(record.get("chapterId"))
		or not SchemaChecks.non_empty_string(record.get("battleId"))
	):
		return SchemaChecks.failure("SAVE_CONTENT_MISMATCH")
	if record.has("progress"):
		if (
			record.has("state")
			or record.has("elapsedMinutes")
			or not record["progress"] is Dictionary
			or record["progress"].get("completedBattle") != record["battleId"]
		):
			return SchemaChecks.failure("INVALID_SAVE_PROGRESS")
		var summary: Dictionary = (
			record["summary"].duplicate(true)
			if record.get("summary") is Dictionary
			else _summary_from_progress(record["progress"], {})
		)
		return {
			"ok": true,
			"kind": "world",
			"chapterId": record["chapterId"],
			"battleId": record["battleId"],
			"progress": record["progress"],
			"summary": summary,
		}
	if not record.get("state") is Dictionary:
		return SchemaChecks.failure("INVALID_SAVE_STATE")
	var elapsed: int = -1
	if record.has("elapsedMinutes"):
		if not SchemaChecks.int_in(record["elapsedMinutes"], 0, Constants.MAX_INT32):
			return SchemaChecks.failure("INVALID_SAVE_TIME")
		elapsed = int(record["elapsedMinutes"])
	var summary: Dictionary = (
		record["summary"].duplicate(true)
		if record.get("summary") is Dictionary
		else _summary_from_battle(
			record["chapterId"], record["battleId"], "", record["state"], elapsed
		)
	)
	var result: Dictionary = {
		"ok": true,
		"kind": "battle",
		"chapterId": record["chapterId"],
		"battleId": record["battleId"],
		"state": record["state"],
		"summary": summary,
	}
	if elapsed >= 0:
		result["elapsedMinutes"] = elapsed
	return result


func _read_envelope(save_path: String) -> Dictionary:
	var raw: Dictionary = AtomicJson.read_json(save_path, "战局")
	if not raw["ok"]:
		if raw.get("missing", false):
			return {"ok": false, "missing": true, "error": "NO_SAVE"}
		return raw
	return parse_envelope(raw["data"])


func _summary_from_battle(
	chapter_id: String,
	battle_id: String,
	battle_name: String,
	state: Dictionary,
	elapsed_minutes: int
) -> Dictionary:
	var party_count: int = 0
	var leader_name: String = ""
	var leader_level: int = 1
	for unit: Variant in state.get("units", []):
		if unit is Dictionary and unit.get("formal", false):
			party_count += 1
			if leader_name.is_empty():
				leader_name = str(unit.get("name", ""))
				leader_level = int(unit.get("level", 1))
	return {
		"kind": "battle",
		"chapterId": chapter_id,
		"battleId": battle_id,
		"battleName": battle_name,
		"round": int(state.get("round", 1)),
		"gold": int(state.get("gold", 0)),
		"elapsedMinutes": elapsed_minutes,
		"partyCount": party_count,
		"leaderName": leader_name,
		"leaderLevel": leader_level,
	}


func _summary_from_progress(progress: Dictionary, extra: Dictionary) -> Dictionary:
	var party: Array = progress.get("party", []) if progress.get("party") is Array else []
	var leader_name: String = ""
	var leader_level: int = 1
	if not party.is_empty() and party[0] is Dictionary:
		leader_name = str(party[0].get("name", ""))
		leader_level = int(party[0].get("level", 1))
	var summary: Dictionary = {
		"kind": "world",
		"chapterId": str(progress.get("chapterId", "")),
		"battleId": str(progress.get("completedBattle", "")),
		"worldNode": int(progress.get("worldNode", 0)),
		"worldLocation": int(progress.get("worldLocation", progress.get("worldNode", 0))),
		"worldStep": int(progress.get("worldStep", 1)),
		"gold": int(progress.get("gold", 0)),
		"elapsedMinutes": int(progress.get("elapsedMinutes", -1)),
		"partyCount": party.size(),
		"leaderName": leader_name,
		"leaderLevel": leader_level,
		"chapterCompleted": bool(progress.get("chapterCompleted", false)),
	}
	for key: String in ["locationName", "battleName"]:
		if extra.has(key):
			summary[key] = str(extra[key])
	return summary
