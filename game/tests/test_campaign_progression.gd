# 战役连续主线推进、章终通关评价、通关后历史遭遇战与四槽冷读黑盒测试。
extends SceneTree

const CatalogValidator = preload("res://app/catalog/catalog_validator.gd")
const ChapterCatalog = preload("res://app/catalog/chapter_catalog.gd")
const ChapterSession = preload("res://app/catalog/chapter_session.gd")
const ChapterStatistics = preload("res://gameplay/chapter_statistics.gd")
const DeploymentBinder = preload("res://gameplay/deployment_binder.gd")
const DeploymentContext = preload("res://gameplay/deployment_context.gd")
const Enums = preload("res://core/domain_enums.gd")
const WorldSession = preload("res://gameplay/world_session.gd")
const SaveStore = preload("res://persistence/save_store.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_chapter_statistics_rating_boundaries(t)
	_test_adaptive_level_fairness_and_promotion_tiers(t)
	_test_boss_scaling_and_stateless_opening(t)
	_test_random_encounter_dynamic_scaling(t)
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


func _test_adaptive_level_fairness_and_promotion_tiers(t: RefCounted) -> void:
	# 1. 验证 DeploymentContext.from_progress 纯函数计算与 stageLevels 查表/缺省回退
	var prog: Dictionary = {
		"worldStep": 4,
		"party":
		[
			{"id": 0, "faction": Enums.Faction.PLAYER, "level": 12},
			{"id": 1, "faction": Enums.Faction.PLAYER, "level": 4},
			{"id": 2, "faction": Enums.Faction.PLAYER, "level": 4},
			{"id": 3, "faction": Enums.Faction.PLAYER, "level": 4},
		],
	}
	var ctx_default: Variant = DeploymentContext.from_progress(prog, {}, "m4")
	t.expect_eq(
		ctx_default,
		{"averageLevel": 6, "stageLevel": 5, "randomEncounter": false},
		"单核 12 级 + 3 名 4 级队员均级为 6"
	)
	var ctx_table: Variant = DeploymentContext.from_progress(
		prog, {"stageLevels": [1, 2, 3, 4, 8]}, "m4"
	)
	t.expect_eq(int(ctx_table["stageLevel"]), 8, "chapterRules.stageLevels 优先于默认斜率")
	var ctx_override: Variant = DeploymentContext.from_progress(
		prog, {"stageLevels": [1, 2, 3, 4, 8], "battleStageLevels": {"m4": 11}}, "m4"
	)
	t.expect_eq(int(ctx_override["stageLevel"]), 11, "battleStageLevels 支持单关覆盖")

	var ctx_fallback: Variant = DeploymentContext.from_progress(prog, {"stageLevels": [1, 2]}, "m4")
	t.expect_eq(int(ctx_fallback["stageLevel"]), 5, "worldStep 超出 stageLevels 长度时回退 1 + worldStep")

	# 2. 验证三档混编转职比例、外观守卫、具名 Boss 必转、高阶精英、友军独立计数、临时部队与 autoPromote 显式覆盖
	var profiles: Dictionary = {}
	var recipes: Dictionary = {}
	var records: Array = []
	for idx: int in range(6):
		var sid: int = 40 + idx
		records.append(_make_test_record(sid, 0, Enums.Faction.ENEMY, 1, [idx, 0]))
		for cid: int in [0, 1]:
			var key: String = "source_%d_job_%d_faction_%d" % [sid, cid, Enums.Faction.ENEMY]
			recipes[key] = key
			profiles[key] = {
				"unit": {"id": sid, "sourceId": sid, "classId": cid, "faction": Enums.Faction.ENEMY}
			}
	# 增加 1 个缺少高阶外观的敌人，验证不会因缺失 recipe 报错
	records.append(_make_test_record(50, 8, Enums.Faction.ENEMY, 1, [6, 0]))
	var no_promo_key: String = "source_50_job_8_faction_%d" % Enums.Faction.ENEMY
	recipes[no_promo_key] = no_promo_key
	profiles[no_promo_key] = {
		"unit": {"id": 50, "sourceId": 50, "classId": 8, "faction": Enums.Faction.ENEMY}
	}
	# 增加 1 个原表已是高阶的精英敌人，验证等级为 min(20, L_enemy + 1)
	records.append(_make_test_record(51, 9, Enums.Faction.ENEMY, 1, [6, 1]))
	var elite_key: String = "source_51_job_9_faction_%d" % Enums.Faction.ENEMY
	recipes[elite_key] = elite_key
	profiles[elite_key] = {
		"unit": {"id": 51, "sourceId": 51, "classId": 9, "faction": Enums.Faction.ENEMY}
	}
	# 增加 1 个原表初阶的具名 Boss (sourceId=91)，验证默认必转与 autoPromote=false 锁死
	records.append(_make_test_record(91, 16, Enums.Faction.ENEMY, 1, [7, 0]))
	for cid: int in [16, 17]:
		var bkey: String = "source_91_job_%d_faction_%d" % [cid, Enums.Faction.ENEMY]
		recipes[bkey] = bkey
		profiles[bkey] = {
			"unit": {"id": 91, "sourceId": 91, "classId": cid, "faction": Enums.Faction.ENEMY}
		}
	# 增加 3 名友军，验证友军独立计数且等级对齐敌军
	for idx: int in range(3):
		var ally_sid: int = 10 + idx
		records.append(_make_test_record(ally_sid, 0, Enums.Faction.ALLY, 1, [idx, 2]))
		for cid: int in [0, 1]:
			var akey: String = "source_%d_job_%d_faction_%d" % [ally_sid, cid, Enums.Faction.ALLY]
			recipes[akey] = akey
			profiles[akey] = {
				"unit":
				{
					"id": ally_sid,
					"sourceId": ally_sid,
					"classId": cid,
					"faction": Enums.Faction.ALLY
				}
			}
	# 增加 1 个高初始等级的新入队正式成员 (sourceId=3, level=10)，验证不被低均级降级且不自动转职
	records.append(_make_test_record(3, 0, Enums.Faction.PLAYER, 10, [0, 1]))
	var recruit_key: String = "source_3_job_0_faction_%d" % Enums.Faction.PLAYER
	recipes[recruit_key] = recruit_key
	profiles[recruit_key] = {
		"unit": {"id": 3, "sourceId": 3, "classId": 0, "faction": Enums.Faction.PLAYER}
	}
	# 增加 1 个空部署槽位临时部队 (slot=0, sourceId=0, classId=8)，验证 L_enemy-1、>=12 级转职及高阶 baseTemplateId
	var temp_rec: Dictionary = _make_test_record(0, 8, Enums.Faction.PLAYER, 1, [1, 1])
	temp_rec["deploymentSlot"] = 0
	temp_rec["policy"] = Enums.AiPolicy.AGGRESSIVE_NEAR
	records.append(temp_rec)
	for cid: int in [8, 9]:
		var tkey: String = "slot_0_job_%d_faction_%d" % [cid, Enums.Faction.PLAYER]
		recipes[tkey] = tkey
		profiles[tkey] = {
			"unit": {"id": 95, "sourceId": 0, "classId": cid, "faction": Enums.Faction.PLAYER}
		}

	var opts_base: Dictionary = {
		"chapterRules": {"formalSourceIds": [0, 1, 2, 3], "namedBossSourceIds": [91]},
	}
	# 6 级上下文：路人 0% 转职，精英 7 级，Boss 8 级且默认必转，临时部队 5 级未转职，新入队 10 级不降级
	var opts_low: Dictionary = opts_base.duplicate(true)
	opts_low["initializationContext"] = {"averageLevel": 6, "stageLevel": 6}
	var res_low: Dictionary = DeploymentBinder.bind(records, profiles, recipes, [], opts_low)
	t.expect_ok(res_low, "6 级上下文绑定成功")
	var by_id_low: Dictionary = _index_spawns_by_id(res_low["spawns"])
	t.expect_eq(int(by_id_low[40]["level"]), 6, "普通敌军取 (L_avg+L_stage)/2 = 6")
	t.expect_eq(int(by_id_low[40]["classId"]), 0, "10 级及以下路人不自动转职")
	t.expect_eq(int(by_id_low[51]["level"]), 7, "原表高阶精英敌军取 L_enemy + 1 = 7")
	t.expect_eq(int(by_id_low[10]["level"]), 6, "友军与敌军同级 = 6")
	t.expect_eq(int(by_id_low[91]["level"]), 8, "具名 Boss 等级 = max(L_avg, L_enemy) + 2 = 8")
	t.expect_eq(int(by_id_low[91]["classId"]), 17, "具名 Boss 默认必转职")
	t.expect_eq(int(by_id_low[3]["level"]), 10, "新入队 10 级正式角色不被 6 级均级反向降级")
	t.expect_eq(int(by_id_low[3]["classId"]), 0, "我方正式角色不自动转职")
	t.expect_eq(int(by_id_low[95]["level"]), 5, "空槽位临时部队等级 = L_enemy - 1 = 5")
	t.expect_eq(int(by_id_low[95]["classId"]), 8, "临时部队未满 12 级不转职")

	# 保底与封顶边界：L_avg=2, L_stage=10 -> L_enemy = max(1, 10-1) = 9；L_avg=20, L_stage=20 -> 封顶 20
	var opts_floor: Dictionary = opts_base.duplicate(true)
	opts_floor["initializationContext"] = {"averageLevel": 2, "stageLevel": 10}
	var res_floor: Dictionary = DeploymentBinder.bind(records, profiles, recipes, [], opts_floor)
	t.expect_ok(res_floor, "保底边界绑定成功")
	var by_id_floor: Dictionary = _index_spawns_by_id(res_floor["spawns"])
	t.expect_eq(int(by_id_floor[40]["level"]), 9, "L_avg 过低时敌军由 L_stage - 1 保底为 9")
	var opts_cap: Dictionary = opts_base.duplicate(true)
	opts_cap["initializationContext"] = {"averageLevel": 20, "stageLevel": 20}
	var res_cap: Dictionary = DeploymentBinder.bind(records, profiles, recipes, [], opts_cap)
	t.expect_ok(res_cap, "20 级封顶边界绑定成功")
	var by_id_cap: Dictionary = _index_spawns_by_id(res_cap["spawns"])
	t.expect_eq(int(by_id_cap[40]["level"]), 20, "普通敌军等级封顶 20")
	t.expect_eq(int(by_id_cap[51]["level"]), 20, "高阶精英敌军等级封顶 20")
	t.expect_eq(int(by_id_cap[91]["level"]), 20, "具名 Boss 等级封顶 20")

	# 10 / 11~12（每 3 转 1） / 13~14（每 2 转 1） / 15+（每 3 转 2）与临时部队 12 级转职
	for case_cfg: Dictionary in [
		{"lv": 10, "enemy_promoted": 0, "ally_promoted": 0, "temp_class": 8},
		{"lv": 11, "enemy_promoted": 2, "ally_promoted": 1, "temp_class": 8},
		{"lv": 13, "enemy_promoted": 3, "ally_promoted": 1, "temp_class": 9},
		{"lv": 15, "enemy_promoted": 4, "ally_promoted": 2, "temp_class": 9},
	]:
		var opts_tier: Dictionary = opts_base.duplicate(true)
		opts_tier["initializationContext"] = {
			"averageLevel": int(case_cfg["lv"]),
			"stageLevel": int(case_cfg["lv"]),
		}
		var bound_tier: Dictionary = DeploymentBinder.bind(
			records, profiles, recipes, [], opts_tier
		)
		t.expect_ok(bound_tier, "等级 %d 绑定成功" % int(case_cfg["lv"]))
		var enemy_promoted: int = 0
		var ally_promoted: int = 0
		var spawns_map: Dictionary = _index_spawns_by_id(bound_tier["spawns"])
		for idx: int in range(6):
			if int(spawns_map[40 + idx]["classId"]) == 1:
				enemy_promoted += 1
		for idx: int in range(3):
			if int(spawns_map[10 + idx]["classId"]) == 1:
				ally_promoted += 1
		t.expect_eq(
			enemy_promoted,
			int(case_cfg["enemy_promoted"]),
			"6 名敌军在 %d 级应转职 %d 名" % [int(case_cfg["lv"]), int(case_cfg["enemy_promoted"])]
		)
		t.expect_eq(
			ally_promoted,
			int(case_cfg["ally_promoted"]),
			"3 名友军在 %d 级应独立转职 %d 名" % [int(case_cfg["lv"]), int(case_cfg["ally_promoted"])]
		)
		t.expect_eq(int(spawns_map[50]["classId"]), 8, "缺少高阶外观的单位安全跳过转职")
		t.expect_eq(
			int(spawns_map[95]["classId"]),
			int(case_cfg["temp_class"]),
			"临时部队在敌军 %d 级时的职业符合 12 级阈值" % int(case_cfg["lv"])
		)
		if int(case_cfg["temp_class"]) == 9:
			t.expect_eq(
				int(spawns_map[95]["baseTemplateId"]),
				19,
				"自动转职后的临时部队改用高阶职业模板 baseTemplateId = 10 + classId"
			)

	# 显式 autoPromote 覆盖、isBoss 标记与战中读档 infer_bindings / 重投影校验
	var override_records: Array = records.duplicate(true)
	override_records[0]["autoPromote"] = true
	override_records[1]["isBoss"] = true
	override_records[8]["autoPromote"] = false
	var bound_override: Dictionary = DeploymentBinder.bind(
		override_records, profiles, recipes, [], opts_low
	)
	t.expect_ok(bound_override, "显式 autoPromote / isBoss 覆盖绑定成功")
	var override_map: Dictionary = _index_spawns_by_id(bound_override["spawns"])
	t.expect_eq(int(override_map[40]["classId"]), 1, "路人显式 autoPromote=true 强制转职")
	t.expect_eq(int(override_map[41]["classId"]), 1, "非名单敌军标 isBoss=true 默认必转")
	t.expect_eq(int(override_map[41]["level"]), 8, "非名单敌军标 isBoss=true 走 Boss 等级公式")
	t.expect_eq(int(override_map[91]["classId"]), 16, "Boss 显式 autoPromote=false 保持初阶")
	var inferred: Dictionary = DeploymentBinder.infer_bindings(
		override_records, [], bound_override["units"], opts_base
	)
	t.expect_ok(inferred, "显式 autoPromote 覆盖后战中读档 infer_bindings 合法")
	t.expect_eq(int(inferred["classes"].get(0, -1)), 1, "infer_bindings 准确记录转职后的 classId")
	# 篡改 autoPromote=false 的 Boss 为高阶职业，读档反推必须拒绝
	var tampered_units: Array = bound_override["units"].duplicate(true)
	for unit: Dictionary in tampered_units:
		if int(unit["id"]) == 91:
			unit["classId"] = 17
	t.expect_fail(
		DeploymentBinder.infer_bindings(override_records, [], tampered_units, opts_base),
		"autoPromote=false 单位被篡改为高阶职业时拒绝读档",
		"INVALID_SAVED_DEPLOYMENT"
	)

	# 空槽位临时部队 >=12 级自动转职后，带 promotions 规则做战中快照读档重投影不附加 promotionBaseClassId
	var promo_opts: Dictionary = opts_base.duplicate(true)
	promo_opts["promotions"] = {"pairs": {8: 9}, "bases": {3: 0}}
	promo_opts["initializationContext"] = {"averageLevel": 13, "stageLevel": 13}
	var bound_temp: Dictionary = DeploymentBinder.bind(records, profiles, recipes, [], promo_opts)
	t.expect_ok(bound_temp, "带 promotions 规则绑定 13 级临时部队成功")
	var inferred_temp: Dictionary = DeploymentBinder.infer_bindings(
		records, [], bound_temp["units"], promo_opts
	)
	t.expect_ok(inferred_temp, "13 级自动转职临时部队 infer_bindings 通过")
	var restore_opts: Dictionary = opts_base.duplicate(true)
	restore_opts["promotions"] = promo_opts["promotions"]
	restore_opts["identityBindings"] = inferred_temp["bindings"]
	restore_opts["classBindings"] = inferred_temp["classes"]
	var rebound_temp: Dictionary = DeploymentBinder.bind(
		records, profiles, recipes, [], restore_opts
	)
	t.expect_ok(rebound_temp, "13 级自动转职临时部队战中读档重投影通过")
	var rebound_temp_spawn: Dictionary = _index_spawns_by_id(rebound_temp["spawns"])[95]
	t.expect(
		not rebound_temp_spawn.has("promotionBaseClassId"),
		"战中读档重投影后已自动转职临时部队不附加 promotionBaseClassId"
	)

	# 非法 autoPromote / isBoss / DeploymentContext / chapterRules 返回结构化错误
	var bad_records: Array = records.duplicate(true)
	bad_records[0]["autoPromote"] = "yes"
	t.expect_fail(
		DeploymentBinder.bind(bad_records, profiles, recipes, [], opts_low),
		"非布尔 autoPromote 被校验拒绝",
		"INVALID_DEPLOYMENT_RECORD"
	)
	var bad_boss_records: Array = records.duplicate(true)
	bad_boss_records[0]["isBoss"] = 1
	t.expect_fail(
		DeploymentBinder.bind(bad_boss_records, profiles, recipes, [], opts_low),
		"非布尔 isBoss 被校验拒绝",
		"INVALID_DEPLOYMENT_RECORD"
	)
	var bad_opts: Dictionary = opts_base.duplicate(true)
	bad_opts["initializationContext"] = {"averageLevel": 0, "stageLevel": 5}
	t.expect_fail(
		DeploymentBinder.bind(records, profiles, recipes, [], bad_opts),
		"非法 DeploymentContext 被校验拒绝",
		"INVALID_DEPLOYMENT_CONTEXT"
	)
	var loaded_cat: Dictionary = ChapterCatalog.load_or_get(Harness.CHAPTER_1)
	t.expect_ok(loaded_cat, "加载初章目录用于校验 chapterRules")
	var cat: RefCounted = loaded_cat["catalog"]
	var bad_rules: Dictionary = cat.rules.duplicate(true)
	bad_rules["chapterRules"]["stageLevels"] = [0]
	t.expect_fail(
		CatalogValidator.validate_chapter_static(
			cat.chapter, bad_rules, cat.controls, cat.tileset, cat.catalog
		),
		"非法 chapterRules.stageLevels 被 CatalogValidator 拒绝",
		"INVALID_CHAPTER_RULES"
	)


func _test_boss_scaling_and_stateless_opening(t: RefCounted) -> void:
	# 1. 新开局即使外部误传非法或高练度上下文，m0 仍强制忽略，杜绝跨档污染
	var m0_clean: Dictionary = ChapterSession.new().open(
		Harness.CHAPTER_1, "m0", {"new": true}, Harness.fixed_rng([0])
	)
	var m0_polluted: Dictionary = ChapterSession.new().open(
		Harness.CHAPTER_1, "m0", {"new": true}, Harness.fixed_rng([0]), {"averageLevel": 999}
	)
	t.expect_ok(m0_clean, "m0 正常新开局成功")
	t.expect_ok(m0_polluted, "m0 直接忽略外部误传上下文成功")
	var clean_units: Dictionary = _index_spawns_by_id(m0_clean["battle"].snapshot()["units"])
	var polluted_units: Dictionary = _index_spawns_by_id(m0_polluted["battle"].snapshot()["units"])
	for uid: Variant in clean_units:
		t.expect_eq(
			int(polluted_units[uid]["level"]),
			int(clean_units[uid]["level"]),
			"新游戏首关单位 %d 不受外部上下文污染" % int(uid)
		)

	# 2. 验证 Boss 属性只看自身成长 ×2 + maxHp+20 + proficiency=level*5，不吸取我方超模属性，且战中快照可无损读档
	t.expect_ok(m0_clean["battle"].turns.win_with_assistance(), "完成 m0")
	var settled_m0: Dictionary = m0_clean["battle"].turns.complete_victory(0)
	t.expect_ok(settled_m0, "结算 m0")
	var prog_normal: Dictionary = settled_m0["progress"].duplicate(true)
	var prog_buffed: Dictionary = settled_m0["progress"].duplicate(true)
	for member: Dictionary in prog_buffed["party"]:
		member["maxHp"] = 60
		member["hp"] = 60
		member["proficiency"] = 800
		for stat: String in member["attributes"]:
			member["attributes"][stat] = 30
	var m1_normal: Dictionary = ChapterSession.new().open(
		Harness.CHAPTER_1, "m1", {"progress": prog_normal}, Harness.fixed_rng([0])
	)
	var m1_buffed: Dictionary = ChapterSession.new().open(
		Harness.CHAPTER_1, "m1", {"progress": prog_buffed}, Harness.fixed_rng([0])
	)
	t.expect_ok(m1_normal, "常规属性进入 m1")
	t.expect_ok(m1_buffed, "全属性 30 队伍进入 m1")
	var boss_normal: Dictionary = _index_spawns_by_id(m1_normal["battle"].snapshot()["units"])[81]
	var boss_buffed: Dictionary = _index_spawns_by_id(m1_buffed["battle"].snapshot()["units"])[81]
	t.expect_eq(boss_buffed["attributes"], boss_normal["attributes"], "具名 Boss 不再跨维吸取我方最高属性")
	t.expect_eq(int(boss_buffed["maxHp"]), int(boss_normal["maxHp"]), "具名 Boss 不再跨维吸取我方 maxHp")
	t.expect_eq(
		int(boss_normal["proficiency"]), int(boss_normal["level"]) * 5, "具名 Boss 武器熟练度等于 level * 5"
	)
	var snap_m1: Dictionary = m1_normal["battle"].snapshot()
	var restored_m1: Dictionary = ChapterSession.new().open(
		Harness.CHAPTER_1, "m1", {"snapshot": snap_m1}, Harness.fixed_rng([0])
	)
	t.expect_ok(restored_m1, "m1 战中快照恢复通过")


func _test_random_encounter_dynamic_scaling(t: RefCounted) -> void:
	# 推进到 worldStep >= 6 解锁遭遇战，构造低/中/高均级进度验证 m17/m18 动态追赶与 m19 不受影响
	var opened: Dictionary = t.open_chapter_battle("m0", {"new": true}, Harness.fixed_rng([0]))
	t.expect_ok(opened, "开启 m0 用于构造遭遇战测试进度")
	var world_rules: RefCounted = WorldSession.new(opened["content"]["rules"])
	var current: Dictionary = opened
	var enc_progress: Dictionary = {}
	for _hop: int in range(8):
		var battle: RefCounted = current["battle"]
		t.expect_ok(battle.turns.win_with_assistance(), "推进前置主线 " + battle.battle_id)
		var routes: Array = current["content"]["story"].get("routeChoices", [])
		var chosen_route: int = (
			int(routes[0]["routeIndex"])
			if not routes.is_empty()
			else int(battle.snapshot().get("campaign", {}).get("route", 0))
		)
		var settled: Dictionary = battle.turns.complete_victory(chosen_route)
		t.expect_ok(settled, "结算前置主线 " + battle.battle_id)
		var prog: Dictionary = settled["progress"]
		if int(prog["worldStep"]) >= 6:
			enc_progress = prog
			break
		var route_nodes: Array = current["content"]["story"]["world"]["routes"][int(prog["route"])]
		var next_id: String = world_rules.battle_id_for_node(
			int(route_nodes[int(prog["worldStep"])])
		)
		current = ChapterSession.new().open(
			Harness.CHAPTER_1, next_id, {"progress": prog}, Harness.fixed_rng([0])
		)
		t.expect_ok(current, "进入前置主线 " + next_id)
	t.expect(not enc_progress.is_empty(), "成功推进到 worldStep >= 6")

	# 低均级 (5) -> 下限 6 级；中均级 (12) -> 11 级；高均级 (20) -> 上限 16 级
	var m17_low_hp: int = 0
	var m17_high_hp: int = 0
	for case_cfg: Dictionary in [
		{"battleId": "m17", "partyLv": 5, "expectedLv": 6},
		{"battleId": "m17", "partyLv": 12, "expectedLv": 11},
		{"battleId": "m18", "partyLv": 20, "expectedLv": 16},
	]:
		var prog_case: Dictionary = enc_progress.duplicate(true)
		for member: Dictionary in prog_case["party"]:
			member["level"] = int(case_cfg["partyLv"])
		var bid: String = str(case_cfg["battleId"])
		var enc_open: Dictionary = ChapterSession.new().open(
			Harness.CHAPTER_1, bid, {"encounter": prog_case}, Harness.fixed_rng([0])
		)
		t.expect_ok(enc_open, "遭遇战 %s (均级 %d) 开启成功" % [bid, int(case_cfg["partyLv"])])
		var snap: Dictionary = enc_open["battle"].snapshot()
		var enemy_count: int = 0
		var sample_hp: int = 0
		for unit: Dictionary in snap["units"]:
			if int(unit["faction"]) == Enums.Faction.ENEMY:
				enemy_count += 1
				t.expect_eq(
					int(unit["level"]),
					int(case_cfg["expectedLv"]),
					"%s 敌军 %d 应为 %d 级" % [bid, int(unit["id"]), int(case_cfg["expectedLv"])]
				)
				if sample_hp == 0:
					sample_hp = int(unit["maxHp"])
		t.expect(enemy_count > 0, "%s 包含敌军单位" % bid)
		if bid == "m17" and int(case_cfg["partyLv"]) == 5:
			m17_low_hp = sample_hp
		elif bid == "m17" and int(case_cfg["partyLv"]) == 12:
			m17_high_hp = sample_hp
		# 验证随机遭遇战动态生成后，战中快照可无损读档恢复
		var restored_enc: Dictionary = ChapterSession.new().open(
			Harness.CHAPTER_1, bid, {"snapshot": snap}, Harness.fixed_rng([0])
		)
		t.expect_ok(restored_enc, "遭遇战 %s 战中快照恢复通过" % bid)
	t.expect(m17_high_hp > m17_low_hp, "遭遇战敌军属性随动态等级增长（11 级 HP 高于 6 级）")

	# 特典关 m19 不属于随机遭遇战，Boss 80 仍走具名 Boss 等级公式（均级 12 -> Boss 14 级）
	var prog_bonus: Dictionary = enc_progress.duplicate(true)
	for member: Dictionary in prog_bonus["party"]:
		member["level"] = 12
	var m19_open: Dictionary = ChapterSession.new().open(
		Harness.CHAPTER_1, "m19", {"encounter": prog_bonus}, Harness.fixed_rng([0])
	)
	t.expect_ok(m19_open, "特典关 m19 开启成功")
	var m19_units: Dictionary = _index_spawns_by_id(m19_open["battle"].snapshot()["units"])
	t.expect_eq(int(m19_units[80]["level"]), 14, "特典关 m19 具名 Boss 仍走 Boss 公式 (12 + 2 = 14)")


func _make_test_record(sid: int, cid: int, faction: int, lv: int, pos: Array) -> Dictionary:
	return {
		"kind": 1,
		"sourceId": sid,
		"classId": cid,
		"faction": faction,
		"level": lv,
		"flags": 0,
		"policy": 0,
		"randomEquipment": false,
		"itemChoices": [0, 0, 0],
		"dropTemplateId": 0,
		"position": pos,
	}


func _index_spawns_by_id(items: Array) -> Dictionary:
	var result: Dictionary = {}
	for item: Dictionary in items:
		result[int(item["id"])] = item
	return result
