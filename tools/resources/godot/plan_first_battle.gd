# 首战自动化试玩规划脚本（供 tools/emblem_dev/qa/playtest.py 调用）。
# 读取当前战局存档快照，调用现代 TacticalAI 为我方单位生成一步可执行指令并写出 JSON。
extends SceneTree

const SaveStore = preload("res://persistence/save_store.gd")
const ChapterSession = preload("res://app/catalog/chapter_session.gd")
const CombatRules = preload("res://gameplay/combat_rules.gd")
const TacticalAI = preload("res://gameplay/tactical_ai.gd")


func _initialize() -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var record: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	var envelope: Dictionary = SaveStore.new().parse_envelope(record)
	var loaded: Dictionary = ChapterSession.new().hydrate_save(envelope)
	if not loaded["ok"]:
		push_error(JSON.stringify(loaded))
		quit(1)
		return
	if envelope.get("kind", "") == "world":
		_write(args[2], {"kind": "completed", "progress": loaded["progress"]})
		quit(0)
		return
	var battle: RefCounted = loaded["battle"]
	var content: Dictionary = loaded["content"]
	var combat_rules: RefCounted = CombatRules.new(content["rules"], battle.battle_map)
	var ai: RefCounted = TacticalAI.new(content["rules"], battle.battle_map, combat_rules)
	var assignment_record: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[1]))
	var assignments: Dictionary = {}
	if assignment_record.get("round") == battle.round_number:
		for key: String in assignment_record.get("values", {}):
			assignments[int(key)] = int(assignment_record["values"][key])
	for id: int in ai.order(battle.snapshot()["units"], 0):
		var actor: Dictionary = battle.unit(id)
		if not actor["visible"] or int(actor["hp"]) <= 0 or int(actor["action"]) != 0:
			continue
		var before: Dictionary = actor.duplicate(true)
		if id == 0 and int(actor["hp"]) * 2 < int(actor["maxHp"]):
			var usable: Array = battle.support.item_options(id).get("use", [])
			for item_index: int in range(usable.size()):
				if int(usable[item_index]["templateId"]) != 60:
					continue
				var healer: Dictionary = battle.unit(9)
				var destination := Vector2i(int(actor["x"]), int(actor["y"]))
				var best_score: int = 100000
				for cell: Vector2i in battle.movement_field(id):
					if not battle.preview_move(id, cell)["ok"]:
						continue
					var near_enemy: int = 1000
					for enemy: Dictionary in battle.snapshot()["units"]:
						if int(enemy["faction"]) == 2 and int(enemy["hp"]) > 0 and enemy["visible"]:
							near_enemy = mini(
								near_enemy,
								absi(cell.x - int(enemy["x"])) + absi(cell.y - int(enemy["y"]))
							)
					var score: int = (
						(absi(cell.x - int(healer["x"])) + absi(cell.y - int(healer["y"]))) * 100
						- near_enemy
					)
					if score < best_score:
						best_score = score
						destination = cell
				var steps: int = 0
				if destination != Vector2i(int(actor["x"]), int(actor["y"])):
					var moved: Dictionary = battle.move_unit(id, destination)
					steps = moved["path"].size() - 1
				var rows: Array[String] = ["information"]
				for key: String in ["attack", "heal", "trade", "inventory", "wait", "cancel_move"]:
					if key in battle.actions_for(id):
						rows.append(key)
				_write(
					args[2],
					{
						"kind": "action",
						"round": battle.round_number,
						"actor": before,
						"destination": [destination.x, destination.y],
						"moveSteps": steps,
						"action": "use_herb",
						"itemIndex": item_index,
						"target": {},
						"menuRows": rows,
						"assignments": {"round": battle.round_number, "values": assignments},
						"equipBeforeMove": "",
					}
				)
				quit(0)
				return
		var plan: Dictionary = ai.plan(
			actor,
			battle.snapshot()["units"],
			battle.unit(battle.commander_id),
			battle.command_policy,
			battle.round_number,
			assignments
		)
		# The player-controlled required healer must not use a disposable NPC's advance policy.
		if id == 9:
			plan = _support_plan(battle)
		if not plan["equipItem"].is_empty():
			battle.support.equip_unit(id, plan["equipItem"])
		var destination := Vector2i(plan["cell"])
		var move_steps: int = 0
		if destination != Vector2i(int(actor["x"]), int(actor["y"])):
			var moved: Dictionary = battle.move_unit(id, destination)
			if not moved["ok"]:
				push_error(JSON.stringify(moved))
				quit(1)
				return
			move_steps = moved["path"].size() - 1
		var visible: Array[String] = ["information"]
		var available: Array = battle.actions_for(id)
		for key: String in ["attack", "heal", "trade", "inventory", "wait", "cancel_move"]:
			if key in available:
				visible.append(key)
		var action: String = (
			"attack"
			if int(plan["attackTarget"]) >= 0
			else ("heal" if int(plan["healTarget"]) >= 0 else "wait")
		)
		var target: Dictionary = {}
		var choices: Array = []
		var selected: String = ""
		if action == "attack":
			choices = battle.combat.weapons(id)
			selected = battle.unit(id)["equippedInstanceId"]
			target = battle.unit(int(plan["attackTarget"]))
		elif action == "heal":
			for held: Dictionary in battle.unit(id)["inventory"]:
				if not battle.staff.targets(id, held["id"]).is_empty():
					choices.append({"item": held})
			selected = plan["healItem"]
			target = battle.unit(int(plan["healTarget"]))
		var item_index: int = -1
		for index: int in range(choices.size()):
			if choices[index]["item"]["id"] == selected:
				item_index = index
		if not plan["allocation"].is_empty():
			var allocated: int = int(plan["allocation"]["unit"])
			assignments[allocated] = (
				int(assignments.get(allocated, 0)) + int(plan["allocation"]["power"])
			)
		_write(
			args[2],
			{
				"kind": "action",
				"round": battle.round_number,
				"actor": before,
				"destination": [destination.x, destination.y],
				"moveSteps": move_steps,
				"action": action,
				"target": target,
				"itemIndex": item_index,
				"menuRows": visible,
				"assignments": {"round": battle.round_number, "values": assignments},
				"equipBeforeMove":
				plan["equipItem"] if plan["equipItem"] != before["equippedInstanceId"] else "",
			}
		)
		quit(0)
		return
	_write(args[2], {"kind": "end_turn", "round": battle.round_number})
	quit(0)


func _write(path: String, value: Dictionary) -> void:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	file.store_string(JSON.stringify(value, "  "))
	file.close()


func _support_plan(battle: RefCounted) -> Dictionary:
	var actor: Dictionary = battle.unit(9)
	var hero: Dictionary = battle.unit(0)
	var origin := Vector2i(int(actor["x"]), int(actor["y"]))
	var best_score: int = -1000000
	var result: Dictionary = {
		"cell": origin,
		"attackTarget": -1,
		"healTarget": -1,
		"healItem": "",
		"equipItem": "",
		"allocation": {},
	}
	var units: Array = battle.snapshot()["units"]
	for cell: Vector2i in battle.movement_field(9):
		if not battle.preview_move(9, cell)["ok"]:
			continue
		var margin: int = 100
		for enemy: Dictionary in units:
			if int(enemy["faction"]) == 2 and int(enemy["hp"]) > 0 and enemy["visible"]:
				margin = mini(
					margin,
					(
						absi(cell.x - int(enemy["x"]))
						+ absi(cell.y - int(enemy["y"]))
						- int(enemy["move"])
						- 2
					)
				)
		var score: int = (
			margin * 100
			- (absi(cell.x - int(hero["x"])) + absi(cell.y - int(hero["y"]))) * 3
			- (cell - origin).length_squared()
		)
		if cell != origin:
			battle.move_unit(9, cell)
		var staff: String = ""
		if int(hero["hp"]) < int(hero["maxHp"]):
			for held: Dictionary in actor["inventory"]:
				if 0 in battle.staff.targets(9, held["id"]):
					staff = held["id"]
					score += 40
					break
		if cell != origin:
			battle.cancel_move()
		if score > best_score:
			best_score = score
			result["cell"] = cell
			result["healTarget"] = 0 if not staff.is_empty() else -1
			result["healItem"] = staff
	return result
