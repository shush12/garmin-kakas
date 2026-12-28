// Where the summary comes from: the watch reads kakas.org's Supabase itself, with its own login
// (Login.mc), with the site's own queries and rules. Read-only.
//
// Requests (the background's lite fetch skips those marked full):
//   [token refresh, about once an hour]
//   [my own row, once an hour]                users (+ course_array_member)
//   [my course's companies, once a day]       company            -> scope below
// then, three at a time in the app, and one at a time in the background, which has little memory:
//   schedules                                 company (+ daily_schedule, team_schedule, personal_schedule)
//   [array schedules, if I am in an array]    array_schedule
//   deadlines and logistics                   company (+ task_deadline, logistics_task_assignment)
//   inquiries (+ forms, feedback: full)       company (+ inquiry, form, mashov)
//   polls                                     poll
//   messages (full)                           message
//   [feedback progress (full)]                rpc/my_mashov_progress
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
    private const SCAN = 600;            // characters of a message's HTML read, at most

    private const ROW = 3600;           // seconds my own row is good for

    private enum { ME, COMPANIES, SCHEDULES, ARRAYS, TASKS, LISTS, POLLS, MESSAGES, PROGRESS, TOMORROW, SAVE }

    private var _done as Method;         // method(err as String?) as Void
    private var _lite as Boolean;        // the background's: today only, fewer lists
    private var _all as Boolean;         // the user asked: what is kept is asked again too
    private var _uid = "";
    private var _team = null;
    private var _arrays as Array<String> = [] as Array<String>;
    private var _scope = "";             // PostgREST `or` for rows shared with me
    private var _sched = null;           // the schedules, and my arrays', until both came
    private var _more = null;
    private var _sum = {} as Dictionary;
    private var _saving = false;
    private var _tidy as Array<Dictionary> = [{}, {}] as Array<Dictionary>;     // titles and places, by the site's text
    private var _mashov as Array<Array> = [] as Array<Array>;  // active feedback forms, [id, title]

    function initialize(lite as Boolean, all as Boolean, done as Method) {
        DirectBase.initialize();
        _lite = lite;
        _all = all;
        _done = done;
        _lanes = lite ? 1 : 3;
    }

    function ready() as Void {
        if (dead) {
            return;
        }
        _uid = uid();
        _sched = null;
        _more = null;
        _sum = {};
        _saving = false;
        var kept = Application.Storage.getValue("rme");
        if (!_all && kept instanceof Dictionary && kept.get("ar") != null) {
            var age = Time.now().value() - (kept.get("t") as Number);
            if (age >= 0 && age < ROW) {
                known(kept);
                return;
            }
        }
        begin([[ME, null]] as Array<Array>);
    }

    function failed(why as Number or String) as Void {
        stop();
        finish(why instanceof String ? why : netError(why));
    }

    protected function next() as Void {
        if (_lite || _saving) {
            finish(null);
        } else {
            _saving = true;
            begin([[SAVE, null]] as Array<Array>);
        }
    }

    protected function send(what as Number, x) as Void {
        if (what == ME) {
            askMe(what);
        } else if (what == COMPANIES) {
            get("company?select=id,course_id,variant", false, what, null);
        } else if (what == SCHEDULES) {
            askSchedules();
        } else if (what == ARRAYS) {
            var ids = "";
            for (var i = 0; i < _arrays.size(); i++) {
                ids += (i > 0 ? "," : "") + _arrays[i];
            }
            get("array_schedule?select=date,events&array_id=in.(" + ids + ")&date=gte." + Store.today() + "&date=lte." + (_lite ? Store.today() : day(1)),
                false, what, null);
        } else if (what == TASKS) {
            get("company?select=task_deadline(id,title,due_date,team,task_status(status)),logistics_task_assignment(status,logistics_task(title,task_date,time_start,due_date))" +
                "&id=eq." + _company +
                "&task_deadline.due_date=gte." + day(-7) + "&task_deadline.order=due_date.asc&task_deadline.limit=50&task_deadline.task_status.user_id=eq." + _uid +
                "&logistics_task_assignment.status=eq.pending&logistics_task_assignment.limit=100",
                true, what, null);
        } else if (what == LISTS) {
            askLists();
        } else if (what == POLLS) {
            get("poll?select=id,title,poll_vote(id)&or=" + _scope + "&is_completed=eq.false&poll_vote.voter_id=eq." + _uid +
                "&order=created_at.desc&limit=30", false, what, null);
        } else if (what == MESSAGES) {
            get("message?select=title,content&or=" + _scope + "&or=(expires_at.is.null,expires_at.gt." + isoNow() + ")" +
                "&is_hidden=eq.false&order=created_at.desc&limit=5", false, what, null);
        } else if (what == TOMORROW || what == SAVE) {
            later(what, null);
        } else {
            var ids = [];
            for (var i = 0; i < _mashov.size(); i++) {
                ids.add(_mashov[i][0]);
            }
            post("/rest/v1/rpc/my_mashov_progress", { "p_mashov_ids" => ids }, null, what, null);
        }
    }

    protected function took(what as Number, x, code as Number, data) as Boolean {
        var any = data as Object?;
        if (what == PROGRESS) {
            gotProgress(code, any);
            return true;
        } else if (what == TOMORROW) {
            _sum.put("ev2", events(_sched as Dictionary, _more != null ? _more as Array : [], day(1)));
            _sched = null;
            _more = null;
            return true;
        } else if (what == SAVE) {
            return true;
        }
        var one = what == ME || what == SCHEDULES || what == TASKS || what == LISTS;
        if (code != 200 || !(one ? any instanceof Dictionary : any instanceof Array)) {
            _step = ["p", "c", "s", "a", "t", "l", "v", "m"][what];
            failed(code == 200 ? -400 : code);
            return false;
        }
        if (what == ME) {
            known(keepMe(any as Dictionary));
            return false;
        } else if (what == COMPANIES) {
            gotCompanies(any as Array);
            return false;
        } else if (what == SCHEDULES) {
            _sched = any;
            buildEvents();
        } else if (what == ARRAYS) {
            _more = any;
            buildEvents();
        } else if (what == TASKS) {
            gotTasks(any as Dictionary);
        } else if (what == LISTS) {
            gotLists(any as Dictionary);
        } else if (what == POLLS) {
            gotPolls(any as Array);
        } else {
            gotMessages(any as Array);
        }
        return true;
    }

    // ---------- profile and scope ----------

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
        // The course's companies change rarely.
        var kept = Application.Storage.getValue("scope");
        if (kept instanceof String && kept.find(_company) != null && (_lite || (!_all && Store.today().equals(Application.Storage.getValue("scopeD"))))) {
            _scope = kept;
            rest();
        } else {
            begin([[COMPANIES, null]] as Array<Array>);
        }
    }

    private function rest() as Void {
        var todo = [[SCHEDULES, null]] as Array<Array>;
        if (_arrays.size() > 0) {
            todo.add([ARRAYS, null]);
        }
        todo.addAll([[TASKS, null], [LISTS, null], [POLLS, null]] as Array<Array>);
        if (!_lite) {
            todo.add([MESSAGES, null]);
        }
        begin(todo);
    }

    // What is shared with me: rows of my company, plus course-wide or array rows of the other
    // companies of my course (the site's rule for "my course").
    private function gotCompanies(all as Array) as Void {
        var mine = null;
        for (var i = 0; i < all.size(); i++) {
            var c = all[i];
            if (c instanceof Dictionary && _company.equals(c["id"])) {
                mine = c;
            }
        }
        var others = "";
        if (mine != null) {
            var byCourse = (mine as Dictionary).hasKey("course_id");
            var course = (mine as Dictionary)["course_id"];
            var regular = !"kaksia".equals((mine as Dictionary)["variant"]);
            for (var i = 0; i < all.size(); i++) {
                var c = all[i];
                if (!(c instanceof Dictionary) || _company.equals(c["id"])) {
                    continue;
                }
                var same = byCourse ? (course != null && course.equals(c["course_id"])) : (regular && !"kaksia".equals(c["variant"]));
                if (same) {
                    others += (others.length() > 0 ? "," : "") + c["id"];
                }
            }
        }
        _scope = others.length() == 0 ? "(company_id.eq." + _company + ")" :
            "(company_id.eq." + _company + ",and(course_wide.eq.true,company_id.in.(" + others + ")),and(array_id.not.is.null,company_id.in.(" + others + ")))";
        Application.Storage.setValue("scope", _scope);
        Application.Storage.setValue("scopeD", Store.today());
        rest();
    }

    // ---------- schedules ----------

    private function askSchedules() as Void {
        // The site's schedules in one request: the company's, my team's and my own.
        var last = _lite ? Store.today() : day(1);
        var tables = ["daily_schedule", "team_schedule", "personal_schedule"];
        var sel = "";
        var flt = "";
        for (var i = 0; i < tables.size(); i++) {
            sel += (i > 0 ? "," : "") + tables[i] + "(date,events)";
            flt += "&" + tables[i] + ".date=gte." + Store.today() + "&" + tables[i] + ".date=lte." + last;
        }
        flt += "&team_schedule.team=eq." + (_team != null ? Communications.encodeURL(_team as String) : "none") + "&personal_schedule.user_id=eq." + _uid;
        get("company?select=" + sel + "&id=eq." + _company + flt, true, SCHEDULES, null);
    }

    // Once the schedules came, and my arrays' if I am in any.
    private function buildEvents() as Void {
        if (_sched == null || (_more == null && _arrays.size() > 0)) {
            return;
        }
        var arrays = _more != null ? _more as Array : [];
        var s = _sched as Dictionary;
        _sum.put("v", 1);
        _sum.put("day", Store.today());
        _sum.put("upd", hhmm(Store.nowMinutes()));
        _sum.put("ev", events(s, arrays, Store.today()));
        if (!_lite) {
            _todo.add([TOMORROW, null]);
        }
    }

    // ---------- deadlines and logistics ----------

    private function gotTasks(d as Dictionary) as Void {
        // Deadlines of my team (or of everyone) not marked done, by due date: [DD.MM, title].
        var dtl = [];
        var n = 0;
        var td = d["task_deadline"];
        if (td instanceof Array) {
            for (var i = 0; i < td.size(); i++) {
                var t = td[i];
                if (!(t instanceof Dictionary) || !(t["due_date"] instanceof String)) {
                    continue;
                }
                if (t["team"] != null && _team != null && !_team.equals(t["team"])) {
                    continue;
                }
                if (isDone(t["task_status"])) {
                    continue;
                }
                n++;
                if (dtl.size() < (_lite ? 3 : 8)) {
                    var due = t["due_date"] as String;
                    dtl.add([due.substring(8, 10) + "." + due.substring(5, 7), line(t["title"], 48)]);
                }
            }
        }
        _sum.put("dt", n);
        _sum.put("dtl", dtl);

        // Logistics: by date, [DD.MM, HH:MM, title].
        var most = _lite ? 3 : 8;
        var many = 0;
        var lt = [] as Array;
        var la = d["logistics_task_assignment"];
        if (la instanceof Array) {
            for (var i = 0; i < la.size(); i++) {
                var a = la[i];
                var t = a instanceof Dictionary ? a["logistics_task"] : null;
                if (!(t instanceof Dictionary)) {
                    continue;
                }
                var date = t["task_date"] instanceof String ? t["task_date"] as String : (t["due_date"] instanceof String ? t["due_date"] as String : "9999");
                many++;
                // Only the first ones are kept, in order.
                var key = date.length() < 10 ? 99999999 : (date.substring(0, 4) + date.substring(5, 7) + date.substring(8, 10)).toNumber();
                key = key == null ? 99999999 : key;
                var at = lt.size();
                while (at > 0 && ((lt[at - 1] as Array)[4] as Number) > key) {
                    at--;
                }
                if (at < most) {
                    put(lt, [date, t["task_date"] instanceof String, t["time_start"], t["title"], key], at);
                    if (lt.size() > most) {
                        lt = lt.slice(0, most);
                    }
                }
            }
        }
        var ltl = [];
        for (var i = 0; i < lt.size(); i++) {
            var t = lt[i] as Array;
            var date = t[0] as String;
            ltl.add([t[1] == true ? date.substring(8, 10) + "." + date.substring(5, 7) : "", hhmm5(t[2]), line(t[3], 48)]);
        }
        _sum.put("lt", many);
        _sum.put("ltl", ltl);
    }

    // ---------- inquiries, forms, feedback, polls, messages ----------

    private function askLists() as Void {
        var sel = "inquiry(last_activity_at,last_activity_user_id,inquiry_read(last_read_at))";
        var flt = "&inquiry.inquiry_read.user_id=eq." + _uid + "&inquiry.order=last_activity_at.desc&inquiry.limit=200";
        if (!_lite) {
            sel += ",form(title,closes_at,form_response(id)),mashov(id,title)";
            flt += "&form.form_response.user_id=eq." + _uid + "&form.order=created_at.desc&form.limit=100" +
                "&mashov.is_active=eq.true&mashov.order=created_at.desc&mashov.limit=20";
        }
        get("company?select=" + sel + "&id=eq." + _company + flt, true, LISTS, null);
    }

    private function gotLists(d as Dictionary) as Void {
        // Inquiries with activity by someone else since I last read them.
        var unread = 0;
        var iq = d["inquiry"];
        if (iq instanceof Array) {
            for (var i = 0; i < iq.size(); i++) {
                var q = iq[i];
                if (!(q instanceof Dictionary) || _uid.equals(q["last_activity_user_id"]) || !(q["last_activity_at"] instanceof String)) {
                    continue;
                }
                var reads = q["inquiry_read"];
                var read = reads instanceof Array && reads.size() > 0 && reads[0] instanceof Dictionary ? (reads[0] as Dictionary)["last_read_at"] : null;
                if (!(read instanceof String) || isoKey(q["last_activity_at"] as String) > isoKey(read as String)) {
                    unread++;
                }
            }
        }
        _sum.put("inq", unread);

        if (!_lite) {
            // Forms I have not answered that are still open.
            var fml = [];
            var n = 0;
            var fs = d["form"];
            var now = isoKey(isoNow());
            if (fs instanceof Array) {
                for (var i = 0; i < fs.size(); i++) {
                    var f = fs[i];
                    if (!(f instanceof Dictionary) || count(f["form_response"]) > 0) {
                        continue;
                    }
                    if (f["closes_at"] instanceof String && isoKey(f["closes_at"] as String) <= now) {
                        continue;
                    }
                    n++;
                    if (fml.size() < 5) {
                        fml.add(line(f["title"], 60));
                    }
                }
            }
            _sum.put("fm", n);
            _sum.put("fml", fml);
            // Active feedback forms; whether I finished each is asked last.
            _mashov = [] as Array<Array>;
            var mb = d["mashov"];
            if (mb instanceof Array) {
                for (var i = 0; i < mb.size(); i++) {
                    var m = mb[i];
                    if (m instanceof Dictionary && m["id"] instanceof String) {
                        _mashov.add([m["id"], line(m["title"], 60)]);
                    }
                }
            }
            if (_mashov.size() > 0) {
                _todo.add([PROGRESS, null]);
            } else {
                _sum.put("mb", 0);
                _sum.put("mbl", []);
            }
        }
    }

    // Polls shared with me that I have not voted in.
    private function gotPolls(ps as Array) as Void {
        var pll = [];
        var n = 0;
        for (var i = 0; i < ps.size(); i++) {
            var p = ps[i];
            if (p instanceof Dictionary && count(p["poll_vote"]) == 0) {
                n++;
                if (pll.size() < 5) {
                    pll.add(line(p["title"], 60));
                }
            }
        }
        _sum.put("pl", n);
        if (!_lite) {
            _sum.put("pll", pll);
        }
    }

    private function gotMessages(ms as Array) as Void {
        var msg = [];
        for (var i = 0; i < ms.size(); i++) {
            var m = ms[i];
            if (m instanceof Dictionary) {
                msg.add([line(m["title"], 60), line(m["content"], 160)]);
            }
        }
        _sum.put("msg", msg);
    }

    // Feedback forms I have not finished, by the site's own check: [{mashov_id, complete}, ...]. If it
    // fails, the count is left out.
    private function gotProgress(code as Number, list as Object?) as Void {
        if (code == 200 && list instanceof Array) {
            var done = {} as Dictionary;
            for (var i = 0; i < list.size(); i++) {
                var p = list[i];
                if (p instanceof Dictionary && p["complete"] == true) {
                    done.put(p["mashov_id"], true);
                }
            }
            var mbl = [];
            var n = 0;
            for (var i = 0; i < _mashov.size(); i++) {
                var m = _mashov[i];
                if (!done.hasKey(m[0])) {
                    n++;
                    if (mbl.size() < 5) {
                        mbl.add(m[1]);
                    }
                }
            }
            _sum.put("mb", n);
            _sum.put("mbl", mbl);
        } else {
            System.println("mashov progress: " + code);
        }
        _mashov = [] as Array<Array>;
    }

    // ---------- the summary's pieces ----------

    // A day's events as the site shows them: my personal schedule for
    // the day, if it has a row, replaces the company's, team's and arrays'. Hidden ones dropped,
    // by start time, exact repeats dropped. [start, end, title, location, kind]. The lite list is
    // the next events only (what is over is left out).
    private function events(s as Dictionary, arrays as Array, date as String) as Array {
        var own = null;
        var ps = s["personal_schedule"];
        if (ps instanceof Array) {
            for (var i = 0; i < ps.size(); i++) {
                var r = ps[i];
                if (r instanceof Dictionary && date.equals(r["date"]) && r["events"] instanceof Array) {
                    own = r["events"];
                    break;
                }
            }
        }
        var rows = own != null ? own as Array : rowsOn(s["daily_schedule"], date);
        if (own == null) {
            rows.addAll(rowsOn(s["team_schedule"], date));
            rows.addAll(rowsOn(arrays, date));
        }
        var max = _lite ? 12 : 30;
        var now = Store.nowMinutes();
        var live = _lite && date.equals(Store.today());
        var out = [] as Array;
        var keys = [] as Array<Number>;     // the minute each starts at
        for (var i = 0; i < rows.size(); i++) {
            var e = rows[i];
            if (!(e instanceof Dictionary) || e["hidden"] == true) {
                continue;
            }
            var ev = [hhmm5(e["time_start"]), hhmm5(e["time_end"]), "", "", ""];
            if (live && Store.isOver(ev, now)) {
                continue;
            }
            ev[2] = tidy(0, e["title"], 48);
            // After what starts before it, or with it. From the end: they mostly come in order.
            var key = Store.minutes(ev[0]);
            var at = keys.size();
            while (at > 0 && keys[at - 1] > key) {
                at--;
            }
            var twice = false;
            for (var j = at - 1; j >= 0 && keys[j] == key && !twice; j--) {
                var o = out[j] as Array;
                twice = (ev[1] as String).equals(o[1]) && (ev[2] as String).equals(o[2]);
            }
            if (twice) {
                continue;
            }
            ev[3] = _lite ? "" : tidy(1, e["location"], 32);
            ev[4] = kind(e["category"]);
            put(out, ev, at);
            put(keys, key, at);
        }
        return out.size() > max ? out.slice(0, max) : out;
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

    // The events of every row of `rows` dated `date`.
    private function rowsOn(rows, date as String) as Array {
        var out = [];
        if (rows instanceof Array) {
            for (var i = 0; i < rows.size(); i++) {
                var r = rows[i];
                if (r instanceof Dictionary && date.equals(r["date"]) && r["events"] instanceof Array) {
                    out.addAll(r["events"] as Array);
                }
            }
        }
        return out;
    }

    private function isDone(st) as Boolean {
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

    private function count(v) as Number {
        return v instanceof Array ? v.size() : 0;
    }

    // ---------- helpers ----------

    private function put(arr as Array, item, at as Number) as Void {
        arr.add(item);
        for (var i = arr.size() - 1; i > at; i--) {
            arr[i] = arr[i - 1];
        }
        arr[at] = item;
    }

    private function day(offset as Number) as String {
        var i = Gregorian.info(Time.now().add(new Time.Duration(offset * 86400)), Time.FORMAT_SHORT);
        return Lang.format("$1$-$2$-$3$", [i.year, (i.month as Number).format("%02d"), (i.day as Number).format("%02d")]);
    }

    private function hhmm(m as Number) as String {
        return (m / 60).format("%02d") + ":" + (m % 60).format("%02d");
    }

    // "08:30:00" to "08:30"; anything else to "".
    private function hhmm5(v) as String {
        return v instanceof String && (v as String).length() >= 5 ? (v as String).substring(0, 5) : "";
    }

    // "2026-12-21T14:05..." to 202612211405, comparable. UTC on both sides of each comparison.
    private function isoKey(s as String) as Long {
        if (s.length() < 16) {
            return 0l;
        }
        var n = (s.substring(0, 4) + s.substring(5, 7) + s.substring(8, 10) + s.substring(11, 13) + s.substring(14, 16)).toLong();
        return n == null ? 0l : n;
    }

    private function isoNow() as String {
        var i = Gregorian.utcInfo(Time.now(), Time.FORMAT_SHORT);
        return (i.year as Number).format("%04d") + "-" + (i.month as Number).format("%02d") + "-" + (i.day as Number).format("%02d") +
            "T" + (i.hour as Number).format("%02d") + ":" + (i.min as Number).format("%02d") + ":00";
    }

    // Text for the watch, on one line: tags dropped, entities decoded (named and numeric),
    // links as "(קישור)", emoji dropped, white space collapsed, an ellipsis if cut. Reads at most
    // SCAN characters, and takes plain text a run at a time: work on each character is what trips the
    // watchdog, on a day with many events.
    private function line(v, max as Number) as String {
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
                var end = c.slice(i, null).indexOf('>');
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
    private function link(c as Array<Char>, i as Number) as Boolean {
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
    private function entity(e as String) as String {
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
    private function space(s as String) as String {
        return s.length() == 0 || s.substring(s.length() - 1, s.length()).equals(" ") ? s : s + " ";
    }

    private function trim(s as String) as String {
        while (s.length() > 0 && s.substring(0, 1).equals(" ")) {
            s = s.substring(1, s.length());
        }
        while (s.length() > 0 && s.substring(s.length() - 1, s.length()).equals(" ")) {
            s = s.substring(0, s.length() - 1);
        }
        return s;
    }

    private function netError(code as Number) as String {
        if (code == Communications.BLE_CONNECTION_UNAVAILABLE || code == -2) {
            return "אין חיבור לטלפון. בדקו שאפליקציית Garmin Connect פתוחה ושה-Bluetooth פעיל.";
        }
        if (code == Communications.NETWORK_REQUEST_TIMED_OUT) {
            return "הקקסיה לא ענתה בזמן. נסו שוב.";
        }
        // Short, so the home screen shows it whole: the code and the step (see the request list).
        return "שגיאה " + code + " " + _step;
    }

    private function finish(err as String?) as Void {
        if (dead) {
            return;
        }
        if (err == null) {
            Store.save(_sum, _lite);
        }
        System.println(Store.today() + " " + hhmm(Store.nowMinutes()) + " direct " + (_lite ? "lite " : "") + (err == null ? "ok" : "ERR " + err) +
            " | ev " + Store.list(_sum, "ev").size() + " ev2 " + Store.list(_sum, "ev2").size() + " msg " + Store.list(_sum, "msg").size() +
            " pl " + Store.num(_sum, "pl") + " fm " + Store.num(_sum, "fm") + " mb " + Store.num(_sum, "mb") + " inq " + Store.num(_sum, "inq") +
            " dt " + Store.num(_sum, "dt") + " lt " + Store.num(_sum, "lt"));
        _sum = {};
        _done.invoke(err);
    }
}
