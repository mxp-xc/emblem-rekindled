# 领域与显示公共常量。
# 集中维护网格像素尺寸、经济上限、背包容量、属性顺序与逻辑时钟周期。
extends RefCounted

# 战术地图单个格子的源逻辑像素尺寸。
const TILE_PIXELS: int = 24

# 战局与世界通用的金钱上限。
const MAX_GOLD: int = 9999999

# 单个单位背包最多持有的物品数量。
const BAG_CAPACITY: int = 6

# 队伍仓库最多存放的物品数量。
const WAREHOUSE_CAPACITY: int = 40

# 持久化进度槽位总数。
const SAVE_SLOT_COUNT: int = 4

# 战斗与地图演出的标准逻辑 tick 周期（毫秒，对应 15.38 Hz）。
const TICK_MILLIS: int = 65

# 32 位有符号整数上限，用于安全校验存档与计数器边界。
const MAX_INT32: int = 2147483647

# 常规单位等级上限。
const MAX_LEVEL: int = 20

# 召唤单位因等级浮动可能达到的等级上限。
const MAX_SUMMON_LEVEL: int = 22

# 具名首领继承玩家战力后的单项属性上限。
const BOSS_STAT_CAP: int = 99

# 武器熟练度存储上限（展示值 = proficiency / 10）。
const MAX_PROFICIENCY: int = 800

# 单位完整八项成长与展示属性顺序。
const STAT_ORDER: Array[String] = [
	"strength", "skill", "speed", "defense", "magic", "luck", "maxHp", "move"
]

# 单位存放在 unit["attributes"] 字典中的六项基础战斗属性顺序。
const CORE_ATTRIBUTES: Array[String] = ["strength", "skill", "speed", "defense", "magic", "luck"]

# 常规四邻域方向（寻路、交易、相邻交互）。
const NEIGHBORS: Array[Vector2i] = [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]

# 增援与召唤落点尝试顺序（左、上、下、右）。
const SPAWN_NEIGHBORS: Array[Vector2i] = [Vector2i.LEFT, Vector2i.UP, Vector2i.DOWN, Vector2i.RIGHT]
