# 像素战棋 UI 设计系统与共享原语单元测试（覆盖全部 game/ui/ 核心模块）。
extends SceneTree

const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const SafeViewportBox = preload("res://ui/layout/safe_viewport_box.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSoftkeyBar = preload("res://ui/primitives/pixel_softkey_bar.gd")
const PixelTabStrip = preload("res://ui/primitives/pixel_tab_strip.gd")
const PixelStepper = preload("res://ui/primitives/pixel_stepper.gd")
const PixelHpBar = preload("res://ui/primitives/pixel_hp_bar.gd")
const PixelConfirmModal = preload("res://ui/primitives/pixel_confirm_modal.gd")
const PhaseBanner = preload("res://ui/feedback/phase_banner.gd")
const FloatingNumber = preload("res://ui/feedback/floating_number.gd")
const MessagePanel = preload("res://ui/message_panel.gd")
const PrologueView = preload("res://ui/prologue_view.gd")
const CombatHud = preload("res://ui/combat_hud.gd")
const ItemDetails = preload("res://ui/item_details.gd")
const ExchangeScreen = preload("res://ui/exchange_screen.gd")
const Harness = preload("res://tests/support/test_harness.gd")


func _initialize() -> void:
	var t: RefCounted = Harness.new()
	var opened: Dictionary = t.open_chapter_battle("m0")
	t.expect_ok(opened, "加载 m0 内容用于 UI 资产绑定")
	var content: Dictionary = opened["content"]
	_test_tokens_assets_and_theme(t, content)
	_test_primitives_and_shared_components(t, content, opened["battle"])
	quit(t.finish("ui design system"))


func _test_tokens_assets_and_theme(t: RefCounted, content: Dictionary) -> void:
	# 字阶单调递增契约
	var title_sz: int = PixelTokens.font_size("title", 3)
	var heading_sz: int = PixelTokens.font_size("heading", 3)
	var body_sz: int = PixelTokens.font_size("body", 3)
	var label_sz: int = PixelTokens.font_size("label", 3)
	var caption_sz: int = PixelTokens.font_size("caption", 3)
	t.expect(
		(
			title_sz > heading_sz
			and heading_sz > body_sz
			and body_sz >= label_sz
			and label_sz > caption_sz
		),
		"字阶层次满足 title > heading > body >= label > caption"
	)
	t.expect(PixelTokens.MIN_TOUCH_PX >= 44.0, "触控最小热区达标 (>= 44px)")

	# 共享资产缓存
	var assets: RefCounted = UiAssets.new()
	assets.bind_content(content)
	var icon_a: Texture2D = assets.item_icon(1)
	var icon_b: Texture2D = assets.item_icon(1)
	t.expect(icon_a != null and icon_a == icon_b, "UiAssets.item_icon 返回非空且命中进程缓存")

	# 中文避头标点折行与零 GPU 回读图标裁剪
	var wrapped: PackedStringArray = PixelTheme.wrap_text(
		"这是一段很长的王国战棋对话内容，用来验证中文行首避头标点禁则！", 140.0, 18
	)
	t.expect(wrapped.size() >= 2, "长中文文本按像素宽度正确折行")
	for line: String in wrapped:
		t.expect(
			not line.begins_with("，") and not line.begins_with("！") and not line.begins_with("。"),
			"行首不出现禁则标点: " + line
		)
	var cropped: Texture2D = PixelTheme.sprite_icon(icon_a)
	t.expect(cropped != null, "PixelTheme.sprite_icon 裁剪返回有效纹理")
	var theme_a: Theme = PixelTheme.new().create(content["interface"], "", 3)
	var theme_b: Theme = PixelTheme.new().create(content["interface"], "", 3)
	t.expect(theme_a == theme_b, "同 px_scale 命中静态 Theme 缓存")


func _test_primitives_and_shared_components(
	t: RefCounted, content: Dictionary, battle: RefCounted
) -> void:
	var assets: RefCounted = UiAssets.new()
	assets.bind_content(content)
	var area := Rect2(0, 0, 540, 960)

	var safe_box: Control = SafeViewportBox.new()
	safe_box.set_safe_area(Rect2(16, 48, 508, 864))
	t.expect_eq(safe_box.effective_safe_area(), Rect2(16, 48, 508, 864), "SafeViewportBox 生效")
	safe_box.free()

	var surface: Control = PixelSurface.new()
	surface.bind_assets(assets)
	surface.set_variant("parchment")
	t.expect(surface.content_rect().size.x >= 0.0, "PixelSurface 正常计算内容区")
	surface.free()

	var row_a: BaseButton = PixelRowButton.new()
	var row_b: BaseButton = PixelRowButton.new()
	row_a.configure("铁剑", "30/30", assets.item_icon(1), true)
	row_b.configure("药草", "3/3", null, false)
	t.expect(NavigableView.is_navigable(row_a), "启用态 PixelRowButton 可导航")
	t.expect(not NavigableView.is_navigable(row_b), "禁用态 PixelRowButton 不可导航")
	row_a.free()
	row_b.free()

	var softkeys: Control = PixelSoftkeyBar.new()
	softkeys.configure_primary("确认", true)
	softkeys.configure_back("返回", true)
	t.expect(softkeys.buttons().size() >= 2, "PixelSoftkeyBar 维护主按钮与返回按钮")
	softkeys.free()

	var tabs: Control = PixelTabStrip.new()
	tabs.set_pages(["常规", "辅助"], 0)
	tabs.step_page(1)
	for scale: int in [1, 2, 3]:
		var heading_sz: int = PixelTokens.font_size("heading", scale)
		var min_no_overlap: float = (
			float(2 * scale) + PixelTabStrip.FONT.get_height(heading_sz) + float(8 * scale)
		)
		t.expect(
			PixelTabStrip.preferred_height(scale) >= min_no_overlap,
			"PixelTabStrip 在 %dx 倍率下为标题与页签圆点预留不重叠高度" % scale
		)
	tabs.free()

	var stepper: Control = PixelStepper.new()
	stepper.set_options(["项A", "项B"], 0)
	stepper.step(1)
	stepper.free()

	var hp_bar: Control = PixelHpBar.new()
	hp_bar.set_hp(12, 24, false)
	hp_bar.set_heal_preview(20)
	hp_bar.free()

	var modal: Control = PixelConfirmModal.new()
	modal.bind_assets(assets)
	modal.set_safe_area(area)
	modal.present("确认覆盖记录吗？", "确认", "覆盖", "取消", true)
	t.expect(modal.visible, "PixelConfirmModal 弹出可见")
	modal.cancel()
	t.expect(not modal.visible, "取消后关闭确认弹窗")
	modal.free()

	var banner: Control = PhaseBanner.new()
	banner.bind_assets(assets)
	banner.set_safe_area(area)
	banner.present_phase(0, 1)
	t.expect(banner.visible, "PhaseBanner 呈现我方回合横幅")
	banner.skip()
	banner.free()

	var floater: Control = FloatingNumber.new()
	floater.spawn_damage(18, Vector2(200, 300), true)
	t.expect(floater.is_active(), "FloatingNumber 生成暴击飘字")
	floater.clear()
	floater.free()

	var panel: Control = MessagePanel.new()
	panel.setup(content)
	panel.set_content_area(area)
	panel.present_notice("测试通知文本", "系统提示")
	t.expect(panel.visible, "MessagePanel 显示通知")
	panel.free()

	var prologue: Control = PrologueView.new()
	prologue.setup(content)
	prologue.set_safe_area(area)
	prologue.present("第一行序章\n第二行序章")
	t.expect(prologue.visible, "PrologueView 呈现序章")
	prologue.skip()
	prologue.free()

	var hud: Control = CombatHud.new()
	hud.setup(content)
	hud.set_safe_area(area)
	hud.free()

	var details: Control = ItemDetails.new()
	details.setup(content)
	details.present({"templateId": 1, "durability": 30})
	t.expect(details.visible, "ItemDetails 渲染武器详情")
	details.free()

	var exchange: Control = ExchangeScreen.new()
	exchange.setup(content)
	exchange.present(battle.unit(0), battle.unit(9))
	t.expect(exchange.visible, "共享 ExchangeScreen 呈现双栏交换界面")
	exchange.free()
	assets.clear_cache()
	PixelTheme.clear_caches()
