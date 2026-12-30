// The app's first screen: signing in while the watch has no login, else the home screen, which
// HomeView draws: the event on now (or next), which opens the day's schedule (ScheduleView),
// what is open, and messages, which open their own screens (SectionView).
// This view also starts the fetching of the summary, and signing in and out. All of it
// goes through the phone's Bluetooth, which comes and goes, so nothing waits for it: the
// screens always draw what is saved, and tick() tries again and gives up on what got stuck.
import Toybox.Application;
import Toybox.Attention;
import Toybox.Background;
import Toybox.Communications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.System;
import Toybox.Time;
import Toybox.WatchUi;

// Colours, fonts and icons the screens share.
module Ui {
    const ACCENT = 0x4FA3FF;
    const NOW = 0x5BD67A;
    const WARN = 0xFF8A65;
    const MISSING = 0xFF4D4D;   // who is not here, in the company's roll call

    var fs = null;       // Hebrew fonts: small, large, extra large
    var fl = null;
    var fxl = null;      // these two load when first used: xl(), digits()
    var fnum = null;
    var version = 0;     // bumped on every new summary, so the screens rebuild

    // Of the screen. Asking the system builds a large object, too slow for every draw.
    var rect = false;
    var width = 0;
    var height = 0;

    // An event's colour by its kind (ev[4], from Direct's kind()).
    function kindColor(e as Array) as Number {
        var k = e.size() > 4 ? e[4] : null;
        if ("a".equals(k)) { return 0x3B82F6; }   // academy
        if ("t".equals(k)) { return 0x22C55E; }   // team
        if ("c".equals(k)) { return 0xF97316; }   // company
        if ("b".equals(k)) { return 0x71717A; }   // breaks
        if ("m".equals(k)) { return 0x9CA3AF; }   // meals and prayers
        if ("l".equals(k)) { return 0xA855F7; }   // ל"ע
        if ("r".equals(k)) { return 0x94A3B8; }   // routine
        return 0x14B8A6;
    }

    function load() as Void {
        if (fs == null) {
            fs = WatchUi.loadResource(Rez.Fonts.HebS);
            fl = WatchUi.loadResource(Rez.Fonts.HebL);
            var ds = System.getDeviceSettings();
            rect = ds.screenShape == System.SCREEN_SHAPE_RECTANGLE;
            width = ds.screenWidth;
            height = ds.screenHeight;
        }
    }

    function xl() {
        if (fxl == null) {
            fxl = WatchUi.loadResource(Rez.Fonts.HebXL);
        }
        return fxl;
    }

    function digits() {
        if (fnum == null) {
            fnum = WatchUi.loadResource(Rez.Fonts.Num);
        }
        return fnum;
    }

    // Smooth edges for circles, lines and rounded corners: off unless asked for on every draw.
    function smooth(dc as Dc) as Void {
        if (Palette.SMOOTH && dc has :setAntiAlias) {
            dc.setAntiAlias(true);
        }
    }

    // Is the summary today's? If not, nothing in it is on now, or over.
    function live() as Boolean {
        var sum = Saved.summary();
        return sum != null && Store.today().equals(sum.get("day"));
    }

    // A length of time in minutes: "דקה", "38 דק׳", "שעה", "1:25 שע׳".
    function span(n as Number) as String {
        return Store.span(n);
    }

    // 0: a clock, 1: a ticked box, 2: a speech bubble; `r` is its half size.
    function icon(dc as Dc, kind as Number, x as Number, y as Number, r as Number, color as Number) as Void {
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(r / 5 + 1);
        if (kind == 0) {
            dc.drawCircle(x, y, r);
            dc.drawLine(x, y, x, y - r * 6 / 10);
            dc.drawLine(x, y, x + r * 5 / 10, y);
        } else if (kind == 1) {
            dc.drawRoundedRectangle(x - r, y - r, 2 * r, 2 * r, r / 3);
            dc.drawLine(x - r / 2, y, x - r / 8, y + r * 4 / 10);
            dc.drawLine(x - r / 8, y + r * 4 / 10, x + r * 6 / 10, y - r * 5 / 10);
        } else {
            dc.fillRoundedRectangle(x - r, y - r * 8 / 10, 2 * r, r * 3 / 2, r / 3);
            dc.fillPolygon([[x + r / 6, y + r * 6 / 10], [x + r * 6 / 10, y + r * 6 / 10], [x + r / 2, y + r]]);
            dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(2);
            dc.drawLine(x - r / 2, y - r / 3, x + r / 2, y - r / 3);
            dc.drawLine(x - r / 2, y + r / 6, x + r / 4, y + r / 6);
        }
        dc.setPenWidth(1);
    }

    // A count in a filled circle.
    function badge(dc as Dc, x as Number, y as Number, r as Number, n as Number, fill as Number) as Void {
        var s = n > 99 ? "99" : n.toString();
        // The font does not shrink with the screen: on a small one (390 px) two digits are
        // wider than the circle, so the circle grows to fit them.
        var fit = (dc.getTextWidthInPixels(s, fs) + 8) / 2;
        dc.setColor(fill, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(x, y, fit > r ? fit : r);
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x, y, fs, s, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }
}

class MainView extends WatchUi.View {
    private const STUCK = 60;       // seconds to wait for an answer before giving up on it
    private const FRESH = 300;      // seconds between fetches while the app stays open (see fresh())

    private var _status = null;  // a problem, or "loading"
    private var _short = null;   // the same in a word or two, for the top of the home screen
    private var _pair = null;    // while the user has to sign in: "note", how that is going
    private var _ask = 0;        // when to ask the phone for the sign-in (seconds), 0: not to
    private var _page = 0;       // the sign-in screen's: the notification, the QR code, and what to do after it
    private var _qr = null;
    private var _busy = false;   // a request is out, since _since
    private var _since = 0;
    private var _asked = false;  // the user asked for this fetch: show it, and what comes of it
    private var _next = 0;       // when to fetch (or pair) again (seconds)
    private var _fails = 0;      // in a row
    private var _online = true;
    private var _minute = -1;    // the one on the screen
    private var _focus = 0;      // the part picked with the buttons
    private var _home as Home;
    private var _direct = null;  // the fetch (Direct.mc) while it runs
    private var _was = null;     // the summary before it
    private var _clock as Boolean = false;
    private var _frame as Frame = new Frame();
    private var _shown as Number = 0;       // since when the home screen shows, by the timer; 0: it does not
    private var _menu = null;    // the schedule, while it is open: a new summary refills it

    function initialize() {
        View.initialize();
        Ui.load();
        _home = new Home();
        // Opened again soon after it fetched: that is still fresh.
        var last = Application.Storage.getValue("full");
        if (last instanceof Number && Ui.live() && last <= Time.now().value()) {
            _next = last + FRESH;
        }
        // The app died in a fetch: the same again would close it each time it is opened. What is saved
        // shows, and the next one waits, unless the user asks for it.
        if (Application.Storage.getValue("trying") == true) {
            Application.Storage.deleteValue("trying");
            if (Saved.summary() != null) {
                _next = Time.now().value() + FRESH;
            }
        }
    }

    // The app closes as it should, maybe in the middle of a fetch.
    function closed() as Void {
        Application.Storage.deleteValue("trying");
    }

    function onShow() as Void {
        _menu = null;
        if (!_clock) {
            // Runs while the app is open, under the other screens as well.
            _clock = true;
            Ticks.start(:clock, 3000, self, :tick, true);
        }
        tick();     // on opening, fetches; later only if it is time to
        _shown = System.getTimer();
    }

    function onHide() as Void {
        _shown = 0;
    }

    // Every few seconds: redraws when the minute changes (not more: a redraw costs battery),
    // drops a request that got no answer, and fetches when it is time to, or once the phone is
    // back. Public for the timer.
    function tick() as Void {
        if (_pair == null) {
            Roll.tick(self);
            Company.tick();
        }
        var now = Time.now().value();
        var minute = Store.nowMinutes();
        if (minute != _minute) {
            if (minute < _minute && _fails == 0) {
                _next = 0;      // a new day: what is saved is yesterday's
            }
            _minute = minute;
            WatchUi.requestUpdate();
        }
        prepare();
        if (_busy) {
            // Many requests, so the time is each one's. They are not cancelled: one may bring a
            // new login.
            if (_direct != null && now - (_direct as Direct).since > STUCK) {
                (_direct as Direct).dead = true;
                onDirect("הקקסיה לא ענתה בזמן. נסו שוב.");
            }
            return;
        }
        if (_short != null && !_asked && now - _since > 15 && Saved.summary() != null) {
            // A problem was shown for long enough; if the data gets old, the screen says so.
            _short = null;
            WatchUi.requestUpdate();
        }
        var online = Store.online();
        if (online && !_online && _fails > 0) {
            _next = 0;      // the phone is back
            _fails = 0;
        }
        _online = online;
        if (_pair != null) {
            askPhone(now);
            return;
        }
        if (now < _next) {
            return;
        }
        if (Store.every() == 0 && Store.linked()) {
            // Only by hand: refresh() is the one way to fetch. With nothing saved, say so.
            if (_status == null && Saved.summary() == null) {
                _status = "לחיצה לרענון";
                WatchUi.requestUpdate();
            }
            return;
        }
        if (!online) {
            // Nothing to show at all: say why.
            if (_status == null && Saved.summary() == null) {
                failed(Communications.BLE_CONNECTION_UNAVAILABLE);
            }
            return;
        }
        if (Store.linked()) {
            // Its many requests would keep a roll call waiting.
            if (Saved.summary() == null || (Roll.menu == null && !Roll._busy && Company.menu == null)) {
                fetch();
            }
        } else {
            startSignIn();
        }
    }

    // The background saved a summary: as after a fetch, the open screens change only if it has
    // news, so that a message being read stays open.
    function reload() as Void {
        var was = Store._sum;
        Store.drop();
        if (was == null || !same(Saved.summary(), was)) {
            changed();
        } else {
            WatchUi.requestUpdate();
        }
    }

    // A new summary: every open screen is out of date.
    function changed() as Void {
        Ui.version++;
        if (_menu != null) {
            (_menu as ScheduleMenu).fill();
        }
        WatchUi.requestUpdate();
    }

    // ---------- network ----------

    // The roll call opened: its requests before a fetch's.
    function giveWay() as Void {
        if (_direct != null) {
            (_direct as Summary).giveWay();
        }
    }

    // The user asks for new data, or to try signing in again.
    function refresh() as Void {
        if (_busy && _asked) {
            return;
        }
        _asked = true;
        if (_busy) {
            WatchUi.requestUpdate();    // one is on its way already: now it shows
            return;
        }
        if (!Store.online()) {
            _since = Time.now().value();
            failed(Communications.BLE_CONNECTION_UNAVAILABLE);
        } else if (Store.linked()) {
            fetch();
        } else {
            startSignIn();
        }
    }

    private function fetch() as Void {
        _busy = true;
        _since = Time.now().value();
        if (Saved.summary() == null) {
            _status = "טוען…";
        }
        if (_asked || Saved.summary() == null) {
            WatchUi.requestUpdate();
        }
        _was = Saved.summary();
        Application.Storage.setValue("trying", true);
        _direct = new Summary(_asked, method(:onDirect));
        (_direct as Direct).start();
    }

    // The fetch is done: Direct saved the summary itself.
    function onDirect(err as String?) as Void {
        _busy = false;
        _direct = null;
        if (err == null) {
            Store.drop();
            Alerts.scheduleNext();
            succeeded(!same(Saved.summary(), _was));
        } else if (!Store.linked()) {
            _asked = false;         // the site ended the login
            changed();
            startSignIn();
        } else {
            failed(err);
        }
        Application.Storage.deleteValue("trying");
    }

    private function succeeded(news as Boolean) as Void {
        var shown = _asked || _status != null || _short != null;
        _status = null;
        _short = null;
        _asked = false;
        _fails = 0;
        _next = Time.now().value() + fresh();
        if (news) {
            changed();
        } else if (shown) {
            WatchUi.requestUpdate();
        }
    }

    // Seconds to the next fetch while the app stays open: 5 minutes, or longer if so set.
    private function fresh() as Number {
        var every = Store.every();
        return every > Store.REFRESH ? every * 60 : FRESH;
    }

    // Tries again in 15 seconds, then 30, 60 and so on up to 5 minutes. A fetch the user did not
    // ask for fails quietly, if there is something to show.
    private function failed(code as Number or String) as Void {
        var wait = _fails > 4 ? FRESH : 15 << _fails;
        _fails++;
        _next = Time.now().value() + (wait > FRESH ? FRESH : wait);
        if (_asked || Saved.summary() == null) {
            _status = code instanceof String ? code : errorText(code);
            _short = code == Communications.BLE_CONNECTION_UNAVAILABLE ? "אין טלפון"
                : (code == Communications.NETWORK_REQUEST_TIMED_OUT || code == Communications.BLE_HOST_TIMEOUT ? "אין תשובה"
                : (code instanceof String ? "שגיאה" : "שגיאה " + code));
        }
        _asked = false;
        WatchUi.requestUpdate();
    }

    // Do two summaries (or parts of them) say the same? All but when they were made.
    private function same(a, b) as Boolean {
        if (a instanceof Dictionary) {
            if (!(b instanceof Dictionary)) {
                return false;
            }
            var keys = a.keys();
            for (var i = 0; i < keys.size(); i++) {
                if (!"upd".equals(keys[i]) && !same(a.get(keys[i]), b.get(keys[i]))) {
                    return false;
                }
            }
            return true;
        }
        if (a instanceof Array) {
            if (!(b instanceof Array) || a.size() != b.size()) {
                return false;
            }
            for (var i = 0; i < a.size(); i++) {
                if (!same(a[i], b[i])) {
                    return false;
                }
            }
            return true;
        }
        return a == null ? b == null : (b != null && a.equals(b));
    }

    // The user has to sign in on the phone (SignIn.mc). `note` says how it is going.
    function signIn(note as String?) as Void {
        _busy = false;
        _asked = false;
        _status = null;
        _short = null;
        _pair = { "note" => note };
        _page = 0;
        WatchUi.requestUpdate();
    }

    function signedIn() as Void {
        _pair = null;
        _qr = null;
        _fails = 0;
        Alerts.scheduleNext();
        if (Attention has :vibrate) {
            Attention.vibrate([new Attention.VibeProfile(60, 250)]);
        }
        refresh();
    }

    private function startSignIn() as Void {
        Roll.unsure();      // it may be another account now
        signIn(null);
        // Asked at each opening: the phone may have missed the last one, or not shown it. A moment later if it
        // was asked not long ago, for an answer that came while the app was closed.
        var now = Time.now().value();
        if (SignIn.pasted()) {
            return;
        }
        _ask = SignIn.waiting() ? now + 4 : now;
        askPhone(now);
    }

    // Asks for the sign-in once it is time to and the phone is there.
    private function askPhone(now as Number) as Void {
        if (_ask != 0 && now >= _ask && !SignIn._busy) {
            var there = SignIn.phone();
            if (there) {
                _ask = 0;
                SignIn.send();
            }
            if (there != (_pair.get("off") != true)) {
                _pair.put("off", !there);
                WatchUi.requestUpdate();
            }
        }
    }

    // From one of the sign-in's pages to the next, and from the last one asks the phone again.
    private function turn() as Void {
        if (SignIn._busy) {
            return;
        }
        if (_page < 2) {
            _page++;
            if (_page == 1) {
                _ask = 0;       // no notification in the middle of it
                _qr = new Qr(SignIn.address());
            }
            WatchUi.requestUpdate();
            return;
        }
        _qr = null;
        signIn("נשלחה שוב.");
        _ask = Time.now().value();
        askPhone(_ask);
    }

    function unpair() as Void {
        Communications.cancelAllRequests();     // an answer to the old login must not be saved
        _busy = false;
        if (_direct != null) {
            (_direct as Direct).dead = true;
        }
        SignIn.out();
        Store.forget();
        Roll.forget();
        Background.deleteTemporalEvent();
        _focus = 0;
        startSignIn();
    }

    private function errorText(code) as String {
        if (code == Communications.BLE_CONNECTION_UNAVAILABLE) {
            return "אין חיבור לטלפון. בדקו שאפליקציית Garmin Connect פתוחה ושה-Bluetooth פעיל.";
        }
        if (code == Communications.NETWORK_REQUEST_TIMED_OUT || code == Communications.BLE_HOST_TIMEOUT) {
            return "הקקסיה לא ענתה בזמן. נסו שוב.";
        }
        if (code instanceof Number && code >= 500) {
            return "הקקסיה לא זמינה כרגע (" + code + ").";
        }
        return "שגיאת תקשורת (" + code + ").";
    }

    // ---------- input ----------

    function ready() as Boolean {
        return _pair == null && Saved.summary() != null;
    }

    function move(dir as Number) as Void {
        if (!ready()) {
            return;
        }
        _focus = (_focus + dir + 3) % 3;
        WatchUi.requestUpdate();
    }

    function open(i as Number) as Void {
        if (_pair != null) {
            turn();
            return;
        }
        if (!ready()) {
            refresh();  // nothing to show: try again
            return;
        }
        if (i < 0 || i > 2) {
            return;
        }
        _focus = i;
        if (i == 0) {
            var m = new ScheduleMenu();
            _menu = m;
            WatchUi.pushView(m, new ScheduleDelegate(self), WatchUi.SLIDE_LEFT);
            return;
        }
        var v = new SectionView(i, null);
        WatchUi.pushView(v, new SectionDelegate(v, self, 1), WatchUi.SLIDE_LEFT);
    }

    function openFocused() as Void {
        open(_pair != null ? 0 : _focus);
    }

    // The part of the home screen at a tap, or -1.
    function partAt(at as Array<Number>) as Number {
        return _home.at(at[0], at[1]);
    }

    // ---------- drawing ----------

    function onUpdate(dc as Dc) as Void {
        var sum = Saved.summary();
        if (_pair == null && sum != null && _frame.holds(key(sum), sum)) {
            _frame.show(dc);
            return;
        }
        blank(dc);
        if (_pair != null) {
            drawSignIn(dc);
        } else {
            drawHome(dc);
        }
    }

    private function blank(dc as Dc) as Void {
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        Ui.smooth(dc);
    }

    // All that the home screen's picture depends on, besides the summary.
    private function key(sum as Dictionary) as String {
        return Store.today() + "|" + Store.nowMinutes() + "|" + Ui.version + "|" + _focus + "|" + Home.style() + "|"
            + Store.prayersHidden() + "|" + Store.skipOn() + "|" + note(sum);
    }

    // While this screen rests, the pictures of it and of the timeline are made, one at a time, so
    // that a swipe finds them ready. It takes longer than a draw: never when the user waits. Not on
    // the older watches: nothing is swiped there.
    private function prepare() as Void {
        var sum = Saved.summary();
        if (!Palette.SMOOTH || _shown == 0 || _pair != null || sum == null || System.getTimer() - _shown < 500) {
            return;
        }
        var k = key(sum);
        if (_frame.holds(k, sum)) {
            Days.prepare();
            return;
        }
        var to = _frame.begin();
        if (to != null) {
            blank(to);
            drawHome(to);
            _frame.done(k, sum);
        } else {
            Days.prepare();
        }
    }

    private function drawHome(dc as Dc) as Void {
        var w = dc.getWidth();
        var k = dc.getHeight();          // laid out for 454 px, scaled to the screen
        var cx = w / 2;
        var cy = k / 2;
        var c = Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER;
        var sum = Saved.summary();

        if (sum == null) {
            _home.clear();
            // Nothing to show yet: the problem (or "loading") in the middle, in full.
            dc.setColor(Ui.ACCENT, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, k * 70 / 454, Ui.fl, Rtl.line("קקסיה"), c);
            if (_status != null) {
                var lines = Rtl.wrap(dc, _status, Ui.fs, k * 300 / 454);
                var y = cy - lines.size() * 19 + 19;
                dc.setColor((_status.equals("טוען…")) ? Graphics.COLOR_LT_GRAY : Ui.WARN, Graphics.COLOR_TRANSPARENT);
                for (var i = 0; i < lines.size(); i++) {
                    dc.drawText(cx, y + i * 38, Ui.fs, lines[i], c);
                }
            }
            return;
        }

        _home.draw(dc, sum, note(sum), _focus);
    }

    // In the clock's place: that it is refreshing, a problem, or that the data is old.
    private function note(sum as Dictionary) as String? {
        if (_busy && _asked) {
            return Home.REFRESHING;
        } else if (_short != null) {
            return _short;
        }
        return Store.old(sum) ? "עודכן " + sum.get("upd") : null;
    }

    // Black on white, as cameras read best.
    private function drawQr(dc as Dc) as Void {
        var h = dc.getHeight();
        var c = Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER;
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_WHITE);
        dc.clear();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        var side = (h - 53 * Qr.size()) / 2;
        var y = side - Graphics.getFontHeight(Ui.fs) / 2 - h / 60;
        dc.drawText(dc.getWidth() / 2, y, Ui.fs, Rtl.line("סורקים בטלפון"), c);
        dc.drawText(dc.getWidth() / 2, h - y, Ui.fs, Rtl.line("סרקתי: לחיצה"), c);
        if ((_qr as Qr).ready()) {
            (_qr as Qr).draw(dc);
        } else {
            dc.drawText(dc.getWidth() / 2, h / 2, Ui.fs, Rtl.line("רגע…"), c);
        }
    }

    private function drawSignIn(dc as Dc) as Void {
        if (_page == 1) {
            drawQr(dc);
            return;
        }
        var cx = dc.getWidth() / 2;
        var k = dc.getHeight();          // laid out for 454 px, scaled to the screen
        var wide = Ui.rect ? dc.getWidth() * 15 / 16 : 0;       // no round edge there
        var c = Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER;
        var text = ["נשלחה הודעה לטלפון.", "פותחים אותה ומתחברים", "עם חשבון Google", "של הקקסיה."];
        var note = _pair.get("note");
        if (_pair.get("off") == true) {
            text = ["אין חיבור לטלפון.", "פותחים בו את", "Garmin Connect", "ומחכים רגע."];
            note = null;
        }
        var title = "חיבור לקקסיה";
        var tap = "לא הגיעה? לחיצה כאן";
        if (_page == 2) {
            title = "השלב הבא";
            text = ["מתחברים, ומעתיקים", "את כתובת הדף שנפתח.", "ב-Connect IQ, Kakas,", "הגדרות: מדביקים."];
            note = null;
            tap = "לחיצה: התחלה מחדש";
        }
        dc.setColor(Ui.ACCENT, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, k * 80 / 454, Ui.fl, Rtl.fit(dc, title, Ui.fl, wide != 0 ? wide : k * 300 / 454), c);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        for (var i = 0; i < text.size(); i++) {
            dc.drawText(cx, k * (155 + i * 40) / 454, Ui.fs, Rtl.fit(dc, text[i], Ui.fs, wide != 0 ? wide : k * 390 / 454), c);
        }
        if (note instanceof String) {
            dc.setColor(Ui.WARN, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, k * 326 / 454, Ui.fs, Rtl.fit(dc, note, Ui.fs, wide != 0 ? wide : k * 370 / 454), c);
        }
        dc.setColor(Ui.ACCENT, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, k * 376 / 454, Ui.fs, Rtl.fit(dc, tap, Ui.fs, wide != 0 ? wide : k * 320 / 454), c);
    }
}

class MainDelegate extends WatchUi.BehaviorDelegate {
    private var _view as MainView;

    function initialize(view as MainView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onNextPage() as Boolean {
        _view.move(1);
        return true;
    }

    function onPreviousPage() as Boolean {
        _view.move(-1);
        return true;
    }

    // To the left: the timeline. To the right: the roll call, for who may count; for the others it
    // stays the watch's own BACK.
    private function side(left as Boolean) as Boolean {
        if (Swipe.echo()) {
            return true;
        }
        if (!_view.ready() || (!left && !Roll.offered())) {
            return false;
        }
        Swipe.acted();
        if (left) {
            var t = Days.open(true);
            WatchUi.pushView(t, new TimelineDelegate(t, _view, 1), WatchUi.SLIDE_LEFT);
        } else {
            RollMenus.show(WatchUi.SLIDE_RIGHT, false);
        }
        Swipe.after();
        return true;
    }

    // Connect IQ 3.3 and up; the older watches have no touchscreen anyway.
    (:fullcolor)
    function onDrag(evt as WatchUi.DragEvent) as Boolean {
        var way = Swipe.way(evt, true);
        return way != 0 && side(way < 0);
    }

    function onSwipe(evt as WatchUi.SwipeEvent) as Boolean {
        var d = evt.getDirection();
        return Swipe.echo() || ((d == WatchUi.SWIPE_LEFT || d == WatchUi.SWIPE_RIGHT) && side(d == WatchUi.SWIPE_LEFT));
    }

    // The button closes the app (false: the system's own); a swipe comes here first, then to onSwipe.
    function onBack() as Boolean {
        return Swipe.echo();
    }

    // Not handled here, so that a tap comes to onTap and START to onKey.
    function onSelect() as Boolean {
        return false;
    }

    function onTap(evt as WatchUi.ClickEvent) as Boolean {
        _view.open(_view.partAt(evt.getCoordinates()));
        return true;
    }

    function onKey(evt as WatchUi.KeyEvent) as Boolean {
        if (evt.getKey() == WatchUi.KEY_ENTER) {
            _view.openFocused();
            return true;
        }
        return false;
    }

    function onMenu() as Boolean {
        HebMenu.settings(_view, 0);
        return true;
    }
}

// Menus drawn in the app's own Hebrew font (the system font has no Hebrew).
module HebMenu {
    function make(title as String, items as Array) as WatchUi.CustomMenu {
        var menu = new WatchUi.CustomMenu(84, Graphics.COLOR_BLACK, { :title => new MenuTitle(Ui.fl, title) });
        for (var i = 0; i < items.size(); i++) {
            var it = items[i] as Array;
            menu.addItem(new HebItem(it[0], it[1] as String, it[2], Ui.fl));
        }
        return menu;
    }

    // The home screen's styles, the one in use marked.
    function styles(view as MainView) as Void {
        var names = Home.names();
        var items = [];
        for (var i = 0; i < names.size(); i++) {
            var it = i == Home.style();
            items.add([i, it ? "• " + names[i] : names[i], it ? Ui.NOW : null]);
        }
        var menu = make("עיצוב", items);
        menu.setFocus(Home.style());
        WatchUi.switchToView(menu, new KakasMenuDelegate(view, 0), WatchUi.SLIDE_LEFT);
    }

    // The settings, each showing its value; selecting one changes it.
    function prefs(focus as Number) as WatchUi.CustomMenu {
        var lead = Store.alertLead();
        var every = Store.every();
        var items = [
            [:alert, lead == 0 ? "התראה: כבויה" : "התראה: " + lead + " דק׳", null],
            [:skip, Store.skipOn() ? "הפסקות: מדלג" : "הפסקות: מציג", null],
            [:brief, Store.briefOn() ? "תדריך: פועל" : "תדריך: כבוי", null],
            [:prayers, Store.prayersHidden() ? "תפילות: מוסתרות" : "תפילות: מוצגות", null],
            [:every, "רענון: " + (every == 0 ? "ידני" : (every == 180 ? "3 שעות" : Store.span(every))), null]
        ];
        if (Company.choice()) {
            items.add([:company, Company.on() ? "ממ\"יה: סמ\"פ" : "ממ\"יה: מ\"מ", null]);
        }
        var menu = make("הגדרות", items);
        menu.setFocus(focus);
        return menu;
    }

    // From the home screen (depth 0) or a section (depth 1).
    function settings(view as MainView, depth as Number) as Void {
        // With a touchscreen these two are a swipe on the home screen: to the right, and to the left.
        var touch = System.getDeviceSettings().isTouchScreen;
        var items = !touch && Roll.offered() ? [[:roll, "ממ\"יה", null]] : [];
        items.addAll([[:refresh, "רענון", null], [:style, "עיצוב המסך", null]]);
        if (!touch) {
            items.add([:timeline, "ציר זמן", null]);
        }
        items.addAll([[:prefs, "הגדרות", null], [:unpair, "ניתוק השעון", Ui.WARN]]);
        WatchUi.pushView(make("קקסיה", items),
            new KakasMenuDelegate(view, depth), WatchUi.SLIDE_UP);
    }
}

class MenuTitle extends WatchUi.Drawable {
    private var _font;
    private var _text as String;
    private var _line = null;

    function initialize(font, text as String) {
        Drawable.initialize({});
        _font = font;
        _text = text;
    }

    function draw(dc as Dc) as Void {
        dc.setColor(Ui.ACCENT, Graphics.COLOR_TRANSPARENT);
        var w = dc.getWidth();
        if (_line == null) {
            _line = Rtl.fit(dc, _text, _font, w * 2 / 3);
        }
        dc.drawText(w / 2, dc.getHeight() * 2 / 3, _font, _line as String,
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }
}

class HebItem extends WatchUi.CustomMenuItem {
    private var _text as String;
    private var _color;
    private var _font;
    private var _line = null;       // ready to draw: a scroll draws it again on every step

    function initialize(id, text as String, color, font) {
        CustomMenuItem.initialize(id, {});
        _text = text;
        _color = color;
        _font = font;
    }

    function draw(dc as Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        // The menu marks the focused item itself.
        dc.setColor(_color != null ? _color as Number : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        if (_line == null) {
            _line = Rtl.fit(dc, _text, _font, w * 5 / 6);
        }
        dc.drawText(w / 2, h / 2, _font, _line as String,
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }
}

class KakasMenuDelegate extends WatchUi.Menu2InputDelegate {
    private var _view as MainView;
    private var _depth as Number;    // screens under the menu to close as well on disconnect

    function initialize(view as MainView, depth as Number) {
        Menu2InputDelegate.initialize();
        _view = view;
        _depth = depth;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        if (id == :roll) {
            RollMenus.show(WatchUi.SLIDE_LEFT, true);
        } else if (id == :refresh) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            _view.refresh();
        } else if (id == :style) {
            HebMenu.styles(_view);
        } else if (id instanceof Number) {
            Home.setStyle(id);
            WatchUi.popView(WatchUi.SLIDE_DOWN);
        } else if (id == :timeline) {
            var t = Days.open(true);
            WatchUi.switchToView(t, new TimelineDelegate(t, _view, _depth + 1), WatchUi.SLIDE_LEFT);
        } else if (id == :prefs) {
            WatchUi.switchToView(HebMenu.prefs(0), new KakasMenuDelegate(_view, _depth), WatchUi.SLIDE_LEFT);
        } else if (id == :company) {
            Company.change();
            WatchUi.switchToView(HebMenu.prefs(5), new KakasMenuDelegate(_view, _depth), WatchUi.SLIDE_IMMEDIATE);
        } else if (id == :alert || id == :skip || id == :brief || id == :prayers || id == :every) {
            // Change it, then show the menu again with the new value.
            var s = Application.Storage;
            var focus = 0;
            if (id == :alert) {
                var l = Store.alertLead();
                s.setValue("sAlert", l == 0 ? 5 : (l == 5 ? 10 : (l == 10 ? 15 : 0)));
            } else if (id == :skip) {
                s.setValue("sSkip", !Store.skipOn());
                focus = 1;
            } else if (id == :brief) {
                s.setValue("sBrief", !Store.briefOn());
                focus = 2;
            } else if (id == :every) {
                var e = Store.every();
                s.setValue("sEvery", e == 15 ? 30 : (e == 30 ? 60 : (e == 60 ? 180 : (e == 180 ? 0 : 15))));
                focus = 4;
            } else {
                Saved.hidePrayers(!Store.prayersHidden());
                focus = 3;
            }
            Alerts.scheduleNext();
            _view.changed();
            WatchUi.switchToView(HebMenu.prefs(focus), new KakasMenuDelegate(_view, _depth), WatchUi.SLIDE_IMMEDIATE);
        } else if (id == :unpair) {
            // Asked first, with "cancel" on top.
            WatchUi.switchToView(
                HebMenu.make("לנתק את השעון?", [[:cancel, "ביטול", null], [:yes, "ניתוק", Ui.WARN]]),
                new KakasMenuDelegate(_view, _depth), WatchUi.SLIDE_LEFT);
        } else if (id == :yes) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            for (var i = 0; i < _depth; i++) {
                WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
            }
            _view.unpair();
        } else {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
        }
    }
}
