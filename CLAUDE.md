# Kakas

kakas.org on a Garmin watch: a Connect IQ widget (Monkey C) in `garmin/`. The watch signs in and talks to
the site's Supabase by itself: there is no server. It only reads, but for the team's roll call
(ממ"יה). User-facing docs are in Hebrew: [README.md](README.md) and [garmin/README.md](garmin/README.md).

It has a glance (the event now or next, and what is open), a home screen in five styles, the day's
schedule as a native menu, a timeline, a scrolling screen for open items and messages, and the roll call.

It started as Doronn4/kakas-garmin, whose watch goes through a server of its own. That server, its
pairing, installer, store and release tools were taken out here; the history has them.

## Rules

- Never commit a developer key (`*.der`), `garmin/bin/`, a `*.prg`, or a login (an access or refresh token).
- Never ask anyone to paste a login, or the address of a sign-in page, into a chat.
- `Site.mc` holds the site's public (anon) key, which the site gives to every browser. No other key
  belongs in the code.
- Never write to the site beyond the four roll call tables, and test writes only against a fake one.
- The app id in `manifest.xml` is this app's own. Never go back to `d67fa9…` (Doron's app in the store) or use the id
  of a beta: the store refuses both. An update there needs the same id, a higher `version`, and the same developer key.
- No real names, schedules or roll calls in code, tests or pictures.
- Regenerate fonts only with `garmin/tools/make_font.py` (see Fonts below).

## Build, run, install

Needs Java 17+, the Connect IQ SDK 9.3.1 or newer with every device in `manifest.xml`, and a
developer key kept outside the repo:

```sh
openssl genrsa -out key.pem 4096
openssl pkcs8 -topk8 -inform PEM -outform DER -in key.pem -out developer_key.der -nocrypt
cd garmin
monkeyc -f monkey.jungle -d fr265 -o bin/kakas.prg -y <key.der> -w     # and each id in manifest.xml
```

- Builds must pass the default type check with no warnings. The one exception: the Forerunner 645
  Music has no glances, so its build notes that the `(:glance)` annotations and fonts are ignored.
- Simulator: start `<sdk>/bin/simulator`, then `monkeydo bin/kakas.prg fr265`. Ctrl+M shows memory use.
  With several simulators at once, a window sometimes stops repainting: check the log too.
- Test against a fake Supabase: change `Site.URL` in a copy of the project (plain `http` needs "Use
  Device HTTPS Requirements" off). Try what the site can answer: a refused write (403), an ended
  login (400 on a refresh), no answer, a user without permission, one without a team.
- Install: copy the `.prg` to `GARMIN/Apps` over USB. The same app id and key replace the installed
  one and keep its login. Raise `version` in `manifest.xml` for a new build.

## Talking to the site

- `SignIn.mc`: `makeOAuthRequest` shows the site's own Google sign-in on the phone, which returns to an image
  on kakas.org with a one-time code (PKCE; the verifier stays on the watch).
  Garmin Connect shows it as a notification, by Bluetooth only (`phoneConnected`, not `Store.online()`), and the watch is
  not told if it did: on an iPhone that may not send notifications, nothing shows. So it is asked for at each
  opening (up to 1.6.1 not for 10 minutes, while the screen said it was), and after 25 seconds the screen says what to do.
- `Login.mc`: the one place a login is refreshed. Supabase refresh tokens are single use. A lock in Storage
  (`rtLock`) keeps the background and the app from refreshing at the same time, and in one process
  the second waits for the first (`Session.renew()`). A refused token is marked dead (`rtDead`) and never
  sent again: the watch asks for a new sign-in, and keeps a roll call that was not sent. A refresh with
  no answer is sent once more right away, inside Supabase's reuse window. `DirectBase` is what every
  set of requests starts from, and it sends them: a subclass gives it a list (`begin()`), says what each one is
  (`send()`), takes the answers in (`took()`) and goes on when all came (`next()`). Three are out at once in the
  app, one in the background, which has little memory. `keepMe()` keeps my own row ("rme", good for an hour):
  the company, team and arrays, and my role: `ok` may count, `all` sees the company.
- `Direct.mc` builds the summary with the site's own queries and rules (`x-acting-company` header, the
  company and course filters, the personal schedule in place of the others, repeats dropped). `Direct` itself is
  the background's, and small: the day's events, saved at once, and then the counts, each of which may fail
  alone. `Summary.mc` extends it for the app: tomorrow, the lists, forms, feedback and messages. Nothing that
  only the app needs belongs in `Direct`: a class there costs the background memory. The app's fetch is 5
  requests and one more for active feedback forms; my own row is asked for once an hour and
  the course's companies once a day, or when the user asks to refresh. Keep it so: each takes a second or more.
  A list the site refuses keeps its last values (`without()`); no answer at all fails the whole fetch.
- A schedule too big for the memory (-402, -403, or less than `ROOM` left in the background) is read 8 events a
  request (`PAGES`: `e0:events->0` and on, one schedule after another), and so for the rest of that day (`paged`
  in Storage for the background, `pagedApp` for the app).
- `DirectRoll.mc` writes the roll call by the rules of the site's page: the first mark starts the count, an
  ended one is cleared after `auto_clear_minutes`, marks older than a newer count are dropped, and an
  ended count is logged once. The watch has no PATCH, and the Forerunner 265 sends one JSON object in a
  request, so a row is changed by an upsert, one row in each request. It sends up to three at once
  (fewer after `BLE_QUEUE_FULL`), writes marks by a list read in the last 90 seconds without reading it
  again (`RollKept.base`; any failure drops it; not reasons, whose row carries `is_present`), and
  answers the screen before the statistics (`roll_call_mark_log`) go out.
- PostgREST checks column names before RLS: a GET with the public key answers 42703 for a column that
  does not exist, and 42501 (no permission) if all do. One wrong name fails the whole request. `users` has
  `display_name` but no `full_name`; `roll_call_member` has `full_name`.

The summary's keys (short, since watch memory is small): `day`, `upd` (`HH:MM`), `ev` / `ev2` (today's and
tomorrow's events, `[start, end, title, location, kind]`), `inq` (unread inquiries), `lt` / `ltl` (logistics
tasks, a count and a list), `pl` / `pll` (polls), `fm` / `fml` (forms), `dt` / `dtl` (deadlines), `mb` / `mbl`
(feedback), `msg` (`[title, body]`) and `rc` (may count). The kind is one letter from the site's
category: `a` academy, `t` team, `c` company, `b` breaks, `m` meals and prayers, `l` ל"ע, `r` routine, `''`
general. Never fetch `mashov.items`: it is large and nested, and the watch could not parse it (error -400).

## Code map (`garmin/source`)

- `Roll.mc`: the team's roll call, by a swipe to the right on the home screen (in the menu only without a
  touchscreen), for who may count on the site. Everyone else gets no menu item, no setting, and the swipe stays the watch's BACK.
  Counting never waits for the phone. In Storage: `rc` the site's last list, `rcq` the changes not sent yet
  (by person, with times), `rca` an answer the background got, for the app to take in. The app sends from
  `Roll.tick()`, or `Roll.soon()` right after a tap; closed, the background does (`RollSend.mc`), with a run
  every 5 minutes while `rcq` waits (not on the 645 Music: there when the app opens). What was sent is
  removed from `rcq` only if it did not change meanwhile. Signing in again keeps an unsent count if it is the
  same team (`unsure()`); disconnecting erases it. The list is always in order (`kind()`: missing with no
  reason, missing with one, here), so whoever is marked goes down at once and the next one comes under the finger
  (`order()`: the rows stay and get other people, as an open menu ignores `setFocus`). A tap in the first 0.4 seconds
  after that is dropped, and for 2 seconds one that would take back the mark of who came under the finger (`_held`).
  `early()`: a tap in the first 0.7 seconds of a screen is dropped. Without it a double
  tap on a name also wrote the first reason for them, and one on "mark all" confirmed itself. A new screen
  here must call `turned()`.
- `Company.mc`: the whole company's roll call, read only, as the site's own summary: each team, its commander, how
  many are here, who is missing and why. A team is red only if someone is missing with no reason given, and orange
  if everyone missing has one (`unexplained()`). `CompanyView` is one page in two parts: the teams, and under them how
  many are missing with no reason and who, by team. A scroll rests in one part or the other, never between them
  (`rest()`). A team not counted yet is only named there, as all of its people would be missing. A team's page lists only who is missing, in the same order. No text
  there ends in an ellipsis: rows are as tall as the longest needs (`RollDraw.most()`), the title has the commanders'
  full names, and the list of teams shortens them to first names. `Company.on()` picks between it and the team's list: by the role (`samap`,
  `samsap`, or no team of one's own), unless changed in the settings (`sRoll`, which holds the role it was
  changed in, so a new role starts over). Fetched only while open, everyone in one request
  (`split`: a team in each, once a watch could not take it whole). The commanders' names come once a day: the `users`
  table may show only one's own row, and then the site's `getRoster` function has them.
- `KakasApp.mc`: the app, glance and background entry points. The background fetches a lite summary,
  then runs `Alerts`.
- `Alerts.mc` (background scope: the glance has no memory for the day's events): alerts before
  events and the morning brief, as `Background.requestApplicationWake` (the watch buzzes and offers to open the app). It also sets the
  next background run: just before the next alert, else in 15 minutes, never sooner than 5 minutes
  after the last run (the system throws otherwise). With alerts and the brief both off, it is the
  plain 15-minute `Duration` as before. How often to fetch is a setting (`sEvery`: 15, 30, 60 or
  180 minutes, 0 for only by hand; `Store.every()`). `untilFetch()` counts from the last
  saved fetch (`got`), so a run for an alert, or soon after the app fetched, does not fetch. At
  0 nothing but `MainView.refresh()` fetches, not even opening the app, and with no alert left
  today no run is set. It reads the day's events from `evs`, not
  the full summary, and its text has no Hebrew, since the wake prompt is built-in UI. The settings
  (`sAlert`, `sSkip`, `sBrief`, `sEvery` in Storage) are in the menu's "הגדרות" (`HebMenu.prefs`).
- `Timeline.mc`: the day on an hour scale, from a swipe to the left on the home screen (the
  menu's "ציר זמן" without a touchscreen): dark cards with a stripe in the
  kind's colour, side by side when events overlap. Short events make the whole scale taller, so
  that their name fits (`build()`). A card's text is wrapped once, when it is first drawn, and
  stays on the screen while the card's top scrolls off. It scrolls like `SectionView`. A tap opens
  an event in full; a swipe to the side changes the day (a new view, so the firmware slides it). The
  same swipe also comes as `onSwipe` or BACK, which `Swipe.echo()` drops. `Days` keeps both
  days' views. Yesterday's data is
  shown with its date.
- `Saved.mc` (the app only): putting the full summary together from what is in Storage.
- `Show.mc` (glance scope): what the glance and the app show, and the texts they share (`nextLine`, `total`, `span`,
  `old`). Not in `Store`, as the background loads all of that. `current()`
  picks the events to show first, for the glance, the home screen and the schedule alike: all that are
  on now (events can overlap), the first to end first; else the next, with any that start with it. With
  "skip breaks" on (`sSkip`), a break or a meal gives way to a real event, but not to the lights out (`lightsOut()`, by
  the title): up to 1.6.2 it did, and all evening the watch showed that and not dinner.
- `Store.mc` (glance and background scope): storage, the summary and time helpers.
  Every screen reads the day's events through `events()`, which leaves out prayers if the user hid
  them in the watch's menu (Storage `noPray`, off by default). The site has no field for them, so
  `isPrayer()` goes by the title, and keeps an event when in doubt.
  The background's save is `lite`, without its events (`evs` has them); `count()` adds the counts to it.
  The background reads only the next 12 events (`LITE`), so `keepPast()` keeps the rest of the day from `evs`: what is
  over, and, if there may be more than 12, what comes after the last one. Up to 1.6.2 it kept only what ended at midnight or
  later, so with the phone away for some hours the watch jumped to the lights out. In `evs` an event is one text
  (`pack()`), as arrays a day of 30 did not fit in the background's memory: read it with `whole()`.
  `Saved.summary()` and `events()` are kept in memory until `drop()`: reading Storage on every draw made
  scrolling slow. Whatever saves a summary must call `drop()`.
- `Glance.mc`: the name of the event on now (bold) and how long is left, with a bar; or the next one;
  or two at once (`two()` if both names fit, else the second as `+ name`). It redraws when the minute
  changes and when the background brings data. The right edge comes from the round screen's geometry and
  the glance's position on it, per device (in `right()`, taken from each device's `simulator.json`; the 240 px watches' in `GlanceSmall.mc`).
  A new device needs its numbers added there.
- `MainView.mc`: when to fetch and to ask for a sign-in (see Bluetooth below), the `Ui` module
  (colours, fonts, drawn icons, badges), and `HebMenu` (the menu: roll call, refresh, the home
  screen's style, settings, disconnect).
- `HomeView.mc`: draws the home screen in one of five styles (`RING`, `LIST`, `DIAL`, `BLOCKS`,
  `CARDS`; Storage `style`), and says what is at a tap (`at()`). Laid out for 416 px. The default is
  `RING`, and `CARDS` on the rectangle and on the watches with few colours. Every style must show:
  one event on now, two at once, more ("+1"), the next one, two starting together, none, a long
  name, and a note in the clock's place.
- `ScheduleView.mc`: today's events as a `CustomMenu`, so the firmware scrolls and snaps it like
  the watch's own menus. An item's `dc` reaches the screen's right edge but not its left one.
  The Venu and vívoactive ignore the menu's `:focus` and open at the top, so there what is over
  goes to the end of the list. The menu redraws its items on every scroll step, so `EventItem`
  works out its lines once a minute (`layout()`) and `draw()` only draws them.
- `Ticks.mc`: the app's one timer, for the clock, what is to run in a moment, and `Later`, a step of our own in a list
  of requests. Never start another `Timer` but for a glide.
- `Swipe.mc`: a finger going sideways counts as soon as its way is clear, not when it is lifted. The
  roll call is a native menu, which cannot tell when the finger is lifted, so only a quick one opens
  it early.
- `Frame.mc`: the finished picture of a screen, copied when it slides in or out, as the watch draws it
  twice then. Making one takes longer than a draw, so `MainView.prepare()` does it only from the
  timer, while the home screen rests. Whatever a screen shows must be in its `key()`.
- `SectionView.mc`: cards in a scrolling column (one event in full, open items with count chips,
  messages that a tap opens in full). `ScrollView`, its base and `CompanyView`'s, follows the finger (`drag()`) and
  glides (`step()`).
- `Rtl.mc`: Hebrew line wrapping (read the next section first).

## Hebrew and right-to-left text

- The firmware runs the Unicode bidi algorithm, but always in a left-to-right paragraph. So
  `Rtl.mc` wraps lines in logical order and surrounds each Hebrew line with RLM (U+200F,
  zero-width).
- In a line that mixes in English (`לdrive`, `Google Drive`), `Rtl.line()` splits the line into
  Hebrew and English runs and emits them in reverse order.
- A no-break space (U+00A0) keeps two words on one line (`"עד" + nbsp + time`). `unglue()` draws it
  as a normal space, because the fonts have no glyph for it.
- The system font has no Hebrew. Never put Hebrew in `Menu2`, `Confirmation`, or other built-in UI.
  Use `HebMenu` (a `CustomMenu` drawn with our fonts) or draw it yourself.

## Fonts

The fonts are Heebo bitmap fonts (`resources/fonts/heb_{g,s,l,xl}`), made with
`tools/make_font.py`. The TTF is `Heebo[wght].ttf` from github.com/google/fonts (ofl/heebo), and it
is not in the repo. The glance font `heb_g` (28 px) is built with `full`, so English shows too, and so is
`heb_gb` (30 px, weight 700), the event's name there. Both
must stay glance-scoped (`scope="glance"` in `fonts.xml`).

`num` is digits and a colon only, for the ring style's big number (`make_font.py ... digits 700`).

The PNGs must be opaque, white on black: the resource compiler reads a pixel's brightness, not its
alpha. With white pixels and the shape in the alpha channel, `antialias="true"` did nothing and the
text was jagged. The ones in `resources-small/` are still like that, on purpose (not antialiased).
Shapes are smooth only after `Ui.smooth(dc)`, which every draw must call.

## Bluetooth: never wait for it

Requests go through the phone, which comes and goes. The screens always draw what is saved, and
`MainView.tick()` (every 3 seconds) does the rest: it gives up on a request with no answer after 60
seconds (`STUCK`), tries a failed one again after 15, 30, 60... seconds up to 5 minutes, fetches again
after 5 minutes (`FRESH`; longer if set, never in manual mode; it counts from the last full fetch, `full`, also when
the app is opened again), and right away when the phone is back if the last one failed. No
request is sent without a phone (`Store.online()`), in the background either. A fetch the user did not
ask for fails quietly. `Ui.version` goes up only when a summary has news (`same()`), so an open message
stays open.

## Pitfalls found so far

- **Events that end at midnight or later** ("22:00" to "00:00"): use `Store.end()` or `endOf()`,
  never `minutes(e[1])`, or they count as over all day.
- **Timers:** a watch allows three at once, the Forerunner 265 too, and one more closes the app: "Too Many Timers Error"
  is not an exception, so no `try` helps. Up to 1.6.0 opening the roll call while a fetch was in its own steps did it.
  Everything but a glide waits in `Ticks`; `MainView`'s clock is there, and redraws the other screens each minute.
- **The phone's queue:** with too many requests out, `makeWebRequest()` answers `BLE_QUEUE_FULL` before it returns, and
  without the request's `:context`, so a callback that expects one closes the app ("Not Enough Arguments Error"). `Reply`
  holds the context instead, and `DirectBase.pump()` is safe to be answered in the middle. To see it: open the roll call
  while a fetch runs, with `lag` in the fake site.
- **What people type:** names have spaces before them, or are only spaces, empty or null. `Rtl.split()` of an empty text
  has no lines: never take its `[0]` unchecked. Test the roll call with such names, reasons too.
- **A quote in a name:** the simulator puts a `"` in a request's JSON as it is, and the site refuses it. Not known on a watch.
- **Taps vs START:** a `BehaviorDelegate` sends a tap to `onSelect` before `onTap`. The delegates
  return `false` from `onSelect`, so taps reach `onTap` and START reaches `onKey(KEY_ENTER)`.
- **`System.getDeviceSettings()`** builds a large object: not in anything drawn often. `Ui.rect`,
  `Ui.width` and `Ui.height` have the screen's.
- **Watchdog:** the watch closes an app that runs 240,000 instructions without a pause ("Code Executed Too Long",
  the IQ icon with a yellow "!"). Up to 1.5.3 a day of 26 events did it in `Direct`, seconds after opening and again
  each time, so it looked as if a swipe did. Keep per-character work small (`Direct.line()` takes plain text a run at
  a time), read long lists once, and give long work a step of its own (`DirectBase.later()`, the app only). Use
  `Rtl.split(..., max)` to stop once enough lines are wrapped. Test with 26 events on both days, 8 teams of 22, and
  long messages, with `watchdogCount` in the device's `simulator.json` lowered to 60000: all must still pass.
  `CompanyView` lays out 16 names in a draw and goes on in the next (`lines()`), and draws only what shows (`below()`).
  The section screens wrap a few texts in each draw and keep the lines (`SectionView.add()`), and messages are cleaned
  one in a step (`Summary.gotText()`).
- **The background's memory:** 64 KB on every watch, of which about 17 KB are free when a fetch starts. Up to 1.5.4 a
  day of 12 events with open tasks, or a roll call of 22, ran out of it: the update failed or crashed, and nobody saw, as
  it shows only in the glance. So run it for real after any change there: a release build (`-r`), Simulation > Background
  Events, with 12, 16, 26 and 40 events a day and teams of 22 and 45, and print `System.getSystemStats().freeMemory`.
  The roll call's answer from there is only "sent" (`ok`); a team it cannot read (over 30 or so) waits for the app (`rcx`).
- **Midnight and clock changes:** the app fetches as soon as the day changes. Count a day by its date or from noon
  (`dayAfter()`), and an alert from the clock now, not from midnight: a day may have 23 or 25 hours.
- **A crash in a fetch** must not come back at each opening: `trying` in Storage is set while one runs, and if it is
  still there at the next opening, that one shows what is saved and waits 5 minutes (`MainView.initialize()`).
- **Screen sizes:** lay things out for 454 px and scale by `screen / 454` (416 px: the Venu 2
  and FR 265; 390 px: the vívoactive 5 and 6, FR 70, 165, 170; 360 px: the Venu 2S and FR 265S).
  The Venu Sq 2 is a 320x360 rectangle: check `screenShape` wherever the round edge is kept
  clear (the home screen's `room()`, the section's card width, the glance's right edge).
- **The older Forerunners** (240 px, Connect IQ 3.2 and 3.3). Only the 645 Music is still supported. The
  245 Music, 745, 945 and 945 LTE were dropped with the server: their glance has 32 KB and loads the
  background's code too, and reading the site from the watch takes 50. They need a smaller background
  before they can come back. Their code (`(:fewcolor)`, `GlanceSmall.mc`, `resources-small/`) is kept:
  - Fonts: half-size ones in `resources-small/` (`monkey.jungle` adds it for them). Section
    sizes scale with the text font's height (`px()` in `SectionView`); anything new laid out in
    pixels should too.
  - Colours: 64 (each channel 00, 55, AA or FF), so dark greys turn black. The card colours are
    in `Palette.mc` in two versions, picked by `excludeAnnotations` in `monkey.jungle`.
  - The 645 Music has no glances: it is an old-style widget, which opens on the home screen.
  - Memory: the glance and the background have 32 KB and 64 KB. Neither loads the full summary:
    the background saves its lite one as `lite` (no events in it), both saves write the glance's small copy `gl`,
    and `Saved.summary()` merges `lite` into `sum` for the app.
    `evs` is the whole day's events, for the app and `Alerts`; `gl` has only the
    next 6 (10 on the other watches), trimmed: the 745's glance has about 4 KB left for data. A
    run that does not fetch renews it from `evs` (`Alerts.renewGlance()`).
  - No touchscreen: START opens a cut message (`SectionView.press()`).
  - The 245 and 55 have only 64 KB for the whole app: the code and fonts alone take 54 KB, so
    they are not supported yet. The Forerunner 45 runs no apps.
  Fonts don't scale: size anything that holds text from the text (`Ui.badge` grows to fit).
  Keep text inside the round edge; the usable width at a given height is
  `2 * sqrt(r^2 - dy^2)`.
- **Launcher icons:** the 965 wants 65x65 (`resources/`), the Venu 2 70x70
  (`resources-venu2/`), the vívoactive 5 56x56 (`resources-vivoactive5/`). The others share
  `resources-icon<size>/` (40, 54, 60, 61), each listed in `monkey.jungle`. The size is `launcherIcon` in the
  device's `compiler.json`.
  All are made from `tools/logo.png` with `tools/make_icon.py`, on a circle: round screens cut a
  square's corners off in the glance list, and the Venu draws a ring around it.
- **Glance memory:** glance code and resources need `(:glance)` or `scope="glance"`. On the 240 px
  watches a busy day ran out of it, so `Store.glanceOf()` keeps six events at most there, none that is
  over, with short names, and they have a small glance of their own (`GlanceSmall.mc`, `(:fewcolor)`). The
  background's code counts too: these watches load it with the glance. Test changes there with
  16 events and long names, in a release build (`-r`): a
  debug build takes 2 KB more and runs out of memory on such a day. On the 745 it then uses 26.1 KB of 28.6. Several simulators at once sometimes stop repainting their window: look
  for the draws in the log, not only at the picture.

## Adding a device

1. Add it to `manifest.xml`, and its icon: a `resources-icon<size>/` line in `monkey.jungle`
   (make the folder if no device has that size yet).
2. Add its glance position in `Glance.right()`. Two devices with the same screen size are told
   apart by the glance's width (the vívoactive 5 and 6; the FR 165 and the FR 70/170).
3. Build with no warnings (one about the glance's memory limit means it will not run), then check
   the glance, home screen, sections, roll call and sign-in in the simulator.
