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
    const LINE = 22;        // letters in a line of the team's page title

    var teams = null as Array<Array>?;
    var at = 0;             // when all of it last came
    var menu = null as CompanyView?;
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
        if (s instanceof Dictionary && u != null && s.get("v") == 2 && (s.get("of") as Object).equals(u.get("co"))) {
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
            (menu as CompanyView).fill();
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
        if (menu == null) {
            return;
        }
        (menu as CompanyView).look();
        if (!Store.linked()) {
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
        (menu as CompanyView).look();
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

    // Who is here and who is not, in the teams `of`. Each row is read once: a company is large, and the watch
    // stops an app that works too long at a time.
    function people(of as Array<Array>, rows as Array<Dictionary>) as Void {
        var place = {} as Dictionary;
        var why = [] as Array<Array>;       // of each team: who is missing with a reason
        for (var i = 0; i < of.size(); i++) {
            var t = of[i];
            place.put(t[ID], i);
            why.add([]);
            t[HERE] = 0;
            t[ALL] = 0;
            t[LIST] = [];
        }
        for (var i = 0; i < rows.size(); i++) {
            var r = rows[i];
            var k = r.get("team") == null ? null : place.get(r.get("team") as Object) as Number?;
            if (k == null) {
                continue;
            }
            var t = of[k];
            t[ALL] = (t[ALL] as Number) + 1;
            if (r.get("is_present") == true) {
                t[HERE] = (t[HERE] as Number) + 1;
                continue;
            }
            var w = text(r.get("absence_reason"));
            (w.length() > 0 ? why[k] : t[LIST] as Array).add([person(r.get("full_name")), w]);
        }
        for (var i = 0; i < of.size(); i++) {
            of[i][LIST] = ((of[i][LIST] as Array).addAll(why[i]) as Array).slice(0, MOST);
        }
    }

    function person(v) as String {
        var s = text(v);
        return s.length() > 0 ? s : "בלי שם";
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
        return l.size() > 0 && (l[0][1] as String).length() == 0;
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

    // The commanders of a team, one by one: LEAD has them as the site shows them, "a · b".
    function names(lead as String) as Array<String> {
        var out = [] as Array<String>;
        while (lead.length() > 0) {
            var i = lead.find(" · ") as Number?;
            var one = text(i == null ? lead : lead.substring(0, i));
            if (one.length() > 0) {
                out.add(one);
            }
            lead = i == null || i + 3 >= lead.length() ? "" : lead.substring(i + 3, lead.length()) as String;
        }
        return out;
    }

    // The commanders for one line of the teams' list: in full, else by first name, else the first of them
    // and how many more. Their full names are on the team's page.
    function short(dc as Dc, lead as String, w as Number) as String {
        if (dc.getTextWidthInPixels(lead, Ui.fs) <= w) {
            return Rtl.line(lead);
        }
        var all = names(lead);
        if (all.size() == 0) {
            return "";
        }
        var first = "";
        for (var i = 0; i < all.size(); i++) {
            var k = all[i].find(" ") as Number?;
            all[i] = k == null ? all[i] : all[i].substring(0, k) as String;
            first += (i > 0 ? " · " : "") + all[i];
        }
        if (dc.getTextWidthInPixels(first, Ui.fs) > w) {
            first = all[0] + (all.size() > 1 ? " +" + (all.size() - 1) : "");
        }
        var lines = Rtl.split(dc, first, Ui.fs, w, 1);
        return lines.size() > 0 ? Rtl.line(lines[0]) : "";
    }

    // The same in full, in lines of up to LINE letters, for the team's page. By letters and not by width, as
    // the page's title needs its height before there is anything to measure on.
    function full(lead as String) as Array<String> {
        var all = names(lead);
        var out = [] as Array<String>;
        var cur = "";
        for (var i = 0; i < all.size(); i++) {
            if (cur.length() > 0 && cur.length() + 3 + all[i].length() <= LINE) {
                cur += " · " + all[i];
                continue;
            }
            if (cur.length() > 0) {
                out.add(cur);
            }
            cur = all[i];
            while (cur.length() > LINE) {
                var k = LINE;
                while (k > 0 && !(cur.substring(k, k + 1) as String).equals(" ")) {
                    k--;
                }
                k = k == 0 ? LINE : k;
                out.add(cur.substring(0, k) as String);
                cur = cur.substring(k, cur.length()) as String;
                if ((cur.substring(0, 1) as String).equals(" ")) {
                    cur = cur.substring(1, cur.length()) as String;
                }
            }
        }
        if (cur.length() > 0) {
            out.add(cur);
        }
        return out;
    }

    // As the site shows it: people do write a space before a name.
    function text(v) as String {
        var s = v == null ? "" : v.toString();
        while (s.length() > 0 && " ".equals(s.substring(0, 1))) {
            s = s.substring(1, s.length()) as String;
        }
        while (s.length() > 0 && " ".equals(s.substring(s.length() - 1, s.length()))) {
            s = s.substring(0, s.length() - 1) as String;
        }
        return s.length() > 60 ? s.substring(0, 60) as String : s;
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
                    Application.Storage.setValue("rco", { "v" => 2, "of" => u.get("co"), "t" => at, "d" => _day, "l" => led, "c" => teams } as Dictionary<String, Application.PropertyValueType>);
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
            (menu as CompanyView).fill();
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
                Company.people([t] as Array<Array>, rows);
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
                Company.people(Company.teams as Array<Array>, _rows as Array<Dictionary>);
                _rows = null;
            }
            Company.changed();
        }
        return true;
    }
}

// ---------- the screens ----------

// The whole company: the teams, and under them, as a page of its own, how many are missing with no reason
// and who, by team. It is one page, but a scroll never rests between the two (rest()). A tap on a team, there
// or here, opens who is missing in it.
class CompanyView extends ScrollView {
    // Sizes are for 454 px, but for what holds text: that goes by the font.
    private var _old = true;            // the rows are to be made again
    private var _note = "";             // how fresh it is, under the title
    private var _noteY = 0;
    private var _second as Number = 0;  // where the second part begins, or 0
    private var _texts as Array<Array> = [] as Array<Array>;    // [middle, text, font, colour, at the right (else centred)]
    private var _card = null as Array<Number>?; // [top, bottom]
    private var _parts as Array<Array> = [] as Array<Array>;    // [top, bottom, team] in the card, for taps
    private var _rows as Array<Array> = [] as Array<Array>;     // the teams: [middle, team, lines, their colour, mark, its colour]
    private var _tall as Number = 88;           // a team's row
    private var _focus = -1;            // the row picked with the buttons
    private const NAMES = 16;           // how many names a draw may lay out
    private const LEAST = 8;            // and in one part: more than a line has
    private var _made as Dictionary = {};       // each team's names in lines, by team: [the names, the lines]
    private var _short as Dictionary = {};      // the teams' rows, ready to draw, by their text
    private var _left = 0;              // names this draw may still lay out
    private var _more = false;          // the next one has some
    private var _whole = 0;             // how many names are in all the lines of join() but the last
    // What there is to lay out: teams with anyone in them, those not counted yet, and [team, names with no reason, these as text].
    private var _teams as Array<Array> = [] as Array<Array>;
    private var _idle as Array<String> = [] as Array<String>;
    private var _bare as Array<Array> = [] as Array<Array>;
    private var _n = 0;                 // how many names in all

    function initialize() {
        ScrollView.initialize();
        _note = Company.note();
    }

    // Something new came.
    function fill() as Void {
        _old = true;
        _note = Company.note();
        WatchUi.requestUpdate();
    }

    // Every few seconds. (Not when drawing: it asks the system about the phone, which is slow.)
    function look() as Void {
        var note = Company.note();
        if (!note.equals(_note)) {
            _note = note;
            WatchUi.requestUpdate();
        }
    }

    private function text(y as Number, s as String, font, color as Number, side as Boolean) as Number {
        var h = font == Ui.fl ? Graphics.getFontHeight(Ui.fl) * 52 / 59 : RollDraw.step();
        _texts.add([y + h / 2, s, font, color, side]);
        return y + h;
    }

    private function px(n as Number) as Number {
        return n * Ui.height / 454;
    }

    // The names with " · " between them, in lines of whole names.
    private function join(dc as Dc, names as Array<String>, w as Number) as Array<String> {
        var out = [] as Array<String>;
        var cur = "";
        _whole = 0;
        for (var i = 0; i < names.size(); i++) {
            var both = cur.length() > 0 ? cur + " · " + names[i] : names[i];
            if (dc.getTextWidthInPixels(both, Ui.fs) <= w) {
                cur = both;
                continue;
            }
            if (cur.length() > 0) {
                out.add(Rtl.line(cur));
            }
            _whole = i;
            cur = names[i];
            if (dc.getTextWidthInPixels(cur, Ui.fs) > w) {
                out.addAll(Rtl.wrap(dc, cur, Ui.fs, w));
                cur = "";
                _whole = i + 1;
            }
        }
        if (cur.length() > 0) {
            out.add(Rtl.line(cur));
        }
        return out;
    }

    // The same for a team, kept: with most of a company missing it is hundreds of names, too many to lay out in
    // one draw (the watchdog). So some in each, and until they are done the team has the lines it had before.
    private function lines(dc as Dc, id, names as Array<String>, key as String, w as Number) as Array<String> {
        var it = _made.get(id) as Array?;       // [the names, the lines, how many names are in them, the lines before]
        if (it == null || !key.equals(it[0])) {
            it = [key, [] as Array<String>, 0, it == null ? null : (it[3] != null ? it[3] : it[1])] as Array;
            _made.put(id, it);
        }
        var i = it[2] as Number;
        if (i < names.size() && _left > 0) {
            // A part ends with a full line, or with the names: the line it stopped in is made again.
            var part = names.slice(i, i + (_left > LEAST ? _left : LEAST));
            var rows = join(dc, part, w);
            var all = i + part.size() >= names.size();
            if (!all && rows.size() > 1 && _whole < part.size()) {
                rows = rows.slice(0, -1);
                i += _whole;
            } else {
                i += part.size();
            }
            _left -= part.size();
            (it[1] as Array<String>).addAll(rows);
            it[2] = i;
            if (all) {
                it[3] = null;
            }
        }
        if (i < names.size()) {
            _more = true;
        }
        return (it[3] != null ? it[3] : it[1]) as Array<String>;
    }

    // One line of a team's row, kept.
    private function brief(dc as Dc, s as String, w as Number, lead as Boolean) as String {
        var key = (lead ? "L" : "T") + s;
        var out = _short.get(key) as String?;
        if (out == null) {
            if (_left <= 0) {
                _more = true;
                return "";
            }
            if (_short.size() > 200) {
                _short = {};
            }
            _left -= 4;         // about the work of four names
            out = lead ? Company.short(dc, s, w) : Rtl.fit(dc, s, Ui.fs, w);
            _short.put(key, out);
        }
        return out;
    }

    private function gather() as Void {
        _old = false;
        // Teams with nobody in them are left out, once that is known.
        _teams = [] as Array<Array>;
        _idle = [] as Array<String>;
        _bare = [] as Array<Array>;
        _n = 0;
        for (var i = 0; Company.teams != null && i < (Company.teams as Array).size(); i++) {
            var t = (Company.teams as Array<Array>)[i];
            var all = t[Company.ALL] as Number;
            if (all == 0) {
                continue;
            }
            _teams.add(t);
            if (all > 0 && Company.idle(t)) {
                _idle.add(t[Company.NAME] as String);    // everyone is missing there: that says nothing
            } else if (Company.unexplained(t)) {
                var names = [] as Array<String>;
                var list = t[Company.LIST] as Array<Array>;
                for (var k = 0; k < list.size() && (list[k][1] as String).length() == 0; k++) {
                    names.add(list[k][0] as String);
                }
                _n += names.size();
                _bare.add([t, names, names.toString()]);
            }
        }
    }

    private function build(dc as Dc) as Void {
        _left = NAMES;
        if (_old) {
            gather();
            _left = NAMES / 2;
        }
        _more = false;
        _texts = [] as Array<Array>;
        _parts = [] as Array<Array>;
        _rows = [] as Array<Array>;
        _card = null;
        var teams = _teams;
        var idle = _idle;
        var bare = _bare;
        var n = _n;
        var known = teams.size() > 0 && Company.sum()[1] > 0;
        var none = known && idle.size() == teams.size();
        var first = text(Ui.rect ? px(10) : px(36), Rtl.line("הצוותים"), Ui.fl, Ui.ACCENT, false);
        _noteY = first + RollDraw.step() / 2;
        var y = first + RollDraw.step() + px(12);
        _second = 0;
        if (teams.size() == 0) {
            var why = Company.user() == null ? "אין לך הרשאה" : (Company.at > 0 && !Company.busy ? "אין אנשים ברשימות" : (Store.online() ? "טוען את הפלוגה…" : "צריך טלפון בפעם הראשונה"));
            _height = text(y + px(50), Rtl.fit(dc, why, Ui.fs, Ui.width * 5 / 6), Ui.fs, Graphics.COLOR_WHITE, false);
            return;
        }
        _tall = Graphics.getFontHeight(Ui.fs) * 88 / 45;
        for (var i = 0; i < teams.size(); i++) {
            team(dc, teams[i], y + _tall / 2);
            y += _tall;
        }
        if (_focus >= teams.size()) {
            _focus = teams.size() - 1;
        }
        _height = y + px(Ui.rect ? 16 : 70);
        if (!known) {
            return;
        }

        // The second part, off the screen while the first is on it.
        _second = _height > Ui.height ? _height : Ui.height;
        y = _second + px(Ui.rect ? 10 : 36);
        var color = none ? Ui.WARN : (n == 0 ? Ui.NOW : Ui.MISSING);
        y = text(y, Rtl.line(none ? "עוד לא ספרו" : (n == 0 ? "אין חסרים" : n.toString())), Ui.fl, color, false);
        if (!none) {
            y = text(y - px(4), Rtl.line(n == 0 ? "בלי סיבה" : (n == 1 ? "חסר בלי סיבה" : "חסרים בלי סיבה")), Ui.fs, color, false);
        }
        y += px(12);
        var w = right() - left() - 2 * px(24);
        var h = RollDraw.step();
        if (bare.size() > 0) {
            var top = y;
            y += px(12);
            for (var i = 0; i < bare.size(); i++) {
                var t = bare[i][0] as Array;
                var from = y;
                // While a team is counted, who was not marked yet is missing too.
                var busy = t[Company.STARTED] != 0 && t[Company.ENDED] == 0;
                y = text(y, brief(dc, t[Company.NAME] + (busy ? " · עוד סופרים" : ""), w, false), Ui.fs, Ui.ACCENT, true);
                var rows = lines(dc, t[Company.ID], bare[i][1] as Array<String>, bare[i][2] as String, w);
                for (var k = 0; k < rows.size(); k++) {
                    _texts.add([y + h / 2, rows[k], Ui.fs, Graphics.COLOR_WHITE, true]);
                    y += h;
                }
                y += px(12);
                _parts.add([from, y, t[Company.ID]]);
            }
            _card = [top, y];
            y += px(14);
        }
        if (idle.size() > 0 && !none) {
            y = text(y, Rtl.line("עוד לא ספרו"), Ui.fs, Ui.WARN, false);
            var lines = join(dc, idle, w);
            for (var i = 0; i < lines.size(); i++) {
                y = text(y, lines[i], Ui.fs, Graphics.COLOR_WHITE, false);
            }
            y += px(14);
        }
        _height = y + px(Ui.rect ? 16 : 70);
        if (_height < _second + Ui.height) {
            _height = _second + Ui.height;
        }
    }

    // "צוות 3 · 18/20", and under it the team's commander, as on the site. The circle: how many are missing,
    // red if any of them has no reason, else orange; green with a tick when nobody is; empty when the team
    // was not counted yet.
    private function team(dc as Dc, t as Array, mid as Number) as Void {
        var w = RollDraw.room(dc);
        var all = t[Company.ALL] as Number;
        var n = all - (t[Company.HERE] as Number);
        var lead = t[Company.LEAD] as String;
        var top = t[Company.NAME] + (all < 0 ? "" : " · " + t[Company.HERE] + "/" + all);
        var mark = all < 0 || Company.idle(t) ? RollDraw.EMPTY : (n == 0 ? RollDraw.TICK : n);
        _rows.add([mid, t[Company.ID],
            [brief(dc, top, w, false), brief(dc, lead.length() > 0 ? lead : (all < 0 ? "טוען…" : Company.state(t)), w, lead.length() > 0)],
            lead.length() > 0 ? Ui.ACCENT : Graphics.COLOR_LT_GRAY, mark,
            mark == RollDraw.EMPTY ? Graphics.COLOR_LT_GRAY : (n == 0 ? Ui.NOW : (Company.unexplained(t) ? Ui.MISSING : Ui.WARN))]);
    }

    // The card's sides.
    private function left() as Number {
        return Ui.width * (Ui.rect ? 5 : 11) / 100;
    }

    private function right() as Number {
        return Ui.width - left();
    }

    // The first of a list, from top to bottom, that is lower than `y`: there may be hundreds of lines.
    private function below(list as Array<Array>, y as Number) as Number {
        var a = 0;
        var b = list.size();
        while (a < b) {
            var m = (a + b) / 2;
            if ((list[m][0] as Number) > y) {
                b = m;
            } else {
                a = m + 1;
            }
        }
        return a;
    }

    function onUpdate(dc as Dc) as Void {
        _top = 0;
        _bottom = dc.getHeight();
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        Ui.smooth(dc);
        if (_old || _more) {
            build(dc);
            if (_more) {
                WatchUi.requestUpdate();
            }
        }
        clamp();
        var mid = Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER;
        var side = Graphics.TEXT_JUSTIFY_RIGHT | Graphics.TEXT_JUSTIFY_VCENTER;
        var step = RollDraw.step();
        var card = _card as Array<Number>?;
        if (card != null && card[1] > _offset) {
            // Only what is on the screen of a long one, and its corners.
            var a = card[0] - _offset;
            var b = card[1] - _offset;
            a = a < -px(40) ? -px(40) : a;
            b = b > _bottom + px(40) ? _bottom + px(40) : b;
            if (b > a) {
                dc.setColor(Palette.CARD_BAD, Graphics.COLOR_TRANSPARENT);
                dc.fillRoundedRectangle(left(), a, right() - left(), b - a, px(26));
            }
        }
        if (_noteY + step > _offset) {
            dc.setColor(Company._fails > 0 && !Company.busy ? Ui.WARN : Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(Ui.width / 2, _noteY - _offset, Ui.fs, Rtl.line(_note), mid);
        }
        for (var i = below(_texts, _offset - step); i < _texts.size(); i++) {
            var t = _texts[i];
            var y = (t[0] as Number) - _offset;
            if (y >= _bottom + step) {
                break;
            }
            dc.setColor(t[3] as Number, Graphics.COLOR_TRANSPARENT);
            dc.drawText(t[4] ? right() - px(24) : Ui.width / 2, y, t[2], t[1] as String, t[4] ? side : mid);
        }
        for (var i = below(_rows, _offset - _tall / 2); i < _rows.size(); i++) {
            var t = _rows[i];
            var y = (t[0] as Number) - _offset;
            if (y >= _bottom + _tall / 2) {
                break;
            }
            if (i == _focus) {
                dc.setColor(Palette.CARD_FOCUS, Graphics.COLOR_TRANSPARENT);
                dc.fillRoundedRectangle(left(), y - _tall / 2, right() - left(), _tall, px(18));
            }
            RollDraw.row(dc, y, t[2] as Array<String>, 1, t[3] as Number, t[4] as Number, t[5] as Number);
        }
        drawScrollbar(dc, _bottom);
    }

    // ---------- input ----------

    // The buttons go from team to team, and then down the second part. (A swipe comes here as well.)
    function move(dir as Number) as Void {
        if (dragged()) {
            return;
        }
        _from = aim();
        var next = _focus + dir;
        if (_second > 0 && _from >= _second) {
            // In the second part: a page, and up from its top to the last team.
            if (dir > 0 || _from > _second) {
                glideTo(_from + dir * _bottom * 55 / 100);
                return;
            }
            next = _rows.size() - 1;
        }
        if (next >= _rows.size()) {
            if (_second == 0) {
                return;
            }
            _focus = -1;
            glideTo(_second);
        } else {
            _focus = next < 0 ? -1 : next;
            glideTo(next < 0 ? 0 : (_rows[next][0] as Number) - _bottom / 2);
        }
        WatchUi.requestUpdate();
    }

    // Either part, and not some of both. A scroll goes from one to the other once it is well past the end,
    // and then to the edge of it, however quick it was.
    protected function rest(to as Number) as Number {
        var end = _second - Ui.height;
        if (_second == 0) {
            return to;
        }
        var some = Ui.height * 12 / 100;
        if (_from < _second - Ui.height / 2) {
            return to <= end ? to : (to - end > some && _from >= end - Ui.height ? _second : end);
        }
        return to >= _second ? to : (_second - to > some ? end : _second);
    }

    function drag(start as Boolean, stop as Boolean, y as Number) as Void {
        _focus = -1;
        ScrollView.drag(start, stop, y);
    }

    // The team at a tap, or null.
    function at(y as Number) {
        y += _offset;
        for (var i = 0; i < _rows.size(); i++) {
            if ((y - (_rows[i][0] as Number)).abs() <= _tall / 2) {
                return _rows[i][1];
            }
        }
        for (var i = 0; i < _parts.size(); i++) {
            if (y >= (_parts[i][0] as Number) && y < (_parts[i][1] as Number)) {
                return _parts[i][2];
            }
        }
        return null;
    }

    function focused() {
        return _focus >= 0 && _focus < _rows.size() ? _rows[_focus][1] : null;
    }
}

class CompanyDelegate extends WatchUi.BehaviorDelegate {
    private var _view as CompanyView;

    function initialize(view as CompanyView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    private function open(id) as Void {
        var t = id != null ? Company.team(id) : null;
        if (!Roll.early() && t != null && t[Company.ALL] as Number > 0) {
            Roll.turned();
            Company.page = new TeamMenu(id);
            WatchUi.pushView(Company.page as TeamMenu, new TeamDelegate(), WatchUi.SLIDE_LEFT);
        }
    }

    private function close() as Boolean {
        if (Swipe.echo()) {
            return true;        // the swipe that opened it, which is BACK as well
        }
        Swipe.acted();
        Company.menu = null;
        Company.drop();
        WatchUi.popView(WatchUi.SLIDE_RIGHT);
        return true;
    }

    function onNextPage() as Boolean {
        _view.move(1);
        return true;
    }

    function onPreviousPage() as Boolean {
        _view.move(-1);
        return true;
    }

    // Connect IQ 3.3 and up; the older watches have no touchscreen anyway.
    (:fullcolor)
    function onDrag(evt as WatchUi.DragEvent) as Boolean {
        var t = evt.getType();
        if (Swipe.way(evt, false) > 0) {
            return close();
        }
        _view.drag(t == WatchUi.DRAG_TYPE_START, t == WatchUi.DRAG_TYPE_STOP, evt.getCoordinates()[1]);
        return true;
    }

    function onSwipe(evt as WatchUi.SwipeEvent) as Boolean {
        return Swipe.echo() || (evt.getDirection() == WatchUi.SWIPE_RIGHT && close());
    }

    function onBack() as Boolean {
        return close();
    }

    // Not handled here, so that a tap comes to onTap and START to onKey.
    function onSelect() as Boolean {
        return false;
    }

    function onTap(evt as WatchUi.ClickEvent) as Boolean {
        open(_view.at(evt.getCoordinates()[1]));
        return true;
    }

    function onKey(evt as WatchUi.KeyEvent) as Boolean {
        if (evt.getKey() == WatchUi.KEY_ENTER) {
            open(_view.focused());
            return true;
        }
        return false;
    }
}

// One team: who is missing with no reason (red), then who has one (orange). Who is here is not listed.
class TeamMenu extends WatchUi.CustomMenu {
    private var _team;
    private var _count = 0;
    private var _of = "";
    private var _lead = 0;              // lines of the commanders' names, and of the longest row
    private var _lines = 2;

    function initialize(id) {
        _team = id;
        _lead = lead();
        _lines = most();
        CustomMenu.initialize(RollDraw.tall(_lines), Graphics.COLOR_BLACK, {
            :title => new TeamTitle(id, _lead < 2 && _lines < 3),
            :titleItemHeight => Ui.height * 130 / 454 + RollDraw.step() * (_lead < 2 && _lines < 3 ? _lead : _lead - 1)
        });
        add();
    }

    private function list() as Array<Array> {
        var t = Company.team(_team);
        return t != null ? t[Company.LIST] as Array<Array> : [] as Array<Array>;
    }

    private function lead() as Number {
        var t = Company.team(_team);
        return t != null ? Company.full(t[Company.LEAD] as String).size() : 0;
    }

    private function most() as Number {
        return RollDraw.most(list(), 0, 1);
    }

    private function add() as Void {
        var all = list();
        _of = all.toString();
        for (var i = 0; i < all.size(); i++) {
            addItem(new PersonItem(all[i][0] as String, all[i][1] as String, _lines));
        }
        if (all.size() == 0) {
            addItem(new HebItem(:none, "כולם נוכחים", Ui.NOW, Ui.fs));
        }
        _count = all.size() > 0 ? all.size() : 1;
    }

    function fill() as Void {
        if (lead() != _lead || most() > _lines) {
            // The sizes of a menu cannot change: another one in its place.
            Company.page = new TeamMenu(_team);
            WatchUi.switchToView(Company.page as TeamMenu, new TeamDelegate(), WatchUi.SLIDE_IMMEDIATE);
            return;
        }
        if (list().toString().equals(_of)) {
            return;
        }
        for (var i = _count - 1; i >= 0; i--) {
            deleteItem(i);
        }
        add();
    }
}

// The team and how many are here, its commander in full, and how its count stands. With more than one line
// of commanders, or tall rows, a round screen has no room for that: the first is orange if nobody counted.
class TeamTitle extends WatchUi.Drawable {
    private var _team;
    private var _state as Boolean;      // is there room for how the count stands?

    function initialize(id, state as Boolean) {
        Drawable.initialize({});
        _team = id;
        _state = state;
    }

    function draw(dc as Dc) as Void {
        var t = Company.team(_team);
        if (t == null) {
            return;
        }
        var w = dc.getWidth();
        var base = Ui.height * 130 / 454;
        var just = Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER;
        var lead = Company.full(t[Company.LEAD] as String);
        var idle = Company.idle(t);
        var y = dc.getHeight() - base * 23 / 100;
        if (_state) {
            dc.setColor(idle ? Ui.WARN : Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w / 2, y, Ui.fs, Rtl.line(Company.state(t)), just);
            y -= RollDraw.step();
        }
        dc.setColor(Ui.ACCENT, Graphics.COLOR_TRANSPARENT);
        for (var i = lead.size() - 1; i >= 0; i--) {
            dc.drawText(w / 2, y, Ui.fs, Rtl.line(lead[i]), just);
            y -= RollDraw.step();
        }
        dc.setColor(t[Company.HERE] == t[Company.ALL] ? Ui.NOW : (idle && !_state ? Ui.WARN : Graphics.COLOR_WHITE), Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, y + RollDraw.step() - base * 37 / 100, Ui.fl, Rtl.fit(dc, t[Company.NAME] + " · " + t[Company.HERE] + "/" + t[Company.ALL], Ui.fl, w * 2 / 3), just);
    }
}

// Someone missing, with the reason under the name.
class PersonItem extends WatchUi.CustomMenuItem {
    private var _name as String;
    private var _why as String;
    private var _most as Number;                    // lines there is room for
    private var _lines = null as Array<String>?;    // ready to draw
    private var _names = 0;                         // how many of them are the name

    function initialize(name as String, why as String, most as Number) {
        CustomMenuItem.initialize(name, {});
        _name = name;
        _why = why;
        _most = most;
    }

    function draw(dc as Dc) as Void {
        var bare = _why.length() == 0;
        if (_lines == null) {
            _names = RollDraw.name(dc, _name, _why, _most).size();
            _lines = RollDraw.lines(dc, _name, _why, _most);
        }
        RollDraw.row(dc, dc.getHeight() / 2, _lines as Array<String>, _names, Ui.WARN, RollDraw.CROSS, bare ? Ui.MISSING : Ui.WARN);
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
        Swipe.acted();          // the rest of the swipe is not for the screen under it
        Roll.turned();
        WatchUi.popView(WatchUi.SLIDE_RIGHT);
    }
}
