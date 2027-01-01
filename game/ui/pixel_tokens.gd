# 像素战棋视觉设计令牌（“索菲亚王室石板与羊皮金铜”）。
# 集中维护语义色板、阶梯字号、整数像素倍率与触控最小热区常量，严禁功能层散落硬编码色值。
extends RefCounted

const DomainEnums = preload("res://core/domain_enums.gd")

# --- 暗石板背景 ---
const BG_DEEP := Color("#0c1420")
const BG_SURFACE := Color("#162336")
const BG_ELEVATED := Color("#21344d")
const BG_HEADER := Color("#0f1c2e")
const BG_SCRIM := Color(0.03, 0.05, 0.09, 0.78)

# --- 对话与通知面板渐变 ---
const TONE_ALLY_TOP := Color("#1c345f")
const TONE_ALLY_BOTTOM := Color("#4a6ea8")
const TONE_ENEMY_TOP := Color("#400600")
const TONE_ENEMY_BOTTOM := Color("#9e3838")
const TONE_NARRATION_TOP := Color("#e8d9c0")
const TONE_NARRATION_BOTTOM := Color("#cdb796")
const TONE_NOTICE_TOP := Color("#08224a")
const TONE_NOTICE_BOTTOM := Color("#1f4982")

# --- 语义文字色（羊皮纸旁白采用 TEXT_DARK，对比度 >= 9.0:1） ---
const TEXT_PRIMARY := Color("#f6f4ee")
const TEXT_SECONDARY := Color("#b8c8dc")
const TEXT_MUTED := Color("#8799b0")
const TEXT_DARK := Color("#241b15")
const TEXT_GOLD := Color("#f3d26b")
const TEXT_FOCUS := Color("#fff5b8")
const TEXT_DANGER := Color("#ff8a80")
const TEXT_POSITIVE := Color("#8be28b")
const TEXT_WARNING := Color("#f5b855")
const TEXT_SHADOW := Color(0.03, 0.05, 0.08, 0.92)

# --- 阵营与范围语义色 ---
const FACTION_PLAYER := Color("#3b82f6")
const FACTION_ALLY := Color("#2ea86f")
const FACTION_ENEMY := Color("#d94c4c")
const FIELD_TRADE := Color("#00d8ff")

# --- 金属边框与交互行状态色 ---
const BORDER_OUTER := Color("#0a0f18")
const BORDER_METAL := Color("#6e849e")
const BORDER_HIGHLIGHT := Color("#c8d7e8")
const BORDER_GOLD := Color("#d8b25c")
const ROW_HOVER := Color("#314d6e")
const ROW_PRESSED := Color("#132030")
const ROW_SELECTED := Color("#3b5c82")
const ROW_LOCKED := Color("#6b4c1f")

# --- 血条、序章与投影辅助色 ---
const HP_HIGH := Color("#48c774")
const HP_MID := Color("#f0b429")
const HP_LOW := Color("#e5484d")
const HP_HEAL_PULSE := Color("#7ef2c8")
const HP_TRACK := Color("#101a28")
const PROLOGUE_CRIMSON_DARK := Color("#a91a27")
const PROLOGUE_CRIMSON_LIGHT := Color("#ce3143")
const PANEL_SHADOW := Color(0.02, 0.04, 0.07, 0.56)
const TRANSPARENT := Color(0.0, 0.0, 0.0, 0.0)

# --- 原生参考画布、间距基准与最小触控热区 ---
const NATIVE_WIDTH: float = 240.0
const NATIVE_HEIGHT: float = 320.0
const MIN_TOUCH_PX: float = 48.0
const SOFTKEY_BAR_MIN_HEIGHT: float = 52.0
const SOFTKEY_MIN_WIDTH: float = 96.0
const SPACE_XS: int = 2
const SPACE_SM: int = 4
const SPACE_MD: int = 8
const SPACE_LG: int = 12


# 按语义角色与整数像素倍率返回字号，严格保证 title > heading > body >= label > caption。
# 支持角色："title"、"heading"、"body"、"label"、"caption"、"number"。
static func font_size(role: String, px_scale: int = 3) -> int:
	var scale: int = maxi(1, px_scale)
	match role:
		"title":
			return maxi(24, 15 * scale)
		"heading":
			return maxi(20, 13 * scale)
		"body", "number":
			return maxi(17, 11 * scale)
		"label":
			return maxi(15, 10 * scale)
		"caption":
			return maxi(14, 9 * scale)
		_:
			return maxi(17, 11 * scale)


# 计算给定布局区域相对于 240x320 原生画布的整数像素缩放倍率（最小为 1）。
static func integer_scale(area: Rect2) -> int:
	if area.size.x <= 0.0 or area.size.y <= 0.0:
		return 1
	return maxi(1, floori(minf(area.size.x / NATIVE_WIDTH, area.size.y / NATIVE_HEIGHT)))


# 计算给定布局区域相对于 240x320 原生画布的连续像素比例因子（最小为 1.0）。
static func pixel_factor(area: Rect2) -> float:
	if area.size.x <= 0.0 or area.size.y <= 0.0:
		return 1.0
	return maxf(1.0, minf(area.size.x / NATIVE_WIDTH, area.size.y / NATIVE_HEIGHT))


# 按领域阵营枚举值返回对应语义阵营主色。
static func faction_color(faction: int) -> Color:
	match faction:
		DomainEnums.Faction.ALLY:
			return FACTION_ALLY
		DomainEnums.Faction.ENEMY:
			return FACTION_ENEMY
		_:
			return FACTION_PLAYER
