// The whole company's roll call, as the company commander and their deputy see it on the site ("סיכום
// פלוגתי"): each team, how many are here, and who is not. It only reads. Who gets this and who gets
// their own team's list (Roll.mc): on().
//
// It is asked for only while it is on the screen. The last one is kept in Storage ("rco"), and shown
// with its time.
import Toybox.Application;
import Toybox.Communications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.Time;
import Toybox.Time.Gregorian;
import Toybox.WatchUi;

module Company {
    // A team. LIST: its people, [name, reason, here (1 or 0)]: who is missing first, those without a
    // reason before the others. ALL is -1 until they came. STARTED and ENDED: its count's times on the
    // site, or 0. LEAD: its commander's name, as the site writes it over the team's list.
    enum { ID, NAME, HERE, ALL, STARTED, ENDED, LIST, LEAD }

    const OPEN = 60;        // seconds between fetches while it is on the screen
    const STUCK = 60;
    const MOST = 60;        // people kept by name in a team

    var teams = null as Array<Array>?;
    var at = 0;             // when all of it last came
    var menu = null as CompanyMenu?;
    var page = null as TeamMenu?;
    var busy = false;
    var quiet = false;      // what is still asked for is not worth showing as a refresh
    var split = false;      // the whole company in one answer is too much for this watch
    var led = "";           // the day the commanders' names came

    var _call = null as CompanyCall?;
    var _next = 0;
    var _fails = 0;
    var _code = 0;
    var _day = "";          // when the teams' names came
    var _asked = 0;         // when the commanders were last asked for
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
        if (s instanceof Dictionary && u != null && s.get("l") != null && (s.get("of") as Object).equals(u.get("co"))) {
            teams = s.get("c") as Array<Array>;
            at = s.get("t") as Number;
            _day = s.get("d") as String;
            led = s.get("l") as String;
        }
    }

    // Another account, or none.
    function forget() as Void {
        Application.Storage.deleteValue("rco");
        drop();
        teams = null;
        at = 0;
        _day = "";
        led = "";
        _asked = 0;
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
        quiet = false;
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
                t = [id, "", 0, -1, 0, 0, [], ""];
            }
            t[NAME] = "צוות " + text(rows[i].get("name"));
            out.add(t);
        }
        teams = out;
        _day = Store.today();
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
        var ok = [] as Array<Array>;
        var all = 0;
        for (var i = 0; i < rows.size(); i++) {
            var r = rows[i];
            if (!(t[ID] as Object).equals(r.get("team"))) {
                continue;
            }
            all++;
            var on = r.get("is_present") == true;
            var w = on ? "" : text(r.get("absence_reason"));
            here += on ? 1 : 0;
            (on ? ok : (w.length() > 0 ? why : bare)).add([text(r.get("full_name")), w, on ? 1 : 0]);
        }
        t[HERE] = here;
        t[ALL] = all;
        t[LIST] = (bare.addAll(why) as Array).addAll(ok).slice(0, MOST);
    }

    function counts(rows as Array<Dictionary>) as Void {
        for (var i = 0; i < (teams as Array).size(); i++) {
            var t = (teams as Array<Array>)[i];
            t[STARTED] = 0;
            t[ENDED] = 0;
            for (var j = 0; j < rows.size(); j++) {
                if ((t[ID] as Object).equals(rows[j].get("team"))) {
                    t[STARTED] = Times.seconds(rows[j].get("count_started_at"));
                    t[ENDED] = Times.seconds(rows[j].get("count_finished_at"));
                }
            }
        }
    }

    // Is anyone missing with no reason given? They are first in the list.
    function unexplained(t as Array) as Boolean {
        var l = t[LIST] as Array<Array>;
        return l.size() > 0 && l[0][2] == 0 && (l[0][1] as String).length() == 0;
    }

    // Is it time to ask for the commanders' names? If that failed, not again right away.
    function leaderless() as Boolean {
        if (Store.today().equals(led) || Roll.now() - _asked < 600) {
            return false;
        }
        _asked = Roll.now();
        return true;
    }

    // The teams and who is missing came.
    function came() as Void {
        quiet = true;
        at = Roll.now();
        changed();
    }

    // The teams' commanders, from the site's users. How many teams still have none.
    function leaders(users as Array) as Number {
        var none = 0;
        for (var i = 0; teams != null && i < (teams as Array).size(); i++) {
            var t = (teams as Array<Array>)[i];
            var names = "";
            for (var j = 0; j < users.size(); j++) {
                var u = users[j];
                if (u instanceof Dictionary && "platoon_commander".equals(u.get("position")) && (t[ID] as Object).equals(u.get("team"))) {
                    var n = text(u.get("display_name"));
                    names += (names.length() > 0 && n.length() > 0 ? " · " : "") + n;
                }
            }
            t[LEAD] = names;
            none += names.length() == 0 ? 1 : 0;
        }
        changed();
        return none;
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
            var u = user();
            if (u != null) {
                try {
                    Application.Storage.setValue("rco", { "of" => u.get("co"), "t" => at, "d" => _day, "l" => led, "c" => teams } as Dictionary<String, Application.PropertyValueType>);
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
        } else if (busy && !quiet) {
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

// One fetch: the counts' times and everyone in the lists, two requests, and once a day the teams' names.
// After that, and once a day, the commanders' names: without them the rest still shows.
class CompanyCall extends DirectBase {
    private enum { TEAMS, COUNTS, PEOPLE, SYNC, LEADERS, ROSTER }

    private var _known as Boolean;      // the teams' names
    private var _counts = null;         // answers that wait for the names
    private var _rows = null;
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
        var todo = [[COUNTS, null]] as Array<Array>;
        if (!_known) {
            todo.add([TEAMS, null]);
        }
        if (!Company.split) {
            todo.add([PEOPLE, null]);
        } else if (_known) {
            byTeam(todo);
        }
        begin(todo);
    }

    function failed(why as Number or String) as Void {
        stop();
        if (!dead) {
            Company.ended(why instanceof Number ? why : (Login.linked() ? 0 : 401));
        }
    }

    private function byTeam(todo as Array<Array>) as Void {
        var t = Company.teams as Array<Array>;
        for (var i = 0; i < t.size(); i++) {
            todo.add([PEOPLE, t[i][Company.ID]]);
        }
    }

    protected function next() as Void {
        if (!_synced && Company.sum()[1] == 0 && (Company.teams as Array).size() > 0 && RollKept.old(60)) {
            _synced = true;             // the site makes the lists the first time
            begin([[SYNC, null]] as Array<Array>);
        } else if (!Company.quiet) {
            Company.came();
            if (Company.leaderless()) {
                begin([[LEADERS, null]] as Array<Array>);
            } else {
                next();
            }
        } else {
            Company.ended(200);
        }
    }

    protected function send(what as Number, x) as Void {
        var co = "company_id=eq." + _company;
        if (what == TEAMS) {
            get("team?select=id,name,sort_order&" + co + "&order=sort_order.asc&limit=30", false, what, x);
        } else if (what == COUNTS) {
            get("roll_call_setting?select=team,count_started_at,count_finished_at&" + co + "&limit=50", false, what, x);
        } else if (what == PEOPLE) {
            get("roll_call_member?select=team,full_name,is_present,absence_reason&" + co + (x != null ? "&team=eq." + Communications.encodeURL(x.toString()) : "") +
                "&order=sort_order.asc&limit=500", false, what, x);
        } else if (what == LEADERS) {
            get("users?select=team,position,display_name&" + co + "&position=eq.platoon_commander&limit=50", false, what, x);
        } else if (what == ROSTER) {
            post("/functions/v1/getRoster", { "company_id" => _company }, null, what, x);
        } else {
            RollKept.sync();
            post("/rest/v1/rpc/sync_roll_call_members", { "p_company_id" => _company }, null, what, x);
        }
    }

    protected function took(what as Number, x, code as Number, data) as Boolean {
        var any = data as Object?;
        if (what == SYNC) {
            ready();                    // whatever it answered
            return false;
        } else if (what == LEADERS || what == ROSTER) {
            // The table may show only my own row. Then the site's own function, which has everyone.
            var users = any instanceof Dictionary ? any.get("users") : any;
            var got = code == 200 && users instanceof Array;
            if ((!got || Company.leaders(users as Array) > 0) && what == LEADERS) {
                _todo.add([ROSTER, null]);
            } else if (got) {
                Company.led = Store.today();
            }
            return true;
        } else if (what == PEOPLE && x == null && (code == Communications.NETWORK_RESPONSE_TOO_LARGE || code == Communications.NETWORK_RESPONSE_OUT_OF_MEMORY
            || code == Communications.INVALID_HTTP_BODY_IN_NETWORK_RESPONSE)) {
            // Too much for this watch at once: from now on, a team at a time.
            Company.split = true;
            if (_known) {
                byTeam(_todo);
            }
            return true;
        } else if (code != 200 || !(any instanceof Array)) {
            failed(code == 200 ? -400 : code);
            return false;
        }
        var rows = any as Array<Dictionary>;
        if (what == TEAMS) {
            Company.named(rows);
            _known = true;
            if (Company.split) {
                byTeam(_todo);
            }
        } else if (what == COUNTS) {
            _counts = rows;
        } else if (x != null) {
            var t = Company.team(x);
            if (t != null) {
                Company.people(t, rows);
            }
        } else {
            _rows = rows;
        }
        if (_known) {
            if (_counts != null) {
                Company.counts(_counts as Array<Dictionary>);
                _counts = null;
            }
            if (_rows != null) {
                for (var i = 0; i < (Company.teams as Array).size(); i++) {
                    Company.people((Company.teams as Array<Array>)[i], _rows as Array<Dictionary>);
                }
                _rows = null;
            }
            Company.changed();
        }
        return true;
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

// "צוות 3 · 18/20", and under it the team's commander, as on the site. The circle: how many are
// missing, red if any of them has no reason, else orange; green with a tick when nobody is; empty when the
// team was not counted yet.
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
        var all = t[Company.ALL] as Number;
        var n = all - (t[Company.HERE] as Number);
        var idle = Company.idle(t);
        var lead = t[Company.LEAD] as String;
        var under = lead.length() > 0 ? lead : (all < 0 ? "טוען…" : Company.state(t));
        var top = t[Company.NAME] + (all < 0 ? "" : " · " + t[Company.HERE] + "/" + all);
        if (!(top + under).equals(_of)) {
            _of = top + under;
            _top = Rtl.fit(dc, top, Ui.fs, w);
            _line = Rtl.fit(dc, under, Ui.fs, w);
        }
        var mark = all < 0 || idle ? RollDraw.EMPTY : (n == 0 ? RollDraw.TICK : n);
        RollDraw.row(dc, _top, _line, lead.length() > 0 ? Ui.ACCENT : Graphics.COLOR_LT_GRAY,
            mark, mark == RollDraw.EMPTY ? Graphics.COLOR_LT_GRAY : (n == 0 ? Ui.NOW : (Company.unexplained(t) ? Ui.MISSING : Ui.WARN)));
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

// One team: who is missing with no reason (red), who has one (orange), then who is here (green).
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

    private function list() as Array<Array> {
        var t = Company.team(_team);
        return t != null ? t[Company.LIST] as Array<Array> : [] as Array<Array>;
    }

    private function add() as Void {
        var all = list();
        _of = all.toString();
        for (var i = 0; i < all.size(); i++) {
            addItem(new PersonItem(all[i][0] as String, all[i][1] as String, all[i][2] == 1));
        }
        _count = all.size();
    }

    function fill() as Void {
        if (list().toString().equals(_of)) {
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
                Company.state(t), Company.idle(t) ? Ui.WARN : Graphics.COLOR_LT_GRAY);
        }
    }
}

class PersonItem extends WatchUi.CustomMenuItem {
    private var _name as String;
    private var _why as String;
    private var _here as Boolean;
    private var _fit = false;

    function initialize(name as String, why as String, here as Boolean) {
        CustomMenuItem.initialize(name, {});
        _name = name;
        _why = why;
        _here = here;
    }

    function draw(dc as Dc) as Void {
        if (!_fit) {
            _fit = true;
            var w = RollDraw.room(dc);
            _name = Rtl.fit(dc, _name, Ui.fs, w);
            _why = _why.length() > 0 ? Rtl.fit(dc, _why, Ui.fs, w) : "";
        }
        RollDraw.row(dc, _name, _why, Ui.WARN, _here ? RollDraw.TICK : RollDraw.CROSS, _here ? Ui.NOW : (_why.length() > 0 ? Ui.WARN : Ui.MISSING));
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
