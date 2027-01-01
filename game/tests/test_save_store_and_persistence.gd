# 持久化层单元测试：覆盖 AtomicJsonFile、SaveStore 毫秒级摘要头、跨章水合与 SettingsStore。
extends SceneTree

const AtomicJson = preload("res://persistence/atomic_json_file.gd")
const SaveStore = preload("res://persistence/save_store.gd")
const SettingsStore = preload("res://persistence/settings_store.gd")
const ChapterSession = preload("res://app/catalog/chapter_session.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_atomic_json_and_corruption_guard(t)
	_test_battle_save_slot_summaries_and_hydrate(t)
	_test_settings_store(t)
	quit(t.finish("save store and persistence"))


func _test_atomic_json_and_corruption_guard(t: RefCounted) -> void:
	var dir: String = t.make_temp_dir("persist")
	var file_path: String = dir.path_join("sample.json")
	var missing: Dictionary = AtomicJson.read_json(file_path, "样本")
	t.expect(not missing["ok"] and bool(missing.get("missing", false)), "缺失文件明确标记 missing")
	t.expect_ok(AtomicJson.write_json(file_path, {"alpha": 1, "beta": "ok"}, "样本"), "原子写入成功")
	var loaded: Dictionary = AtomicJson.read_json(file_path, "样本")
	t.expect_ok(loaded, "原子读取成功")
	t.expect_eq(int(loaded["data"]["alpha"]), 1, "写入字段往返一致")

	# 损坏 JSON 文件应报错而不崩溃
	var raw_file: FileAccess = FileAccess.open(file_path, FileAccess.WRITE)
	raw_file.store_string("{corrupt")
	raw_file.close()
	var corrupt: Dictionary = AtomicJson.read_json(file_path, "样本")
	t.expect(not corrupt["ok"] and not bool(corrupt.get("missing", false)), "损坏文件返回失败且非 missing")


func _test_battle_save_slot_summaries_and_hydrate(t: RefCounted) -> void:
	var dir: String = t.make_temp_dir("saves")
	var store: RefCounted = SaveStore.new(dir.path_join("battle_save.json"))
	t.expect(not store.has_save(), "初始无中断存档")

	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	var battle: RefCounted = opened["battle"]
	t.expect_ok(store.write_battle(battle, "王都郊外", 12), "写入中断战局存档")
	t.expect(store.has_save(), "has_save 返回 true")
	var raw_env: Dictionary = store.read_raw()
	t.expect_ok(raw_env, "纯存储层 read_raw 不加载章节资源即可解析信封")
	t.expect_eq(raw_env["kind"], "battle", "信封类型为 battle")
	t.expect_eq(raw_env["summary"].get("battleName"), "王都郊外", "摘要头记录关卡名称")
	t.expect_eq(int(raw_env["summary"].get("elapsedMinutes")), 12, "摘要头记录游玩分钟数")

	var hydrated: Dictionary = ChapterSession.new().hydrate_save(raw_env, Harness.fixed_rng([0]))
	t.expect_ok(hydrated, "ChapterSession.hydrate_save 跨层水合战局成功")
	t.expect_eq(hydrated["battle"].battle_id, "m0", "水合后战局 ID 正确")
	t.expect_eq(int(hydrated.get("elapsedMinutes", -1)), 12, "水合保留 elapsedMinutes")

	# 测试 4 槽位世界进度写入与毫秒级 list_slot_summaries
	t.expect_ok(battle.turns.win_with_assistance(), "完成 m0")
	var settled: Dictionary = battle.turns.complete_victory(0)
	t.expect_ok(settled, "结算世界进度")
	t.expect_ok(
		store.write_slot(0, settled["progress"], {"locationName": "王都", "battleName": "初战"}),
		"写入槽位 0 世界进度"
	)
	var start_us: int = Time.get_ticks_usec()
	var summaries: Array[Dictionary] = store.list_slot_summaries()
	var elapsed_ms: float = float(Time.get_ticks_usec() - start_us) / 1000.0
	t.expect_eq(summaries.size(), SaveStore.SLOT_COUNT, "返回全部 4 个槽位摘要")
	t.expect_eq(summaries[0]["status"], "ok", "槽位 0 状态为 ok")
	t.expect_eq(summaries[0]["summary"].get("locationName"), "王都", "槽位 0 摘要保留地点名")
	t.expect_eq(summaries[1]["status"], "empty", "空槽位标记为 empty")
	t.expect(elapsed_ms < 50.0, "4 槽位摘要头读取应远快于 50ms，实际=%.2fms" % elapsed_ms)

	var slot_hydrated: Dictionary = ChapterSession.new().hydrate_save(store.read_slot_raw(0))
	t.expect_ok(slot_hydrated, "世界进度槽位水合校验通过")
	t.expect_eq(slot_hydrated["progress"]["completedBattle"], "m0", "世界进度通关关卡一致")


func _test_settings_store(t: RefCounted) -> void:
	var dir: String = t.make_temp_dir("settings")
	var store: RefCounted = SettingsStore.new(dir.path_join("settings.json"))
	var initial: Dictionary = store.read()
	t.expect_ok(initial, "缺失设置返回默认值")
	t.expect(bool(initial["missing"]), "首次读取标记 missing = true")
	t.expect_eq(bool(initial["settings"]["assist_unlocked"]), false, "默认关闭辅助模式总开关")
	var custom: Dictionary = {
		"volume": 0.75,
		"music_enabled": true,
		"assist_unlocked": true,
		"share_experience": true,
		"full_growth": true,
		"infinite_action": true,
		"bonus_battle_used": true,
	}
	t.expect_ok(store.write(custom), "写入自定义设置")
	var reloaded: Dictionary = store.read()
	t.expect_ok(reloaded, "重读自定义设置")
	t.expect(not bool(reloaded["missing"]), "已存文件 missing = false")
	t.expect_eq(bool(reloaded["settings"]["assist_unlocked"]), true, "辅助模式总开关持久化")
	t.expect_eq(bool(reloaded["settings"]["share_experience"]), true, "经验共享开关持久化")
	t.expect_eq(bool(reloaded["settings"]["infinite_action"]), true, "无限行动开关持久化")
	t.expect_eq(bool(reloaded["settings"]["bonus_battle_used"]), true, "特典开关持久化")
	t.expect_fail(store.write({"volume": 2.5, "music_enabled": true}), "越界音量被拒绝")
