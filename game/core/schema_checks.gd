# 统一 JSON 数值与结构校验工具。
# 全仓单一权威校验实现，消除跨文件重复的 _integer / _integer_in 私有副本。
extends RefCounted


# 判断值是否为有限整数（兼容 Godot JSON 解析出的整型浮点如 1.0）。
static func is_int(value: Variant) -> bool:
	if value is int:
		return true
	if value is float:
		return is_finite(value) and value == floorf(value)
	return false


# 判断值是否为闭区间 [minimum, maximum] 内的整数。
static func int_in(value: Variant, minimum: int, maximum: int) -> bool:
	if not is_int(value):
		return false
	var numeric: float = float(value)
	return numeric >= float(minimum) and numeric <= float(maximum)


# 判断值是否为非负整数（>= 0）。
static func nonnegative_int(value: Variant) -> bool:
	return is_int(value) and float(value) >= 0.0


# 判断值是否为正整数（>= 1）。
static func positive_int(value: Variant) -> bool:
	return is_int(value) and float(value) >= 1.0


# 判断值是否为非空字符串。
static func non_empty_string(value: Variant) -> bool:
	return value is String and not value.is_empty()


# 判断值是否为有限浮点或整数且位于闭区间 [minimum, maximum]。
static func float_in(value: Variant, minimum: float, maximum: float) -> bool:
	if not (value is int or value is float):
		return false
	var numeric: float = float(value)
	return is_finite(numeric) and numeric >= minimum and numeric <= maximum


# 校验 height x width 的二维整数网格，每个元素均在 [min_val, max_val] 内。
static func valid_grid(grid: Variant, width: int, height: int, min_val: int, max_val: int) -> bool:
	if not grid is Array or grid.size() != height:
		return false
	for row: Variant in grid:
		if not row is Array or row.size() != width:
			return false
		for cell: Variant in row:
			if not int_in(cell, min_val, max_val):
				return false
	return true


# 构造统一失败返回契约，可附带 path 等结构化诊断字段。
static func failure(code: String, extra: Dictionary = {}) -> Dictionary:
	var result: Dictionary = {"ok": false, "error": code}
	if not extra.is_empty():
		result.merge(extra, true)
	return result
