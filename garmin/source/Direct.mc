// Where the summary comes from: the watch reads kakas.org's Supabase itself, with its own login
// (Login.mc), with the site's own queries and rules. Read-only.
//
// Requests:
//   [token refresh, about once an hour]
//   [my own row, once an hour]                users (+ course_array_member)
//   schedules                                 company (+ daily_schedule, team_schedule, personal_schedule)
//   [array schedules, if I am in an array]    array_schedule
//   deadlines and logistics                   company (+ task_deadline, logistics_task_assignment)
//   inquiries                                 company (+ inquiry)
//   polls                                     poll
// The app asks for more, three at a time: Summary.mc. This class is what the background needs, and no
// more: it has 64 KB, of which the code leaves about 18, and an answer it has no room for fails (-403). So it
// asks for one thing at a time, saves the day's events as soon as they came, and only counts the rest:
// a count that fails stays as it was.
import Toybox.Application;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.StringUtil;
import Toybox.System;
import Toybox.Time;
import Toybox.Time.Gregorian;

(:background)
class Direct extends DirectBase {
    protected const SCAN = 600;         // characters of a message's HTML read, at most
    private const ROW = 3600;           // seconds my own row is good for
    private const ROOM = 12500;         // bytes the background needs to go on, with the answer still in memory
    private const PAGE = 8;             // events in a request, where a whole day does not fit

    protected enum { ME, COMPANIES, SCHEDULES, ARRAYS, PAGES, TASKS, LISTS, POLLS, MESSAGES, PROGRESS, TOMORROW, TEXT, SAVE }

    protected var _done as Method;       // method(err as String?) as Void
    protected var _bg = true;
    protected var _max = Store.LITE;     // events kept of a day
    protected var _uid = "";
    protected var _team = null;
    protected var _arrays as Array<String> = [] as Array<String>;
    protected var _scope = "";           // PostgREST `or` for rows shared with me
    protected var _sum = {} as Dictionary;
    protected var _paged = false;        // the schedules come a few events at a time
    private var _sched = null;           // the schedules, and my arrays', until both came
    private var _more = null;
    private var _list = [] as Array;      // the day being put together, and the minute each event starts at
    private var _keys as Array<Number> = [] as Array<Number>;
    private var _mine = {} as Dictionary;    // days that my personal schedule has (paged)
    private var _tidy as Array<Dictionary> = [{}, {}] as Array<Dictionary>;     // titles and places, by the site's text

    function initialize(done as Method) {
        DirectBase.initialize();
        _done = done;
        _lanes = 1;
    }

    function ready() as Void {
        if (dead) {
            return;
        }
        _uid = uid();
        _sum = {};
        clear();
        var kept = again() ? null : Application.Storage.getValue("rme");
        if (kept instanceof Dictionary && kept.get("ar") != null) {
            var age = Time.now().value() - (kept.get("t") as Number);
            if (age >= 0 && age < ROW) {
                known(kept);
                return;
            }
        }
        begin([[ME, null]] as Array<Array>);
    }

    // What the app does more than the background (Summary.mc).
    protected function again() as Boolean {
        return false;       // what is kept is asked for again too
    }

    protected function last() as String {
        return Store.today();
    }

    // My company is known: what to ask for next.
    protected function scoped() as Void {
        var kept = Application.Storage.getValue("scope");
        _scope = kept instanceof String && kept.find(_company) != null ? kept : "";     // the app finds it
        rest();
    }

    protected function rest() as Void {
        var todo = schedules();
        todo.addAll([[TASKS, null], [LISTS, null]] as Array<Array>);
        if (_scope.length() > 0) {
            todo.add([POLLS, null]);
        }
        begin(todo);
    }

    // The day's events are in _sum.
    protected function built() as Void {
        Store.save(_sum, true);
        _sum = {};
        if (!_paged) {
            Application.Storage.deleteValue(flag());
        }
    }

    function failed(why as Number or String) as Void {
        stop();
        if (!_paged) {
            Application.Storage.deleteValue(flag());
        }
        finish(why instanceof String ? why : why + " " + _step);
    }

    protected function next() as Void {
        if (_sum.size() > 0) {
            Store.count(_sum);
        }
        finish(null);
    }

    protected function finish(err as String?) as Void {
        if (dead) {
            return;
        }
        System.println(Store.today() + " " + hhmm(Store.nowMinutes()) + " " + (err == null ? "ok" : "ERR " + err));
        clear();            // the memory is needed for what comes now
        _sum = {};
        _done.invoke(err);
    }

    protected function clear() as Void {
        _sched = null;
        _more = null;
        _list = [];
        _keys = [] as Array<Number>;
        _mine = {};
        _tidy = [{}, {}] as Array<Dictionary>;
    }

    protected function send(what as Number, x) as Void {
        if (what == ME) {
            askMe(what);
        } else if (what == SCHEDULES) {
            // The site's schedules in one request: the company's, my team's and my own.
            if (_bg) {
                Application.Storage.setValue(flag(), Store.today());
            }
            var sel = "";
            var flt = "";
            for (var i = 0; i < 3; i++) {
                sel += (i > 0 ? "," : "") + table(i) + "(date,events)";
                flt += filter(i);
            }
            get("company?select=" + sel + "&id=eq." + _company + flt, true, what, null);
        } else if (what == ARRAYS) {
            get("array_schedule?select=date,events" + filter(3), false, what, null);
        } else if (what == PAGES) {
            askPage(x as Array<Number>);
        } else if (what == TASKS) {
            get("company?select=task_deadline(team,task_status(status)),logistics_task_assignment(logistics_task(due_date))" + tasksOf(), true, what, null);
        } else if (what == LISTS) {
            get("company?select=inquiry(last_activity_at,last_activity_user_id,inquiry_read(last_read_at))" + inquiries(), true, what, null);
        } else {
            get("poll?select=poll_vote(id)" + polls(), false, what, null);
        }
    }

    protected function took(what as Number, x, code as Number, data) as Boolean {
        var any = data as Object?;
        if ((what == SCHEDULES || what == ARRAYS) && (code == Communications.NETWORK_RESPONSE_OUT_OF_MEMORY || code == Communications.NETWORK_RESPONSE_TOO_LARGE
            || (_bg && System.getSystemStats().freeMemory < ROOM))) {
            _paged = true;
            Application.Storage.setValue(flag(), Store.today());
            clear();
            rest();
            return false;
        }
        var one = what == ME || what == SCHEDULES || what == TASKS || what == LISTS || (what == PAGES && (x as Array)[0] != 3);
        if (code != 200 || !(one ? any instanceof Dictionary : any instanceof Array)) {
            _step = ["p", "c", "s", "a", "g", "t", "l", "v", "m", "f"][what];
            return without(what, code == 200 ? -400 : code);
        }
        if (what == ME) {
            known(keepMe(any as Dictionary));
            return false;
        } else if (what == SCHEDULES) {
            _sched = any;
            build();
        } else if (what == ARRAYS) {
            _more = any;
            build();
        } else if (what == PAGES) {
            gotPage(x as Array<Number>, any);
        } else if (what == TASKS) {
            gotTasks(any as Dictionary);
        } else if (what == LISTS) {
            _sum.put("inq", unread((any as Dictionary)["inquiry"]));
        } else {
            gotPolls(any as Array);
        }
        return true;
    }

    // One request failed. Without my row or the schedules there is no summary; without another list there is.
    // False: that was the end.
    protected function without(what as Number, code as Number) as Boolean {
        if (what > PAGES) {
            System.println("without " + _step + " " + code);
            return true;
        }
        failed(code);
        return false;
    }

    // ---------- profile ----------

    private function known(user as Dictionary) as Void {
        _company = user.get("co") as String;
        if (_company.length() == 0) {
            finish("המשתמש לא משויך לפלוגה בקקסיה");
            return;
        }
        _team = (user.get("team") as String).length() > 0 ? user.get("team") : null;
        _arrays = user.get("ar") as Array<String>;
        if (user.get("ok") == 1) {
            _sum.put("rc", 1);         // the roll call is offered
        }
        scoped();
    }

    // ---------- schedules ----------

    // In Storage, today's date: the schedules do not fit in the memory at once. The background's also stands while
    // it reads them, since the watch may close it in the middle.
    private function flag() as String {
        return _bg ? "paged" : "pagedApp";
    }

    protected function schedules() as Array<Array> {
        var all = _arrays.size() > 0;
        _paged = _paged || Store.today().equals(Application.Storage.getValue(flag()));
        if (_paged) {
            var todo = [[PAGES, [2, 0]], [PAGES, [0, 0]], [PAGES, [1, 0]]] as Array<Array>;     // my own first
            if (all) {
                todo.add([PAGES, [3, 0]]);
            }
            return todo;
        }
        return (all ? [[SCHEDULES, null], [ARRAYS, null]] : [[SCHEDULES, null]]) as Array<Array>;
    }

    private function table(i as Number) as String {
        return ["daily_schedule", "team_schedule", "personal_schedule", "array_schedule"][i] as String;
    }

    // Which rows of a schedule: its days, and whose.
    private function filter(i as Number) as String {
        var t = "&" + (i < 3 ? table(i) + "." : "");
        var f = t + "date=gte." + Store.today() + t + "date=lte." + last();
        if (i == 1) {
            f += t + "team=eq." + (_team != null ? Communications.encodeURL(_team as String) : "none");
        } else if (i == 2) {
            f += t + "user_id=eq." + _uid;
        } else if (i == 3) {
            var ids = "";
            for (var k = 0; k < _arrays.size(); k++) {
                ids += (k > 0 ? "," : "") + _arrays[k];
            }
            f += "&array_id=in.(" + ids + ")";
        }
        return f;
    }

    // Once the schedules came, and my arrays' if I am in any.
    private function build() as Void {
        if (_sched == null || (_more == null && _arrays.size() > 0)) {
            return;
        }
        day("ev", Store.today());
        if (last().equals(Store.today())) {
            clear();
        } else {
            _todo.add([TOMORROW, null]);
        }
        built();
    }

    // A day's events as the site shows them: my personal schedule for the day, if it has a row, replaces the
    // company's, team's and arrays'. [start, end, title, location, kind], by start time.
    protected function day(name as String, date as String) as Void {
        var s = _sched as Dictionary;
        var own = rowsOn(s["personal_schedule"], date);
        if (own != null) {
            place(own, date);
        } else {
            place(rowsOn(s["daily_schedule"], date), date);
            place(rowsOn(s["team_schedule"], date), date);
            place(rowsOn(_more, date), date);
        }
        keep(name);
    }

    protected function keep(name as String) as Void {
        if (!_sum.hasKey("day")) {
            _sum.put("v", 1);
            _sum.put("day", Store.today());
            _sum.put("upd", hhmm(Store.nowMinutes()));
        }
        _sum.put(name, _list);
        _list = [];
        _keys = [] as Array<Number>;
    }

    // Adds events in their place, without those that are hidden, or an exact repeat. The background's list is only
    // of what is not over.
    private function place(rows as Array?, date as String) as Void {
        var now = Store.nowMinutes();
        for (var i = 0; rows != null && i < rows.size(); i++) {
            var e = rows[i] as Object?;
            if (!(e instanceof Dictionary) || e["hidden"] == true) {
                continue;
            }
            var ev = [hhmm5(e["time_start"]), hhmm5(e["time_end"]), "", "", ""];
            if (_bg && Store.isOver(ev, now)) {
                continue;
            }
            // After what starts before it, or with it. From the end: they mostly come in order.
            var key = Store.minutes(ev[0]);
            var at = _keys.size();
            while (at > 0 && _keys[at - 1] > key) {
                at--;
            }
            if (at >= _max) {
                continue;
            }
            ev[2] = tidy(0, e["title"], 48);
            if ((ev[2] as String).length() == 0) {
                ev[2] = "אירוע";        // no name, or only what the fonts do not have (an emoji)
            }
            var twice = false;
            for (var j = at - 1; j >= 0 && _keys[j] == key && !twice; j--) {
                var o = (_list as Array<Array>)[j];
                twice = (ev[1] as String).equals(o[1]) && (ev[2] as String).equals(o[2]);
            }
            if (twice) {
                continue;
            }
            ev[3] = _bg ? "" : tidy(1, e["location"], 32);
            ev[4] = kind(e["category"]);
            put(_list, ev, at);
            put(_keys as Array, key, at);
            if (_keys.size() > _max) {
                _list = _list.slice(0, _max);
                _keys = _keys.slice(0, _max) as Array<Number>;
            }
        }
    }

    // The events of the rows dated `date`, or null if there is no such row. (`rows` may be of any kind.)
    private function rowsOn(rows, date as String) as Array? {
        var out = null;
        if (rows instanceof Array) {
            for (var i = 0; i < rows.size(); i++) {
                var r = rows[i];
                if (r instanceof Dictionary && date.equals(r["date"]) && r["events"] instanceof Array) {
                    out = out == null ? r["events"] : (out as Array).addAll(r["events"] as Array);
                }
            }
        }
        return out;
    }

    // ---------- the same, a few events at a time ----------

    // `x`: which schedule, and from which event on. All days' rows come together, each with its own events.
    private function askPage(x as Array<Number>) as Void {
        var sel = "(date";
        for (var i = 0; i < PAGE; i++) {
            sel += ",e" + i + ":events-%3E" + (x[1] + i);
        }
        if (x[0] == 3) {
            get("array_schedule?select=" + sel.substring(1, sel.length()) + filter(3), false, PAGES, x);
        } else {
            get("company?select=" + table(x[0]) + sel + ")&id=eq." + _company + filter(x[0]) + "&" + table(x[0]) + ".events=not.is.null", true, PAGES, x);
        }
    }

    // Each day is put together in _sum, as [events, their minutes], until the last page.
    private function gotPage(x as Array<Number>, any) as Void {
        var rows = x[0] == 3 ? any : (any as Dictionary)[table(x[0])];
        var more = false;
        for (var i = 0; rows instanceof Array && i < rows.size(); i++) {
            var r = rows[i] as Object?;
            if (!(r instanceof Dictionary) || !(r["date"] instanceof String)) {
                continue;
            }
            var date = r["date"] as String;
            if (x[0] == 2) {
                _mine.put(date, true);
            } else if (_mine.hasKey(date)) {
                continue;
            }
            var es = [];
            for (var k = 0; k < PAGE; k++) {
                es.add(r["e" + k]);
            }
            more = more || es[PAGE - 1] != null;
            var had = _tidy[1].get(date) as Array?;
            _list = had != null ? had[0] as Array : [];
            _keys = (had != null ? had[1] : []) as Array<Number>;
            place(es, date);
            _tidy[1].put(date, [_list, _keys]);
        }
        if (more) {
            _todo = ([[PAGES, [x[0], x[1] + PAGE]]] as Array<Array>).addAll(_todo) as Array<Array>;
        } else if (_todo.size() == 0 || (_todo[0] as Array)[0] != PAGES) {
            var days = [Store.today(), last()];
            for (var i = 0; i < (days[0].equals(days[1]) ? 1 : 2); i++) {
                var had = _tidy[1].get(days[i]) as Array?;
                _list = had != null ? had[0] as Array : [];
                keep(i == 0 ? "ev" : "ev2");
            }
            clear();
            built();
        }
    }

    // ---------- counts ----------

    // My team's deadlines (or everyone's), and tasks given out.
    protected function tasksOf() as String {
        return "&id=eq." + _company + "&task_deadline.due_date=gte." + dayAfter(-7) + "&task_deadline.order=due_date.asc&task_deadline.limit=50&task_deadline.task_status.user_id=eq." + _uid +
            "&logistics_task_assignment.status=eq.pending&logistics_task_assignment.limit=100";
    }

    protected function inquiries() as String {
        return "&id=eq." + _company + "&inquiry.inquiry_read.user_id=eq." + _uid + "&inquiry.order=last_activity_at.desc&inquiry.limit=200";
    }

    protected function polls() as String {
        return "&or=" + _scope + "&is_completed=eq.false&poll_vote.voter_id=eq." + _uid + "&order=created_at.desc&limit=30";
    }

    protected function gotTasks(d as Dictionary) as Void {
        var n = 0;
        var td = d["task_deadline"] as Object?;
        for (var i = 0; td instanceof Array && i < (td as Array).size(); i++) {
            n += due(td[i]) ? 1 : 0;
        }
        _sum.put("dt", n);
        n = 0;
        var la = d["logistics_task_assignment"] as Object?;
        for (var i = 0; la instanceof Array && i < la.size(); i++) {
            var a = la[i] as Object?;
            n += a instanceof Dictionary && a["logistics_task"] instanceof Dictionary ? 1 : 0;
        }
        _sum.put("lt", n);
    }

    // A deadline of my team (or of everyone) that is not marked done.
    protected function due(t) as Boolean {
        return t instanceof Dictionary && (t["team"] == null || _team == null || (_team as Object).equals(t["team"])) && !isDone(t["task_status"]);
    }

    // Inquiries with activity by someone else since I last read them.
    protected function unread(iq) as Number {
        var n = 0;
        for (var i = 0; iq instanceof Array && i < iq.size(); i++) {
            var q = iq[i] as Object?;
            if (!(q instanceof Dictionary) || _uid.equals(q["last_activity_user_id"]) || !(q["last_activity_at"] instanceof String)) {
                continue;
            }
            var reads = q["inquiry_read"];
            var read = reads instanceof Array && reads.size() > 0 && reads[0] instanceof Dictionary ? (reads[0] as Dictionary)["last_read_at"] : null;
            if (!(read instanceof String) || isoKey(q["last_activity_at"] as String) > isoKey(read as String)) {
                n++;
            }
        }
        return n;
    }

    // Polls shared with me that I have not voted in.
    protected function gotPolls(ps as Array) as Void {
        var n = 0;
        for (var i = 0; i < ps.size(); i++) {
            var p = ps[i] as Object?;
            n += p instanceof Dictionary && count(p["poll_vote"]) == 0 ? 1 : 0;
        }
        _sum.put("pl", n);
    }

    // line(), for what comes again and again in a schedule.
    private function tidy(kind as Number, v, max as Number) as String {
        if (!(v instanceof String)) {
            return "";
        }
        var had = _tidy[kind].get(v);
        if (had == null) {
            had = line(v, max);
            _tidy[kind].put(v, had);
        }
        return had as String;
    }

    // One letter from the site's category.
    private function kind(c) as String {
        if (!(c instanceof String)) {
            return "";
        }
        if (c.find("הפסק") != null) { return "b"; }
        if (c.find("ארוחות") != null || c.find("תפילות") != null) { return "m"; }
        if (c.find("אקדמיה") != null) { return "a"; }
        if (c.find("צוותי") != null) { return "t"; }
        if (c.find("פלוגתי") != null) { return "c"; }
        if (c.find("ל\"ע") != null || c.find("ל.ע") != null) { return "l"; }
        if (c.find("שגרה") != null) { return "r"; }
        return "";
    }

    protected function isDone(st) as Boolean {
        if (st instanceof Array) {
            for (var i = 0; i < st.size(); i++) {
                var s = st[i];
                if (s instanceof Dictionary && "done".equals(s["status"])) {
                    return true;
                }
            }
        }
        return false;
    }

    protected function count(v) as Number {
        return v instanceof Array ? v.size() : 0;
    }

    // ---------- helpers ----------

    protected function put(arr as Array, item, at as Number) as Void {
        arr.add(item);
        for (var i = arr.size() - 1; i > at; i--) {
            arr[i] = arr[i - 1];
        }
        arr[at] = item;
    }

    // By noon: a day may have 23 hours, or 25.
    protected function dayAfter(offset as Number) as String {
        var i = Gregorian.info(Time.today().add(new Time.Duration(offset * 86400 + 43200)), Time.FORMAT_SHORT);
        return Lang.format("$1$-$2$-$3$", [i.year, (i.month as Number).format("%02d"), (i.day as Number).format("%02d")]);
    }

    protected function hhmm(m as Number) as String {
        return (m / 60).format("%02d") + ":" + (m % 60).format("%02d");
    }

    // "08:30:00" to "08:30"; anything else to "".
    protected function hhmm5(v) as String {
        return v instanceof String && (v as String).length() >= 5 ? (v as String).substring(0, 5) : "";
    }

    // "2026-12-21T14:05..." to 202612211405, comparable. UTC on both sides of each comparison.
    protected function isoKey(s as String) as Long {
        if (s.length() < 16) {
            return 0l;
        }
        var n = (s.substring(0, 4) + s.substring(5, 7) + s.substring(8, 10) + s.substring(11, 13) + s.substring(14, 16)).toLong();
        return n == null ? 0l : n;
    }

    // Text for the watch, on one line: tags dropped, entities decoded (named and numeric),
    // links as "(קישור)", emoji dropped, white space collapsed, an ellipsis if cut. Reads at most
    // SCAN characters, and takes plain text a run at a time: work on each character is what trips the
    // watchdog, on a day with many events.
    protected function line(v, max as Number) as String {
        if (!(v instanceof String)) {
            return "";
        }
        var src = v as String;
        if (src.length() > SCAN) {
            src = src.substring(0, SCAN);
        }
        var c = src.toCharArray();
        var n = c.size();
        var out = "";
        var i = 0;
        while (i < n && out.length() < max) {
            // Letters, digits, signs, and a space after one of them.
            var from = i;
            var to = i + max - out.length();
            to = to > n ? n : to;
            while (i < to) {
                var u = c[i].toNumber();
                if (u >= 0x5D0 && u <= 0x5EA) {
                    i++;
                } else if (u == 0x20) {
                    if (i == from || c[i - 1] == ' ') {
                        break;
                    }
                    i++;
                } else if (u < 0x20 || u == 0x26 || u == 0x3C || u == 0xA0 || u == 0x200D || u >= 0x2100 || ((u == 0x68 || u == 0x77) && link(c, i))) {
                    break;
                } else {
                    i++;
                }
            }
            if (i > from) {
                out += StringUtil.charArrayToString(c.slice(from, i) as Array<Char>);
                continue;
            }
            var ch = c[i];
            i++;
            if (ch == '<') {
                // Near, as a rule: a copy of all the rest for each tag is slow.
                var end = c.slice(i, i + 60 < n ? i + 60 : n).indexOf('>');
                if (end < 0) {
                    end = c.slice(i, null).indexOf('>');
                }
                i = end < 0 ? n : i + end + 1;
                out = space(out);
            } else if (ch == '&') {
                var j = i;
                var ent = "";
                while (j < n && j < i + 9 && c[j] != ';') {
                    ent += c[j];
                    j++;
                }
                if (j < n && c[j] == ';') {
                    out += entity(ent);
                    i = j + 1;
                } else {
                    out += "&";
                }
            } else if (ch == 'h' || ch == 'w') {
                while (i < n && c[i] != ' ' && c[i] != '<' && c[i] != '\n' && c[i] != '"') {
                    i++;
                }
                out = space(out) + "(קישור)";
            } else if (ch == '\n' || ch == '\r' || ch == '\t' || ch == ' ' || ch.toNumber() == 0xA0) {
                out = space(out);
            }
        }
        out = trim(out);
        if (i < n || src.length() < (v as String).length()) {
            return trim(out.length() > max - 1 ? out.substring(0, max - 1) : out) + "…";
        }
        return out;
    }

    // "http://", "https://" or "www." at `i`.
    protected function link(c as Array<Char>, i as Number) as Boolean {
        if (i + 1 >= c.size() || c[i + 1] != (c[i] == 'h' ? 't' : 'w')) {
            return false;
        }
        var s = "";
        for (var k = i; k < c.size() && k < i + 8; k++) {
            s += c[k];
        }
        return s.find("http://") == 0 || s.find("https://") == 0 || s.find("www.") == 0;
    }

    // An HTML entity's text: amp, lt, gt, quot, apos, nbsp, #nn and #xHH.
    protected function entity(e as String) as String {
        if (e.length() > 1 && e.substring(0, 1).equals("#")) {
            var hex = e.substring(1, 2).equals("x") || e.substring(1, 2).equals("X");
            var n = (hex ? e.substring(2, e.length()) : e.substring(1, e.length())).toNumberWithBase(hex ? 16 : 10);
            return n != null && n > 0 && n < 0x2100 ? (n as Number).toChar().toString() : "";
        }
        var names = { "amp" => "&", "lt" => "<", "gt" => ">", "quot" => "\"", "apos" => "'", "nbsp" => " " };
        var t = names[e.toLower()];
        return t instanceof String ? t : "";
    }

    // `s` ending in one space (none at the start).
    protected function space(s as String) as String {
        return s.length() == 0 || s.substring(s.length() - 1, s.length()).equals(" ") ? s : s + " ";
    }

    protected function trim(s as String) as String {
        while (s.length() > 0 && s.substring(0, 1).equals(" ")) {
            s = s.substring(1, s.length());
        }
        while (s.length() > 0 && s.substring(s.length() - 1, s.length()).equals(" ")) {
            s = s.substring(0, s.length() - 1);
        }
        return s;
    }
}
