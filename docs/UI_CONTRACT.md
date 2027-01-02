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
| `pairingChanged(serverId:)` | The engine's pairing card opened on a satellite (a Pair, or a PC that asked for a PIN as it was connected to): the pair sheet shows it, in place of an address sheet. The card closed, paired or cancelled in the engine: the pair sheet lowers with nothing left to cancel. |
| `openSetup(SetupEntry)` | Raise the setup cover over whatever covered the tabs and start the walk (effect `startSetup(entry)`). |
| `setupEnded(SetupEnding)` | Lower the setup cover, select Home and complete the welcome (effects `endSetup`, `markWelcomeComplete`). Both endings, `bound` and `skipped`, do the same. Ignored while no setup cover is up. |
| `dim` | Lay the dim over whatever is on screen (`NavigationState.dimmed`): the tabs, a sheet, the setup walk or a play screen, none of which moves under it. Ignored while dimmed already. The accessory's Dim sends it, and the shell when the low-power countdown ends (`SettingsStore.lowPowerDue`); `dimAllowed(_:)` says when the countdown may run: whenever the dim is not up. |
| `wake` | Lift the dim. Ignored unless it is up. The scene's `TouchWatcher` sends it on any touch while dimmed, so a touch anywhere wakes. |
| `coverDismissed` | The system lowered the cover (a swipe down, a scene change). Setup ends as a skip, play as a close. |
| `connectTo(id:)` | Siri, Spotlight or Shortcuts' Connect to a PC (an App Intent, below): the engine reaches for the PC (effect `connect(id:)`) and, while the tabs are on screen, the PC's page shows alone on Connections, the dim lifting and a sheet going with its pairing. Under play or the setup walk nothing moves but the effect. |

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
started, so the tabs never flash; a later launch starts on Home with no
cover.

The four tabs, in tab-bar order: **Home** (`house`), **Controllers**
(`gamecontroller`), **Connections** (the antenna stand-in for the Satellite
glyph) and **Settings** (`gearshape`). The pushed pages are **Name on your PC**
(`Page.deviceName`, pushed from Settings), a **controller's page**
(`Page.controller(id:)`, from its card or Controller settings in the editor),
**Edit binding** (`Page.editBinding(controllerId:preselectedPcId:)`, from a
binding, controller or PC), a **PC's page** (`Page.pcDetail(id:)`, from a
paired Satellite or Moonlight PC), **Help & FAQ** (`Page.help`,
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
  screens (Controller detail, Edit binding, PC detail, Settings, Diagnostics,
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

### Home inventory (D-89)

One scroll area skips empty sections. Active bindings includes saved,
waiting and failed routes. Each card retains the route, battery and most
important status. Emulate as shares a row with the slot. To PC and From PC
show the live features as monochrome icons. A dash means the direction is
empty. An ellipsis replaces whole icons, and VoiceOver and Edit binding
give the full lists with their destination. Rates keep latency and include
input and motion for physical controllers or motion and touch on screen,
where supported. Each Hz reading has its source glyph and spoken label.
Direction captions sit above the full-width icon rows. When the readings
outgrow the available width, the card stacks them with their source glyphs.

A paused route mutes the saved details and replaces rates with Paused.
The card body and Edit binding open the same editor. Context commands
keep the other actions. Available controllers reuses the hardware cards
for unbound physical controllers, connected first. Available connections
reuses the saved PC cards. Connected PCs sort by this client's confirmed
live bindings, most first, then connected or ready PCs with none, followed
by disconnected PCs. Ties keep inventory order. Discovery and known-full
online PCs stay in Connections. Add a binding shares the native toolbar
with the Home title from the start, using `.inlineLarge` or `.inline` in
compact height (D-90). The plus keeps its spoken name when space is tight.
When all sections are empty a single large action starts the same setup flow.

### The session accessory

The shell attaches the native tab bar accessory only for sessions it still
manages. A paired or ready PC alone leaves it hidden. Multiple sessions
retain a list of named actions for each PC and grouped recovery.

- **Expanded**, with the tab bar at full height: the PC's name over
  "Streaming · 3 pads · 4 ms" and a Dim button (moon); the on-screen
  gamepad opens from the binding editor or context menu. A
  `stoppedResponding` session, one whose heartbeat acks
  falter, draws "Stopped responding" in the error colour with a Reconnect
  button, the Connections tab wears its badge (`connectionsBadge`: that
  PC, plus every paired PC whose key was revoked or whose last attempt
  failed), and the affected binding menus on Home offer Reconnect (D4; the engine's `linkHealth` reads a faltering link
  as lost). A `reconnecting` session, the PC the person reached for while
  it carries pads and no session is up, draws "Connecting…" under the PC's
  name with a spinner and no button, and goes as the session comes up or
  the reach ends; a silent retry never shows it. A `failed` session, the
  PC with pads bound whose rows carry a failure (`ConnectionFact.notice`,
  such as the data path the network blocks or a session another device
  took), draws that failure's words in the error colour with Reconnect, so
  the reason reaches every tab. While the low-power
  countdown runs its last five seconds, the streaming line reads "Low
  power in 5 s" and the compact control speaks the summary.
- **Compact** uses 44 pt round controls. The chevron toggles the full
  accessory or opens the controls sheet when landscape height or the
  minimized tab bar forces inline placement. Dim and recovery follow
  session state. Open mouse requires a single eligible destination.
  The collapsed accessory has no text, count, dot or microphone.

- A Reconnect whose closure is nil is left out. Dim sends `navigation.send(.dim)`;
  Reconnect calls `reconnectSession` on `ConnectionsStore` for one PC, or
  `reconnectAllFailed` for the grouped recovery, which closes each faltering
  session and opens it again. TipKit's dim hint points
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
  on-screen controller's binding. The gamepad's switches live on the
  controller's page. Open mouse belongs to the PC that grants it. The
  gamepad includes its own touchpad, with a tap for its click. The mouse
  and the touchpad wear their glyphs beside their names. Open touchpad
  targets the selected controller through `aimPlay(at:)`. Its touches go
  through that pad's slot, whose descriptor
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
  draws the clock from `ConnectionsStore.clockNow` (the dim runs the clock while it is
  up) and, while a session is up, the session card: the accessory's own
  line and each bound pad's level (`dimCoverState`). It is raised by the
  accessory's Dim, and by the shell when the low-power countdown ends:
  exactly while Dish holds the screen on (`screenHeld`: a session streaming
  with an active binding and Keep screen on set), on whatever screen, the
  engine's `LowPowerWatch` counts the seconds without a touch on the phone
  up to Settings › Dim screen after (the `TouchWatcher` reports each touch;
  controller input never counts), and the shell sends `dim` when it is due
  and tells the engine so (`lowPowerHandled`). While the dim is up the scene's
  `ScreenDimmer`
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
sheet its draft and whether the engine refused it.

- **Pair with a PC** (`PairSheet`, B5): from Pair on a found or revoked row,
  Re-pair on a PC's page, a PC that wants a PIN on Pick your PC, and from the
  engine itself when a PC connected to by address asks for one
  (the shell's `onChange(of: connectionsStore.activePairingSheetId)` sends
  `pairingChanged`). The card is `pairSheetState(pairing:serverId:deviceName:typed:)`
  over `connectionsStore.openPairing`: the satellite's PIN typed into as many cells as
  the engine's PIN has (`pairingPinDigits`, the field over the cells sending
  a whole PIN through `submitPin`), the hint where it is on the PC, "or", the
  request card (this iPhone's code, "Waiting · 1:58", the time left of what
  the satellite keeps the request (the engine's `ApprovalPolling`) counted
  down as each approval poll moves the attempt's `elapsedMs`, with no line of
  its own for the expiry; approved;
  declined or expired with Try again, which is `newCode`), and Rename this
  iPhone, which edits the name through `renameThisIPhone` so the request is
  filed again under it. A refused PIN is worded on the card and clears the
  cells. The sheet lowers when the engine's card closes: paired (on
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
  `closeSheet`. The port behind all of it is `ControllersFacts.port`, read once
  by the scene from the hardware's model identifier; the same fact words
  an attached pad's link "Lightning" in place of "USB-C", gives Help &
  FAQ its "My wired controller doesn't show up" question, and lets Add a
  controller's hint name the adapter.

### The scene

[`DishScene`](../Sources/Dish/DishScene.swift) is not a view. It builds
`AppContainer` and `NavigationStore` once, injects the container's six stores
(`.dishStores(container)`) and the navigation store, passes down `settingsURL`,
`appVersion` and `thirdPartyNotice` (the values only UIKit and the bundles can
give, so no view reads UIKit or a bundle), sets `.preferredColorScheme` from
`settingsStore.preferencesFacts.appearance` through `colorScheme(for:)`, and sets
`UIApplication.shared.isIdleTimerDisabled` from `idleTimerDisabled(sessions:preferences:pictureHoldingAwake:)`: the engine's `screenHeld`, held only while a session streams with an active binding (a pad iOS lists, or the on-screen controller while its screen is up) and Keep screen on is set, or a picture stream that holds the screen awake, so a PC that stopped answering, a bare connection or a binding whose pad is away lets the phone lock like any other app,
in an `onChange`. It reads the
device's idiom once, gives the `OrientationLock` its first answer for that
device before UIKit asks (`follow(_:)`), turns the window as the cover
changes, and puts `WindowReader` at the window's root, the one reader of the
window's size classes and shape, which hands them down as `windowFacts`.
It also turns TipKit on (`TipKitTips.configure`, unless the defaults say
`tips_hidden`),
hands the navigation store TipKit's `learned` and `ConnectionsStore`'s `connect`,
and hands App Intents the `IntentRouter` they post through, once, from its
body (`AppDependencyManager.shared`, a host singleton read only here).

## Pages

A page is `Sources/Dish/UI/Pages/<Name>Page.swift`, with its sections as
further `View` types in the same folder (`ControllerSections.swift`,
`SettingsSections.swift`). Fluid cards (`BindingCardView`, `ControllerCardView`, `PcCardView`,
`SlotMeterView`) live in `Sources/Dish/UI/Kit/`. A page that is a tab root
is a thin view that reads its stores' fact slices (`controllersFacts`,
`connectionsFacts`, `sessionFacts`, ...), builds its state with its mapper
and hands it to a `<Name>PageBody` that draws the state, so a preview can draw
any state without an engine.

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
3. **Intents only.** A user action is a call on one of the six UI stores or an
   event to the `NavigationStore`.
4. **Lifecycle hooks forward.** `onAppear` and `onDisappear` call
   `pageAppeared(...)` and `pageDisappeared(...)` on a store the page already
   reads for its facts, and nothing else;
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
| `HomePage` | `HomePageState` | `homePageState` | The three Home inventories use two columns at 668 pt of clear width. Rate changes update only the live label. |
| `ControllersPage` | `ControllersPageState` | `controllersPageState` | Hardware cards list the connection, capabilities and binding of each attached, on-screen or remembered controller. Tap a card for its settings. Bind or Open binding opens the editor. |
| `ConnectionsPage` | `ConnectionsPageState` (`title`, `add`, `ConnectionsContent`: `denied`, `empty`, `list`) | `connectionsPageState(facts:settingsURL:words:)`, over `ConnectionsFacts` | Fluid `PcCardView` cards for PAIRED and FOUND ON PCs (with adaptive `SlotMeterView`, Protocol v5 Open mouse, context menu, and Forget dialog), Moonlight hosts card, pull-to-refresh, Local Network denied blocker, and `+` toolbar Add by address (plus `Scan` when split). |
| `SettingsPage` | `SettingsPageState` | `settingsPageState(preferences:forwarding:steamBluetooth:controllerDb:appVersion:words:)` | Canonical 9-section Settings tab (D-72) capped at `contentMaxReading` (`680 pt`), Support Dish LAST in Section 9 (About and Support Dish). |
| `DiagnosticsPage` | `DiagnosticsPageState` | `diagnosticsPageState(facts:appVersion:locale:timeZone:words:)` | DISH, report/question actions, CONNECTIONS (Satellite + Moonlight), CONTROLLERS (with `Test this controller` -> `BenchPage`), optional LOCK STATISTICS, and EVENTS flight recorder, capped at `680 pt`. |
| `HelpPage` | `HelpPageState` | `helpPageState(port:words:)` | Walk me through setup (`openSetup(.guide)`), then CONCEPTS, BEST PERFORMANCE, TROUBLESHOOTING (one question more on a Lightning iPhone: the wired pad that never shows up) and ABOUT DISH as `DisclosureGroup`s, then LINKS. |
| `SupportPage` | `SupportPageState` (`SupportShelfState`: `loading`, `tips`, `unavailable`; `SupportNoticeState`: `none`, `thanks`, `note`) | `supportPageState(support:words:)` | The heart, the pitch, the three tips with StoreKit's own prices (`settingsStore.tip`), the outcome, and Restore purchases (`settingsStore.restoreTips`); `onAppear` sends `pageAppeared(.support)`, which loads the shelf. |
| `LicensesPage` | `LicensesPageState` (`LicensesContent`: `missing` or `notice`) | `licensesPageState(notice:appVersion:words:)` | The bundled `THIRD_PARTY.md`, handed down by the scene as `\.thirdPartyNotice`, then the LGPL notice and "Dish 0.1.0 · TinkerNorth · LGPL-3.0". |
| `ControllerPage` | `ControllerPageState` | `controllerPageState` | Hardware preferences take effect immediately. The page offers supported features including the light bar, capabilities, tuning and tests. The on-screen controller has its skin and Arrange controls here. A remembered offline controller can be forgotten. |
| `EditBindingPage` | `EditBindingPageState` | `editBindingPageState` | Destination and Emulate as form one draft. What reaches your game shows the effect of the choices. Bind or Apply sends the draft. Cancel or Discard leaves it unapplied. The N-14 guard protects a changed draft when a navigation event would remove it. Controller settings opens the hardware page above the draft. A live binding can open its gamepad or touchpad. |
| `PcDetailPage` | `PcDetailPageState` | `pcDetailPageState` | Shows PC identity, capabilities, slot use and connection actions. Live telemetry updates in a separate view. Copy address and Edit address act on this PC. A bound controller opens its editor. Bind a controller offers eligible controllers when capacity and pairing allow, with the PC selected. Open mouse acts on a session that permits it. Forget asks first. |
| `BenchPage` | `BenchPageState` (`BenchContent`: `pad` or `gone`) | `benchPageState(id:facts:words:)`, over `BenchFacts` | Controller tests, the support contract's bench, titled for the tests and subtitled with the pad's name: the intro, then a section for each item the pad's path carries (`benchReach`, `benchTests`) and none for an item it cannot, each a `RowButton` per test under its eyebrow with what the tests do beneath: RUMBLE (Weak motor, Strong motor, Both motors; the on-screen controller's one Short buzz on the phone), TRIGGER RUMBLE (each trigger's motor and both), LIGHT BAR (the cycle), PLAYER LEDS (the cycle), ADAPTIVE TRIGGERS (Trigger resistance) and STICK TESTS (the drift and range tests with the countdown, then the result, as a line in mono); "Nothing on this controller’s path can be tested from here." for a path that carries none. A tap calls `runBenchTest`; while the pad runs a test every row waits (`enabled`) and the running one spins. DID IT WORK? asks after a test ends ("Weak motor: did it work?") with It worked and It didn’t work (`answerBenchTest`), and lists the answers, newest first, with the hint before any. A pad that left shows "This controller isn’t connected to your iPhone." |
| `DeviceNamePage` | `DeviceNamePageState` | `deviceNamePageState(preferences:words:)` | A text field whose draft is the page's own `@State`, committed with `setDeviceName`. |
| `DeadZonesPage` | `DeadZonesPageState` (`DeadZonesContent`: `pad` or `gone`) | `deadZonesPageState(id:controllers:zones:words:)` | A controller's Dead zones: the stick and trigger dead zones as sliders over the desktops' 0 to 30 percent with a readout each, through `setStickDeadzone` and `setTriggerDeadzone` as they move, and Reset to defaults through `resetDeadzones`; the page's subtitle is the pad's name, and a pad that left shows "This controller isn’t connected to your iPhone." |
| `PairSheet` | `PairSheetState` (`card(PairCardState)` or `ended`) | `pairSheetState(pairing:serverId:deviceName:typed:words:)` | "The sheets" above: the cells, the request with its code, the outcomes and Rename this iPhone. |
| `AddByAddressSheet` | `AddByAddressSheetState` | `addByAddressSheetState(draft:rejected:connecting:lastEvent:words:)` | "The sheets" above: the field, the default port, Connect with its spinner, the refusal or the failure. |
| `LightningAdapterSheet` | `LightningAdapterSheetState` | `lightningAdapterSheetState(words:)` | "The sheets" above: the phone, the adapter and the controller, why a cable alone will not do, the three steps, the Bluetooth aside, Apple's page and Done. |
| the shell | `[TabItemState]`, `SessionBarState?`, `TabLayout`, `RowOpening`, `TabDetailState` | `shellTabItems(connectionsBadge:words:)`, `sessionBarState(sessions:lowPower:words:)`, `idleTimerDisabled(sessions:preferences:)`, `tabLayout(_:window:)`, `rowOpening(_:layout:)`, `listSelection(_:layout:)`, `tabDetailState(_:opened:controllers:paired:words:)` | The tab titles, symbols and the Connections badge (the session's PC that stopped responding, plus every paired PC whose key was revoked or whose last attempt failed); `ShellTabsHost` and `SessionAccessoryContent` isolating 1 Hz session ticks away from active tab stacks; on an iPad, which tabs split, what a row does in each layout, and the column beside a split's list. |

### Card context menus and pull to refresh

Binding, controller and PC cards offer their actions under a long press
(`CardContextMenu` with `26 pt` continuous preview corners and `D-49`'s three
semantic SwiftUI `Section` groups: `Open`, state-available actions shown only
when applicable and never dimmed, and destructive `Unbind` or `Forget`). Every
menu is a fact of the card's mapper, `RowActionsState`, drawn by `RowMenu` and
handed to the page's own `act`, which calls the same intents the controller's
and the PC's pages do. A card with nothing to offer (`state.isEmpty`, such as
an unsupported pad `C13`) attaches no context menu. Cards have no `.swipeActions`
and no `Bind to` submenu (`D-85`, `D-87`).

| Card | Group 1 (Open) | Group 2 (State-available) | Group 3 (Destructive) |
|---|---|---|---|
| A binding | Open | Edit binding, available play and recovery actions | Unbind |
| A bound controller, including the on-screen controller | Open | Open binding | Unbind |
| An unbound controller | Open | Bind while connected | |
| A pad Dish cannot read (`C13`) | | | |
| A paired PC, online | Open | Open mouse (when permitted on online Satellite v5), Disconnect | Forget |
| A paired PC, stopped responding (`.unsteady`) | Open | Reconnect, Disconnect | Forget |
| A paired PC, connecting | Open | Cancel | Forget |
| A paired PC, offline | Open | Connect (plus Re-pair only when pairing is needed) | Forget |
| A paired PC whose key was revoked (`.needsPairing`) | Open | Re-pair | Forget |
| A PC found on the network, or typed by its address and not yet paired | | Pair | |

Unbind follows `D-71` everywhere: while streaming it asks first in a destructive
confirmation dialog, and while idle it unbinds immediately with an Undo toast.
Forget asks first in `ForgetDialog` (over `forgetState(bound:)`), and only the
dialog's Forget calls `forget`. Re-pair and Pair open the pair sheet, Connect,
Reconnect, Cancel, and Disconnect call the matching connection intents, Open
opens the editor, controller or PC detail page, and Open gamepad / Open mouse / Open
touchpad aim and open the play cover.

Pull to refresh on Home and Connections (`RefreshableWhenPrimed`) is gated on
`localNetworkPrimed && localNetwork != .denied` (`D-67`, `D-83.1`) and calls
`refreshConnections`, the person's own scan through the Local Network seam,
which returns once discovery has adopted the scan. Connections and the
Bluetooth and PC steps in Setup keep one labelled progress row above
the scroll view in the pane that shows results (D-90). Pairing and
address checks stay in their own sheets.

On iPhone, tapping “Searching…” in an opaque top safe-area inset opened
the PC that had scrolled underneath it. The status and the list now occupy
separate rows in a `VStack` so their touch areas never overlap. Only the
status row appears or disappears. The same list keeps its scroll position
and handles pull to refresh.

### The setup cover

`SetupCover` is a `NavigationStack` hosting one step at a time, chosen by
`setupCoverState(setup:inputs:width:widthClass:)` from `controllersStore.setup`,
under the system toolbar:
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
| Binding · 3 of 3 | `ReviewStep` | `ReviewStepState` | The pad and the PC (a PC added by address is named once it is paired, from `ConnectionsFacts.addedByAddress`; until then "A PC by address", still to pair), Emulate as (DualSense, DualShock 4, Xbox Wireless, Switch Pro, DualSense Edge), the Motion switch, the Sends to PC and Gets back columns, and Bind. |

Skip and Bind both send `setupEnded` and return to Home. Bind calls
`bindSetup` on `ControllersStore`, and `SetupWizardCoordinator` binds the
selected controller and PC (`bindDraft`). Home shows the resulting binding.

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
| scans or pulls | `ConnectionsFacts.scanning` | Connections keeps progress above the list. A pull shows native feedback until the scan is adopted. |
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
`NavigationStore` and its `ConnectionsStore`'s paired PCs and hands to App Intents'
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

A view is layout. The scene hands the shell the six narrow UI stores of
`Sources/DishEngine/UIState/` and `NavigationStore`, and no engine object
besides; the Apple TV's scene hands its shell the same six and `TVShellState`.
Everything a page draws is a published fact of a store, read from the slice
the page maps (`controllersFacts`, `connectionsFacts`, `sessionFacts`,
`preferencesFacts`, `forwardingFacts`, `supportFacts`, `playFacts`, `setup`,
`diagnosticsFacts`) and turned into the page's state by its mapper; no store
vends a whole and no view names one (V14). Every setter a page reaches is an
intent of a store, which forwards to the coordinator that owns the behaviour:
Settings' are on `SettingsStore` (`AppLifecycleCoordinator` behind it), the
setup cover's on `ControllersStore` (`SetupWizardCoordinator`).

[`ViewPurityTests`](../Tests/ArchitectureTests/ViewPurityTests.swift) and
[`StoreUsePurityTests`](../Tests/ArchitectureTests/StoreUsePurityTests.swift)
hold every file under `Sources/Dish` and `Sources/DishTV` that declares or
extends a `View`, and every file there that holds a store, to these rules,
line by line (a whole-line comment is not code), exactly as the tests
implement them. The scene seams are left out of the sweep and declare no view:
`DishScene.swift`, `Scene/` and `UI/Shell/ShellEnvironment.swift` on iOS;
`DishTVScene.swift`, `Navigation/`, `TopShelf/` and the input and display
hosts under `Play/` (`TVPlayInputHost.swift`, `TVPlayInputPolicy.swift`,
`TVDisplayModeController.swift`) on tvOS.

| # | Rule | Caught by | Where |
|---|---|---|---|
| V1 | No clock | `Date()`, `TimelineView` | every view |
| V2 | No IO | `UIPasteboard`, `UIApplication`, `UserDefaults`, `URLSession`, `Bundle.main`, `UIDevice`, `ProcessInfo.processInfo`, `UIScreen.main` | every view |
| V3 | No waiting | `Task.sleep`, `Timer.`, `DispatchQueue.` | every view, and every file under `Sources/DishTV` |
| V4 | No subscriptions | `.sink(`, `withObservationTracking` | every view |
| V5 | No formatting | `String(format:`, `.formatted(`, any `...Formatter` | every view |
| V6 | Narrow stores observed | an `@Environment(Type.self)` of any type but the six stores (`ConnectionsStore`, `ControllersStore`, `DiagnosticsStore`, `LibraryStore`, `PlaySessionStore`, `SettingsStore`) and `NavigationStore`, with `TVShellState` beside them under `Sources/DishTV`; `@Bindable`, `@ObservedObject`, `@StateObject` and `@EnvironmentObject` anywhere | every file under `Sources/Dish` and `Sources/DishTV` |
| V7 | No engine objects | `localNetwork.`, `preferences.`, `onboarding.`, `appearance.`, `device.`, `streaming.`, `setupSource.`, `stores.`, `screen.`, `wifi.`, `moonlight.`, `hub.`, `container.`, `coordinators.`, `network.`, `diagnostics.`, `diagnosticsLog.`, `mediaHost.`, `multiStream.`, `restGateway.`, `closeWatch.`, `castController.`, `reconfigurator.`, `settings.`, `pads.`, `input.`, `store.` | every view |
| V8 | A store is facts and intents | `<store>.<name>` where `<name>` is neither a fact (a `var` its `Sources/DishEngine/UIState/<Store>.swift` declares) nor an intent (a `func` of it); a store under a second name (`let store = libraryStore`, a capture list that renames it) | every file that holds a store |
| V9 | No decision on a store | `if` / `guard` / `while` / `switch` / `where`, a ternary, a comparison or a collection lookup on a store fact, whether read off the store, bound to a local, iterated in a loop, or handed in as a parameter or property typed as an engine read model (struct or enum; events such as `ScreenEventEnvelope` excluded); an intent's answer is the engine's decision and passes | every view and every file that holds a store |
| V10 | No token picked | a ternary between `DishTheme` / `DishFont` tokens or `Color.clear` | pages |
| V11 | No boolean rules | `&&`, `\|\|` | pages, and every other file that holds a store |
| V12 | No fallback words | `??`, `.isEmpty ?` | pages, and every other file that holds a store |
| V13 | No window traits | `@Environment(\.horizontalSizeClass)`, `@Environment(\.verticalSizeClass)`, `userInterfaceIdiom` | every file under `Sources/Dish` but the scene and its seams (`DishScene.swift`, `Scene/`, `ShellEnvironment.swift`); a page takes `windowFacts` from the environment and hands it to its mapper |
| V14 | A page reads its narrow slice | `shellFacts` or `screenPlayFacts` named by a view or declared by a store; `homePlayCardsFacts` in `TVShellView`; `playOverlayFacts` in Home / PC Detail pages | every view, and the six stores under `Sources/DishEngine/UIState` |
| V15 | Store-member budget | more than 20 distinct `<store>.<member>` accesses in one file; no file stands above the budget, and one that ever does is recorded at its count in `StoreUsePurityTests` and may only shrink | every file that holds a store |

"Pages" are every view but the components, which own their states (K2): the
kit of each library (`Sources/Dish/UI/Kit/`, `Sources/DishTV/Kit/`) and
`Theme.swift`. A choice a page would have made is a mapper's: a colour
is a function returning the token (`destinationMark`, `connectionMark`), an
enablement rule a flag in the state (`ReviewStepState.motionEnabled`), a
fallback word the state's string (`deviceNameText`, which words "iPhone" when
the stored name is empty). `DishScene.swift` is the scene, not a view; its
seams under `Scene/` (the orientation lock, the window's reader, a modifier)
are none either, and the environment keys it fills are in
`UI/Shell/ShellEnvironment.swift`. The sweep checks that no scene seam of
either library declares a view, since a view there would be read by no rule.
The V6 and V7 rows above are compared with the lists the test holds, so the
table cannot name a type or an identifier the test does not.

A file holds a store when it injects one (`@Environment(PlaySessionStore.self)`)
or is handed one (a stored property or a parameter typed as one of the six
stores): the views, and the action routers the pages build
(`ConnectionActionRouter`, `ControllerActionRouter`, `PlayActionRouter`,
`TVPlayActionRouter`).
[`StoreUsePurityTests`](../Tests/ArchitectureTests/StoreUsePurityTests.swift)
finds a store by its type in every file of `Sources/Dish` and
`Sources/DishTV` outside the scene seams and the mappers, so a call moved from
a view into a router is still read by V8, V9, V11, V12 and V15. Under V15 a
router is counted on its own, like a view, with the same budget of 20, and
none stands above it: the Arrange editor over a play screen reads its two
stores itself (`PlayPadArrangeEditor`), as the controller page's sheet does,
instead of through the play router. A page reports
its appearance (`pageAppeared`, `pageDisappeared`) through a store it reads
for its own facts, and no file holds a store for that report alone.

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
| K3 | **A kit component never reads the domain.** It imports SwiftUI and Foundation only (and TipKit, for `HintTip` alone), reads no store from the environment and binds to none (`ImportBoundariesTests.testAKitComponentReadsNoDomain`); it takes values, tokens and closures, and the page hands it its state. |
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
