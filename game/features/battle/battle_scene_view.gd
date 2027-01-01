# 独立战斗舞台播放器与双层像素画布（合并原 battle_view.gd 与 battle_canvas.gd）。
# 变更动机：
# 1. 采用脏 tick 渲染策略，仅在 65ms 逻辑 tick 真正推进或视口 resize 时触发重绘，消除 60/120Hz 冗余绘制；
# 2. 彻底移除预渲染 clip / textures 旧回退分支，直接消费 BattleSimulator 与 BattleStageBinder v2 数据；
# 3. 支持换关原地重绑 setup()，避免销毁重建画布与 CombatHud 子树。
extends Control

signal completed

const BattleSimulator = preload("res://features/battle/battle_simulator.gd")
const SceneEffects = preload("res://features/battle/battle_scene_effects.gd")
const CombatHud = preload("res://ui/combat_hud.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const FAST_FORWARD_SCALE: float = 2.5

var playing: bool = false
var model: RefCounted
var _content: Dictionary = {}
var _binder: RefCounted
var _assets: RefCounted
var _background: Control
var _foreground: Control
var _hud: Control
var _participants: Array = []
var _elapsed: float = 0.0
var _tick_millis: float = 65.0
var _fast_forward: bool = false
var _textures: Dictionary = {}


func _ready() -> void:
	set_process(false)


# 绑定当前关卡数据、战斗舞台绑定器与共享 UiAssets（支持换关幂等原地重绑）。
func setup(content: Dictionary, binder: RefCounted, shared_assets: RefCounted = null) -> void:
	_content = content
	_binder = binder
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	_tick_millis = float(content["timing"]["tickMillis"])
	if _background != null:
		_background.rebind(content, _textures)
		_hud.setup(content, _assets)
		_foreground.rebind(content, _textures)
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_background = _StagePass.new(false)
	add_child(_background)
	_background.rebind(content, _textures)
	_hud = CombatHud.new()
	add_child(_hud)
	_hud.setup(content, _assets)
	_foreground = _StagePass.new(true)
	add_child(_foreground)
	_foreground.rebind(content, _textures)
	set_process(false)
	hide()


# 按战斗结算结果启动独立舞台演出，直至全部打击与拖尾结束发出 completed 信号。
func play(result: Dictionary) -> Dictionary:
	if playing:
		return {"ok": false, "error": "BATTLE_SCENE_ALREADY_PLAYING"}
	var prepared: Dictionary = _binder.prepare(result)
	if not prepared["ok"]:
		return prepared
	playing = true
	_fast_forward = false
	model = BattleSimulator.new(prepared)
	_participants = result["participants"]
	_hud.present(result, true)
	_elapsed = 0.0
	model.advance()
	_render_frame()
	show()
	set_process(true)
	await completed
	_fast_forward = false
	hide()
	return {"ok": true}


# 立即将当前独立战斗演出推进至结束帧并完成结算退出（保留全部伤害与成长结果）。
func skip_to_end() -> void:
	if not playing or model == null:
		return
	var guard: int = 2000
	while not model.finished and guard > 0:
		model.advance()
		guard -= 1
	_render_frame()
	playing = false
	_fast_forward = false
	set_process(false)
	completed.emit()


# 响应返回键/系统返回：跳过当前独立战斗演出至结算。
func go_back() -> void:
	skip_to_end()


# 响应键盘输入：按住空格/回车临时加速演出。
func handle_key(event: InputEventKey) -> bool:
	if not playing:
		return false
	if event.keycode in [KEY_SPACE, KEY_ENTER, KEY_KP_ENTER]:
		_fast_forward = event.pressed
		return true
	return false


func _gui_input(event: InputEvent) -> void:
	if not playing:
		return
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_RIGHT and event.pressed and not event.canceled:
			skip_to_end()
			accept_event()
			return
		if event.button_index == MOUSE_BUTTON_LEFT:
			_fast_forward = event.pressed and not event.canceled
			accept_event()
	elif event is InputEventScreenTouch:
		_fast_forward = event.pressed and not event.canceled
		accept_event()


func _process(delta: float) -> void:
	if model == null:
		set_process(false)
		return
	var rate: float = FAST_FORWARD_SCALE if _fast_forward else 1.0
	_elapsed += delta * 1000.0 * rate
	var advanced: bool = false
	while _elapsed >= _tick_millis and not model.finished:
		_elapsed -= _tick_millis
		model.advance()
		advanced = true
	if advanced:
		_render_frame()
	if model.finished:
		playing = false
		_fast_forward = false
		set_process(false)
		completed.emit()


func _render_frame() -> void:
	_background.present(model.frame, _participants)
	_hud.set_display(model.frame)
	_foreground.present(model.frame, _participants)


# 独立战斗舞台的背景/前景渲染通道（背景层绘天空、云层与地形台；前景层绘人物、特效、光束与闪屏）。
class _StagePass:
	extends Control

	var foreground_pass: bool = false
	var frame: Dictionary = {}
	var _content: Dictionary = {}
	var _participants: Dictionary = {}
	var _textures: Dictionary = {}

	# 指定前景或背景通道并关闭输入拦截。
	func _init(is_foreground: bool) -> void:
		foreground_pass = is_foreground
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		resized.connect(queue_redraw)

	# 绑定最新关卡数据与共享贴图缓存。
	func rebind(content: Dictionary, texture_cache: Dictionary) -> void:
		_content = content
		_textures = texture_cache
		queue_redraw()

	# 更新当前模拟帧状态并请求重绘。
	func present(state: Dictionary, participants: Array) -> void:
		frame = state
		_participants.clear()
		for actor: Dictionary in participants:
			_participants[int(actor["id"])] = actor
		queue_redraw()

	func _draw() -> void:
		if not foreground_pass:
			draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_DEEP)
		if frame.is_empty():
			return
		var area: Rect2 = PixelTheme.portrait_area(size)
		var factor: float = area.size.x / PixelTokens.NATIVE_WIDTH
		var origin := Vector2(area.position.x, (size.y - PixelTokens.NATIVE_HEIGHT * factor) * 0.5)
		if foreground_pass:
			_draw_foreground(area, origin, factor)
		else:
			_draw_background(area, origin, factor)

	func _draw_background(area: Rect2, origin: Vector2, factor: float) -> void:
		var shake := Vector2(frame["backgroundOffset"][0], frame["backgroundOffset"][1])
		var sky: Dictionary = frame["sky"]
		var stage: Dictionary = sky["stage"]
		var stage_area := (
			Rect2(
				origin + Vector2(0.0, float(stage["top"])) * factor,
				Vector2(PixelTokens.NATIVE_WIDTH, float(stage["height"])) * factor
			)
			. intersection(area)
		)
		var sky_color: Variant = sky.get("color")
		var critical_remaining: int = int(sky.get("criticalRemaining", 0))
		if critical_remaining > 0:
			for rect: Array in SceneEffects.critical_sky_rectangles(
				240, int(stage["height"]), critical_remaining, Vector2i(shake)
			):
				var shape := (
					Rect2(
						origin + Vector2(int(rect[0]), int(stage["top"]) + int(rect[1])) * factor,
						Vector2(int(rect[2]), int(rect[3])) * factor
					)
					. intersection(area)
				)
				if shape.has_area():
					draw_rect(shape, Color.hex((int(rect[4]) << 8) | 255))
		else:
			draw_rect(
				stage_area,
				Color.hex(0x88d7ffff if sky_color == null else (int(sky_color) << 8) | 255)
			)
		if sky_color == null and critical_remaining == 0:
			var cloud: Dictionary = sky["cloud"]
			var cloud_tex: Texture2D = _texture(str(cloud["texture"]))
			var x: int = int(shake.x) - int(sky["scroll"])
			while x < 240:
				var at := (
					origin
					+ (
						Vector2(
							x + int(cloud["offsetX"]),
							int(stage["top"]) + shake.y + int(cloud["offsetY"])
						)
						* factor
					)
				)
				_draw_clipped(cloud_tex, Rect2(at, cloud_tex.get_size() * factor), area)
				x += int(cloud["virtualWidth"])
		var terrains: Dictionary = frame.get("participantTerrains", {})
		for role: String in ["attacker", "defender"]:
			var unit_id: int = int(frame["roles"][role])
			var terrain: int = int(terrains.get(unit_id, 0))
			var bg_key: String = str(_content["battleArt"]["terrainBackgrounds"][str(terrain)])
			var frames: Array = _content["battleArt"]["backgrounds"][bg_key]["frames"]
			var placement: Dictionary = frame["terrainPlacement"][role]
			var start: Vector2 = origin + (Vector2(placement["x"], placement["y"]) + shake) * factor
			var clip := (
				Rect2(start, Vector2(placement["clipWidth"], placement["clipHeight"]) * factor)
				. intersection(area)
			)
			for index: int in range(int(placement["tileCount"])):
				var tile: Dictionary = frames[1 if index == int(placement["markedTile"]) else index]
				var tex: Texture2D = _texture(str(tile["texture"]))
				var offset := Vector2(
					placement["offsetX"] + index * placement["tileWidth"] + tile["offsetX"],
					tile["offsetY"]
				)
				_draw_clipped(tex, Rect2(start + offset * factor, tex.get_size() * factor), clip)

	func _draw_foreground(area: Rect2, origin: Vector2, factor: float) -> void:
		for layer: Dictionary in frame["layers"]:
			var pos := Vector2(layer["x"], layer["y"])
			if layer.has("beam"):
				_draw_beam(layer["beam"], pos, area, origin, factor)
				continue
			if layer.has("particles"):
				_draw_particles(layer["particles"], pos, area, origin, factor)
				continue
			var tex: Texture2D
			if layer.has("actor"):
				var pose: Dictionary = _content["battleArt"]["appearances"][layer["appearance"]]["frames"][int(
					layer["frame"]
				)]
				tex = _texture(str(pose["texture"]))
				pos += Vector2(pose["offsetX"], pose["offsetY"])
			else:
				var source: Variant = layer["textureSource"]
				tex = source if source is Texture2D else _texture(str(source))
			_draw_clipped(tex, Rect2(origin + pos * factor, tex.get_size() * factor), area)
		if frame["flash"] != null:
			draw_rect(area, Color.hex((int(frame["flash"]) << 8) | 255))

	func _draw_beam(
		beam: Dictionary, pos: Vector2, area: Rect2, origin: Vector2, factor: float
	) -> void:
		var elapsed: int = int(beam["elapsed"])
		var width: int = (
			9
			if elapsed == 0 or elapsed == int(beam["duration"]) - 50
			else (12 if elapsed == 50 else 24)
		)
		var current: int = width
		for color_hex: int in [16225309, 16634902, 0xfff799]:
			var point := pos + Vector2(-(current >> 1), -60)
			var shape := Rect2(origin + point * factor, Vector2(current, 60) * factor).intersection(
				area
			)
			if shape.has_area():
				draw_rect(shape, Color.hex((color_hex << 8) | 255))
			current -= width / 3

	func _draw_particles(
		sparks: RefCounted, pos: Vector2, area: Rect2, origin: Vector2, factor: float
	) -> void:
		var color := Color.hex((sparks.color << 8) | 255)
		for particle: Array in sparks.particles:
			var point := pos + Vector2(int(particle[0]) >> 10, int(particle[1]) >> 10)
			var shape := (
				Rect2(origin + point * factor, Vector2.ONE * int(particle[4]) * factor)
				. intersection(area)
			)
			if shape.has_area():
				draw_rect(shape, color)

	func _draw_clipped(texture: Texture2D, destination: Rect2, clip: Rect2) -> void:
		if texture == null:
			return
		var visible_rect: Rect2 = destination.intersection(clip)
		if not visible_rect.has_area():
			return
		var ratio: Vector2 = texture.get_size() / destination.size
		var src := Rect2(
			(visible_rect.position - destination.position) * ratio, visible_rect.size * ratio
		)
		draw_texture_rect_region(texture, visible_rect, src)

	func _texture(path: String) -> Texture2D:
		if not _textures.has(path):
			_textures[path] = load(path)
		return _textures[path]
