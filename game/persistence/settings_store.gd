# 设备偏好与辅助功能开关持久化模块。
# 统一复用 AtomicJsonFile 执行原子写入，确保损坏或写入中断不丢失原设置。
extends RefCounted

const SchemaChecks = preload("res://core/schema_checks.gd")
const AtomicJson = preload("res://persistence/atomic_json_file.gd")

const SETTINGS_VERSION: int = 1
const BATTLE_ANIM_MODES: Array[String] = ["full", "smart", "map"]

var path: String


# 绑定设置文件路径，默认为 user://settings.json。
func _init(settings_path: String = "user://settings.json") -> void:
	path = settings_path


# 读取设置；文件不存在时返回合理默认值并标记 missing = true。
func read() -> Dictionary:
	var raw: Dictionary = AtomicJson.read_json(path, "设置")
	if not raw["ok"]:
		if raw.get("missing", false):
			return {
				"ok": true,
				"missing": true,
				"settings": default_settings(),
			}
		return {"ok": false, "missing": false, "error": raw["error"]}
	var data: Dictionary = raw["data"]
	if (
		not SchemaChecks.is_int(data.get("version"))
		or int(data["version"]) != SETTINGS_VERSION
		or not _valid(data)
	):
		return {"ok": false, "missing": false, "error": "INVALID_SETTINGS_FILE"}
	return {
		"ok": true,
		"missing": false,
		"settings":
		{
			"volume": float(data["volume"]),
			"music_enabled": bool(data["music_enabled"]),
			"assist_unlocked": bool(data.get("assist_unlocked", false)),
			"share_experience": bool(data.get("share_experience", false)),
			"full_growth": bool(data.get("full_growth", false)),
			"infinite_action": bool(data.get("infinite_action", false)),
			"bonus_battle_used": bool(data.get("bonus_battle_used", false)),
			"fast_enemy_turn": bool(data.get("fast_enemy_turn", false)),
			"battle_animation_mode": str(data.get("battle_animation_mode", "full")),
		},
	}


# 校验并原子写入最新设置字典。
func write(settings: Dictionary) -> Dictionary:
	if not _valid(settings):
		return {"ok": false, "missing": false, "error": "INVALID_SETTINGS_VALUE"}
	var payload: Dictionary = {
		"version": SETTINGS_VERSION,
		"volume": float(settings["volume"]),
		"music_enabled": bool(settings["music_enabled"]),
		"assist_unlocked": bool(settings.get("assist_unlocked", false)),
		"share_experience": bool(settings.get("share_experience", false)),
		"full_growth": bool(settings.get("full_growth", false)),
		"infinite_action": bool(settings.get("infinite_action", false)),
		"bonus_battle_used": bool(settings.get("bonus_battle_used", false)),
		"fast_enemy_turn": bool(settings.get("fast_enemy_turn", false)),
		"battle_animation_mode": str(settings.get("battle_animation_mode", "full")),
	}
	return AtomicJson.write_json(path, payload, "设置")


# 返回首次运行时的默认设置。
static func default_settings() -> Dictionary:
	return {
		"volume": 0.45,
		"music_enabled": false,
		"assist_unlocked": false,
		"share_experience": false,
		"full_growth": false,
		"infinite_action": false,
		"bonus_battle_used": false,
		"fast_enemy_turn": false,
		"battle_animation_mode": "full",
	}


# 仅在调试构建中读取 EMBLEM_ASSIST 环境变量，便于开发环境直接启用辅助模式而不污染发布包。
static func is_assist_env_enabled() -> bool:
	if not OS.is_debug_build():
		return false
	var raw: String = OS.get_environment("EMBLEM_ASSIST").strip_edges().to_lower()
	return raw in ["1", "true", "yes", "on"]


# 生成切换辅助模式总开关时的设置补丁；关闭时一并清空全部辅助子开关。
static func assistance_unlock_patch(unlocked: bool) -> Dictionary:
	if unlocked:
		return {"assist_unlocked": true}
	return {
		"assist_unlocked": false,
		"share_experience": false,
		"full_growth": false,
		"infinite_action": false,
	}


func _valid(settings: Dictionary) -> bool:
	return (
		SchemaChecks.float_in(settings.get("volume"), 0.0, 1.0)
		and settings.get("music_enabled") is bool
		and settings.get("assist_unlocked", false) is bool
		and settings.get("share_experience", false) is bool
		and settings.get("full_growth", false) is bool
		and settings.get("infinite_action", false) is bool
		and settings.get("bonus_battle_used", false) is bool
		and settings.get("fast_enemy_turn", false) is bool
		and str(settings.get("battle_animation_mode", "full")) in BATTLE_ANIM_MODES
	)
