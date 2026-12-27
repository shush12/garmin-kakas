// The roll call's side of the site: takes what the watch changed (Roll.queue()), writes it to the
// site's roll call tables as the user, and answers with the list as it is now (view()). Applying the
// same changes twice changes nothing, and marks older than a newer count on the site are dropped.
//
// The watch has no PATCH, and its requests hold one JSON object. So a row is changed by an upsert
// (POST with Prefer: resolution=merge-duplicates), one row in each request. An upsert needs the
// row's required fields too: they are sent as they were last read.
//
// Each request takes a second or more over Bluetooth, so: up to three are out at once; a mark made
// soon after the list was read is written without reading it again (RollKept.base); and what the
// user need not wait for (the statistics, the names) goes after the answer.
import Toybox.Application;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.System;
import Toybox.Time;
import Toybox.Time.Gregorian;

(:background)
class DirectRoll extends DirectBase {
    private const CLEAR = 15;       // minutes from the end of a count until the site clears it
    private const OLD = 43200;      // seconds: marks older than this are another day's
    private const GRACE = 60;       // seconds of difference between the clocks

    private const READ = 90;        // seconds a list that was read is good enough to write by

    private enum { MEMBERS, SETTINGS, LOGS, MEMBER, MARK_LOG, SETTING, COUNT_LOG, SYNC, NAMES, ROSTER }
    private enum { FIRST_SYNC, READING, WRITING, STATS, AFTER }

    private var _q as Dictionary;
    private var _done as Method;    // method(code as Number, data as Dictionary?) as Void
    private var _me as Dictionary = {};
    private var _team = "";         // for a URL
    private var _rows as Array<Dictionary> = [];
    private var _want as Array<Boolean> = [];   // who should be here, by row
    private var _setting = null;    // the setting's id
    private var _started = 0;       // the site's count: started, ended, minutes until it is cleared
    private var _ended = 0;
    private var _minutes = 15;
    private var _from = 0;          // when the count of these marks started
    private var _put as Dictionary = {};        // what changes in the setting
    private var _logs as Array<Number> = [];    // when counts ended, by the site's log
    private var _stats as Array<Array<Number>> = [];
    private var _told = false;      // the answer was given
    private var _bg as Boolean;

    private var _todo as Array<Array<Number>> = [];     // [what, index] still to send
    private var _phase = 0;
    private var _out = 0;           // requests that are out, and how many may be
    private var _lanes = 3;
    private var _run = 0;           // an answer to an earlier run is not for this one

    // `bg`: from the background, which ends with the answer.
    function initialize(q as Dictionary, bg as Boolean, done as Method) {
        DirectBase.initialize();
        _q = q;
        _bg = bg;
        _done = done;
    }

    // The last one's statistics are still going out: leave them their place in the phone's queue.
    function share() as Void {
        _lanes = 2;
    }

    function idle() as Boolean {
        return dead || (_out == 0 && _todo.size() == 0);
    }

    private function changed() as Boolean {
        return _q.get("m") != null;
    }

    function ready() as Void {
        if (dead) {
            return;
        }
        _put = {};
        var user = Application.Storage.getValue("rme");
        if (user instanceof Dictionary) {
            known(user);
        } else {
            askMe(true, method(:onMe));
        }
    }

    function failed(why as Number or String) as Void {
        // A text comes from the login: no answer, or it has ended.
        end(why instanceof Number ? why : (Login.linked() ? 0 : 401), null);
    }

    private function end(code as Number, data as Dictionary?) as Void {
        if (code != 200) {
            _run++;                     // the rest is not waited for
            _todo = [];
            RollKept.base = null;       // who knows what was written
        }
        if (!dead && !_told) {
            _told = true;
            System.println("roll " + (changed() ? "sent " : "list ") + code + " " + _step);
            _done.invoke(code, data);
        }
    }

    function onMe(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null) as Void {
        if (!dead && ok(code, data, false)) {
            known(keepMe(data as Dictionary));
        }
    }

    private function known(user as Dictionary) as Void {
        if (user.get("ok") != 1 || "".equals(user.get("team"))) {
            end(200, { "no" => 1 });
            return;
        }
        _me = user;
        _company = user.get("co") as String;
        _team = Communications.encodeURL(user.get("team") as String);
        var b = RollKept.base;
        // Not for a reason: its row is sent whole, with whether they are here, which someone else may
        // have changed since.
        if (b != null && changed() && (_q.get("f") as Array).size() == 0 && (_q.get("r") as Dictionary).size() == 0 && b.get("of").equals(_company + _team)
            && Time.now().value() - (b.get("t") as Number) < READ) {
            _rows = b.get("rows") as Array<Dictionary>;
            _setting = b.get("id");
            _started = b.get("s") as Number;
            _ended = b.get("e") as Number;
            _minutes = b.get("a") as Number;
            _logs = [];
            write();
            return;
        }
        read();
    }

    private function mine() as String {
        return "&company_id=eq." + _company + "&team=eq." + _team;
    }

    // ---------- requests, a few at once ----------

    private function begin(phase as Number, todo as Array<Array<Number>>) as Void {
        _phase = phase;
        _todo = todo;
        _run++;
        _out = 0;
        pump();
    }

    private function pump() as Void {
        while (_out < _lanes && _todo.size() > 0) {
            var it = _todo[0];
            _todo = _todo.slice(1, null);
            _out++;
            send(it[0], it[1]);
        }
        if (_out == 0) {
            next();
        }
    }

    function onAnswer(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null, context as Object) as Void {
        var c = context as Array<Number>;
        if (dead || c[0] != _run) {
            return;
        }
        since = Time.now().value();
        _out--;
        if (code == Communications.BLE_QUEUE_FULL && _out > 0) {
            // Too many at once for this phone: wait for the others.
            _lanes = _out;
            _todo = ([[c[1], c[2]]] as Array<Array<Number>>).addAll(_todo) as Array<Array<Number>>;
            return;
        }
        if (code == 401 && _told) {
            return;                     // what is left can wait for another time
        }
        if (refusedToken(code)) {
            _run++;
            return;                     // ready() starts over
        }
        if (took(c[1], c[2], code, data)) {
            pump();
        }
    }

    // The phase is done.
    private function next() as Void {
        if (_phase == FIRST_SYNC) {
            read();
        } else if (_phase == READING) {
            if (_rows.size() == 0 && !changed() && Time.now().value() - RollKept.synced > 60) {
                begin(FIRST_SYNC, [[SYNC, 0]]);     // the site makes the list the first time
                return;
            }
            RollKept.base = { "t" => Time.now().value(), "of" => _company + _team, "rows" => _rows, "id" => _setting, "s" => _started, "e" => _ended, "a" => _minutes };
            if (changed()) {
                write();
                return;
            }
            view();
            // Then what makes the next list better: who joined the team, by the site's own function,
            // as its page calls it, and the names.
            var todo = [] as Array<Array<Number>>;
            if (Time.now().value() - RollKept.synced > 300) {
                todo.add([SYNC, 0]);
            }
            if (!named()) {
                todo.add([NAMES, 0]);
            }
            if (todo.size() > 0) {
                begin(AFTER, todo);
            }
        } else if (_phase == WRITING) {
            if (!_bg) {
                view();
            }
            if (_bg || _stats.size() > 0) {
                _lanes = _bg ? _lanes : 2;
                begin(STATS, _stats);
            }
        } else if (_phase == STATS && _bg) {
            view();
        }
    }

    private function read() as Void {
        var todo = [[MEMBERS, 0], [SETTINGS, 0]] as Array<Array<Number>>;
        if (changed()) {
            todo.add([LOGS, 0]);
        }
        begin(READING, todo);
    }

    private function write() as Void {
        var todo = plan(_logs);
        begin(WRITING, todo);
    }

    private function list(data) as Array<Dictionary> {
        return data as Object as Array<Dictionary>;
    }

    // Takes an answer in. False: it failed, and that was the end.
    private function took(what as Number, i as Number, code as Number, data) as Boolean {
        var good = (code == 200 || code == 201) && data instanceof Array;
        if (what == SYNC) {
            return true;                // the list is good enough without it
        } else if (what == NAMES || what == ROSTER) {
            gotNames(what, code, data);
            return true;
        } else if (what == MARK_LOG) {
            return true;                // as on the site, the statistics may fail
        } else if (!good || (what > LOGS && list(data).size() == 0)) {
            _step = ["m", "s", "l", "wm", "", "ws", "wc"][what];
            failed(code == 200 || code == 201 ? (what > LOGS ? 403 : -400) : code);
            return false;
        }
        var b = RollKept.base;
        if (what == MEMBERS) {
            _rows = list(data);
        } else if (what == SETTINGS) {
            _setting = null;
            _started = 0;
            _ended = 0;
            _minutes = CLEAR;
            if (list(data).size() > 0) {
                var s = list(data)[0];
                _setting = s.get("id");
                _started = Times.seconds(s.get("count_started_at"));
                _ended = Times.seconds(s.get("count_finished_at"));
                if (s.get("auto_clear_minutes") instanceof Number) {
                    _minutes = s.get("auto_clear_minutes") as Number;
                }
            }
        } else if (what == LOGS) {
            _logs = [];
            for (var j = 0; j < list(data).size(); j++) {
                _logs.add(Times.seconds(list(data)[j].get("finished_at")));
            }
        } else if (what == MEMBER) {
            var why = reason(_rows[i], _q.get("r") as Dictionary, Time.now().value());
            _rows[i].put("is_present", _want[i]);
            if (why != null) {
                _rows[i].put("absence_reason", why);
            }
        } else if (what == SETTING) {
            if (_put.hasKey("count_started_at")) {
                _started = _put.get("count_started_at") != null ? _put.get("count_started_at") as Number : 0;
            }
            if (_put.hasKey("count_finished_at")) {
                _ended = _put.get("count_finished_at") != null ? _put.get("count_finished_at") as Number : 0;
            }
            _setting = list(data)[0].get("id");
            if (b != null) {
                b.put("id", _setting);
                b.put("s", _started);
                b.put("e", _ended);
            }
        }
        return true;
    }

    // ---------- what to write ----------

    private function expired(now as Number) as Boolean {
        return _ended != 0 && _ended + _minutes * 60 <= now;
    }

    private function plan(logs as Array<Number>) as Array<Array<Number>> {
        var todo = [] as Array<Array<Number>>;
        _stats = [];
        var now = Time.now().value();
        var m = _q.get("m") as Dictionary;
        var r = _q.get("r") as Dictionary;
        var c = _q.get("c") as Number;
        var f = _q.get("f") as Array<Array<Number> >;
        // A count that began or ended on the site after a mark was made on the watch is newer.
        var newer = _started > _ended ? _started : _ended;
        if (logs.size() > 0 && logs[0] > newer) {
            newer = logs[0];
        }
        newer -= GRACE;

        // The finished counts the site does not have yet: the same one may be sent twice.
        var finish = false;
        var ends = [] as Array<Array<Number>>;
        for (var i = 0; i < f.size(); i++) {
            var have = f[i][1] <= 0;
            for (var j = 0; j < logs.size(); j++) {
                have = have || (logs[j] - f[i][1]).abs() < 10;
            }
            if (!have) {
                ends.add([COUNT_LOG, i]);
                finish = i == f.size() - 1 && _q.get("e") == 1 && fresh(f[i][1], newer, now);
            }
        }

        // Marks by row, those that still count.
        var marks = [] as Array<Array?>;
        var any = false;
        var first = 0;
        for (var i = 0; i < _rows.size(); i++) {
            var k = m.get(_rows[i].get("id")) as Array?;
            if (k != null && !fresh(k[1] as Number, newer, now)) {
                k = null;
            }
            marks.add(k);
            if (k != null) {
                any = true;
                if (k[0] == 1 && (first == 0 || (k[1] as Number) < first)) {
                    first = k[1] as Number;
                }
            }
        }
        var cleared = fresh(c, newer, now);
        var act = any || cleared || finish;
        // The site clears an ended count when someone opens the page. If nobody has, clear it first.
        var reset = cleared || expired(now);

        _want = [] as Array<Boolean>;
        var some = false;
        for (var i = 0; i < _rows.size(); i++) {
            var row = _rows[i];
            var was = row.get("is_present") == true;
            var k = marks[i];
            var on = !act ? was : (k != null ? k[0] == 1 : (!reset && was));
            _want.add(on);
            some = some || on;
            // Reasons outlive a count on the site, so they are only checked for age.
            if (on != was || reason(row, r, now) != null) {
                todo.add([MEMBER, i]);
                if (on && !was) {
                    _stats.add([MARK_LOG, i]);
                }
            }
        }
        if (act) {
            _from = reset ? 0 : _started;
            if (reset && (_ended != 0 || _started != 0)) {
                _put.put("count_finished_at", null);
                _put.put("count_started_at", null);
            }
            if (_from == 0 && some && (reset || _ended == 0) && first > 0) {
                _from = first < now ? first : now;
                _put.put("count_started_at", _from);
            }
            if (finish) {
                // The time until it is cleared runs from when the count reached the site.
                var at = f[f.size() - 1][1];
                _put.put("count_finished_at", now - at > GRACE || at > now ? now : at);
                _put.put("count_started_at", null);
            }
            if (_put.size() > 0) {
                todo.add([SETTING, 0]);
            }
        }
        todo.addAll(ends);
        return todo;
    }

    private function fresh(at as Number, newer as Number, now as Number) as Boolean {
        return at > 0 && at >= newer && now - at <= OLD;
    }

    // The new reason for this row, or null.
    private function reason(row as Dictionary, r as Dictionary, now as Number) as String? {
        var w = r.get(row.get("id")) as Array?;
        if (w == null || now - (w[1] as Number) > OLD) {
            return null;
        }
        var old = row.get("absence_reason");
        return (w[0] as String).equals(old instanceof String ? old : "") ? null : w[0] as String;
    }

    // ---------- writing, one row at a time ----------

    private function send(what as Number, i as Number) as Void {
        if (what == MEMBERS) {
            ask("roll_call_member?select=id,user_id,full_name,is_present,absence_reason,sort_order" + mine() + "&order=sort_order.asc&limit=100", [_run, what, i]);
            return;
        } else if (what == SETTINGS) {
            ask("roll_call_setting?select=id,count_started_at,count_finished_at,auto_clear_minutes" + mine() + "&limit=1", [_run, what, i]);
            return;
        } else if (what == LOGS) {
            ask("roll_call_count_log?select=finished_at" + mine() + "&order=finished_at.desc&limit=20", [_run, what, i]);
            return;
        } else if (what == NAMES) {
            ask("users?select=id,display_name,position,team&company_id=eq." + _company + "&team=eq." + _team + "&limit=100", [_run, what, i]);
            return;
        } else if (what == SYNC) {
            RollKept.synced = Time.now().value();
            tell("/rest/v1/rpc/sync_roll_call_members", { "p_company_id" => _company }, null, [_run, what, i]);
            return;
        } else if (what == ROSTER) {
            tell("/functions/v1/getRoster", { "company_id" => _company }, null, [_run, what, i]);
            return;
        }
        var row = { "company_id" => _company, "team" => _me.get("team") };
        var now = Time.now().value();
        if (what == MEMBER) {
            var p = _rows[i];
            row.put("id", p.get("id"));
            row.put("full_name", p.get("full_name"));
            row.put("is_present", _want[i]);
            if (p.get("sort_order") != null) {
                row.put("sort_order", p.get("sort_order"));
            }
            if (p.get("user_id") != null) {
                row.put("user_id", p.get("user_id"));
            }
            var why = reason(p, _q.get("r") as Dictionary, now);
            if (why != null) {
                row.put("absence_reason", why);
            }
            put(what, i, "roll_call_member", row, true);
        } else if (what == MARK_LOG) {
            // For the site's statistics.
            var p = _rows[i];
            var at = ((_q.get("m") as Dictionary).get(p.get("id")) as Array)[1] as Number;
            at = at < now ? at : now;
            row.put("member_id", p.get("id"));
            if (p.get("user_id") != null) {
                row.put("user_id", p.get("user_id"));
            }
            row.put("member_name", p.get("full_name") instanceof String ? p.get("full_name") : "—");
            row.put("marked_at", iso(at));
            if (_from != 0) {
                row.put("count_started_at", iso(_from));
                row.put("seconds_from_start", at > _from ? at - _from : 0);
            }
            put(what, i, "roll_call_mark_log", row, false);
        } else if (what == SETTING) {
            row.put("auto_clear_minutes", _minutes);
            if (_setting != null) {
                row.put("id", _setting);
            }
            var keys = _put.keys();
            for (var k = 0; k < keys.size(); k++) {
                var v = _put.get(keys[k]);
                row.put(keys[k] as String, v == null ? null : iso(v as Number));
            }
            put(what, i, "roll_call_setting", row, _setting != null);
        } else {
            var c = (_q.get("f") as Array<Array<Number> >)[i];
            row.put("finished_at", iso(c[1]));
            if (c[0] != 0) {
                row.put("started_at", iso(c[0]));
                row.put("duration_seconds", c[1] > c[0] ? c[1] - c[0] : 0);
            }
            row.put("present_count", c[2]);
            row.put("total_count", c[3]);
            put(what, i, "roll_call_count_log", row, false);
        }
    }

    private function put(what as Number, i as Number, table as String, row as Dictionary, there as Boolean) as Void {
        tell("/rest/v1/" + table + "?select=id", row, there ? "resolution=merge-duplicates,return=representation" : "return=representation", [_run, what, i]);
    }

    private function ask(path as String, context as Array<Number>) as Void {
        request(Communications.HTTP_REQUEST_METHOD_GET, "/rest/v1/" + path, null, null, context);
    }

    private function tell(path as String, body as Dictionary, prefer as String?, context as Array<Number>) as Void {
        request(Communications.HTTP_REQUEST_METHOD_POST, path, body, prefer, context);
    }

    private function request(how as Communications.HttpRequestMethod, path as String, body as Dictionary?, prefer as String?, context as Array<Number>) as Void {
        since = Time.now().value();
        var h = auth();
        if (body != null) {
            h.put("Content-Type", Communications.REQUEST_CONTENT_TYPE_JSON);
        } else {
            h.put("Accept", "application/json");
        }
        if (prefer != null) {
            h.put("Prefer", prefer);
        }
        Communications.makeWebRequest(Site.URL + path, body,
            { :method => how, :headers => h, :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON, :context => context },
            method(:onAnswer));
    }

    // ---------- names ----------

    // The names people chose on the site, and who the team's commander is: {user id: [name, 1 or 0]},
    // kept for a day in "rcn". The list has everyone's full name without them. The table may
    // show only my own row; then the site's own function for it, which gives the whole company.
    private function named() as Boolean {
        var n = Application.Storage.getValue("rcn");
        return n instanceof Dictionary && Time.now().value() - (n.get("t") as Number) < 86400 && unknown(n.get("u") as Dictionary) == 0;
    }

    private function unknown(names as Dictionary) as Number {
        var n = 0;
        for (var i = 0; i < _rows.size(); i++) {
            var id = _rows[i].get("user_id");
            if (id != null && names.get(id) == null) {
                n++;
            }
        }
        return n;
    }

    private function gotNames(what as Number, code as Number, data) as Void {
        var all = what == NAMES ? data : (data instanceof Dictionary ? data.get("users") : null);
        var names = code == 200 && all instanceof Array ? ours(all) : {};
        if (what == NAMES && unknown(names) > 0) {
            _todo.add([ROSTER, 0]);
            return;
        }
        if (names.size() > 0 || !(Application.Storage.getValue("rcn") instanceof Dictionary)) {
            keepNames(names);
            RollKept.again = true;
        }
    }

    private function ours(users as Array) as Dictionary {
        var out = {};
        for (var i = 0; i < users.size(); i++) {
            var u = users[i];
            if (u instanceof Dictionary && u.get("id") instanceof String && (_me.get("team") as String).equals(u.get("team"))) {
                out.put(u["id"], [clean(u.get("display_name")), "platoon_commander".equals(u.get("position")) ? 1 : 0]);
            }
        }
        return out;
    }

    // Someone still unknown gets an empty entry: their full name is used, and nobody asks for them
    // again until tomorrow.
    private function keepNames(names as Dictionary) as Void {
        for (var i = 0; i < _rows.size(); i++) {
            var id = _rows[i].get("user_id");
            if (id != null && names.get(id) == null) {
                names.put(id, uid().equals(id) ? [clean(_me.get("name")), _me.get("cmd")] : ["", 0]);
            }
        }
        Application.Storage.setValue("rcn", { "t" => Time.now().value(), "u" => names } as Dictionary<String, Application.PropertyValueType>);
    }

    // ---------- the answer ----------

    private function view() as Void {
        var now = Time.now().value();
        var over = expired(now);
        var kept = Application.Storage.getValue("rcn");
        var names = kept instanceof Dictionary ? kept.get("u") as Dictionary : {};
        var out = [] as Array<Array>;
        var keys = [] as Array<Array<Char>>;
        for (var i = 0; i < _rows.size(); i++) {
            var r = _rows[i];
            var u = r.get("user_id") != null ? names.get(r.get("user_id")) as Array? : null;
            var name = u != null && (u[0] as String).length() > 0 ? u[0] as String : clean(r.get("full_name"));
            var p = [r["id"], name, r.get("is_present") == true && !over ? 1 : 0, clean(r.get("absence_reason")), u != null ? u[1] : 0];
            // By name.
            var key = name.toCharArray();
            var at = out.size();
            while (at > 0 && before(key, keys[at - 1])) {
                at--;
            }
            out = into(out, p, at) as Array<Array>;
            keys = into(keys, key, at) as Array<Array<Char> >;
        }
        end(200, {
            "m" => out,
            "s" => _ended != 0 ? 0 : _started,
            "f" => over ? 0 : _ended,
            "x" => _ended != 0 && !over ? _ended + _minutes * 60 - now : 0,
            "a" => _minutes,
            "n" => now
        });
    }

    private function into(list as Array, item, at as Number) as Array {
        var out = list.slice(0, at);
        out.add(item);
        out.addAll(list.slice(at, null));
        return out;
    }

    private function before(a as Array<Char>, b as Array<Char>) as Boolean {
        for (var i = 0; i < a.size() && i < b.size(); i++) {
            if (a[i] != b[i]) {
                return a[i].toNumber() < b[i].toNumber();
            }
        }
        return a.size() < b.size();
    }

    private function clean(v) as String {
        if (!(v instanceof String)) {
            return "";
        }
        var s = v as String;
        while (s.length() > 0 && s.substring(0, 1).equals(" ")) {
            s = s.substring(1, s.length());
        }
        while (s.length() > 0 && s.substring(s.length() - 1, s.length()).equals(" ")) {
            s = s.substring(0, s.length() - 1);
        }
        return s.length() > 32 ? s.substring(0, 32) : s;
    }

    // ---------- times: seconds since 1970 here, "2026-12-27T08:30:00+00:00" (UTC) on the site ----------

    private function iso(at as Number) as String {
        var i = Gregorian.utcInfo(new Time.Moment(at), Time.FORMAT_SHORT);
        return Lang.format("$1$-$2$-$3$T$4$:$5$:$6$Z", [
            i.year, (i.month as Number).format("%02d"), i.day.format("%02d"), i.hour.format("%02d"), i.min.format("%02d"), i.sec.format("%02d")]);
    }
}

// What this process remembers between requests.
(:background)
module RollKept {
    var synced = 0;                 // when the site last brought the list up to date for us
    var base = null as Dictionary?; // the list as last read from the site, with what was written since
    var again = false;              // names came: the list on the screen is worth asking for again
}

// The site's times: "2026-12-27T08:30:00+00:00" (UTC) there, seconds since 1970 here.
(:background)
module Times {
    function seconds(v) as Number {
        if (!(v instanceof String) || (v as String).length() < 19) {
            return 0;
        }
        var s = v as String;
        return Gregorian.moment({
            :year => part(s, 0, 4), :month => part(s, 5, 7), :day => part(s, 8, 10),
            :hour => part(s, 11, 13), :minute => part(s, 14, 16), :second => part(s, 17, 19)
        }).value();
    }

    function part(s as String, from as Number, to as Number) as Number {
        var n = s.substring(from, to).toNumber();
        return n == null ? 0 : n;
    }
}
