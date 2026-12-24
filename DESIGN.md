# Vaulty design system: "Liquid Glass"

Soft, bright and a little playful, in the spirit of Apple's Liquid Glass (iOS 26). This file is the source of
truth for UI decisions. The tokens live in `lib/theme/app_theme.dart`, the glass pieces in
`lib/widgets/glass.dart`, the icons in `lib/widgets/glyphs.dart`, and the components in
`lib/widgets/common.dart`.

## Why this direction (Dec 2026)

- **Glass is the platform's language now.** iOS 26 and the apps built for it draw controls as translucent
  layers floating over content: rounded capsules, a bright rim, a soft shadow and colour showing through.
  Gen Z reads that as current, and paper-and-ink as last year's.
- **Colour without noise.** A few faint colour glows sit behind every page, and the glass cards pick them up.
  They stay soft on purpose. Tried on a phone, stronger glows were tiring to look at (and cost text contrast)
  and weaker ones made the app dull; the current values sit between the two.
- **Bold, tight sans headlines** (Instrument Sans 700 with negative tracking) carry the brand voice that the
  serif used to.
- **Privacy you can see.** Values hide behind a fixed **••••** and a closed eye, never a blur, so nothing about a
  value (not even its length) shows until you choose to look.

Vo, the mascot, is still reserved for emotional moments: onboarding, empty states and the lock screen.

## Rules

1. **No emoji in the UI.** Use Vaulty Glyphs (`VIcon(G.x)`). User content can still contain emoji.
2. **Every page sits on the glass backdrop.** `GlassBackdrop` (the theme's page transition adds it to every
   route, so scaffolds stay transparent) paints `bg` plus four soft radial orbs. Overlays outside the
   navigator, like the lock screen, wrap themselves in it.
3. **Surfaces are glass.** Cards, chips, outline buttons and icon buttons use `glassDecoration` /
   `glassCircle`: a white gradient, a bright 1px rim and a soft tinted shadow. Don't add solid white cards.
4. **One hero per screen.** `heroDecoration` (ink glass in light, indigo glass in dark) is for the Up next card
   and a memory's countdown. Text on it is white; status colours on it use `kHeroAlert` / `kHeroSoon`, and only
   for big numerals, icons and bars.
5. **Real blur only where content scrolls under.** `FrostedGlass` (a `BackdropFilter`) is for the floating tab
   bar. Cards fake the glass with gradients so long lists stay smooth.
6. **Hide values, don't blur them.** `MaskedValue` shows **••••** plus a closed eye. Secrets (`isSensitive`)
   stay masked until Face ID or a fingerprint; the home screen's eye (`EyeToggle`, saved as
   `AppSettings.hideValues`) masks everything else on the cards, and a tap on a value peeks without a
   prompt.
7. **Colour means something.** Countdowns are neutral ink until they need you: amber when soon, red when
   urgent or overdue.
8. **Lime is rare.** Use it for the Up next numeral, the streak flame, toast icons and the "after" checks. Only on dark
   surfaces: `onInkAccent` picks violet where the dark theme's toast is light.
   Never use it for text on a light background.
9. **Brand violet marks exactly one word per headline** ("Good morning, **Sam.**").
10. **Copyable data is mono** (DM Mono): codes, sizes, prices, passwords.
11. **Don't put an icon in a box by default.** Show a category as a coloured glyph plus a small-caps label
    (`CategoryLabel`).

## Type

| Role | Face | Size / weight | Used for |
|---|---|---|---|
| display | Instrument Sans 700, −1.5 tracking | 40, tight leading | Screen heroes, greetings |
| headline | Instrument Sans 700, −0.9 tracking | 26–32 | Detail titles, sheet titles, questions |
| numeral | Instrument Sans 700, −4.5% tracking | 28–96 | Countdowns, stats, date blocks |
| accent | Instrument Sans 700, brand | inherits | The one emphasised word |
| title | Instrument Sans 700, −0.5 tracking | 20 | Section headers |
| item | Instrument Sans 600 | 15.5 | Row and card titles |
| body / bodySoft | Instrument Sans 400 | 15 / 14.5 | Paragraphs |
| caption | Instrument Sans 400 | 12.5 | Meta lines |
| eyebrow | Instrument Sans 700, caps, +0.9 tracking | 11 | Labels above content |
| mono | DM Mono 500 | 11–26 | Data |

## Colour (light / dark)

| Token | Light | Dark | Use |
|---|---|---|---|
| bg | `#F1EEFF` | `#09080F` | Backdrop under the orbs |
| surface | `#FFFFFF` | `#17161F` | Solid fallbacks (menus, dialogs) |
| sunken | `#ECE9F8` | `#1F1D29` | Tracks, neutral tags |
| line | `#DCD7EC` | `#2E2B3A` | Hairlines |
| ink / inkSoft / inkFaint | `#151419` / `#45424D` / `#56525E` | `#F3F1EC` / `#BDB9C6` / `#A9A5B3` | Text and primary UI |
| brand | `#5039E0` | `#A99DFF` | Accent word, links, active tab |
| brandDeep | `#5039E0` | `#6450DD` | Filled violet under white: switch track (on), add button |
| acid | `#D4F54A` | `#D4F54A` | Lime accent (see rule 8) |
| danger / warn / ok | `#B5222C` / `#86510A` / `#216B49` | brighter equivalents | Status only |
| ochre / rose / teal / slate | `#805310` / `#AC2B51` / `#146A63` / `#505868` | brighter equivalents | Category glyph colours |
| glassTop / Mid / Bottom, glassRim | white at 72 / 40 / 52%, rim 78% | white at 18 / 6 / 11%, rim 20% | Glass surfaces |
| orbLilac / Lime / Sky / Pink | 22 / 21 / 17 / 24% | 24 / 10 / 13 / 23% | Backdrop glows |

Every text colour is at least 4.5:1 (WCAG AA) on bg, surface, sunken, the glass cards and the brightest point
of each orb, in both themes, and status colours also meet it on their soft fills. inkFaint is the floor: use
it for eyebrows, hints and tertiary icons, never for anything lighter. The orbs are kept faint partly so this
holds. If you retune a text token or an orb, re-run the contrast check before merging.

## Spacing, shape and motion

- Spacing scale is 4, 8, 12, 16, 24, 32. Page gutter is 20.
- Layouts are drawn for phone widths: one column. On anything wider (Android tablets, unfolded foldables,
  ChromeOS, a wide split-screen window) the page column stays centred and at most 600 wide (`Space.column`),
  while the backdrop, app bars and scrolling still run edge to edge. Scroll views add `context.pageInsets` to their
  padding (`PageScrollView` for sliver pages), so a thumb on the edge of a tablet still scrolls. Fixed layouts and
  pinned bars pad by it too. Bottom sheets, snackbars and the nav capsule keep to the same column.
- Phones stay in portrait. Screens 600dp or more on their shortest side turn freely: Android 16 ignores the
  portrait lock there for apps targeting SDK 36, and SDK 37 removes the opt-out. Check new screens in landscape
  on a tablet and an unfolded foldable.
- iOS ships iPhone-only, so iPads run the app in iPhone compatibility mode. Before adding the iPad family back,
  give the iOS-only pieces (flow sheets, wheel panels) the same column and support every orientation on iPad,
  because a build that ships with iPad support can't drop it in a later update.
- Radii are 12, 16, 22 and 28; the hero card is 32. Buttons, chips, tabs and the tab bar are full pills.
- Press feedback is a 0.97 scale plus a selection haptic (on iOS, plain taps stay silent and list rows shade
  instead; see [iOS and Android](#ios-and-android)). Springs use `easeOutBack` on **scale only**, never on
  size, because overshooting a size produces negative constraints.
- The floating frosted-glass tab bar, with a white lens under the active tab and a round violet **+** beside
  it, is the signature element.
- **Launch:** the native splash shows Vo centred on `bg`, and `SplashIntro` continues from that exact frame.
  It is the app's one choreographed delight moment, so keep it under 2 s and skippable.

## Vaulty Glyphs

The icons sit on a 24-unit grid with a 1.7 stroke and rounded caps and joins. A filled dot is the only fill
allowed. To add one, add a value to `G` and a `case` in `_GlyphPainter`, then render it on the glyph sheet
next to its neighbours to check its weight.

## Components (`lib/widgets/common.dart`)

`VButton` (ink / brand / outline / ghost / danger) · `VIconButton` · `VCard` · `Hairline` · `Eyebrow` ·
`SectionHeader` · `CountdownTag` · `CategoryLabel` · `Monogram` · `UnderlineTabs` (glass pill filters) · `VChip` ·
`ListGroup` / `ListRow` · `EmptyState` · `Spinner` · `toaster` / `showToast` · `confirmDialog` · `Wordmark`

The website's own pages follow this file too: `site/assets/site.css` copies the tokens and glass recipes, and
`tool/site_glyphs.dart` draws the glyphs it uses as SVG (see WEB.md). Keep them in step when a token or glyph changes.

Glass pieces live in `lib/widgets/glass.dart`: `GlassBackdrop`, `FrostedGlass`, `glassDecoration`, `glassCircle`,
`heroDecoration`, `lensDecoration`, `EyeToggle` and `MaskedValue`.

People live in `lib/widgets/person_widgets.dart`: `PersonAvatar` (their photo in a circle, or the `Monogram` when
they have none; use it wherever a person shows), `NewPersonBubble` (the glass **+** that starts the People row, like a
highlights row) and `PersonSheet` (name, photo and groups, to add or edit someone). A person's page offers the kinds of thing
to add as chips under their name, and the same list behind its bottom button.

PDFs show as `PdfTile` (`lib/widgets/pdf_tile.dart`): the `file` glyph and the name on a sunken tile, next to an item's
photos, never a preview of a page. They open in `PdfView` (`lib/widgets/pdf_view.dart`), a pushed page in the app and a
dialog on the website. It says what's wrong with `PdfNotice`, and asks for a PDF's own password in place of the pages.

Groups of people (Family, Work, Friends, or anything someone makes) live in `lib/widgets/group_widgets.dart`.
`GroupChips` sits above Coming up and People on the home screen, and under the Radar's title: All, then each group as
the same glass pill filters as `UnderlineTabs`, then an Edit pill that opens `GroupsSheet` (add, rename, delete).
Picking one narrows the People row, Up next, Coming up and the Radar to that group's people; the Memory bank keeps its
own filters. Nothing shows until there's a group. `GroupPicker` is the row of chips to tick in the person sheet and on a
person's page, where their groups sit as chips under their name. Before anyone has a group, it offers Family, Work and
Friends as suggestions; none exists until it's picked. How groups are stored is in `lib/models/people_groups.dart`.

Memory UI lives in `lib/widgets/memory_cards.dart`: `HeroCard`, `DateBlock`, `MemoryRow`, `MemoryList`,
`FactCard` and `MemoryGrid`.

Events from the phone's calendar use `CalendarEventList` (`lib/widgets/calendar_events.dart`). They share the memory
row's shape but stay neutral ink with a plain "Today" or weekday, since only the vault's own dates count down.

## iOS and Android

The brand layer is the same on both: type, colour, glyphs, Vo, the capsule nav, pill buttons and hairline
cards. The **system pieces** take each platform's own form, the way a native app's would, and they're set in
the system font (SF on iOS). iOS components pick up brand violet as their tint.

| Piece | Android | iOS |
|---|---|---|
| Confirmations | Material dialog, pill buttons | Alert, Cancel on the left (bold when the other choice destroys data) |
| Rename, edit name | Bottom sheet with a field | Alert with a text field, like renaming an album in Photos |
| "More" (…) | Sheet of rows | Pull-down menu anchored to the button |
| Photo source | Sheet of rows | Action sheet with Cancel |
| Reminder buttons | Actions under the notification | Shown when the notification is held or pulled down |
| Date and time | Material calendar and clock | Wheels in a panel with Cancel and Done |
| Capture, scan, edit | Pushed page | Sheet that stacks the page behind it as a card; swipe down to close, held while there are unsaved changes |
| Short tasks (reminders, renew, tags, passphrase) | Bottom sheet | Bottom sheet with the iOS grabber and dim, over everything |
| Toasts | Snackbar above the nav | Capsule that drops in from the top; swipe it up |
| Radar row swipes | Swipe to renew or archive | Swipe actions: partway reveals a button, all the way fires it |
| Switches, spinners, theme picker | Material | Native switch, activity indicator, sliding segmented control |
| List rows | Shrink slightly on press | Shade while pressed, like a table cell |
| Page bars | Plain | Hairline once content scrolls under; the large title moves into the bar when it scrolls away |
| Tabs | Header scrolls away | Frosted bar with an inline title under the status bar once the header scrolls away |
| Haptics | Selection tick on every tap; medium/heavy impacts | Ticks only on selection controls; success/error notification haptics |
| Unlock wording | Fingerprint or PIN | Face ID, Touch ID or passcode, whichever the phone has |

Both: tapping the status bar (iOS) or the open tab again scrolls back to the top, and the status bar follows the
app's theme rather than the system's. iOS also gets scroll indicators, and photos can be dragged away to close.

When building UI, use the helpers rather than the Material calls, so both platforms stay right:

- `context.isCupertino` (`lib/theme/app_theme.dart`) for the rare platform branch.
- `lib/widgets/adaptive.dart`: `showVSheet`, `pickDate`, `pickTime`, `showTextAlert`, `showActionSheet`,
  `MenuButton`, and `Haptics.success()` / `Haptics.error()`.
- `lib/widgets/flow_sheet.dart`: open a task with `presentFlow`, leave it with `closeFlow` (never
  `Navigator.pop`, which would close only the current step on iOS), and wrap editors in `DismissGuard`.
- `lib/widgets/nav_bar.dart`: `vAppBar` for pushed pages (pass `largeTitle` when the page opens with a large
  title) and `ScrollEdgeBar` for tabs.
- `lib/widgets/swipe_actions.dart`: iOS row swipe actions.
- `Pressable(highlight: true)` for list rows, `showToast` with a `ToastAction` for Undo.

## Sources

- [Tubik Studio: UI design trends 2026](https://tubikstudio.com/blog/ui-design-trends-2026/)
- [Made Good Designs: font trends 2026](https://madegooddesigns.com/font-trends-2026/)
- [Untitled UI: best free fonts for UI](https://www.untitledui.com/blog/best-free-fonts)
- [925 Studios: AI slop design tells](https://www.925studios.co/blog/ai-slop-design-tells)
- [DEV: the purple gradient problem](https://dev.to/james_anderson_h/the-purple-gradient-problem-why-ai-ui-all-looks-alike-and-how-to-fix-it-3j65)
- [Supercharged Studio: Gen Z design aesthetics](https://www.supercharged.studio/blog/gen-z-design-trends)
- [RevenueCat: how Opal scaled](https://www.revenuecat.com/blog/growth/kenneth-schlenker-sub-club-podcast-2026)
- [It's Nice That: Airbnb app redesign](https://www.itsnicethat.com/articles/airbnb-app-redesign-140525)
