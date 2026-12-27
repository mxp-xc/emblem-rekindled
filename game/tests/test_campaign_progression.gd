# 战役连续主线推进、章终通关评价、通关后历史遭遇战与四槽冷读黑盒测试。
extends SceneTree

const ChapterSession = preload("res://app/catalog/chapter_session.gd")
const ChapterStatistics = preload("res://gameplay/chapter_statistics.gd")
const WorldSession = preload("res://gameplay/world_session.gd")
const SaveStore = preload("res://persistence/save_store.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_chapter_statistics_rating_boundaries(t)
	_test_full_route_completion_and_postgame_encounter(t)
	quit(t.finish("campaign progression"))


func _test_chapter_statistics_rating_boundaries(t: RefCounted) -> void:
	var fresh: Dictionary = ChapterStatistics.fresh()
	t.expect_eq(ChapterStatistics.rating(fresh, 1500), "SSS", "零退场且回合<=200 评定 SSS")
	t.expect_eq(
		ChapterStatistics.rating(ChapterStatistics.unknown(), 4001), "SSS", "总战力>4000 即使历史缺失仍定 SSS"
	)
	t.expect_eq(
		ChapterStatistics.rating(ChapterStatistics.unknown(), 1200), "", "缺失历史且战力<=4000 返回空评级"
	)
	t.expect_eq(
		ChapterStatistics.rating(
			{"rounds": 210, "playerRetirements": 2, "allyRetirements": 5}, 2500
		),
		"S",
		"轻度退场评定 S"
	)
	t.expect_eq(
		ChapterStatistics.rating(
			{"rounds": 350, "playerRetirements": 12, "allyRetirements": 20}, 900
		),
		"C",
		"超限回合与高退场评定 C"
	)
	t.expect_eq(ChapterStatistics.command_ability(fresh), 9999, "零友军退场指挥能力满分 9999")


func _test_full_route_completion_and_postgame_encounter(t: RefCounted) -> void:
	# 沿路线 0 完整推进 m0 -> m1 -> m2 -> m3 -> m4 -> m10 -> m5 -> m6 -> m11 -> m15 直至初章通关
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	t.expect_ok(opened, "开启新章节 m0")
	var world_rules: RefCounted = WorldSession.new(opened["content"]["rules"])
	var current: Dictionary = opened
	var completed_progress: Dictionary = {}
	for _hop: int in range(15):
		var battle: RefCounted = current["battle"]
		t.expect_ok(battle.turns.win_with_assistance(), "完成主线关卡 " + battle.battle_id)
		var routes: Array = current["content"]["story"].get("routeChoices", [])
		var chosen_route: int = (
			int(routes[0]["routeIndex"])
			if not routes.is_empty()
			else int(battle.snapshot().get("campaign", {}).get("route", 0))
		)
		var settled: Dictionary = battle.turns.complete_victory(chosen_route)
		t.expect_ok(settled, "提交主线胜利结算 " + battle.battle_id)
		var prog: Dictionary = settled["progress"]
		if bool(prog.get("chapterCompleted", false)):
			completed_progress = prog
			break
		var route_nodes: Array = current["content"]["story"]["world"]["routes"][int(prog["route"])]
		var next_id: String = world_rules.battle_id_for_node(
			int(route_nodes[int(prog["worldStep"])])
		)
		current = ChapterSession.new().open(
			Harness.CHAPTER_1, next_id, {"progress": prog}, Harness.fixed_rng([0])
		)
		t.expect_ok(current, "进入下一主线关卡 " + next_id)

	t.expect(not completed_progress.is_empty(), "成功沿路线 0 抵达初章通关")
	t.expect(bool(completed_progress.get("chapterCompleted", false)), "通关进度标记 chapterCompleted")
	t.expect(completed_progress.has("chapterResult"), "通关进度附带权威 chapterResult 汇总")

	# 通关后拒绝再次按普通主线开局，但允许进入遭遇战并保持 chapterResultHistorical
	t.expect_fail(
		ChapterSession.new().open(
			Harness.CHAPTER_1, "m1", {"progress": completed_progress}, Harness.fixed_rng([0])
		),
		"已通关进度不得重新开启普通主线关",
		"CHAPTER_ALREADY_COMPLETED"
	)
	var postgame_enc: Dictionary = ChapterSession.new().open(
		Harness.CHAPTER_1, "m17", {"encounter": completed_progress}, Harness.fixed_rng([0])
	)
	t.expect_ok(postgame_enc, "通关后仍允许挑战遭遇战 m17")
	t.expect_ok(postgame_enc["battle"].turns.win_with_assistance(), "通关后遭遇战胜利")
	var enc_settled: Dictionary = postgame_enc["battle"].turns.complete_victory(
		int(completed_progress["route"])
	)
	t.expect_ok(enc_settled, "通关后遭遇战结算成功")
	t.expect(
		bool(enc_settled["progress"].get("chapterResultHistorical", false)), "通关后遭遇战保留原通关历史评价标记"
	)

	# 写入 4 槽存档并冷读水合验证
	var dir: String = t.make_temp_dir("campaign_slot")
	var store: RefCounted = SaveStore.new(dir.path_join("battle_save.json"))
	t.expect_ok(store.write_slot(3, enc_settled["progress"], {"locationName": "终焉神殿"}), "写入通关槽位")
	var summaries: Array[Dictionary] = store.list_slot_summaries()
	t.expect(bool(summaries[3]["summary"].get("chapterCompleted", false)), "槽位摘要标记已通关")
	var rehydrated: Dictionary = ChapterSession.new().hydrate_save(store.read_slot_raw(3))
	t.expect_ok(rehydrated, "通关槽位冷读水合校验通过")
