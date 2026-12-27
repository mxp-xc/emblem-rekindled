# 领域强类型枚举定义。
# 供 core / gameplay / persistence / ui / features / app 共享，消除跨层魔法数字与裸位掩码。
extends RefCounted

# 战场单位所属阵营，用于联盟关系判定、回合归属与视觉标记。
enum Faction {
	# 0: 玩家控制阵营（含正式队伍成员与可操控临时角色）。
	PLAYER = 0,
	# 1: 玩家同盟友军阵营（自动行动，可受指挥官加成与方针影响）。
	ALLY = 1,
	# 2: 敌对阵营（自动行动，击败后可触发掉落、经验与撤退事件）。
	ENEMY = 2,
}

# 战局回合阶段顺序，按 PLAYER -> ALLY -> ENEMY 循环流转。
enum Phase {
	# 0: 玩家操作阶段，允许移动、攻击、法杖、道具、交换、存档与结束回合。
	PLAYER = 0,
	# 1: 友军自动行动阶段，由战术 AI 依次执行。
	ALLY = 1,
	# 2: 敌军自动行动阶段，结束后触发回合事件、增援、克隆与回合递增。
	ENEMY = 2,
}

# 单位在当前回合中的行动状态。
enum ActionState {
	# 0: 尚未行动，本回合可执行移动或动作命令。
	READY = 0,
	# 2: 本回合行动已结束（置灰显示，直到下一阶段重置）。
	ACTED = 2,
}

# 友军指挥方针位掩码，由指挥官配置界面组合写入。
enum CommandPolicy {
	# 0: 自由进攻与支援，不附加跟随或原地防守限制。
	NONE = 0,
	# 1: 友军优先向指挥官位置靠拢（跟随方针）。
	FOLLOW = 1,
	# 4: 友军采取防守姿态，不主动发起进攻（防守方针）。
	DEFEND = 4,
	# 5: 同时启用跟随与防守（FOLLOW | DEFEND）。
	FOLLOW_AND_DEFEND = 5,
}

# 单位状态位掩码（flags 字段），避免在业务代码中散落裸二进制常量。
enum UnitFlag {
	# 1: 隐藏或已退场，不参与地图显示、占位与战斗结算。
	HIDDEN = 1,
	# 4: 已触发过首次交战标记，避免重复播放首次接敌剧情。
	MET_IN_COMBAT = 4,
	# 8: 力之杖临时力量 +5 增益，战斗结束后或我方回合开始时清除。
	BUFF_STRENGTH = 8,
	# 32: 魔之杖临时魔力 +5 增益，战斗结束后或我方回合开始时清除。
	BUFF_MAGIC = 32,
	# 64: 本阶段已触发过复活戒或远古元素阶段切换标记，阶段切换时清除。
	PHASE_TRIGGERED = 64,
}

# 敌军/友军 AI 行为限制位掩码（policy 字段）。
enum AiPolicy {
	# 2: 无可攻击/可治疗目标时留在原地待机，不主动追击。
	HOLD_WHEN_IDLE = 2,
	# 4: 严格坚守当前格子，即使有攻击机会也不离开原位。
	HOLD_POSITION = 4,
	# 32: 靠近目标时显著提高进攻倾向（或用于部署槽位记录标识）。
	AGGRESSIVE_NEAR = 32,
}

# 武器与物品装备分类位掩码（item.categoryMask 与 unit.equipMask 按位匹配）。
enum WeaponCategory {
	# 1: 剑类武器（克斧、被枪克）。
	SWORD = 1,
	# 2: 枪类武器（克剑、被斧克）。
	LANCE = 2,
	# 4: 斧类武器（克枪、被剑克）。
	AXE = 4,
	# 8: 弓类远程武器（不参与物理三角克制）。
	BOW = 8,
	# 16: 魔法书（含火/雷/风魔法三角与地图范围魔法）。
	MAGIC = 16,
	# 32: 法杖类（治疗、强化、修理、传送、召唤）。
	STAFF = 32,
	# 64: 道具与饰品类（消耗品、果实、纹章、盾牌、戒指）。
	ITEM = 64,
}

# 职业族群编号（job.classGroup），决定地形移动代价、特效武器克制与 AI 行动优先级。
enum ClassGroup {
	# 0: 王族/领主系。
	LORD = 0,
	# 1: 修女/圣女系。
	CLERIC = 1,
	# 2: 战士/重甲系（易受破甲/斩铁特效克制）。
	WARRIOR = 2,
	# 3: 贤者/魔导师系。
	MAGE = 3,
	# 4: 骑士/龙骑系（易受刺骑特效克制）。
	CAVALIER = 4,
	# 5: 射手/游侠系。
	ARCHER = 5,
	# 6: 神官/神宫系。
	SHRINE = 6,
	# 7: 石人魔物系（不享指挥官加成与经验分配）。
	GOLEM = 7,
	# 8: 石像鬼飞行魔物系（多数地形无视阻挡）。
	GARGOYLE = 8,
	# 9: 邪灵魔物系。
	WRAITH = 9,
	# 10: 远古元素 Boss 系（联动击破与必暴规则）。
	ELEMENTAL = 10,
}


# 判断职业族群是否属于魔物系（石人/石像鬼/邪灵）。
# 魔物单位不受指挥官加成，也不参与经验获取与共享经验分配。
static func is_monster_group(group: int) -> bool:
	return group == ClassGroup.GOLEM or group == ClassGroup.GARGOYLE or group == ClassGroup.WRAITH


# 校验指挥方针值是否为合法组合。
static func is_valid_command_policy(policy: int) -> bool:
	return (
		policy == CommandPolicy.NONE
		or policy == CommandPolicy.FOLLOW
		or policy == CommandPolicy.DEFEND
		or policy == CommandPolicy.FOLLOW_AND_DEFEND
	)
