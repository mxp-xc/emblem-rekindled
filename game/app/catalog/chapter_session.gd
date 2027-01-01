# 章节会话打开与存档水合器（替代原 app/chapter_session.gd）。
# 基于进程级缓存 ChapterCatalog 与 ChapterRegistry 实现毫秒级开局、切关与跨章读档，
# 并提供 SaveStore 信封水合入口 hydrate_save() 与世界进度前置校验 validate_world_progress()。
extends RefCounted

const Enums = preload("res://core/domain_enums.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const BattleSession = preload("res://gameplay/battle_session.gd")
const CampaignRules = preload("res://gameplay/campaign_rules.gd")
const Deployment = preload("res://gameplay/deployment_binder.gd")
const DeploymentContext = preload("res://gameplay/deployment_context.gd")
const Clones = preload("res://gameplay/battle_clones.gd")
const Summons = preload("res://gameplay/battle_summons.gd")
const ChapterRegistry = preload("res://app/catalog/chapter_registry.gd")
const ChapterCatalog = preload("res://app/catalog/chapter_catalog.gd")


# 统一开局入口：组合缓存章节目录、内容绑定、初始单位部署或读档恢复，返回 {ok, content, battle}。
# initialization_context 契约：new / snapshot 来源强制忽略外部传参（防跨档污染）；
# progress / encounter 来源传 null 时自动通过 DeploymentContext.from_progress 实时推导。
func open(
	chapter_path: String,
	battle_id: String = "",
	source: Dictionary = {"new": true},
	random_source: Callable = Callable(),
	initialization_context: Variant = null
) -> Dictionary:
	if source.size() != 1 or source.keys()[0] not in ["new", "progress", "encounter", "snapshot"]:
		return SchemaChecks.failure("INVALID_CHAPTER_SOURCE")
	var ignore_context: bool = source.has("snapshot") or source.has("new")
	if not ignore_context and not DeploymentContext.is_valid(initialization_context):
		return SchemaChecks.failure("INVALID_DEPLOYMENT_CONTEXT")
	if source.has("progress") and source["progress"] is Dictionary:
		var completed_flag: Variant = source["progress"].get("chapterCompleted", false)
		if completed_flag is bool and completed_flag:
			var completed: Dictionary = completed_content(chapter_path, source["progress"])
			return (
				SchemaChecks.failure("CHAPTER_ALREADY_COMPLETED") if completed["ok"] else completed
			)
	var effective_init_context: Variant = null if ignore_context else initialization_context
	var resolved: Dictionary = _resolve(chapter_path, battle_id, source, effective_init_context)
	if not resolved["ok"]:
		return resolved
	var catalog: RefCounted = resolved["catalog"]
	var content: Dictionary = resolved["content"]
	var restored: bool = source.has("snapshot")
	var battle: RefCounted = BattleSession.new(content, random_source, not restored)
	if restored:
		var result: Dictionary = battle.restore_snapshot(source["snapshot"])
		if not result["ok"]:
			return result
	else:
		var snap: Dictionary = battle.snapshot()
		var projected: Dictionary = catalog.reproject(
			content, snap["units"], snap.get("cloneState", {}), snap.get("summonState", {})
		)
		if not projected["ok"]:
			return projected
		content = projected
		battle.adopt_content(content)
		if source.has("progress") or source.has("encounter"):
			var entered: Dictionary = battle.begin_from_progress(
				source["encounter" if source.has("encounter") else "progress"]
			)
			if not entered["ok"]:
				return entered
	return {"ok": true, "content": content, "battle": battle}


# 加载已通关关卡的世界地图上下文内容包（不创建新战局）。
func completed_content(chapter_path: String, progress: Dictionary) -> Dictionary:
	return _resolve(chapter_path, str(progress.get("completedBattle", "")), {"completed": progress})


# 将 SaveStore 读取的原始信封按 chapterId 路由至对应 ChapterCatalog 并水合为战局或世界进度。
func hydrate_save(envelope: Dictionary, random_source: Callable = Callable()) -> Dictionary:
	if not envelope.get("ok", false):
		return envelope
	var chapter_id: String = str(envelope.get("chapterId", ""))
	var chapter_path: String = ChapterRegistry.chapter_path(chapter_id)
	if chapter_path.is_empty():
		return SchemaChecks.failure("UNKNOWN_SAVE_CHAPTER", {"chapterId": chapter_id})
	if envelope["kind"] == "world":
		return validate_world_progress(chapter_path, envelope["progress"])
	var opened: Dictionary = open(
		chapter_path, envelope["battleId"], {"snapshot": envelope["state"]}, random_source
	)
	if not opened["ok"]:
		return opened
	if envelope.has("elapsedMinutes"):
		opened["elapsedMinutes"] = int(envelope["elapsedMinutes"])
	return opened


# 校验世界进度记录与缓存章节目录的一致性，返回规范化 {ok, progress, content}。
func validate_world_progress(chapter_path: String, progress: Dictionary) -> Dictionary:
	if not SchemaChecks.non_empty_string(progress.get("completedBattle")):
		return SchemaChecks.failure("SAVE_PROGRESS_CONTENT_MISMATCH")
	var resolved: Dictionary = completed_content(chapter_path, progress)
	if not resolved["ok"]:
		return resolved
	var validated: Dictionary = CampaignRules.validate_progress(progress, resolved["content"])
	if not validated["ok"]:
		return validated
	return {"ok": true, "progress": validated["progress"], "content": resolved["content"]}


func _resolve(
	chapter_path: String,
	battle_id: String,
	source: Dictionary,
	initialization_context: Variant = null
) -> Dictionary:
	if (
		source.size() != 1
		or source.keys()[0] not in ["new", "progress", "encounter", "snapshot", "completed"]
	):
		return SchemaChecks.failure("INVALID_CHAPTER_SOURCE")
	var loaded: Dictionary = ChapterCatalog.load_or_get(chapter_path)
	if not loaded["ok"]:
		return loaded
	var catalog: RefCounted = loaded["catalog"]
	var chapter: Dictionary = catalog.chapter
	var target_id: String = chapter["firstBattle"] if battle_id.is_empty() else battle_id
	var bundle_res: Dictionary = catalog.battle_bundle(target_id)
	if not bundle_res["ok"]:
		return bundle_res
	var bundle: Dictionary = bundle_res["bundle"]
	var records: Array = bundle["deployments"]
	var story: Dictionary = bundle["storyFragment"]
	if (
		not source.has("snapshot")
		and (source.has("encounter") != (story.get("encounter", false) == true))
	):
		return SchemaChecks.failure("INVALID_CHAPTER_SOURCE")
	var context: Dictionary
	if source.has("new"):
		if not source["new"] is bool or not source["new"] or target_id != chapter["firstBattle"]:
			return SchemaChecks.failure("INVALID_NEW_GAME_ENTRY")
		context = {"ok": true, "party": [], "worldStep": 0, "route": -1}
	elif source.has("snapshot"):
		context = _snapshot_context(catalog, target_id, records, source["snapshot"], story)
	else:
		var completed: bool = source.has("completed")
		var encounter: bool = source.has("encounter")
		context = _world_context(
			catalog,
			target_id,
			records,
			story,
			source["completed" if completed else ("encounter" if encounter else "progress")],
			completed,
			encounter
		)
	if not context["ok"]:
		return context
	var ordering: Dictionary = catalog.party_order(context["party"])
	if not ordering["ok"]:
		return ordering
	context["partyOrder"] = ordering["ids"]
	var derived_context: Variant = initialization_context
	if derived_context == null and (source.has("progress") or source.has("encounter")):
		var progress_value: Variant = source["encounter" if source.has("encounter") else "progress"]
		if progress_value is Dictionary:
			derived_context = DeploymentContext.from_progress(
				progress_value, catalog.rules.get("chapterRules", {}), target_id
			)
	if derived_context != null:
		context["initializationContext"] = derived_context.duplicate(true)
	var prepare_promotions: bool = source.has("snapshot") or source.has("completed")
	var projected: Dictionary = catalog.project_battle(target_id, context, prepare_promotions)
	if not projected["ok"]:
		return projected
	return {"ok": true, "catalog": catalog, "content": projected}


func _world_context(
	catalog: RefCounted,
	battle_id: String,
	records: Array,
	story: Dictionary,
	value: Variant,
	completed: bool,
	encounter: bool
) -> Dictionary:
	var chapter: Dictionary = catalog.chapter
	if (
		not value is Dictionary
		or value.get("chapterId") != chapter["id"]
		or not value.get("party") is Array
		or not SchemaChecks.is_int(value.get("route"))
		or not SchemaChecks.is_int(
			value.get(
				"worldStep", 1 if value.get("completedBattle") == chapter["firstBattle"] else null
			)
		)
	):
		return SchemaChecks.failure("INVALID_CAMPAIGN_ENTRY")
	var route_index: int = int(value["route"])
	var routes: Array = catalog.catalog["storyCommon"]["world"]["routes"]
	if route_index < 0 or route_index >= routes.size() or not routes[route_index] is Array:
		return SchemaChecks.failure("INVALID_CAMPAIGN_ROUTE")
	var route: Array = routes[route_index]
	var next_step: int = int(value.get("worldStep", 1))
	if next_step < 1:
		return SchemaChecks.failure("INVALID_CAMPAIGN_WORLD_STEP")
	if value.has("chapterCompleted") and not value["chapterCompleted"] is bool:
		return SchemaChecks.failure("INVALID_CAMPAIGN_WORLD_STEP")
	var chapter_completed: bool = bool(value.get("chapterCompleted", false))
	if chapter_completed:
		if (
			(not completed and not encounter)
			or next_step != route.size()
			or (not encounter and not story.get("chapterEnd") is Dictionary)
			or (not encounter and story["chapterEnd"].get("id") != chapter["id"])
		):
			return SchemaChecks.failure("INVALID_CAMPAIGN_WORLD_STEP")
	elif next_step >= route.size():
		return SchemaChecks.failure("INVALID_CAMPAIGN_WORLD_STEP")
	var node_battles: Dictionary = catalog.rules.get("chapterRules", {}).get("worldRules", {}).get(
		"nodeBattles", {}
	)
	var prev_node: int = int(route[next_step - 1])
	var prev_battle: String = str(node_battles.get(str(prev_node), "m%d" % prev_node))
	if int(value.get("worldNode", -1)) != prev_node or value.get("completedBattle") != prev_battle:
		return SchemaChecks.failure("INVALID_CAMPAIGN_LOCATION")
	# 动机：通关后遭遇战时 next_step == route.size()，仅在非遭遇战分支索引预期目标关卡，避免越界。
	if not encounter:
		var expected_node: int = int(route[next_step - 1 if completed else next_step])
		var expected_battle: String = str(
			node_battles.get(str(expected_node), "m%d" % expected_node)
		)
		if battle_id != expected_battle:
			return SchemaChecks.failure("INVALID_CAMPAIGN_LOCATION")
	if encounter:
		var min_step: int = int(
			catalog.rules.get("chapterRules", {}).get("worldRules", {}).get("encounters", {}).get(
				"minWorldStep", 6
			)
		)
		var location: Variant = value.get("worldLocation", value["worldNode"])
		if (
			next_step < min_step
			or not SchemaChecks.is_int(location)
			or not route.slice(0, next_step).any(
				func(node: Variant) -> bool: return int(node) == int(location)
			)
		):
			return SchemaChecks.failure("INVALID_CAMPAIGN_LOCATION")
	var step: int = next_step - 1 if completed else next_step
	var expected: Array[int] = Deployment.recruit_order(
		route, chapter["recruitByNode"], next_step, chapter["initialParty"]
	)
	var ordered: Dictionary = _ordered_party(value["party"], expected, true)
	if not ordered["ok"]:
		return ordered
	var inherited_order: Array[int] = []
	if step > 0:
		inherited_order = Deployment.recruit_order(
			route, chapter["recruitByNode"], step, chapter["initialParty"]
		)
	var inherited: Dictionary = _ordered_party(value["party"], inherited_order, false)
	if not inherited["ok"]:
		return inherited
	var classes: Dictionary = {}
	if completed:
		var by_id: Dictionary = {}
		for actor: Dictionary in ordered["party"]:
			by_id[int(actor["id"])] = actor
		for index: int in range(records.size()):
			var raw: Variant = records[index]
			if not raw is Dictionary:
				return SchemaChecks.failure("INVALID_DEPLOYMENTS")
			if (
				int(raw.get("faction", -1)) == Enums.Faction.PLAYER
				and not raw.has("deploymentSlot")
			):
				var id: int = int(raw.get("id", raw.get("sourceId", -1)))
				if by_id.has(id):
					classes[index] = int(by_id[id]["classId"])
	return {
		"ok": true,
		"party": inherited["party"],
		"worldStep": step,
		"route": route_index,
		"classes": classes,
	}


func _snapshot_context(
	catalog: RefCounted, battle_id: String, records: Array, value: Variant, story: Dictionary
) -> Dictionary:
	if not value is Dictionary or not value.get("units") is Array:
		return SchemaChecks.failure("INVALID_SAVE_STATE")
	var chapter: Dictionary = catalog.chapter
	var allow_empty_slots: bool = story.get("encounter", false) == true
	var party: Array = []
	var step: int = 0
	var route_index: int = -1
	var campaign: Variant = value.get("campaign", {})
	if battle_id == chapter["firstBattle"]:
		if not campaign is Dictionary or not campaign.is_empty():
			return SchemaChecks.failure("INVALID_SAVE_CAMPAIGN")
	else:
		if (
			not campaign is Dictionary
			or not SchemaChecks.is_int(campaign.get("route"))
			or not SchemaChecks.is_int(campaign.get("worldStep"))
		):
			return SchemaChecks.failure("INVALID_SAVE_CAMPAIGN")
		route_index = int(campaign["route"])
		step = int(campaign["worldStep"])
		var routes: Array = catalog.catalog["storyCommon"]["world"]["routes"]
		if route_index < 0 or route_index >= routes.size() or not routes[route_index] is Array:
			return SchemaChecks.failure("INVALID_SAVE_CAMPAIGN")
		var route: Array = routes[route_index]
		var min_step: int = int(
			catalog.rules.get("chapterRules", {}).get("worldRules", {}).get("encounters", {}).get(
				"minWorldStep", 6
			)
		)
		if (
			(allow_empty_slots and (step < min_step or step > route.size()))
			or (not allow_empty_slots and (step < 1 or step >= route.size()))
		):
			return SchemaChecks.failure("INVALID_SAVE_CAMPAIGN")
		var node_battles: Dictionary = (
			catalog.rules.get("chapterRules", {}).get("worldRules", {}).get("nodeBattles", {})
		)
		var expected_battle: String = (
			str(node_battles.get(str(int(route[step])), "m%d" % int(route[step])))
			if step < route.size()
			else ""
		)
		if not allow_empty_slots and battle_id != expected_battle:
			return SchemaChecks.failure("INVALID_SAVE_CAMPAIGN")
		var expected: Array[int] = Deployment.recruit_order(
			route, chapter["recruitByNode"], step, chapter["initialParty"]
		)
		var inherited: Dictionary = _ordered_party(value["units"], expected, false)
		if not inherited["ok"]:
			return inherited
		party = inherited["party"]
	var summons: Dictionary = Summons.saved_bindings(
		catalog.catalog.get("summons", {}), records, value
	)
	if not summons["ok"]:
		return summons
	var clone_source: Dictionary = value.duplicate()
	clone_source["units"] = summons["staticUnits"]
	var temp_bounds: Vector2i = Deployment.temporary_pool_bounds(catalog.rules)
	var clones: Dictionary = Clones.saved_bindings(
		story.get("periodicClones"), records, clone_source, temp_bounds
	)
	if not clones["ok"]:
		return clones
	var inferred: Dictionary = (
		Deployment
		. infer_bindings(
			records,
			party,
			clones["staticUnits"],
			{
				"replacedIndices": clones["replacedIndices"] + summons["replacedIndices"],
				"promotions": catalog.promotions,
				"allowEmptySlots": allow_empty_slots,
				"chapterRules": catalog.rules.get("chapterRules", {}),
			}
		)
	)
	if not inferred["ok"]:
		return inferred
	return {
		"ok": true,
		"party": party,
		"worldStep": step,
		"route": route_index,
		"bindings": inferred["bindings"],
		"classes": inferred["classes"],
		"units": value["units"].duplicate(true),
		"cloneState": value.get("cloneState", {}).duplicate(true),
		"summonState": value.get("summonState", {}).duplicate(true),
	}


func _ordered_party(values: Array, expected: Array[int], exact: bool) -> Dictionary:
	var by_id: Dictionary = {}
	for value: Variant in values:
		if not value is Dictionary or not SchemaChecks.is_int(value.get("id")):
			return SchemaChecks.failure("INVALID_CAMPAIGN_PARTY")
		var id: int = int(value["id"])
		if id not in expected:
			if exact:
				return SchemaChecks.failure("INVALID_CAMPAIGN_PARTY")
			continue
		if by_id.has(id) or not SchemaChecks.int_in(value.get("classId"), 0, 40):
			return SchemaChecks.failure("INVALID_CAMPAIGN_PARTY")
		by_id[id] = value
	var party: Array = []
	for id: int in expected:
		if not by_id.has(id):
			return SchemaChecks.failure("INVALID_CAMPAIGN_PARTY")
		party.append(by_id[id].duplicate(true))
	return {"ok": true, "party": party}
