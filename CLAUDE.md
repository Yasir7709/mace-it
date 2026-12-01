# Mace it AI Offline — rules for every task

Native iOS app (Swift 5 language mode, SwiftUI, iOS 18). Built ONLY through GitHub Actions
with **Xcode 16.4** (see `.github/workflows/build-ios.yml`) from `project.yml` (XcodeGen).
The owner has no Mac: code must compile on the first try.

## Design system (must always be followed)

- **Dark theme only.** Near-black background (`Theme.background`, subtle vertical
  gradients are fine). Surfaces are dark glass: `.ultraThinMaterial` or a dark fill
  (`Theme.surface`), a 1pt white border at ~8–15 % opacity (`Theme.border`), corner
  radius 16–24pt, soft shadows.
- **Accent = the cyan→purple gradient** `Theme.accentGradient` (same as the selected
  Simple/Advanced pill). Never use default iOS blue: no `.blue`, no default
  `.accentColor`, no system-blue checkmarks, icons or buttons. `Theme.accent` (violet) is
  only for small tints (toggles, sliders, progress).
- **Icons:** SF Symbols in white or light gray; the gradient only for the selected /
  active state.
- **Text:** white = primary, gray (`Theme.textSecondary` / `Theme.textTertiary`) =
  secondary. Red (`Theme.danger`) only for destructive actions.
- **Never use system UI for user-facing menus or dialogs:** no `.confirmationDialog`,
  `.actionSheet`, `.alert`, default `Menu`, default `Picker` / segmented pickers or
  `Form` styling. Use the themed components in `UI/ThemedComponents.swift`:
  - `ThemedMenu` (glass popover menu: icon + title + optional subtitle, gradient
    checkmark for the selected row, red destructive rows)
  - `.themedConfirm(...)` (small glass popup with title, message and two pill buttons),
    `.themedPrompt(...)` (same with a text field), `.themedNotice(...)` (one OK button)
  - `ThemedSheet` (bottom sheet: grabber, glass background, title + close button)
  - `ThemedPillButton`, `ThemedChip`, `ThemedSegmented`, `ThemedToggleRow`,
    `ThemedTextField`, `ThemedStepper`
  - System long-press `.contextMenu` is allowed (iOS-native gesture) but must stay
    monochrome: apply `.tint(Color.primary)` and only plain Buttons (no submenus).
- **Menus (every menu and chip popup):** build them with `ThemedMenu` (rows) or
  `ThemedPopover` (custom content, e.g. the Images and LoRA popups), never a raw `.popover`
  with a fixed size. Rules, all handled by `ThemedPopover`:
  - Opening a menu first closes the keyboard, then shows the menu; closing it never
    reopens the keyboard.
  - Height = its content, never extra empty space. Max height = the space between the top
    bar and the button (minus 12pt), or below it when there's more room there. Taller
    content scrolls inside, with the selected row scrolled into view. Never cut off and
    never under the top bar, tab bar, keyboard or home indicator.
  - Compact metrics: rows ~44pt, title 16pt semibold, subtitle 13pt grey (one line), icon
    18pt, section header 12pt uppercase grey (`ThemedMenuHeader`), 12pt inner padding,
    corner radius 18pt (`Theme.radiusMenu`), width ~280pt (or the button's width if
    larger, max 340pt). Dark glass, 1pt border, gradient checkmark.
  - Opens above its button with a small arrow pointing at it, kept fully on screen.
  - A few small choices (e.g. 1–4) are one row of pills (selected = gradient), not tall
    rows.
- **Horizontal card rows:** use `PeekingCardRow`: cards narrow enough that the next
  one peeks in (~1/3 visible), a soft fade on the side that has more cards, small page
  dots under the row, and the selected card scrolled into view on open. Selection glow and
  border follow the card's rounded corners (no square backgrounds).
- **Buttons:** pill-shaped, dark glass with white text. Primary = white pill with black
  text, or a gradient pill.
- **Animations:** spring scale + fade for popovers, popups and sheets. Light haptics
  (`Haptics.light()`) on important actions.

## Code rules

- Keep views small: split every card, row, pill and panel into its own `struct` with
  explicit types (closure parameters typed, e.g. `{ (item: GalleryItem) in … }`).
  Xcode 16.4's type checker gives up on long view bodies.
- Swift 5 language mode; `@MainActor` stores; no Swift 6.2-only features.
- Pinned packages in `project.yml` must stay compatible with Xcode 16.4.

## Before finishing any UI task

Check every new or changed screen, menu, popup and button against the design system
above (search for `Menu {`, `Picker(`, `.confirmationDialog`, `.alert(`, `.actionSheet`,
`.blue`, `.accentColor`).
