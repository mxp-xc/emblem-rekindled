# 核心契约单元测试：覆盖 DomainEnums、DomainConstants、SchemaChecks 与 ViewportCamera。
extends SceneTree

const Enums = preload("res://core/domain_enums.gd")
const Constants = preload("res://core/domain_constants.gd")
const SchemaChecks = preload("res://core/schema_checks.gd")
const ViewportCamera = preload("res://core/viewport_camera.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	_test_enums_and_constants(t)
	_test_schema_checks(t)
	_test_viewport_camera(t)
	quit(t.finish("core contracts"))


func _test_enums_and_constants(t: RefCounted) -> void:
	t.expect_eq(Enums.Faction.PLAYER, 0, "PLAYER 阵营枚举值")
	t.expect_eq(Enums.Faction.ALLY, 1, "ALLY 阵营枚举值")
	t.expect_eq(Enums.Faction.ENEMY, 2, "ENEMY 阵营枚举值")
	t.expect(Enums.is_monster_group(Enums.ClassGroup.GOLEM), "魔物职业组判定")
	t.expect(not Enums.is_monster_group(Enums.ClassGroup.LORD), "领主非魔物")
	t.expect(Enums.is_valid_command_policy(Enums.CommandPolicy.NONE), "无指令策略合法")
	t.expect(
		Enums.is_valid_command_policy(Enums.CommandPolicy.FOLLOW | Enums.CommandPolicy.DEFEND),
		"组合指令策略合法"
	)
	t.expect(not Enums.is_valid_command_policy(99), "非法指令策略被拒绝")
	t.expect_eq(Constants.TILE_PIXELS, 24, "标准瓦片尺寸 24px")
	t.expect_eq(Constants.NEIGHBORS.size(), 4, "四邻域方向表完整")


func _test_schema_checks(t: RefCounted) -> void:
	t.expect(SchemaChecks.is_int(42), "整数校验通过")
	t.expect(SchemaChecks.is_int(42.0), "无小数浮点兼容 JSON 整数")
	t.expect(not SchemaChecks.is_int(42.5), "带小数浮点被拒")
	t.expect(not SchemaChecks.is_int(true), "布尔值不得冒充整数")
	t.expect(SchemaChecks.int_in(10, 0, 10), "闭区间上界合法")
	t.expect(not SchemaChecks.int_in(11, 0, 10), "越界整数被拒")
	t.expect(SchemaChecks.non_empty_string("ok"), "非空字符串合法")
	t.expect(not SchemaChecks.non_empty_string(""), "空字符串被拒")
	t.expect(SchemaChecks.float_in(0.5, 0.0, 1.0), "区间浮点合法")
	t.expect(not SchemaChecks.float_in(true, 0.0, 1.0), "布尔值不得冒充浮点")
	var fail: Dictionary = SchemaChecks.failure("BAD_INPUT", {"field": "x"})
	t.expect_fail(fail, "SchemaChecks.failure 返回结构化错误", "BAD_INPUT")
	t.expect_eq(fail.get("field"), "x", "failure 附带扩展字段")


func _test_viewport_camera(t: RefCounted) -> void:
	var cam: RefCounted = ViewportCamera.new()
	cam.configure(Vector2i(20, 25), Vector2(540, 720), Vector2(0, 60), Vector2(540, 960))
	cam.focus_cell(Vector2i(10, 12))
	var screen: Vector2 = cam.screen_at(Vector2(10.5, 12.5))
	t.expect_eq(cam.cell_at(screen), Vector2i(10, 12), "screen_at 与 cell_at 往返一致")
	t.expect_eq(cam.cell_at(Vector2(10, 10)), Vector2i(-1, -1), "视口上方安全区外返回越界格")

	var anchor := Vector2(270, 420)
	var before_world: Vector2 = cam.world_at(anchor)
	cam.zoom_at(cam.zoom * 1.5, anchor)
	var after_world: Vector2 = cam.world_at(anchor)
	t.expect(before_world.distance_to(after_world) < 0.05, "zoom_at 应锚定缩放点世界坐标")

	# 短距离点击不触发拖拽，长距离拖动驱动平移
	cam.begin_pointer(Vector2(200, 300), 1)
	cam.drag_pointer(Vector2(204, 303), 1)
	t.expect(not cam.dragging, "小于阈值位移保持点击态")
	var center_before: Vector2 = cam.center
	cam.drag_pointer(Vector2(260, 300), 1)
	t.expect(cam.dragging, "超过阈值后进入拖拽态")
	t.expect(cam.center.x < center_before.x, "向右拖动应使相机中心左移")
	cam.fit_to_viewport()
	t.expect(cam.zoom >= cam.minimum_zoom(), "自适应缩放不低于最小倍率")
