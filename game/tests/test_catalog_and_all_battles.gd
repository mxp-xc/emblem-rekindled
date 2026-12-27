# 章节目录、全部 20 关契约、v2 零首帧 IO 图集与纹理覆写表黑盒测试。
extends SceneTree

const ChapterCatalog = preload("res://app/catalog/chapter_catalog.gd")
const ChapterRegistry = preload("res://app/catalog/chapter_registry.gd")
const ChapterSession = preload("res://app/catalog/chapter_session.gd")
const AtlasTextureLoader = preload("res://app/catalog/atlas_texture_loader.gd")
const TextureOverrides = preload("res://app/catalog/texture_overrides.gd")
const WorldSession = preload("res://gameplay/world_session.gd")
const Harness = preload("res://tests/support/test_harness.gd")

const OVERRIDE_ROOT: String = "res://tests/fixtures/texture_overrides/"
const OVERRIDE_SOURCE: String = OVERRIDE_ROOT + "base/source.png"
const OVERRIDE_TARGET: String = OVERRIDE_ROOT + "authored/replacement.png"
const OVERRIDE_MISMATCH: String = OVERRIDE_ROOT + "authored/mismatch.png"
const OVERRIDE_TABLE: String = OVERRIDE_ROOT + "authored/texture_overrides.json"


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_chapter_registry_and_cached_catalog(t)
	_test_all_twenty_battles_contract(t)
	_test_atlas_loader_zero_io_and_used_rect(t)
	_test_texture_overrides_contract(t)
	quit(t.finish("catalog and all 20 battles"))


func _test_chapter_registry_and_cached_catalog(t: RefCounted) -> void:
	var default_path: String = ChapterRegistry.default_chapter_path()
	t.expect_eq(default_path, Harness.CHAPTER_1, "默认章节注册路径指向 chapter_1")
	t.expect_eq(ChapterRegistry.chapter_path("chapter_1"), Harness.CHAPTER_1, "按 chapterId 检索路径")
	ChapterCatalog.clear_cache()
	var cold_us: int = Time.get_ticks_usec()
	var first: Dictionary = ChapterCatalog.load_or_get(Harness.CHAPTER_1)
	var cold_ms: float = float(Time.get_ticks_usec() - cold_us) / 1000.0
	t.expect_ok(first, "首次加载 chapter_1 目录成功 (%.1fms)" % cold_ms)

	var warm_us: int = Time.get_ticks_usec()
	var second: Dictionary = ChapterCatalog.load_or_get(Harness.CHAPTER_1)
	var warm_ms: float = float(Time.get_ticks_usec() - warm_us) / 1000.0
	t.expect_ok(second, "命中进程级章节缓存成功")
	t.expect(first["catalog"] == second["catalog"], "进程缓存返回同一不可变目录实例")
	t.expect(warm_ms < 5.0, "命中目录缓存应低于 5ms，实际=%.3fms" % warm_ms)


func _test_all_twenty_battles_contract(t: RefCounted) -> void:
	var loaded: Dictionary = ChapterCatalog.load_or_get(Harness.CHAPTER_1)
	t.expect_ok(loaded, "读取 chapter_1 目录")
	var catalog: RefCounted = loaded["catalog"]
	var battles: Array = catalog.chapter["battles"].keys()
	battles.sort()
	t.expect_eq(battles.size(), 20, "第一章应注册完整 20 场关卡 (m0..m19)")

	# 准备一份合法队伍上下文，遍历全部 20 关做表驱动契约校验
	var m0_open: Dictionary = ChapterSession.new().open(
		Harness.CHAPTER_1, "m0", {"new": true}, Harness.fixed_rng([0])
	)
	t.expect_ok(m0_open, "m0 开局成功")
	var content_m0: Dictionary = m0_open["content"]
	for forbidden: String in ["_library", "_context", "_baseEntry", "_textureOverrides"]:
		t.expect(not content_m0.has(forbidden), "投影输出严禁泄露私有键: " + forbidden)
	t.expect(content_m0.has("tileset"), "投影输出包含瓦片集 tileset 契约")
	t.expect(not content_m0["entry"].has("mapTexture"), "已移除预烘焙整图 mapTexture")

	# 验证全部 20 关静态定义去枚举化，并通过真实主线推进与遭遇开局覆盖每场关卡
	for bid: String in battles:
		var bundle_res: Dictionary = catalog.battle_bundle(bid)
		t.expect_ok(bundle_res, "关卡 %s 静态定义可读取" % bid)
		if bundle_res["ok"]:
			var map_data: Dictionary = bundle_res["bundle"]["map"]
			t.expect(
				not map_data.has("movementCosts") and not map_data.has("terrain"),
				"关卡 %s map.json 已去枚举化（无预烘焙 movementCosts/terrain）" % bid
			)

	var world_rules: RefCounted = WorldSession.new(catalog.rules)
	var verified: Dictionary = {"m0": true}
	var visited_states: Dictionary = {"m0:r-1": true}
	# BFS 按 (battle_id, route) 遍历全部主线分支，真实推进覆盖 m0..m16 并记录遭遇战前置进度
	var queue: Array[Dictionary] = [{"battle": m0_open["battle"], "content": m0_open["content"]}]
	var encounter_progress: Dictionary = {}
	while not queue.is_empty():
		var item: Dictionary = queue.pop_front()
		var current_battle: RefCounted = item["battle"]
		var snapshot_before: Dictionary = current_battle.snapshot()
		var routes: Array = item["content"]["story"].get("routeChoices", [])
		var route_indices: Array[int] = []
		for r: Dictionary in routes:
			route_indices.append(int(r["routeIndex"]))
		if route_indices.is_empty():
			var terminal_route: int = int(snapshot_before.get("campaign", {}).get("route", -1))
			if terminal_route >= 0:
				route_indices.append(terminal_route)
		for r_idx: int in range(route_indices.size()):
			var probe_battle: RefCounted = current_battle
			if r_idx > 0:
				var reopened: Dictionary = ChapterSession.new().open(
					Harness.CHAPTER_1,
					current_battle.battle_id,
					{"snapshot": snapshot_before},
					Harness.fixed_rng([0])
				)
				if not reopened["ok"]:
					continue
				probe_battle = reopened["battle"]
			t.expect_ok(
				probe_battle.turns.win_with_assistance(), "辅助完成关卡 " + probe_battle.battle_id
			)
			var settled: Dictionary = probe_battle.turns.complete_victory(route_indices[r_idx])
			t.expect_ok(settled, "结算关卡进度 " + probe_battle.battle_id)
			if not settled["ok"]:
				continue
			var prog: Dictionary = settled["progress"]
			if int(prog.get("worldStep", 0)) >= 6 and encounter_progress.is_empty():
				encounter_progress = prog.duplicate(true)
			if bool(prog.get("chapterCompleted", false)):
				continue
			var world_routes: Array = item["content"]["story"]["world"]["routes"]
			var route_nodes: Array = world_routes[int(prog["route"])]
			var next_step: int = int(prog.get("worldStep", 1))
			if next_step >= route_nodes.size():
				continue
			var next_id: String = world_rules.battle_id_for_node(int(route_nodes[next_step]))
			var state_key: String = "%s:r%d" % [next_id, int(prog["route"])]
			if next_id.is_empty() or visited_states.has(state_key):
				continue
			visited_states[state_key] = true
			var opened_next: Dictionary = ChapterSession.new().open(
				Harness.CHAPTER_1, next_id, {"progress": prog}, Harness.fixed_rng([0])
			)
			t.expect_ok(opened_next, "按真实推进进度开局 " + next_id)
			if opened_next["ok"]:
				verified[next_id] = true
				queue.append({"battle": opened_next["battle"], "content": opened_next["content"]})

	t.expect(not encounter_progress.is_empty(), "推进过程生成了合法遭遇战前置进度")
	for bid: String in battles:
		if verified.has(bid):
			continue
		var opened_enc: Dictionary = ChapterSession.new().open(
			Harness.CHAPTER_1, bid, {"encounter": encounter_progress}, Harness.fixed_rng([0])
		)
		t.expect_ok(opened_enc, "以真实世界进度开局遭遇/特典关: " + bid)
		if opened_enc["ok"]:
			verified[bid] = true
	t.expect_eq(verified.size(), 20, "第一章全部 20 场关卡（含全部路线分支与遭遇战）全部真实开局通过")


func _test_atlas_loader_zero_io_and_used_rect(t: RefCounted) -> void:
	var manifest: Dictionary = JSON.parse_string(
		FileAccess.get_file_as_string("res://content/chapter_1/generated/atlas/manifest.json")
	)
	t.expect_eq(int(manifest.get("schemaVersion", 0)), 2, "图集清单升级至 schemaVersion 2")
	var atlases: Dictionary = manifest.get("atlases", {})
	t.expect(atlases.size() >= 4, "v2 图集按生命周期拆分为多个分桶纹理")
	var loader: ResourceFormatLoader = AtlasTextureLoader.new(manifest["textures"], atlases)
	var sample_path: String = str(manifest["textures"].keys()[0])
	var rect: Rect2i = loader.used_rect(sample_path)
	t.expect(rect.size.x > 0 and rect.size.y > 0, "v2 图集提供预计算 used_rect 紧包围盒")
	var tex: Resource = ResourceLoader.load(sample_path, "Texture2D")
	t.expect(tex is AtlasTexture, "通过 ResourceLoader 加载逻辑贴图返回 AtlasTexture")
	if tex is AtlasTexture:
		t.expect(tex.has_meta("used_rect"), "AtlasTexture 携带 used_rect 元数据支持零 GPU 回读")


func _test_texture_overrides_contract(t: RefCounted) -> void:
	var reader: Callable = func(path: String) -> Variant:
		if path == "fixture://m0":
			return {"battleId": "m0", "story": "fixture://story0"}
		if path == "fixture://story0":
			return {"images": {"hero": {"texture": OVERRIDE_SOURCE}}}
		return JSON.parse_string(FileAccess.get_file_as_string(path))

	var chapter: Dictionary = {
		"textureOverrides": OVERRIDE_TABLE,
		"battles": {"m0": "fixture://m0"},
	}
	var plan: Dictionary = TextureOverrides.read_plan(chapter, {}, {}, reader)
	t.expect_ok(plan, "合法 authored 纹理覆写表校验通过")
	t.expect_eq(plan["overrides"].get(OVERRIDE_SOURCE), OVERRIDE_TARGET, "覆写映射匹配目标 PNG")

	var view: Dictionary = {
		"units": [{"sprite": OVERRIDE_SOURCE, "hp": 20}], "label": OVERRIDE_SOURCE
	}
	var applied: Dictionary = TextureOverrides.apply(view, plan["overrides"])
	t.expect_eq(applied["units"][0]["sprite"], OVERRIDE_TARGET, "sprite 字段被替换为覆写路径")
	t.expect_eq(applied["label"], OVERRIDE_SOURCE, "非渲染通道文本字段保持不变")
	t.expect_eq(view["units"][0]["sprite"], OVERRIDE_SOURCE, "不修改原始输入字典")

	# 尺寸不匹配的覆写图片必须被拒绝
	var bad_reader: Callable = func(path: String) -> Variant:
		if path == OVERRIDE_TABLE:
			return {OVERRIDE_SOURCE: OVERRIDE_MISMATCH}
		return reader.call(path)
	t.expect_fail(TextureOverrides.read_plan(chapter, {}, {}, bad_reader), "尺寸不匹配的覆写表被拒绝")
