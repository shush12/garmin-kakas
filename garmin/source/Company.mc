// The whole company's roll call, as the company commander and their deputy see it on the site ("סיכום
// פלוגתי"): each team, how many are here, and who is not. It only reads. Who gets this and who gets
// their own team's list (Roll.mc): on().
//
// It is asked for only while it is on the screen, a team at a time, so that no answer is large and
// each row shows as soon as it comes. The last one is kept in Storage ("rco"), and shown with its time.
import Toybox.Application;
import Toybox.Communications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.Time;
import Toybox.Time.Gregorian;
import Toybox.WatchUi;

module Company {
    // A team. OUT: who is not here, [name, reason], those without a reason first. ALL is -1 until its
    // people came. STARTED and ENDED: its count's times on the site, or 0.
    enum { ID, NAME, HERE, ALL, STARTED, ENDED, OUT }

    const OPEN = 60;        // seconds between fetches while it is on the screen
    const STUCK = 60;
    const MOST = 60;        // people kept by name in a team

    var teams = null as Array<Array>?;
    var at = 0;             // when all of it last came
    var menu = null as CompanyMenu?;
    var page = null as TeamMenu?;
    var busy = false;

    var _call = null as CompanyCall?;
    var _next = 0;
    var _fails = 0;
    var _code = 0;
    var _day = "";          // when the teams' names came
    var _loaded = false;

    function user() as Dictionary? {
        var u = Application.Storage.getValue("rme");
        return u instanceof Dictionary && u.get("ok") == 1 ? u : null;
    }

    // Can this user pick between the two? Who has no team has only this one.
    function choice() as Boolean {
        var u = user();
        return u != null && Roll.offered() && !"".equals(u.get("team"));
    }

    // The whole company, or my team? By my role on the site, unless picked otherwise in the settings.
    // The pick ("sRoll") holds the role it was made in, so a new role starts from its own again.
    function on() as Boolean {
        var u = user();
        if (u == null) {
            return false;
        }
        var all = u.get("all") == 1;
        if (Application.Storage.getValue("sRoll") == u.get("all") && u.get("all") != null) {
            all = !all;
        }
        return all || "".equals(u.get("team"));
    }

    function change() as Void {
        var u = user();
        if (u != null && u.get("all") != null) {
            if (Application.Storage.getValue("sRoll") == u.get("all")) {
                Application.Storage.deleteValue("sRoll");
            } else {
                Application.Storage.setValue("sRoll", u.get("all") as Number);
            }
        }
    }

    function load() as Void {
        if (_loaded) {
            return;
        }
        _loaded = true;
        var s = Application.Storage.getValue("rco");
        var u = user();
        if (s instanceof Dictionary && u != null && (s.get("of") as Object).equals(u.get("co"))) {
            teams = s.get("c") as Array<Array>;
            at = s.get("t") as Number;
            _day = s.get("d") as String;
        }
    }

    // Another account, or none.
    function forget() as Void {
        Application.Storage.deleteValue("rco");
        drop();
        teams = null;
        at = 0;
        _day = "";
        _loaded = false;
        _next = 0;
        _fails = 0;
        if (menu != null) {
            (menu as CompanyMenu).fill();
        }
    }

    function drop() as Void {
        if (_call != null) {
            (_call as CompanyCall).dead = true;
        }
        _call = null;
        busy = false;
    }

    // Every few seconds while the app is open, from MainView, and by RollMenus.show().
    function tick() as Void {
        if (menu == null || !Store.linked()) {
            return;
        }
        var t = Roll.now();
        if (busy) {
            if (t - (_call as CompanyCall).since <= STUCK) {
                return;
            }
            ended(0);
        }
        if (!Store.online()) {
            _next = 0;          // right away when the phone is back
            return;
        }
        if (t < _next || t - at < OPEN || user() == null) {
            return;
        }
        busy = true;
        _call = new CompanyCall(teams != null && (teams as Array).size() > 0 && Store.today().equals(_day));
        (_call as CompanyCall).start();
        WatchUi.requestUpdate();
    }

    // The teams, by the site's order. What is known of each stays until its people come.
    function named(rows as Array<Dictionary>) as Void {
        var out = [] as Array<Array>;
        for (var i = 0; i < rows.size(); i++) {
            var id = rows[i].get("id");
            if (id == null) {
                continue;
            }
            var t = team(id) as Array?;
            if (t == null) {
                t = [id, "", 0, -1, 0, 0, []];
            }
            t[NAME] = "צוות " + text(rows[i].get("name"));
            out.add(t);
        }
        teams = out;
        _day = Store.today();
        changed();
    }

    function team(id) as Array? {
        for (var i = 0; teams != null && i < (teams as Array).size(); i++) {
            var t = (teams as Array<Array>)[i];
            if ((t[ID] as Object).equals(id)) {
                return t;
            }
        }
        return null;
    }

    function people(t as Array, rows as Array<Dictionary>) as Void {
        var here = 0;
        var bare = [] as Array<Array>;
        var why = [] as Array<Array>;
        for (var i = 0; i < rows.size(); i++) {
            var r = rows[i];
            if (r.get("is_present") == true) {
                here++;
            } else if (bare.size() + why.size() < MOST) {
                var w = text(r.get("absence_reason"));
                (w.length() > 0 ? why : bare).add([text(r.get("full_name")), w]);
            }
        }
        t[HERE] = here;
        t[ALL] = rows.size();
        t[OUT] = bare.addAll(why);
        changed();
    }

    function text(v) as String {
        var s = v == null ? "" : v.toString();
        return s.length() > 32 ? s.substring(0, 32) as String : s;
    }

    // The end of a fetch: 200, or what went wrong.
    function ended(code as Number) as Void {
        drop();
        _code = code;
        if (code == 200) {
            _fails = 0;
            _next = 0;
            at = Roll.now();
            var u = user();
            if (u != null) {
                try {
                    Application.Storage.setValue("rco", { "of" => u.get("co"), "t" => at, "d" => _day, "c" => teams } as Dictionary<String, Application.PropertyValueType>);
                } catch (e) {
                    Application.Storage.deleteValue("rco");     // too large to keep: it is only shown
                }
            }
        } else {
            _next = Roll.now() + (_fails > 4 ? 300 : 15 << _fails);
            _fails++;
            if (code == 401 && Roll._main != null) {
                (Roll._main as MainView).refresh();     // the site ended the login: asks for a new one
            }
        }
        changed();
    }

    function changed() as Void {
        if (menu != null) {
            (menu as CompanyMenu).fill();
        }
        if (page != null) {
            (page as TeamMenu).fill();
        }
        WatchUi.requestUpdate();
    }

    // [here, all] of the teams that came.
    function sum() as Array<Number> {
        var n = [0, 0];
        for (var i = 0; teams != null && i < (teams as Array).size(); i++) {
            var t = (teams as Array<Array>)[i];
            if (t[ALL] as Number > 0) {
                n[0] += t[HERE] as Number;
                n[1] += t[ALL] as Number;
            }
        }
        return n;
    }

    // Under the numbers: how fresh they are, or why there are none.
    function note() as String {
        var old = at > 0 ? when(at) : null;
        if (!Store.linked()) {
            return "צריך להתחבר בטלפון";
        } else if (busy) {
            return "מרענן…";
        } else if (!Store.online()) {
            return old != null ? "בלי טלפון · " + old : "צריך טלפון";
        } else if (_fails > 0) {
            return _code >= 400 ? "שגיאה מהאתר (" + _code + ")" : "אין תשובה, ינסה שוב";
        }
        return old != null ? "עודכן " + old : "טוען…";
    }

    // "08:12" today, "26.12" before.
    function when(t as Number) as String {
        var i = Gregorian.info(new Time.Moment(t), Time.FORMAT_SHORT);
        var n = Gregorian.info(Time.now(), Time.FORMAT_SHORT);
        return i.day == n.day && i.month == n.month
            ? i.hour.format("%02d") + ":" + i.min.format("%02d")
            : i.day.format("%02d") + "." + (i.month as Number).format("%02d");
    }

    // How a team's count stands.
    function state(t as Array) as String {
        if (t[ENDED] != 0) {
            return "סיימו לספור " + when(t[ENDED] as Number);
        } else if (t[STARTED] != 0) {
            return "סופרים מ-" + when(t[STARTED] as Number);
        }
        return t[HERE] as Number > 0 ? "עוד לא סיימו לספור" : "עוד לא נספר";
    }

    // Nobody was marked yet: nobody is missing either.
    function idle(t as Array) as Boolean {
        return t[HERE] == 0 && t[STARTED] == 0 && t[ENDED] == 0;
    }
}

// One fetch: the teams' names (once a day), then each team's people and the counts' times, a few
// requests at once.
class CompanyCall extends DirectBase {
    private enum { TEAMS, COUNTS, PEOPLE, SYNC }

    private var _known as Boolean;      // the teams' names
    private var _todo as Array<Array> = [];
    private var _out = 0;
    private var _lanes = 3;
    private var _run = 0;               // an answer to an earlier run is not for this one
    private var _synced = false;

    function initialize(known as Boolean) {
        DirectBase.initialize();
        _known = known;
    }

    function ready() as Void {
        var u = Company.user();
        if (dead) {
            return;
        } else if (u == null) {
            failed(403);
            return;
        }
        _company = u.get("co") as String;
        _run++;
        _out = 0;
        _todo = [[_known ? COUNTS : TEAMS, null]] as Array<Array>;
        if (_known) {
            all();
        }
        pump();
    }

    function failed(why as Number or String) as Void {
        if (!dead) {
            Company.ended(why instanceof Number ? why : (Login.linked() ? 0 : 401));
        }
    }

    private function all() as Void {
        var t = Company.teams as Array<Array>;
        for (var i = 0; i < t.size(); i++) {
            _todo.add([PEOPLE, t[i][Company.ID]]);
        }
    }

    private function pump() as Void {
        while (_out < _lanes && _todo.size() > 0) {
            var it = _todo[0];
            _todo = _todo.slice(1, null);
            _out++;
            send(it[0] as Number, it[1]);
        }
        if (_out > 0) {
            return;
        }
        // The site makes and updates the lists when its page opens, by this function.
        if (!_synced && Company.sum()[1] == 0 && (Company.teams as Array).size() > 0 && Time.now().value() - RollKept.synced > 60) {
            _synced = true;
            _todo = [[SYNC, null]] as Array<Array>;
            pump();
            return;
        }
        Company.ended(200);
    }

    private function send(what as Number, id) as Void {
        var co = "company_id=eq." + _company;
        if (what == TEAMS) {
            ask("team?select=id,name,sort_order&" + co + "&order=sort_order.asc&limit=30", what, id);
        } else if (what == COUNTS) {
            ask("roll_call_setting?select=team,count_started_at,count_finished_at&" + co + "&limit=50", what, id);
        } else if (what == PEOPLE) {
            ask("roll_call_member?select=full_name,is_present,absence_reason&" + co + "&team=eq." + Communications.encodeURL(id.toString()) + "&order=sort_order.asc&limit=100", what, id);
        } else {
            RollKept.synced = Time.now().value();
            request(Communications.HTTP_REQUEST_METHOD_POST, "rpc/sync_roll_call_members", { "p_company_id" => _company }, what, id);
        }
    }

    private function ask(path as String, what as Number, id) as Void {
        request(Communications.HTTP_REQUEST_METHOD_GET, path, null, what, id);
    }

    private function request(how as Communications.HttpRequestMethod, path as String, body as Dictionary?, what as Number, id) as Void {
        since = Time.now().value();
        var h = auth();
        if (body != null) {
            h.put("Content-Type", Communications.REQUEST_CONTENT_TYPE_JSON);
        } else {
            h.put("Accept", "application/json");
        }
        Communications.makeWebRequest(Site.URL + "/rest/v1/" + path, body,
            { :method => how, :headers => h, :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON, :context => [_run, what, id] },
            method(:onAnswer));
    }

    function onAnswer(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null, context as Object) as Void {
        var c = context as Array;
        if (dead || c[0] != _run) {
            return;
        }
        since = Time.now().value();
        _out--;
        if (code == Communications.BLE_QUEUE_FULL && _out > 0) {
            _lanes = _out;          // too many at once for this phone: wait for the others
            _todo = ([[c[1], c[2]]] as Array<Array>).addAll(_todo) as Array<Array>;
            return;
        }
        if (refusedToken(code)) {
            _run++;
            return;                 // ready() starts over
        }
        if (c[1] == SYNC) {
            all();                  // whatever it answered
            pump();
            return;
        }
        var any = data as Object?;
        if (code != 200 || !(any instanceof Array)) {
            _run++;
            failed(code == 200 ? -400 : code);
            return;
        }
        var rows = any as Array<Dictionary>;
        if (c[1] == TEAMS) {
            Company.named(rows);
            _todo.add([COUNTS, null]);
            all();
        } else if (c[1] == PEOPLE) {
            var t = Company.team(c[2]);
            if (t != null) {
                Company.people(t, rows);
            }
        } else {
            for (var i = 0; i < (Company.teams as Array).size(); i++) {
                var t = (Company.teams as Array<Array>)[i];
                t[Company.STARTED] = 0;
                t[Company.ENDED] = 0;
                for (var j = 0; j < rows.size(); j++) {
                    if ((t[Company.ID] as Object).equals(rows[j].get("team"))) {
                        t[Company.STARTED] = Times.seconds(rows[j].get("count_started_at"));
                        t[Company.ENDED] = Times.seconds(rows[j].get("count_finished_at"));
                    }
                }
            }
            Company.changed();
        }
        pump();
    }
}

// ---------- the screens ----------

// The teams. A tap opens who is missing in one.
class CompanyMenu extends WatchUi.CustomMenu {
    private var _shown as Array = [];

    function initialize() {
        CustomMenu.initialize(Graphics.getFontHeight(Ui.fs) * 88 / 45, Graphics.COLOR_BLACK, {
            :title => new CompanyTitle(),
            :titleItemHeight => Ui.height * 130 / 454
        });
        add();
    }

    // Teams with nobody in them are left out, once that is known.
    private function rows() as Array {
        var out = [] as Array;
        for (var i = 0; Company.teams != null && i < (Company.teams as Array).size(); i++) {
            var t = (Company.teams as Array<Array>)[i];
            if (t[Company.ALL] != 0) {
                out.add(t[Company.ID]);
            }
        }
        return out;
    }

    private function add() as Void {
        _shown = rows();
        for (var i = 0; i < _shown.size(); i++) {
            addItem(new TeamItem(_shown[i]));
        }
        if (_shown.size() == 0) {
            addItem(new CompanyEmpty());
        }
    }

    function fill() as Void {
        var now = rows();
        var same = now.size() == _shown.size();
        for (var i = 0; same && i < now.size(); i++) {
            same = (now[i] as Object).equals(_shown[i]);
        }
        if (same) {
            return;             // the rows draw what is new themselves
        }
        for (var i = (_shown.size() > 0 ? _shown.size() : 1) - 1; i >= 0; i--) {
            deleteItem(i);
        }
        add();
    }
}

class CompanyTitle extends WatchUi.Drawable {
    function initialize() {
        Drawable.initialize({});
    }

    function draw(dc as Dc) as Void {
        var n = Company.sum();
        RollDraw.title(dc, n[1] > 0 ? n[0] + "/" + n[1] : "ממ\"יה", n[1] == 0 ? Ui.ACCENT : (n[0] == n[1] ? Ui.NOW : Graphics.COLOR_WHITE),
            Company.note(), Company._fails > 0 && !Company.busy ? Ui.WARN : Graphics.COLOR_LT_GRAY);
    }
}

class CompanyEmpty extends WatchUi.CustomMenuItem {
    function initialize() {
        CustomMenuItem.initialize(:none, {});
    }

    function draw(dc as Dc) as Void {
        var s = Company.user() == null ? "אין לך הרשאה" : (Company.at > 0 && !Company.busy ? "אין אנשים ברשימות" : (Store.online() ? "טוען את הפלוגה…" : "צריך טלפון בפעם הראשונה"));
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(dc.getWidth() / 2, dc.getHeight() / 2, Ui.fs, Rtl.fit(dc, s, Ui.fs, dc.getWidth() * 5 / 6), Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }
}

// "צוות 3 · 18/20", and under it who is missing. In the circle, how many: orange once the team is
// done counting, blue while it still counts.
class TeamItem extends WatchUi.CustomMenuItem {
    private var _team;
    private var _of = null;         // what the lines below were made from
    private var _top = "";
    private var _line = "";

    function initialize(id) {
        CustomMenuItem.initialize(id, {});
        _team = id;
    }

    function draw(dc as Dc) as Void {
        var t = Company.team(_team);
        if (t == null) {
            return;
        }
        var w = RollDraw.room(dc);
        var out = t[Company.OUT] as Array<Array>;
        var all = t[Company.ALL] as Number;
        var n = all - (t[Company.HERE] as Number);
        var idle = Company.idle(t);
        var names = "";
        if (all < 0) {
            names = "טוען…";
        } else if (idle) {
            names = Company.state(t);
        } else if (n == 0) {
            names = "כולם נוכחים";
        } else {
            for (var i = 0; i < out.size() && i < 4; i++) {
                names += (i > 0 ? ", " : "") + out[i][0];
            }
        }
        var top = t[Company.NAME] + (all < 0 ? "" : " · " + t[Company.HERE] + "/" + all);
        if (!(top + names).equals(_of)) {
            _of = top + names;
            _top = Rtl.fit(dc, top, Ui.fs, w);
            _line = Rtl.fit(dc, names, Ui.fs, w);
        }
        var color = all < 0 || idle ? Graphics.COLOR_LT_GRAY : (n == 0 ? Ui.NOW : (t[Company.ENDED] != 0 ? Ui.WARN : Ui.ACCENT));
        RollDraw.row(dc, _top, _line, color, n == 0 && all > 0, idle || n <= 0 ? 0 : n);
    }
}

class CompanyDelegate extends WatchUi.Menu2InputDelegate {
    function initialize() {
        Menu2InputDelegate.initialize();
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        if (Roll.early() || !(item instanceof TeamItem)) {
            return;
        }
        var t = Company.team(item.getId());
        if (t != null && t[Company.ALL] as Number > 0) {
            Roll.turned();
            Company.page = new TeamMenu(item.getId());
            WatchUi.pushView(Company.page as TeamMenu, new TeamDelegate(), WatchUi.SLIDE_LEFT);
        }
    }

    function onBack() as Void {
        if (Swipe.echo()) {
            return;             // the swipe that opened it, which is BACK as well
        }
        Company.menu = null;
        Company.drop();
        WatchUi.popView(WatchUi.SLIDE_RIGHT);
    }
}

// One team: who is missing, and why.
class TeamMenu extends WatchUi.CustomMenu {
    private var _team;
    private var _count = 0;
    private var _of = "";

    function initialize(id) {
        _team = id;
        CustomMenu.initialize(Graphics.getFontHeight(Ui.fs) * 82 / 45, Graphics.COLOR_BLACK, {
            :title => new TeamTitle(id),
            :titleItemHeight => Ui.height * 130 / 454
        });
        add();
    }

    private function out() as Array<Array> {
        var t = Company.team(_team);
        return t != null ? t[Company.OUT] as Array<Array> : [] as Array<Array>;
    }

    private function add() as Void {
        var all = out();
        _of = all.toString();
        for (var i = 0; i < all.size(); i++) {
            addItem(new AbsentItem(all[i][0] as String, all[i][1] as String));
        }
        if (all.size() == 0) {
            addItem(new HebItem(:none, "כולם נוכחים", Ui.NOW, Ui.fs));
        }
        _count = all.size() > 0 ? all.size() : 1;
    }

    function fill() as Void {
        if (out().toString().equals(_of)) {
            return;
        }
        for (var i = _count - 1; i >= 0; i--) {
            deleteItem(i);
        }
        add();
    }
}

class TeamTitle extends WatchUi.Drawable {
    private var _team;

    function initialize(id) {
        Drawable.initialize({});
        _team = id;
    }

    function draw(dc as Dc) as Void {
        var t = Company.team(_team);
        if (t != null) {
            RollDraw.title(dc, t[Company.NAME] + " · " + t[Company.HERE] + "/" + t[Company.ALL], t[Company.HERE] == t[Company.ALL] ? Ui.NOW : Graphics.COLOR_WHITE,
                Company.state(t), Graphics.COLOR_LT_GRAY);
        }
    }
}

class AbsentItem extends WatchUi.CustomMenuItem {
    private var _name as String;
    private var _why as String;
    private var _fit = false;

    function initialize(name as String, why as String) {
        CustomMenuItem.initialize(name, {});
        _name = name;
        _why = why;
    }

    function draw(dc as Dc) as Void {
        if (!_fit) {
            _fit = true;
            var w = RollDraw.room(dc);
            _name = Rtl.fit(dc, _name, Ui.fs, w);
            _why = _why.length() > 0 ? Rtl.fit(dc, _why, Ui.fs, w) : "";
        }
        RollDraw.row(dc, _name, _why, _why.length() > 0 ? Ui.WARN : Graphics.COLOR_LT_GRAY, false, 0);
    }
}

class TeamDelegate extends WatchUi.Menu2InputDelegate {
    function initialize() {
        Menu2InputDelegate.initialize();
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
    }

    function onBack() as Void {
        Company.page = null;
        Roll.turned();
        WatchUi.popView(WatchUi.SLIDE_RIGHT);
    }
}
