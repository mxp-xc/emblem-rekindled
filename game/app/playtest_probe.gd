# 只读实机 QA 诊断探针（按需低功耗自适应轮询 + 仅通过 AppShell.diagnostic_snapshot() 公开接缝采样）。
# 变更动机：消除原 100Hz 后台永久空转与对 story_player._world_view 等跨对象私有字段的直接穿透；
# 发布构建自动禁用，调试构建在无请求时以 4Hz 低功耗待机，收到请求后自动切至 50Hz 响应并在闲置 5s 后回落。
extends Node

const AtomicJson = preload("res://persistence/atomic_json_file.gd")

const STANDBY_INTERVAL_SEC: float = 0.25
const ACTIVE_INTERVAL_SEC: float = 0.02
const ACTIVE_HOLD_MILLIS: int = 5000

var _scene: Control
var _directory: String = "user://"
var _timer: Timer
var _last_request_payload: Variant = null
var _last_request_id: String = ""
var _last_active_millis: int = -10000
var _force_active: bool = false


# 初始化只读探针；非调试构建直接返回 enabled=false 并由调用方释放。
func setup(scene: Control, directory: String = "user://") -> Dictionary:
	if not OS.is_debug_build():
		return {"ok": true, "enabled": false}
	if _timer != null:
		return {"ok": false, "error": "PLAYTEST_ALREADY_RUNNING"}
	_scene = scene
	_directory = directory
	_force_active = (
		directory != "user://"
		or "--playtest-probe" in OS.get_cmdline_args()
		or "--playtest-probe" in OS.get_cmdline_user_args()
	)
	_timer = Timer.new()
	_timer.wait_time = ACTIVE_INTERVAL_SEC if _force_active else STANDBY_INTERVAL_SEC
	_timer.ignore_time_scale = true
	_timer.timeout.connect(_read_request)
	add_child(_timer)
	_timer.start()
	return {"ok": true, "enabled": true}


func _read_request() -> void:
	var request_path: String = _directory.path_join("playtest_request.json")
	if not FileAccess.file_exists(request_path):
		_maybe_drop_to_standby()
		return
	var payload: String = FileAccess.get_file_as_string(request_path)
	if payload == _last_request_payload:
		_maybe_drop_to_standby()
		return
	_last_request_payload = payload
	_enter_active_polling()
	var parser := JSON.new()
	var request: Variant = parser.data if parser.parse(payload) == OK else null
	var response: Dictionary
	if (
		not request is Dictionary
		or request.keys() != ["requestId"]
		or not request["requestId"] is String
		or request["requestId"].is_empty()
	):
		response = {"ok": false, "error": "INVALID_PLAYTEST_REQUEST"}
	else:
		if request["requestId"] == _last_request_id:
			return
		_last_request_id = request["requestId"]
		response = _scene.diagnostic_snapshot()
	if request is Dictionary and request.get("requestId") is String:
		response["requestId"] = request["requestId"]
	var written: Dictionary = AtomicJson.write_json(
		_directory.path_join("playtest_state.json"), response, "探针状态"
	)
	if not written["ok"]:
		push_error("Playtest response write failed: " + str(written["error"]))
		_timer.stop()


func _enter_active_polling() -> void:
	_last_active_millis = Time.get_ticks_msec()
	if _timer != null and not is_equal_approx(_timer.wait_time, ACTIVE_INTERVAL_SEC):
		_timer.wait_time = ACTIVE_INTERVAL_SEC


func _maybe_drop_to_standby() -> void:
	if _force_active or _timer == null:
		return
	if (
		not is_equal_approx(_timer.wait_time, STANDBY_INTERVAL_SEC)
		and Time.get_ticks_msec() - _last_active_millis >= ACTIVE_HOLD_MILLIS
	):
		_timer.wait_time = STANDBY_INTERVAL_SEC
