---
name: "Emblem Rekindled"
description: "Portrait-mobile pixel SRPG UI specification for Godot 4."
colors:
  slate-deep: "#0c1420"
  slate-header: "#0f1c2e"
  slate-surface: "#162336"
  slate-elevated: "#21344d"
  row-hover: "#314d6e"
  row-selected: "#3b5c82"
  row-pressed: "#132030"
  row-locked: "#6b4c1f"
  border-outer: "#0a0f18"
  border-metal: "#6e849e"
  border-highlight: "#c8d7e8"
  royal-gold: "#d8b25c"
  text-primary: "#f6f4ee"
  text-secondary: "#b8c8dc"
  text-muted: "#8799b0"
  text-dark: "#241b15"
  text-gold: "#f3d26b"
  text-focus: "#fff5b8"
  text-positive: "#8be28b"
  text-warning: "#f5b855"
  text-danger: "#ff8a80"
  faction-player: "#3b82f6"
  faction-ally: "#2ea86f"
  faction-enemy: "#d94c4c"
  hp-high: "#48c774"
  hp-mid: "#f0b429"
  hp-low: "#e5484d"
  hp-track: "#101a28"
  parchment-top: "#e8d9c0"
  parchment-bottom: "#cdb796"
typography:
  title:
    fontFamily: "Zpix, Noto Sans SC, sans-serif"
    fontSize: "24px"
    fontWeight: 400
    lineHeight: 1.25
  heading:
    fontFamily: "Zpix, Noto Sans SC, sans-serif"
    fontSize: "20px"
    fontWeight: 400
    lineHeight: 1.3
  body:
    fontFamily: "Zpix, Noto Sans SC, sans-serif"
    fontSize: "17px"
    fontWeight: 400
    lineHeight: 1.35
  label:
    fontFamily: "Zpix, Noto Sans SC, sans-serif"
    fontSize: "15px"
    fontWeight: 400
    lineHeight: 1.35
  caption:
    fontFamily: "Zpix, Noto Sans SC, sans-serif"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.3
rounded:
  none: "0px"
spacing:
  xs: "2px"
  sm: "4px"
  md: "8px"
  lg: "12px"
  panel-x: "16px"
  panel-y: "14px"
  touch-min: "48px"
components:
  surface-window:
    backgroundColor: "{colors.slate-surface}"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.none}"
    padding: "14px 16px"
  row-button:
    backgroundColor: "{colors.slate-surface}"
    textColor: "{colors.text-primary}"
    typography: "{typography.body}"
    rounded: "{rounded.none}"
    height: "52px"
    padding: "0 12px"
  row-button-selected:
    backgroundColor: "{colors.row-selected}"
    textColor: "{colors.text-focus}"
    typography: "{typography.body}"
    rounded: "{rounded.none}"
    height: "52px"
    padding: "0 12px"
  hud-bar:
    backgroundColor: "{colors.slate-header}"
    textColor: "{colors.text-primary}"
    typography: "{typography.body}"
    rounded: "{rounded.none}"
    height: "52px"
    padding: "0 12px"
  danger-toggle:
    backgroundColor: "{colors.slate-elevated}"
    textColor: "{colors.text-secondary}"
    typography: "{typography.body}"
    rounded: "{rounded.none}"
    height: "40px"
    padding: "0 12px"
  danger-toggle-active:
    backgroundColor: "{colors.faction-enemy}"
    textColor: "{colors.text-focus}"
    typography: "{typography.body}"
    rounded: "{rounded.none}"
    height: "40px"
    padding: "0 12px"
---

# Design System: Emblem Rekindled

Single-source UI specification for Godot 4 (`game/ui/pixel_tokens.gd`, `game/ui/primitives/`). Frontmatter tokens are normative.

## Overview

**North Star: Slate War Table.** The tactical tilemap holds visual focus; UI chrome recedes into cool dark slate (`slate-deep` through `slate-elevated`) with crisp 1px metal hairlines. All screens target portrait touch smartphones first while preserving desktop keyboard and mouse controls.

- **Luminance ladder:** `slate-deep` (`#0c1420`) < `slate-header` (`#0f1c2e`) < `slate-surface` (`#162336`) < `slate-elevated` (`#21344d`) < `row-selected` (`#3b5c82`). Interactive rows stay brighter than their enclosing surface.
- **Sharp pixel geometry:** `0px` corner radius (`anti_aliasing = false` on `StyleBoxFlat`), 2px double-hairline frames (`1px border-outer` + `1px border-metal`), no protruding corner ornaments.
- **Touch floor:** `>= 48px` minimum hitboxes, `>= 52px` list rows and softkey bars, `>= 72×72px` party avatar selectors.

## Colors

Import every color from `PixelTokens` (`game/ui/pixel_tokens.gd`); hardcoding `Color("#...")` outside `pixel_tokens.gd` violates `ARCH-06`.

- **Surface roles:** `slate-deep` for full-screen backdrops and recessed wells; `slate-header` for docked HUD bars and detail footers; `slate-surface` for floating panels and drawers; `slate-elevated` for inactive pills and stepper wells.
- **Rationed gold (`royal-gold` / `text-gold`):** Reserve gold exclusively for three signals: the 3px left focus bar on active rows, section titles/currency/equipped badges, and the all-units-acted turn-end prompt. Use `border-metal` for structural borders and `faction-enemy` (2px top line) when inspecting enemy units.
- **Text hierarchy:** Pair `text-secondary` for field labels with `text-primary` (or `text-positive` / `text-danger` for deltas and toggles) for values. Use `text-focus` on selected rows and forecast HP readouts; use `text-dark` on `parchment-top`/`parchment-bottom` narration panels.
- **Factions & HP:** `faction-player`, `faction-ally`, `faction-enemy` for 3px left accent stripes; `hp-high`, `hp-mid`, `hp-low` on `hp-track` for `PixelHpBar`.

## Typography

Use `PixelTokens.font_size(role, px_scale)` (`Zpix` with `Noto Sans SC` fallback). Floors guarantee mobile legibility at `px_scale == 1`:

| Role | Formula | Floor | Usage |
| --- | --- | --- | --- |
| `title` | `max(24, 15 * u)` | `24px` | Chapter / full-screen titles |
| `heading` | `max(20, 13 * u)` | `20px` | Panel headers, drawer titles, location names |
| `body` / `number` | `max(17, 11 * u)` | `17px` | List rows, dialogue text, weapon names, combat stats |
| `label` | `max(15, 10 * u)` | `15px` | Stat labels, row hints, compact badges |
| `caption` | `max(14, 9 * u)` | `14px` | Secondary item metadata, slot tags |

## Layout

- **Portrait safe canvas:** Constrain overlays to `width = min(safe.x, safe.y * 0.75)` inside `DisplayServer.get_display_safe_area()` via `SafeViewportBox`.
- **Battlefield frame:** Top `BattleStatusBar` (`52–68px`) holds turn/readiness on the left and a flat `设置` + gear icon button on the right; bottom `MapHud` (`>= 52px`) holds unit/terrain info on the left and the `警戒区` toggle (`88–112 × 36–44px`) on the right.
- **PanelContainer padding (Godot 4 invariant):** `PanelContainer` insets all direct children by its `panel` StyleBox margin, including a child `PixelSurface`. Set `panel` to `PixelTheme.empty_box(0.0, 0.0)` so `PixelSurface` fills 100% of the outer rect, and wrap inner content in a `MarginContainer` (`12–16px` horizontal, `10–14px` vertical).
- **Dynamic height measurement (Godot 4 invariant):** Auto-wrapped `Label` nodes report stale minimum heights on the first layout frame. Size dynamic dialogs (`GameMenu`, `CommanderScreen`) by measuring visible children explicitly with `PixelTheme.FONT.get_multiline_string_size(...)` for labels and `get_combined_minimum_size().y` for controls.
- **Spacing & separation:** `6–8px` between menu rows, `>= 16px` between confirm/cancel buttons in `PixelConfirmModal`, `12px` between party avatar buttons.

## Elevation & Depth

Use flat tonal steps and 1px hairlines:

- **Layer 0:** Battlefield tilemap or `slate-deep`.
- **Layer 1:** Docked `slate-header` bars with a 1px `border-metal` (or 2px `faction-enemy`) edge.
- **Layer 2:** Floating `slate-surface` menus/drawers over `BG_SCRIM` with a 2px hard pixel offset shadow (`PANEL_SHADOW`).
- **Layer 3:** Single centered `PixelConfirmModal` over full-screen scrim.

Separate sub-sections inside a screen with `slate-header`/`slate-deep` background bands or 1px `border-metal` hairlines rather than nesting bordered `PixelSurface` frames.

## Shapes

- **Frames:** `PixelSurface.BORDER_LAYERS = 2` (`1px border-outer` + `1px border-metal`), `0px` radius, `show_corners = false` by default.
- **Vector icons:** Author modern HUD icons (e.g. `game/ui/icons/settings.svg`) as `96×96` SVGs, render with `TEXTURE_FILTER_LINEAR_WITH_MIPMAPS`, and when paired with `Button.text` set `expand_icon = false` + `icon_max_width` so Godot 4 keeps the icon visible alongside text.

## Components

- **`PixelSurface` (`game/ui/primitives/pixel_surface.gd`):** 6 variants (`window`, `card`, `header`, `inset`, `parchment`, `danger`), 8-step vertical gradient, 2px border.
- **`PixelRowButton` (`game/ui/primitives/pixel_row_button.gd`):** `>= 52px` tall, borderless when idle, fixed `left_x` (zero horizontal jitter on focus). Selected state paints `row-selected` + 3px left `royal-gold` stripe + `text-focus`. Supports left icon, left title, and right semantic value (`开`/`关`, durability, price).
- **`PixelStepper` (`game/ui/primitives/pixel_stepper.gd`):** Left/right arrows flanking a flat `slate-deep` value well; 1px `royal-gold` border only when focused.
- **`PixelConfirmModal` (`game/ui/primitives/pixel_confirm_modal.gd`):** Centered dialog with `>= 16px` button gap; `danger = true` focuses `取消` by default.
- **`CombatHud` (`game/ui/combat_hud.gd`):** Map pre-combat forecast uses `slate-header` top/bottom bars positioned above the bottom softkey bar via `bottom_inset`; row 1 shows weapon icon/name/advantage/`×2` + current `HP`, row 2 shows 3-column `威力`/`命中`/`必杀`. Hide `MapHud` while forecast is active.
- **`MessagePanel` & `CutscenePlayer` (`game/ui/message_panel.gd`, `game/features/dialogue/cutscene_player.gd`):** `50 * factor` portrait tucked flush inside `56 * factor` slate bar with 2px faction stripe; mathematically centered notice banner; top-left `记录` and one-tap top-right `跳过` (`>= 92×52px`); omit bottom softkey bar during dialogue/notice/choices.
- **`CommanderScreen` (`game/features/menus/commander_screen.gd`):** Bottom drawer sized to measured header + 3 stepper rows + full-width `完成`/`开始战斗` button; changes apply in real time, tapping above the drawer dismisses in battle.
- **Navigation & Input:** Support Android edge-swipe back (`NOTIFICATION_WM_GO_BACK_REQUEST`) and PC Esc/right-click across all overlays. Require explicit click/tap (never hover/`focus_entered`) to switch world party avatars (`FOCUS_NONE`) or trigger destructive actions. Use one-tap direct actions where reversible (save card click, single-weapon attack auto-skip to forecast, cutscene `跳过`).

## Verification Bar

Before finishing any UI edit, confirm every item holds:
1. Zero hardcoded `Color("#...")` outside `pixel_tokens.gd` and zero `StyleBoxEmpty.new()` outside `pixel_theme.gd` (`ARCH-06`).
2. Every modified `PanelContainer` with a `PixelSurface` child uses `MarginContainer` for inner padding (`10–16px`).
3. Every interactive control meets `>= 48px` touch height (`>= 52px` for list rows) and passes `uv run gdlint` (`<= 800` lines, `<= 100` chars/line).
4. Targeted headless tests (`test_ui_design_system.gd` and affected feature tests with `HOME=/tmp/emblem_test_home`) pass with zero warnings.
