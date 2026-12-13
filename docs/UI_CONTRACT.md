# The UI contract

The iOS twin of dish-mac's `docs/UI_CONTRACT.md`: how the shell is put
together, what a page may and may not do, and the rules a kit component keeps.
The design handoff (boards, screen index, copy rules) is
[`design/README.md`](design/README.md); the tokens are in
[`../DESIGN.md`](../DESIGN.md); the dataflow rules behind all of it are in
[`ARCHITECTURE.md`](ARCHITECTURE.md). The shell, every page, the pair sheet
and the PC's page are built over the engine's live facts; what a test cannot
say, how it looks, is a `#Preview` per state.

## The shell

[`ShellView`](../Sources/Dish/UI/Shell/ShellView.swift) is the scene's one
content: a `TabView` of four `SwiftUI.Tab`s (`Home`, `Controllers`,
`Connections`, `Settings`) in the `sidebarAdaptable` style, each its own
`NavigationStack` (or 2D-gated `NavigationSplitView` on Controllers and
Connections), with the multi-PC session accessory under the tab bar, a
non-colliding top notification toast overlay, and the covers over all of it.
There is one window and no second scene. The tab bar, the toolbars, the
sidebar and the glass are iOS 26's own and are not restyled. Both iPhone and
iPad rotate freely across every screen (`allButUpsideDown` on iPhone, `all` on
iPad; D-80).

Navigation is data.
[`NavigationMachine.swift`](../Sources/Dish/Navigation/NavigationMachine.swift)
is a pure reducer; [`NavigationStore`](../Sources/Dish/Navigation/NavigationStore.swift)
applies its events, runs its effects and hands the tab bar, each stack, the
cover and the sheets their bindings. Pages reach it as the `NavigationStore`
environment value and send it events; a view holds no `NavigationPath` or
`isPresented` of its own for app navigation.

| Event | Effect |
|---|---|
| `select(Tab)` | Switch the tab. A tap on the tab already on screen **pops it to its root**, as iOS does. |
| `push(Page)` | Push a page onto the tab on screen. |
| `show(Page, in: Tab)` | A tab's list opens one of its pages, alone on that tab's stack: on a phone the push from the list, on an iPad the page beside it, so a second row replaces the first rather than stacking on it. Controllers' rows and heart, and Connections' paired rows, send it. |
| `pop` | The page on top leaves: Forget pops the PC's page before the PC goes. |
| `pathChanged(Tab, [Page])` | A stack moved on its own (the back button, a swipe, a system pop): the state follows it. |
| `openSheet(Sheet)` | Raise a sheet over the tabs or the setup cover; refused over play. `pair(serverId:)` also starts the pairing (effect `beginPairing(serverId:)`). |
| `closeSheet` | Lower the sheet: Cancel, the X, a swipe down. A pair sheet's pairing is cancelled with it (effect `cancelPairing(serverId:)`). |
| `pairingChanged(serverId:)` | The model's pairing card opened on a satellite (a Pair, or a PC that asked for a PIN as it was connected to): the pair sheet shows it, in place of an address sheet. The card closed, paired or cancelled in the model: the pair sheet lowers with nothing left to cancel. |
| `openSetup(SetupEntry)` | Raise the setup cover over whatever covered the tabs and start the walk (effect `startSetup(entry)`). |
| `setupEnded(SetupEnding)` | Lower the setup cover, select Controllers and complete the welcome (effects `endSetup`, `markWelcomeComplete`). Both endings, `bound` and `skipped`, do the same. Ignored while no setup cover is up. |
| `dim` | Lay the dim over whatever is on screen (`NavigationState.dimmed`): the tabs, a sheet, the setup walk or a play screen, none of which moves under it. Ignored while dimmed already. The accessory's Dim sends it, and the shell when the low-power countdown ends (`ShellFacts.lowPower.due`); `dimAllowed(_:)` says when the countdown may run: whenever the dim is not up. |
| `wake` | Lift the dim. Ignored unless it is up. The scene's `TouchWatcher` sends it on any touch while dimmed, so a touch anywhere wakes. |
| `coverDismissed` | The system lowered the cover (a swipe down, a scene change). Setup ends as a skip, play as a close. |
| `connectTo(id:)` | Siri, Spotlight or Shortcuts' Connect to a PC (an App Intent, below): the model reaches for the PC (effect `connect(id:)`) and, while the tabs are on screen, the PC's page shows alone on Connections, the dim lifting and a sheet going with its pairing. Under play or the setup walk nothing moves but the effect. |

The store also tells TipKit which hint the person no longer needs after
each event (`learnedHint(_:from:to:)`, "Hints" below): Support Dish
pushed, Add a controller opened or a walk that bound one, Stop gamepad,
the dim risen. An event the machine refused teaches nothing.

`SetupEntry` is `firstRun` (the welcome, then the three steps), `addController`
(straight to Input) and `guide` (Settings › Setup guide: the welcome again).
`Cover` is `setup(SetupEntry)`, `play(PlayScreen)` or `dim`; `Sheet` is
`pair(serverId:)`, `addByAddress` or `lightningAdapter`, and a cover rising
or the setup cover falling takes the sheet with it. On a first run
(`onboarding_welcome_completed` unset, read through `OnboardingPreferenceStore`
when the store is built) the store starts with the setup cover up and the walk
started, so the tabs never flash; a later launch starts on Controllers with no
cover.

The four tabs, in tab-bar order: **Home** (`house`), **Controllers**
(`gamecontroller`), **Connections** (the antenna stand-in for the Satellite
glyph) and **Settings** (`gearshape`). The pushed pages are **Name on your PC**
(`Page.deviceName`, pushed from Settings), a **controller's page**
(`Page.controller(id:)`, pushed from a Controller card), **Configure binding**
(`Page.bindingEditor(id:)`, pushed from a controller's card or page), a **PC's
page** (`Page.pcDetail(id:)`, pushed from a paired PC card), **Moonlight
hosts** (`Page.moonlightHosts`, from Connections), **Help & FAQ** (`Page.help`,
from Settings › Setup & help), **Open source licenses** (`Page.licenses`, from
Settings › About and Support Dish), **Support Dish** (`Page.support`, LAST in
Settings › About and Support Dish), **Diagnostics** (`Page.diagnostics`, from
Settings › Diagnostics and support), **Report a problem / Ask a question**
(`Page.report(_:)`, from Diagnostics), **Controller tests** (`Page.bench(id:)`,
from a controller's card on Diagnostics) and **Dead zones**
(`Page.deadZones(id:)`, from a controller's page). `NavigationCoverageTests` keeps the map whole.

### 2D adaptive layout (`WidthClass × HeightClass`, D-80)

The app runs on the iPhone and the iPad (`TARGETED_DEVICE_FAMILY` 1,2),
evaluating layout continuously across both axes from two facts the scene reads
once and hands down, never read in a view (V13):

- **The device**, `DeviceIdiom`, read by `DishScene` from
  `UIDevice.current.userInterfaceIdiom` through `deviceIdiom(_:)`, for the
  orientation mask alone. `screenOrientation(for:idiom:)` unlocks iPhone
  landscape across every screen (`.allButUpsideDown`) and lets an iPad turn
  all four ways (`.any`). `DishScene` sets `OrientationLock`'s mask from
  `UIDevice.current.userInterfaceIdiom` on init (and `OrientationLock` falls
  back to the window's trait idiom or `.allButUpsideDown` before attach);
  `DishScene` refreshes supported orientations before any geometry update and
  skips `requestGeometryUpdate` on iPad.
- **The window**, `WindowFacts` (`\.windowFacts`): SwiftUI's horizontal and
  vertical size classes, orientation shape, measured size, safe-area insets,
  and D-80 `WidthClass` (`compact < 600`, `medium 600–839`, `expanded 840–1199`,
  `large 1200–1599`, `xlarge >= 1600`) × `HeightClass` (`compact < 480` or
  `verticalSizeClass == .compact`, `medium 480–899`, `expanded >= 900`), read
  by `WindowReader` (`Sources/Dish/Scene/WindowReader.swift`).

What adapts with them (D-80 Laws 1 to 5):

- **The tabs** are `sidebarAdaptable`: on an iPad they adapt into a sidebar of
  the four tabs; on an iPhone, the bottom tab bar. Notification toasts float
  at the top safe area (`.overlay(alignment: .top)`, capped at `sheetMaxWidth`
  `560 pt`) so they never collide with the Tab Bar or `SessionBar`.
- **Strict 2D two-pane gate (`tabLayout(_:window:)`):** `Controllers` and
  `Connections` split into `NavigationSplitView` master-detail strictly when
  **both** `window.width == .regular` **and** `!window.isCompactHeight`.
  Landscape phones (including iPhone Pro Max at `932 × 430`) and short split
  views (`< 480 pt` height) stay single-pane push stacks, eliminating split
  teardown and cramped two-pane layouts.
- **Content-Space Grid Law on Home (`HomePage`):** Home measures its actual
  inner `ScrollView` width via `onGeometryChange` and activates an explicit
  2-column `LazyVGrid([.flexible(), .flexible()])` strictly when
  `availableCanvasWidth >= 2 * cardMinWidth + cardGap` (`668 pt`), never
  spawning a dead 3rd column on iPad 11"/13" and dropping cleanly to 1 column
  when an open iPad sidebar leaves `< 668 pt`. Multi-column grids cap at
  `DishSize.contentMaxGrid` (`1440 pt`) and use `DishSpace.pageMedium`
  (`24 pt`) on medium+ widths (`16 pt` inside split sidebars).
- **`CompactHeight (< 480 pt)` chrome budget:** all four root tabs switch to
  `.navigationBarTitleDisplayMode(.inline)`, `SessionBar` defaults immediately
  to its compact single-row inline form and resets `multiExpanded = false`,
  expanded multi-PC session lists scroll inside a height-capped `ScrollView`
  (`110 pt` compact / `240 pt` standard), `PairSheet` switches to a side-by-side
  2-column (`Path A | Path B`) layout above the landscape keyboard (when
  `widthClass >= .medium`), and `DimCover` switches to a compact side-by-side
  clock + card arrangement (`maxWidth: 440 pt`).
- **Reading widths and keyboard-safe sheets:** single-column reading and form
  screens (Controller detail, PC detail, Binding editor, Settings, Diagnostics,
  Help, Report, Licenses, Support, Bench, Dead zones, Device name, Moonlight
  hosts) cap at `DishSize.contentMaxReading` (`680 pt`) centered on iPad;
  Setup caps at `DishSize.setupColumn` (`600 pt`); modal sheets cap at
  `DishSize.sheetMaxWidth` (`560 pt`), dismiss keyboards interactively
  (`.scrollDismissesKeyboard(.interactively)`), provide a keyboard `Done`
  toolbar button for `.numberPad` and multiline inputs, and keep `Connect` in
  `AddByAddressSheet`'s `.confirmationAction` toolbar item.
- **Responsive play surfaces (`PlayCover`, `GamepadCover`, `MouseCover`,
  `PadArrangeView`):** `PlayCover` measures its real inner safe-area `CGSize`
  via `onGeometryChange` and scales every gamepad control via `PadLayoutMath`
  (`DishCore`) for zero overflow and zero overlap across every phone, tablet,
  and Split View viewport, switching to the stacked **upright** layout whenever
  `width < height || width < 560` (bottom-banded at `padUprightHeight` on tall
  upright tablets). `PadArrangeView` is hoisted above the upright band, places
  `.onFingers` before `.position` with touch-began baseline offsets, mirrors
  right shoulder/trigger `offsetX`, wires L3/R3 click-sticks independently, and
  persists arrangements keyed by `(skin, orientation)`. `MouseCover` uses a
  proportional column (`min(180, width * 0.34)`) in landscape and stacks below
  `MovePad` when `width < height || width < 480`.

### The session accessory

`SessionBar` (kit) is the `tabViewBottomAccessory`, drawn from one
`SessionBarState` that `sessionBarState(_:lowPower:)` builds from
`SessionFacts.session` and `SessionFacts.lowPower`.
`ShellView` attaches it only while that state is non-nil, because iOS 26.0 has
no `isEnabled:` form and an empty accessory still draws its glass. The session
is the live satellite carrying the most pads (`AppModel+Session.swift`).

- **Expanded**, with the tab bar at full height: the PC's name over
  "Streaming · 3 pads · 4 ms" and a Dim button (moon); the on-screen
  gamepad opens from its own row and page, not from here. A
  `stoppedResponding` session, one whose heartbeat acks
  falter, draws "Stopped responding" in the error colour with a Reconnect
  button, the Connections tab wears its badge (`connectionsBadge`: that
  PC, plus every paired PC whose key was revoked or whose last attempt
  failed), and the controller rows bound to that PC say "Connection lost"
  and offer Reconnect (D4; the engine's `linkHealth` reads a faltering link
  as lost). A `reconnecting` session, the PC the person reached for while
  it carries pads and no session is up, draws "Connecting…" under the PC's
  name with a spinner and no button, and goes as the session comes up or
  the reach ends; a silent retry never shows it. A `failed` session, the
  PC with pads bound whose rows carry a failure (`ConnectionFact.notice`,
  such as the data path the network blocks or a session another device
  took), draws that failure's words in the error colour with Reconnect, so
  the reason reaches every tab. While the low-power
  countdown runs its last five seconds, the streaming line reads "Low
  power in 5 s" instead, on the full bar and the inline one.
- **Inline**, while the tab bar is minimized (`.tabBarMinimizeBehavior(.onScrollDown)`):
  `SessionBar` reads `tabViewBottomAccessoryPlacement` and draws the short line
  alone, "3 pads · 4 ms", the warning alone, or the spinner beside
  "Connecting…".
- A Reconnect whose closure is nil is left out. Dim sends `navigation.send(.dim)`;
  Reconnect calls `model.reconnect`, which
  closes the faltering session and opens it again. TipKit's dim hint points
  at Dim until the person has dimmed once ("Hints (TipKit)").

### The covers

All three are `fullScreenCover(item: navigation.cover)`, one presentation per
kind (`CoverIdentity`), so a play screen replacing another (an App Intent's,
say) keeps its cover up; `ShellCover` switches on
the `Cover` case and `NavigationCoverageTests` requires a
`<Name>Cover.swift` for each.

- **Setup** (`Sources/Dish/UI/Setup/SetupCover.swift`): see "The setup cover"
  below. Skip is on the toolbar of every step, including the welcome.
- **Play** (`PlayCover.swift`, the screens in `Sources/Dish/UI/Play/`):
  `openPlay(screen)` raises it and starts the screen on the on-screen
  controller (effect `startPlay`); `closePlay`, Stop gamepad and a system
  dismissal lower it and release what it held (effect `endPlay`). A cover
  replacing another ends it. It rises and falls without the cover's own
  slide (`playCoverMoves(from:to:)`, which the store applies in a
  transaction with animations disabled), so the window's turn to landscape
  and back is the one motion; a play screen replacing another keeps the
  cover up. On an iPhone the scene allows all orientations except upside down
  (`.allButUpsideDown`, `screenOrientation(for:idiom:)`, the `OrientationLock`
  app delegate) across both the shell and Play; an iPad's window turns all four
  ways (`.any`). It is dark, hides the status bar and the
  system's overlays and defers the system's edge gestures. The gamepad, the
  touchpad and the mouse are drawn from `playCoverState`; each control is a
  kit component over the kit's finger surface (`Fingers.swift`: a view of
  UIKit's own in the control's shape, which reports a finger the moment it
  lands and every finger at once, where a SwiftUI gesture waited for the
  finger to move on a device and lost a second finger's lift), so several
  fingers hold several controls and a button stays held until its last
  finger lifts; the touchpad's two slots come from the same fingers
  (`slotFingers`). L3 and R3 are smaller sticks of their own beside each
  stick, as Android's skin has them: a finger on one presses the stick's
  button and tilts the stick (`clickStickEvents`), and its lift lets go of
  both. The way out of every screen is the back button beside
  the PC pill (`PlayBackButton`, C3), which closes the screen and keeps the
  on-screen controller's binding; the gamepad's switches live on the
  controller's page, and the on-screen controller's other screens open
  from its row and its page (Open mouse once the host grants it; its
  touchpad is on the gamepad, as a DualShock's and a DualSense's are, with
  a tap for its click). The mouse and the touchpad wear their glyphs
  beside their names. A screen serves the slot the phone was
  aimed at before it opened (`aimPlay(at:)`, from a pad's Open touchpad or
  Open mouse): its touches go through that pad's slot, whose descriptor
  asks for the screen while it is open, and the pill reads "Connection
  lost" when that pad's PC is down (`PlayFacts.target`, `.destination`).
  A play screen left alone dims like every other screen, its pill reading
  "Low power in 5 s" first (`playPill(_:destination:lowPower:)`), and the
  dim ends no play: what the screen holds goes on underneath.
- **Dim** (`DimCover.swift`): not a cover but a layer (`DimLayer`,
  `.dimLayer()`) that the tabs, each cover and each sheet lay over their
  own content while `NavigationState.dimmed`, since a presented view sits
  above its presenter's layers. `DishTheme.dimBackground` (true black in
  either appearance), `.statusBarHidden()`, `.persistentSystemOverlays(.hidden)`,
  the words "low power" and "tap to wake" in the eyebrow style, and a tap
  anywhere sends `.wake`, as does the scene's `TouchWatcher` on any touch
  while dimmed. It is also an accessibility button with the same action. It
  draws the clock from `ShellFacts.now` (the dim runs the clock while it is
  up) and, while a session is up, the session card: the accessory's own
  line and each bound pad's level (`dimCoverState`). It is raised by the
  accessory's Dim, and by the shell when the low-power countdown ends:
  exactly while Dish holds the screen on (`screenHeld`: a session streaming
  with an active binding and Keep screen on set), on whatever screen, the
  engine's `LowPowerWatch` counts the seconds without a touch on the phone
  up to Settings › Dim screen after (the `TouchWatcher` reports each touch;
  controller input never counts), and the shell sends `dim` when it is due
  and tells the model so. While the dim is up the scene's `ScreenDimmer`
  holds the screen's brightness at 0.01 and gives back what it found on
  wake and on the way to the background.

### The sheets

A sheet is `Sheet.pair(serverId:)`, `Sheet.addByAddress` or
`Sheet.lightningAdapter`, held by the navigation state and drawn by `ShellSheet` (`Sources/Dish/UI/Sheets/`). Two
hosts present it: the tabs, through `navigation.tabsSheet`, while no cover is
up, and the setup cover, through `navigation.setupSheet`, while it is
(`presentedSheet(_:by:)` says which; neither presents over play).
A swipe down sets the binding to nil, which is `closeSheet`. The views hold
only what is theirs: the pair sheet the digits typed so far, the address
sheet its draft and whether the model refused it.

- **Pair with a PC** (`PairSheet`, B5): from Pair on a found or revoked row,
  Re-pair on a PC's page, a PC that wants a PIN on Pick your PC, and from the
  model itself when a PC connected to by address asks for one
  (`ShellView.onChange(of: pairingSheetId(model.openPairing))` sends
  `pairingChanged`). The card is `pairSheetState(pairing:serverId:deviceName:typed:)`
  over `model.openPairing`: the satellite's PIN typed into as many cells as
  the engine's PIN has (`pairingPinDigits`, the field over the cells sending
  a whole PIN through `submitPin`), the hint where it is on the PC, "or", the
  request card (this iPhone's code, "Waiting · 1:58", the time left of what
  the satellite keeps the request (the engine's `ApprovalPolling`) counted
  down as each approval poll moves the attempt's `elapsedMs`, with no line of
  its own for the expiry; approved;
  declined or expired with Try again, which is `newCode`), and Rename this
  iPhone, which edits the name through `renameThisIPhone` so the request is
  filed again under it. A refused PIN is worded on the card and clears the
  cells. The sheet lowers when the model's card closes: paired (on
  Connections the row reads paired; in setup the walk is on Review, which
  names the PC), or cancelled.
- **Add a PC by address** (`AddByAddressSheet`): from the plus on the
  Connections toolbar, from the primer and from Pick your PC (which also
  pick `.byAddress`). One field for the host or host:port, the default port
  named under it (`defaultSatelliteUdpPort`), and Connect, which calls
  `addByAddress`; a text that is not an IPv4 address is refused on the
  sheet, a failure of the attempt is worded from the typed PC's own fact (`AddedByAddressFact`: `reaching` for the spinner, `failure` for the words)
  (`connectionFailureText`, every `ConnectionFailure` case), and a PC that
  wants a PIN replaces the sheet with the pair sheet. `onAppear` sends
  `pageAppeared(.addByAddress)`, which clears the stale event.
- **Wired on this iPhone** (`LightningAdapterSheet`): from the Lightning
  note (`AdapterNoteRow` over `adapterNote(port:)`), which a Lightning
  iPhone shows on the Controllers tab while nothing is listed and under
  the choices of setup's Input step, where the wired row reads "Through
  Apple's Lightning to USB Camera Adapter" with an ADAPTER chip in place
  of BEST. The state is `lightningAdapterSheetState(words:)`: the phone,
  the adapter (`DishImage.adapter`) and the controller in a row, "This
  iPhone has a Lightning port" with why a cable alone will not do, WHAT
  YOU NEED as three steps (the adapter into the phone, the controller's
  cable into the adapter, a charger into the USB 3 adapter's own port),
  "Bluetooth needs no adapter", Apple's page for the adapter through
  `openURL` (`DishLinks.lightningAdapter`), and Done, which is
  `closeSheet`. The port behind all of it is `ShellFacts.port`, read once
  by the scene from the hardware's model identifier; the same fact words
  an attached pad's link "Lightning" in place of "USB-C", gives Help &
  FAQ its "My wired controller doesn't show up" question, and lets Add a
  controller's hint name the adapter.

### The scene

[`DishScene`](../Sources/Dish/DishScene.swift) is not a view. It builds
`AppModel` and `NavigationStore` once, injects both, passes down `settingsURL`,
`appVersion` and `thirdPartyNotice` (the values only UIKit and the bundles can
give, so no view reads UIKit or a bundle), sets `.preferredColorScheme` from
`shellFacts.preferences.appearance` through `colorScheme(for:)`, and sets
`UIApplication.shared.isIdleTimerDisabled` from `idleTimerDisabled(session:preferences:)`, the engine's `screenHeld`: held only while a session streams with an active binding (a pad iOS lists, or the on-screen controller while its screen is up) and Keep screen on is set, so a PC that stopped answering, a bare connection or a binding whose pad is away lets the phone lock like any other app,
in an `onChange`. It reads the
device's idiom once, gives the `OrientationLock` its first answer for that
device before UIKit asks (`follow(_:)`), turns the window as the cover
changes, and puts `WindowReader` at the window's root, the one reader of the
window's size classes and shape, which hands them down as `windowFacts`.
(a session is up and Keep screen on is set) in an `onChange`. It also turns
TipKit on (`TipKitTips.configure`, unless the defaults say `tips_hidden`),
hands the navigation store TipKit's `learned` and the model's `connect`,
and hands App Intents the `IntentRouter` they post through, once, from its
body (`AppDependencyManager.shared`, a host singleton read only here).

## Pages

A page is `Sources/Dish/UI/Pages/<Name>Page.swift`, with its sections as
further `View` types in the same folder (`ControllerSections.swift`,
`SettingsSections.swift`). Fluid cards (`ControllerCardView`, `PcCardView`,
`SlotMeterView`) live in `Sources/Dish/UI/Kit/`. A page that is a tab root
is a thin view that reads the model's fact slices (`controllersFacts`,
`connectionsFacts`, `sessionFacts`, ...), builds its state with its mapper
and hands it to a `<Name>PageBody` that draws the state, so a preview can draw
any state without a model.

1. **One view state per page**, a struct (or an enum with a case for every
   condition) of rendered values: localized strings, `DishTheme` tokens, flags,
   chip models. It is built by a pure mapper in
   `Sources/Dish/UI/Mappers/<Name>Mappers.swift` that takes `words: L10n = .app`
   last, tested in `Tests/DishTests/Mappers/<Name>MappersTests.swift`, one test
   per flow (empty, content, each variant).
2. **A body is layout.** Layout, a `switch` over the view state, and intent
   calls. No string formatting, no `Date()`, no `UIPasteboard`, `UIApplication`,
   `UserDefaults`, `URLSession`, `Task.sleep`, and no engine lookups. Links open
   through SwiftUI's `openURL`; the Settings URL comes from the scene.
3. **Intents only.** A user action is a call on `AppModel` or an event to the
   `NavigationStore`.
4. **Lifecycle hooks forward.** `onAppear` and `onDisappear` call
   `model.pageAppeared(...)` and `model.pageDisappeared(...)` and nothing else;
   the Connections page runs the clock this way, and the Diagnostics page
   the source that re-reads the sessions' words, the pads' rates and the
   lock statistics once a second while it shows.
5. **Every word is an `L10n` property**, in `Sources/Dish/L10n/L10n+<Screen>.swift`.
6. **Use the system's controls.** `List` (`.insetGrouped`), `Section`, `Toggle`,
   `Picker`, `Menu`, `ContentUnavailableView` and toolbar items. No hard-coded
   list corner radius.

Today's pages and their mappers:

| Page | View state | Mapper | What it draws |
|---|---|---|---|
| `HomePage` | `HomePageState` | `homePageState(controllers:connections:pads:settingsURL:window:words:)` | Dish 1.0 Home tab (D-62, D-63, D-80): fluid `ControllerCardView` and `PcCardView` sections in an explicit 2-column grid gated by the Content-Space Grid Law (`availableWidth >= 668 pt`), live `NWPathMonitor` banner, Local Network denied blocker, and compact inline title below `480 pt` height. |
| `ControllersPage` | `ControllersPageState` | `controllersPageState(controllers:apply:paired:pads:port:words:)` | Fluid `ControllerCardView` cards (26 pt continuous corners, 0.5 pt hairline, `ViewThatFits` header/status/facts/actions, collapsed action bar on unsupported pads), Lightning adapter note when applicable, and Add a controller capsule below. |
| `ConnectionsPage` | `ConnectionsPageState` (`title`, `add`, `ConnectionsContent`: `denied`, `empty`, `list`) | `connectionsPageState(facts:settingsURL:words:)`, over `ConnectionsFacts` | Fluid `PcCardView` cards for PAIRED and FOUND ON PCs (with adaptive `SlotMeterView`, Protocol v5 Open mouse, context menu, and Forget dialog), Moonlight hosts card, pull-to-refresh, Local Network denied blocker, and `+` toolbar Add by address (plus `Scan` when split). |
| `SettingsPage` | `SettingsPageState` | `settingsPageState(preferences:forwarding:steamBluetooth:controllerDb:appVersion:words:)` | Canonical 9-section Settings tab (D-72) capped at `contentMaxReading` (`680 pt`), Support Dish LAST in Section 9 (About and Support Dish). |
| `DiagnosticsPage` | `DiagnosticsPageState` | `diagnosticsPageState(facts:appVersion:locale:timeZone:words:)` | DISH, report/question actions, CONNECTIONS (Satellite + Moonlight), CONTROLLERS (with `Test this controller` -> `BenchPage`), optional LOCK STATISTICS, and EVENTS flight recorder, capped at `680 pt`. |
| `HelpPage` | `HelpPageState` | `helpPageState(port:words:)` | Walk me through setup (`openSetup(.guide)`), then CONCEPTS, BEST PERFORMANCE, TROUBLESHOOTING (one question more on a Lightning iPhone: the wired pad that never shows up) and ABOUT DISH as `DisclosureGroup`s, then LINKS. |
| `SupportPage` | `SupportPageState` (`SupportShelfState`: `loading`, `tips`, `unavailable`; `SupportNoticeState`: `none`, `thanks`, `note`) | `supportPageState(support:words:)` | The heart, the pitch, the three tips with StoreKit's own prices (`model.tip`), the outcome, and Restore purchases (`model.restoreTips`); `onAppear` sends `pageAppeared(.support)`, which loads the shelf. |
| `LicensesPage` | `LicensesPageState` (`LicensesContent`: `missing` or `notice`) | `licensesPageState(notice:appVersion:words:)` | The bundled `THIRD_PARTY.md`, handed down by the scene as `\.thirdPartyNotice`, then the LGPL notice and "Dish 0.1.0 · TinkerNorth · LGPL-3.0". |
| `ControllerPage` | `ControllerPageState` (`ControllerContent`: `pad` or `gone`) | `controllerPageState(controllers:paired:apply:pads:port:id:words:)` | C1, the controller's settings, as Android's configure screen: the status card (name, link, family, battery, the mark of the PC it sends to, the spinner while it is being reached for), BINDING with the destination (`BindingDestinationState`: the PC's name beside its mark, or "Not bound"), which opens a menu of the PCs whose link is up (`BindingPickerState.choices`, `bindableConnections`: online or unsteady, as Android offers them; the current one checked; a pick binds through `bind(slotId:to:)`, the prior binding let go), or stands over Find a PC with none up (`BindingPickerState.findPC`, `select(.connections)`), with the footer saying what to do on the Connections tab (pair a PC when none is paired, connect one when none is up), the apply inline under it (`ApplyRowState`: "Applying binding…" with a spinner, "Binding applied", or why it failed with Try again, which binds to the same PC again) and "Updating…" with a spinner while the PC applies the pad's settings (`DestinationFact.updating`), Emulate as (`ControllerEmulateState`, a `Picker` through `setEmulatedType`; for a pad bound to a Moonlight host the protocol's Auto, Xbox, PlayStation and Nintendo through `setMoonlightEmulatedType`, with the footer saying what Auto sends), FUNCTIONS (a `Toggle` per switch the pad has, through `setControllerFeature`; the Motion row carries a line under it, `MotionRowStatus`, worded from `motionIndicatorFor` and in the warning colour when the satellite is to blame) and the microphone and speaker footnote, a Dead zones row that pushes `Page.deadZones(id:)` (left out for the on-screen gamepad), TELEMETRY (`ControllerTelemetryState`: Gamepad, then Motion and Touch for a pad that has the hardware, each a rate in Hz off `shellFacts.diagnostics.pads`, the same `InputRateTracker` readings Diagnostics shows; drawn only once the pad has sent a report, the on-screen gamepad included), and Unbind alone at the foot, red, as iOS keeps what takes something away (`unbind(slotId:)`, through `ControllerActionRouter`). Each change lands as it is made, so there is no Done; what the pad offers to do is its row's. The page runs the source's tick while it shows, through `pageAppeared(.controller)`; the title is the pad's name and the subtitle "84% battery · USB-C". A pad that left while the page was open shows "This controller isn’t connected to your iPhone." |
| `PcDetailPage` | `PcDetailPageState` (`PcDetailContent`: `pc` or `gone`) | `pcDetailPageState(connections:controllers:id:words:)` | D2, a paired PC: the status card ("Online · 4 ms", "Stopped responding", "Connecting…" with the spinner for its mark, when it was seen, "Needs pairing", or why the person's last attempt failed, in the error colour, over "Satellite 2.1.11 · Protocol 3 · 192.168.1.24", with what is known), CARRYING · 2 OF 4 with each bound controller on its slot (or "Nothing bound yet"), WHAT CARRIES each way from the satellite's capabilities (motion while its backend is up, the return path while its feedback is; left out until probed), then Re-pair (the pair sheet), Disconnect while the session is up, Reconnect while it stopped responding, Cancel while the PC is being reached for, Connect while it rests (none of them while its key was revoked), and Forget This PC, a destructive `confirmationDialog` titled "Forget This PC" that names how many controllers stop streaming, pops the page and calls `forget`. A PC forgotten while its page was open shows "This PC is no longer remembered." under the generic title "PC". |
| `BenchPage` | `BenchPageState` (`BenchContent`: `pad` or `gone`) | `benchPageState(id:facts:words:)`, over `BenchFacts` | Controller tests, the support contract's bench, titled for the tests and subtitled with the pad's name: the intro, then a section for each item the pad's path carries (`benchReach`, `benchTests`) and none for an item it cannot, each a `RowButton` per test under its eyebrow with what the tests do beneath: RUMBLE (Weak motor, Strong motor, Both motors; the on-screen controller's one Short buzz on the phone), TRIGGER RUMBLE (each trigger's motor and both), LIGHT BAR (the cycle), PLAYER LEDS (the cycle), ADAPTIVE TRIGGERS (Trigger resistance) and STICK TESTS (the drift and range tests with the countdown, then the result, as a line in mono); "Nothing on this controller’s path can be tested from here." for a path that carries none. A tap calls `runBenchTest`; while the pad runs a test every row waits (`enabled`) and the running one spins. DID IT WORK? asks after a test ends ("Weak motor: did it work?") with It worked and It didn’t work (`answerBenchTest`), and lists the answers, newest first, with the hint before any. A pad that left shows "This controller isn’t connected to your iPhone." |
| `DeviceNamePage` | `DeviceNamePageState` | `deviceNamePageState(preferences:words:)` | A text field whose draft is the page's own `@State`, committed with `setDeviceName`. |
| `DeadZonesPage` | `DeadZonesPageState` (`DeadZonesContent`: `pad` or `gone`) | `deadZonesPageState(id:controllers:zones:words:)` | A controller's Dead zones: the stick and trigger dead zones as sliders over the desktops' 0 to 30 percent with a readout each, through `setStickDeadzone` and `setTriggerDeadzone` as they move, and Reset to defaults through `resetDeadzones`; the page's subtitle is the pad's name, and a pad that left shows "This controller isn’t connected to your iPhone." |
| `PairSheet` | `PairSheetState` (`card(PairCardState)` or `ended`) | `pairSheetState(pairing:serverId:deviceName:typed:words:)` | "The sheets" above: the cells, the request with its code, the outcomes and Rename this iPhone. |
| `AddByAddressSheet` | `AddByAddressSheetState` | `addByAddressSheetState(draft:rejected:connecting:lastEvent:words:)` | "The sheets" above: the field, the default port, Connect with its spinner, the refusal or the failure. |
| `LightningAdapterSheet` | `LightningAdapterSheetState` | `lightningAdapterSheetState(words:)` | "The sheets" above: the phone, the adapter and the controller, why a cable alone will not do, the three steps, the Bluetooth aside, Apple's page and Done. |
| the shell | `[TabItemState]`, `SessionBarState?`, `TabLayout`, `RowOpening`, `TabDetailState` | `tabItems(session:paired:words:)`, `sessionBarState(_:lowPower:words:)`, `idleTimerDisabled(session:preferences:)`, `tabLayout(_:width:)`, `rowOpening(_:layout:)`, `listSelection(_:layout:)`, `tabDetailState(_:opened:controllers:paired:words:)` | The tab titles, symbols and the Connections badge (the session's PC that stopped responding, plus every paired PC whose key was revoked or whose last attempt failed); the accessory's three shapes; on an iPad, which tabs split, what a row does in each layout, and the column beside a split's list. |

### Row actions and pull to refresh

A Controllers or a Connections row offers its actions under a long press
(`contextMenu`) and the quickest of them under a swipe (`swipeActions`).
Every one is a fact of the row's mapper, `RowActionsState` (the menu's
entries, an entry being an action or a submenu, and the actions each edge
reveals), drawn by the kit's `RowActions` modifier and handed to the page's
own `act`, which calls the same intents the controller's and the PC's pages
do. A row with nothing to offer has none.

| Row | Long press | Leading swipe | Trailing swipe |
|---|---|---|---|
| The on-screen controller | Open, then Unbind while bound | Open | Unbind, while bound |
| A pad, bound | Unbind | | Unbind |
| A pad, unbound | Bind to › each paired PC (none while nothing is paired) | | |
| A pad Dish cannot read | | | |
| A paired PC, online | Disconnect, Re-pair, Forget This PC | Disconnect | Forget This PC |
| A paired PC, resting | Connect, Re-pair, Forget This PC | Connect | Forget This PC |
| A paired PC whose key was revoked | Re-pair, Forget This PC | Re-pair | Forget This PC |
| A PC found on the network, or typed by its address and not yet paired | Pair | Pair | |

No swipe runs its action on its own (no full swipe), and a destructive one
wears `DishTheme.error` rather than the destructive role, which would
animate the row away before anything was decided. Forget This PC asks
first, in the same dialog the PC's page asks (the kit's `ForgetDialog`,
over `forgetState(bound:)`), and only the dialog's Forget calls `forget`.
Re-pair and Pair open the pair sheet, Connect and Disconnect call `connect`
and `disconnect`, Bind to and Unbind call `bind(slotId:to:)` and
`unbind(slotId:)`, and Open sends `openPlay(.gamepad)`.

Pull to refresh on Connections (`refreshable`) calls `refreshConnections`,
the person's own scan through the Local Network seam, which returns once
discovery has adopted the scan, so the spinner stays while it looks. The
empty and denied states sit in a scroll view that fills the page, so a pull
reaches them too, and a denied page learns that way that the person allowed
Local Network in Settings.

### The setup cover

`SetupCover` is a `NavigationStack` hosting one step at a time, chosen by
`setupCoverState(facts:)` from `ShellFacts.setup`, under the system toolbar:
a Back chevron when the walk can go back, the title "Set up Dish" with the
subtitle ("Input · 1 of 3", "Destination · 2 of 3", "Binding · 3 of 3"; the
middle dot is U+00B7), and Skip. The welcome has neither title nor subtitle.
The machine is `reduceSetup` in `DishCore` ([`ARCHITECTURE.md`](ARCHITECTURE.md),
"The setup machine"); each step is a view over its mapper's state, in
`Sources/Dish/UI/Setup/` and `Mappers/Setup*Mappers.swift`.

| Step | View | State | What it draws |
|---|---|---|---|
| Welcome | `WelcomeStep` | `WelcomeStepState` | The mark, the headline and intro, three features (bring the controller you own, or play on the screen, and it stays on your network), Continue, and "Get Satellite for your PC" through `openURL`. |
| Input · 1 of 3 | `InputStep` | `InputStepState` | Pads iOS already sees ("Found on this iPhone", each with Use; none today), then Wired controller (marked BEST), Bluetooth controller and On-screen gamepad. A pick moves on. |
| Destination · 2 of 3, the primer | `LocalNetworkStep` | `LocalNetworkStepState` | The phone and the PC over Wi-Fi, why Dish asks, Continue (which asks iOS) and "Add a PC by address", which picks `.byAddress` and opens the address sheet over the cover. Shown while the status is `.unknown`. Its Continue is what marks the primer seen (`local_network_primed`), which lets the Connections tab scan as it opens. |
| Destination · 2 of 3, Pick your PC | `PickPCStep` | `PickPCStepState` | Satellites (FASTEST), the Moonlight hosts (FAST), Add a PC by address, Get Satellite, and, when Local Network is denied, the refusal with Open Settings. A pick moves on; a satellite that wants a PIN (`SetupPCRow.pairServerId`) also opens the pair sheet over the cover, and Review waits under it. |
| Binding · 3 of 3 | `ReviewStep` | `ReviewStepState` | The pad and the PC (a PC added by address is named once it is paired, from `ShellFacts.addedByAddress`; until then "A PC by address", still to pair), Emulate as (DualSense, DualShock 4, Xbox Wireless, Switch Pro, DualSense Edge), the Motion switch, the Sends to PC and Gets back columns, and Bind. |

Skip and Bind each end the walk in the model and send `setupEnded`, which
lands on Controllers. Bind binds the pad the walk names, a pad iOS sees or
the on-screen gamepad, to the satellite it picked or added by address
(`AppModel+Setup.swift`, `bindDraft`); the apply then speaks on the
controller's row on the Controllers tab.

## Feedback

Nothing happens under the hood without the person seeing it. Each intent
that waits or can fail reports through a fact ([ARCHITECTURE.md](ARCHITECTURE.md),
rule 11), and a mapper words every case; `FeedbackTests` pins that every
state, health, phase and failure has words of its own.

| The person | The fact that reports it | Where it shows |
|---|---|---|
| taps Connect on a row or a page, Reconnect on a row, a page or the accessory, or binds a pad to a resting PC | `ConnectionState.connecting` on the PC; `LinkHealth.connecting` on each pad bound to it; `SessionPhase.reconnecting` while the PC carries pads and no session is up | the row's spinner and "Connecting…" with Cancel under the leading swipe and in the menu; the PC page's card with Cancel; the pads' rows and pages, "Living Room PC · Connecting…" with the spinner; the accessory's spinner on every tab; the play pill |
| ...and the attempt fails | `ConnectionFact.notice`, the `ConnectionFailure`, until the next attempt or until the PC is up (`attemptNotice`); `AddedByAddressFact.failure` for a typed PC | the row's and the page's line in the error colour with Connect or Pair to try again; the sheet's error line; the Connections badge |
| ...and the PC comes up | `ConnectionState.online`, `SessionPhase.streaming` | "Online · 4 ms · 2 controllers"; the accessory; the pill |
| watches the PC stop responding | `ConnectionState.unsteady`, `SessionPhase.stoppedResponding`, `LinkHealth.lost` | "Stopped responding · 2 controllers" with Reconnect on the row and the page; the accessory's Reconnect; "Connection lost" on the pads' rows; the badge |
| watches a session open and die with no ack ever coming back (a hotspot that keeps devices apart, a firewall) | `ConnectionFailure.dataPathBlocked`, told by the pool's death handling and kept as the PC's notice through the silent retries; `SessionPhase.failed` while the PC carries pads | "No data gets through to Den PC. The network may block traffic between devices, or the PC’s firewall does." on the row, the page and the accessory, with Reconnect; the badge |
| loses the session to another device | `ConnectionFailure.sessionReplaced`, the retry curve parked | "Another device took over Den PC. Connect to take it back." on the row, the page and the accessory, with Connect or Reconnect |
| waits while a silent retry fails | nothing while the PC is merely off (`needsThePerson` is false for unreachable); the notice when the failure needs them (an identity that changed, a version to update, a session refused) | the row's state alone, or the failure in the error colour |
| binds a pad to a PC that cannot be reached | `ApplyEvent.linkFailed` the moment the reach fails, not when the budget runs out | "The PC didn’t answer in time." with Try again on the pad's row and page; the PC's own failure on its row |
| taps Disconnect or Cancel | `ConnectionState.offline` at once | the row rests |
| taps Forget | the row goes at once; the self-unpair runs behind it | the list |
| binds a pad | `ApplyFact` (`running`, `done`, `failed` with Try again); a failed run's word goes once the person reaches for the PC again or the host carries the pad after all (`dismissFailedApply`, `slotConfirmed`) | the pad's row line with the spinner, its page's BINDING |
| flips a switch or picks Emulate as on a bound pad | `DestinationFact.updating`, the connection's slot sync | "Updating…" under BINDING and on the edit page |
| unbinds a pad | the binding goes at once | the row and the page |
| pairs | `PairingAttempt` (awaiting, submitting, rejected, expired) | the pair sheet |
| adds a PC by address | `AddedByAddressFact` (`reaching`, `failure`); the found row reads `connecting` | the sheet's spinner and error line; the found row |
| streams with an active binding and leaves the phone alone | `LowPowerFact`, counted exactly while the screen is held (`screenHeld`: a streaming session with an active binding and Keep screen on, never one being brought back, stopped responding, failed, carrying no pad or a pad that is away) and the dim is not up | "Low power in 5 s" on the accessory or the play pill, then the dim |
| scans or pulls | `ConnectionsFacts.scanning` | "Searching" in FOUND ON; the pull's spinner until the scan is adopted |
| tips or restores | `SupportFacts.moment` | Support Dish |
| works a Moonlight host | `MoonlightFacts` (pairings in flight, each session's phase, the last word) | the hosts page |

## App Intents

Siri, Spotlight and the Shortcuts app reach Dish through five App Intents
in `Sources/Dish/Intents/`: Open the gamepad, Open the touchpad, Open the
mouse, Dim the screen (`PlayIntents.swift`) and Connect to a PC
(`ConnectToPCIntent.swift`, with `PCEntity` and its `PCQuery` over the
paired PCs, each named as its Connections row names it). Each opens the
app (`supportedModes: .foreground`) and is one navigation event, which it
posts through `IntentRouter`, the seam the scene builds over its
`NavigationStore` and its model's paired PCs and hands to App Intents'
dependency manager: `openPlay(.gamepad)`, `.touchpad`, `.mouse`, `dim`
and `connectTo(id:)`. SwiftUI builds `DishScene` again on its own (a scene
phase change does) and keeps only the first build's `@State`, so the router
is a `@State` too and registers itself from the scene's body, which sees
the kept one, exactly once (`register(with:)`): a second registration while
an intent runs takes away the router the intent resolved, and the intent
traps. The machine's own rules hold, so a play screen ends
a walk it covers and the dim waits under a cover. The engine knows nothing
of the intents.

Three things a probe on the simulator showed decide where the pieces live:

- The App Shortcuts provider (`DishShortcuts`, a phrase and a short title
  per intent) lives in the app target, `App/Sources/DishShortcuts.swift`:
  App Intents drops a provider declared in a package when it merges the
  package's metadata into the app's. The intents it names are therefore
  `public`, the one exception to `DishScene` being the package's only
  public type besides `OrientationLock`.
- No `AppIntentsPackage` is declared on either side. The package's
  intents reach the app's metadata on their own, and an explicit
  `includedPackages` names a type the system looks for as a separate
  bundle's: with the package linked statically, `linkd` refuses the whole
  app ("did not match any imported symbol", then
  `aggregateMetadataIsEmpty`).
- The system reads the intents' words from the app bundle's own tables,
  never from the package's resource bundle, so they live in the app
  target's catalogs: titles, descriptions, the PC's type and parameter
  and the short titles in `App/Resources/Localizable.xcstrings`, and the
  phrases in `App/Resources/AppShortcuts.xcstrings`. They are literals
  App Intents extracts at build time, not `L10n` properties, and
  `AppIntentsLocalizationTests` holds them to the same rules as the
  funnel: every one in its catalog, nothing unused, every language,
  placeholders (`${applicationName}`, `${pc}`) intact.

The intents donate nothing: no `IntentDonationManager`, no
`NSUserActivity`, no indexed entity.

## Hints (TipKit)

Four TipKit hints point at controls the person might miss. Each is a
`Hint` (`HintMappers.swift`) worded by `hintState(_:)` into a `HintState`
(its name in TipKit's store, title, message, glyph, and whether it is
urgent), which the page's state carries and the view anchors with the kit's
`.hint(_:)` modifier, TipKit's own `popoverTip` over `HintTip`; no page
imports TipKit.

| Hint | Points at | Shown | Put to rest by |
|---|---|---|---|
| `supportDish` | The heart on the Controllers toolbar | Once a controller is listed | Support Dish pushed |
| `addController` | Add a controller | Always | Add a controller opened, or a walk that bound a controller |
| `dim` | The session accessory's Dim | While a session streams | The dim risen |

The scene turns TipKit on (`TipKitTips.configure`, at most one hint a day;
TipKit refuses a second configuration, which changes nothing, when SwiftUI
builds the scene again), and the navigation store tells it, through its
`learned` closure,
which hint each event put to rest (`learnedHint(_:from:to:)`). TipKit
keeps what was shown and closed on the device. The UI tests launch with
`-tips_hidden YES`, which leaves TipKit unconfigured, so no popover covers
what they tap.

## View purity

A view is layout. The scene hands the shell two objects, `AppModel` and
`NavigationStore`, and no engine object besides; everything else a page draws
is a published fact of the model, read from the slice the page maps
(`controllersFacts`, `connectionsFacts`, `sessionFacts`, `preferencesFacts`,
`forwardingFacts`, `supportFacts`, `playFacts`, `setup`, `diagnosticsFacts`)
and turned into the page's state by its mapper; `shellFacts`, the whole, is
Diagnostics' alone (V14). Every setter a page reaches is an intent: Settings' are in
`AppModel+Preferences.swift`, the setup cover's in `AppModel+Setup.swift`.

[`ViewPurityTests`](../Tests/ArchitectureTests/ViewPurityTests.swift) holds
every file under `Sources/Dish` that declares a `View` to these rules, line
by line (a whole-line comment is not code), exactly as the test implements
them; V13 holds every file under `Sources/Dish` but the scene's own:

| # | Rule | Caught by | Where |
|---|---|---|---|
| V1 | No clock | `Date()`, `TimelineView` | every view |
| V2 | No IO | `UIPasteboard`, `UIApplication`, `UserDefaults`, `URLSession`, `Bundle.main`, `UIDevice` | every view |
| V3 | No waiting | `Task.sleep`, `Timer.`, `DispatchQueue.` | every view |
| V4 | No subscriptions | `.sink(`, `withObservationTracking` | every view |
| V5 | No formatting | `String(format:`, `.formatted(`, any `...Formatter` | every view |
| V6 | Two objects observed | an `@Environment(Type.self)` of any type but `AppModel` and `NavigationStore`; `@Bindable`, `@ObservedObject`, `@StateObject` and `@EnvironmentObject` nowhere under `Sources/Dish` | every file under `Sources/Dish` |
| V7 | No engine objects | `localNetwork.`, `preferences.`, `onboarding.`, `appearance.`, `device.`, `streaming.`, `setupSource.`, `stores.` | every view |
| V8 | The model is facts and intents | `model.<name>` where `<name>` is neither a fact (a non-private `var` of an `AppModel` file) nor an intent (a `func` of one) | every view |
| V9 | No decision on the model | `if` / `guard` / `switch` over a `model.` fact, a ternary on `model....`, a lookup (`.first`, `.filter`, `.contains`, `.isEmpty`, `.count`, `.map`) on a fact; an intent's answer is the model's decision and passes | every view |
| V10 | No token picked | a ternary between `DishTheme` / `DishFont` tokens or `Color.clear` | pages |
| V11 | No boolean rules | `&&`, `\|\|` | pages |
| V12 | No fallback words | `??`, `.isEmpty ?` | pages |
| V13 | No window traits | `@Environment(\.horizontalSizeClass)`, `@Environment(\.verticalSizeClass)`, `userInterfaceIdiom` | every file under `Sources/Dish` but the scene and its seams (`DishScene.swift`, `Scene/`, `ShellEnvironment.swift`); a page takes `windowFacts` from the environment and hands it to its mapper |
| V14 | A page reads its slice | `model.shellFacts` anywhere but `DiagnosticsPage.swift`, the one page that reads across the slices | every view |

"Pages" are every view but the components, which own their states (K2): the
kit and `Theme.swift`. A choice a page would have made is a mapper's: a colour
is a function returning the token (`destinationMark`, `connectionMark`), an
enablement rule a flag in the state (`ReviewStepState.motionEnabled`), a
fallback word the state's string (`deviceNameText`, which words "iPhone" when
the stored name is empty). `DishScene.swift` is the scene, not a view, and the sweep checks it
declares none; its seams under `Scene/` (the orientation lock, the window's
reader, a modifier) declare none either, and the environment keys it fills
are in `UI/Shell/ShellEnvironment.swift`, which declares no view.

[`NavigationCoverageTests`](../Tests/ArchitectureTests/NavigationCoverageTests.swift)
keeps the map whole: every `Tab` and `Page` case has its title worded in
`ShellMappers` (`tabTitle`, `pageTitle`), its `Sources/Dish/UI/Pages/<Name>Page.swift`,
its `Tests/DishTests/Mappers/<Name>MappersTests.swift` and a branch of the
shell's root or pushed switch, and every `Cover` case has its
`Sources/Dish/UI/Setup/<Name>Cover.swift` and a branch of the cover switch.

## Kit rules

A kit component lives in `Sources/Dish/UI/Kit/` and is drawn from any page's
state. The desktops' C1 to C8, adapted:

| # | Rule |
|---|---|
| K1 | **Two pages that would draw the same thing use a kit component.** One that has a variant is still a kit component. |
| K2 | **A kit component owns its own states.** A page never sets an opacity to say disabled or draws a pressed wash around one. |
| K3 | **A kit component never reads the domain.** It imports SwiftUI and Foundation only (and TipKit, for `HintTip` alone), reads no model from the environment and binds to none (`ImportBoundariesTests.testAKitComponentReadsNoDomain`); it takes values, tokens and closures, and the page hands it its state. |
| K4 | **One name per colour.** A tinted colour is its own `DishTheme` token, never a token times an alpha (`ThemeTokenTests.testAViewDerivesNoColourFromAToken`). |
| K5 | **Colours stay tokens.** A component passes `Color` tokens through and never builds one from components or hex (`ThemeTokenTests.testAViewWritesNoRawColour`). |
| K6 | **Every state a component can be in is reachable from a mapper test.** A state no test builds is not shipped. |
| K7 | **Tokens only.** A kit component sets no raw spacing, padding, corner, frame or glyph size: each is a `DishSize` or `DishSpace` token (`ThemeTokenTests.testAKitComponentSetsNoRawSize`, which rejects a digit after `spacing`, `cornerRadius`, `width`, `height`, `size`, `minLength`, `minWidth`, `minHeight`, `lineWidth` or `.padding(`). |
| K8 | **A glyph is never recoloured by state inside the component.** `RowGlyph` takes its tint and fill as values from the mapper's state; state colour lives in the dot and the chip. |
| K9 | **Every control answers the finger.** A control that stands on its own takes a kit button style (`.card`, `.capsule`, `.round`, `DishCardActionStyle`, `DishFixButtonStyle`: the pressed wash, the shrink, the hover, the disabled fade of DESIGN.md's "Interaction states"), a list row that opens a page or a link, or acts, is a `RowButton` (the whole cell washes, since iOS draws no highlight of its own over a row on the surface colour; `NavigationLink` and `Link` are used nowhere), a split list's rows take `selectedRow(_:)` so the one the detail shows is tinted, and anything else takes a system style that draws its own states; `.plain` and `.borderless` are used nowhere under `Sources/Dish`, a kit file that draws a `Button` names its style, and a control that tracks a finger reads it from `onFingers(_:_:)`, the kit's touch surface, so `DragGesture` and `SpatialEventGesture` are used nowhere under `Sources/Dish` (`InteractionFeedbackTests`). |

Today's kit: `Chip` (BEST, FASTEST, FAST; a tone is `success` or `primary`),
`RowGlyph` (the rounded tile at the head of a row), `ControllerCardView` and
`PcCardView` (fluid Dish 1.0 cards with `SlotMeterView`), `Messages`
(`BlockerCard`, `ErrorBanner`, `Callout`, `NotificationToastHost`,
`ApplyOverlay`), `SessionBar` (the multi-PC session accessory, compact in
`CompactHeight` with height-bounded expanded list), `PinCells`, `RowActions`,
`ForgetDialog`, `HintTip` with `.hint(_:)`, `ButtonStyles` (`PressStyle` as
`.card`, `.capsule` and `.round`, `DishCardActionStyle`, `DishFixButtonStyle`,
and `RowButton`), and the play screens' controls:
`FaceButton`, `RoundPadButton`, `ShoulderButton`, `HoldPanel`,
`PadStickControl`, `TriggerRail`, `DirectionPad`, `MovePad`, `ScrollStrip`,
`TwoFingerSurface`, `Trackpad` (the gamepad's own touchpad: two slots and a
tap, `isTap`, for its click) and `PlayPill`, each reading its fingers from
`onFingers(_:_:)` (`Fingers.swift`, the kit's touch surface: UIKit's own touch
delivery in the control's shape, a ledger of the fingers in landing order and
the pure rules over it, `leadFinger`, `holding`, `scrollStep` and
`slotFingers`, tested in `FingersTests`) and reporting its own finger in its
own units (a held flag, an offset in radii, a position across the surface) for
the page to turn into the reducer's event. `PadStickControl`, `FaceButton`,
`DirectionPad` and `TriggerRail` take their measures as values (a stick's
base and thumb, a face's diameter, an arm's side, a rail's breadth), which
the gamepad hands them from `PadMetrics`: the phone's, or an iPad's on its
side. `SectionEyebrow` and `StatusDot` live
in `Theme.swift` and follow the same rules. The setup chrome's own pieces are
in `UI/Setup/SetupKit.swift` and are host views, not kit: they are built from
a step's state and may use the environment's `openURL`.

## Keyboard

No shortcuts of Dish's own. On an iPad with a keyboard the system's own
focus moves through the sidebar and a split's list, which selects with it
like a tap. VoiceOver labels are part of the views (the Dim button
name themselves, the glyph tiles hide from VoiceOver, the dim is an
accessibility button), and every row text is a Dynamic Type style.
