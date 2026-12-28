// The app's summary: what the background's has (Direct.mc), and tomorrow, the lists themselves, forms,
// feedback and messages. Three requests at a time, and long work in steps of its own. More requests:
//   [my course's companies, once a day]       company            -> scope below
//   forms, feedback (with the inquiries)      company (+ inquiry, form, mashov)
//   messages                                  message
//   [feedback progress]                       rpc/my_mashov_progress
import Toybox.Application;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.Time;
import Toybox.Time.Gregorian;

class Summary extends Direct {
    private var _all as Boolean;         // the user asked: what is kept is asked again too
    private var _saving = false;
    private var _slow = false;
    private var _mashov as Array<Array> = [] as Array<Array>;  // active feedback forms, [id, title]
    private var _texts as Array = [];                          // messages still to clean

    function initialize(all as Boolean, done as Method) {
        Direct.initialize(done);
        _all = all;
        _lanes = 3;
        _bg = false;
        _max = 30;
    }

    // The roll call opened, and the user waits for that: one at a time.
    function giveWay() as Void {
        _slow = true;
        _lanes = 1;
    }

    function ready() as Void {
        _saving = false;
        Direct.ready();
    }

    protected function again() as Boolean {
        return _all;
    }

    protected function last() as String {
        return dayAfter(1);
    }

    function failed(why as Number or String) as Void {
        stop();
        finish(why instanceof String ? why : netError(why));
    }

    protected function built() as Void {
    }

    protected function next() as Void {
        if (_saving) {
            finish(null);
        } else {
            _saving = true;
            begin([[SAVE, null]] as Array<Array>);
        }
    }

    protected function finish(err as String?) as Void {
        if (err == null && !dead) {
            Store.save(_sum, false);
        }
        Direct.finish(err);
    }

    protected function send(what as Number, x) as Void {
        if (what == COMPANIES) {
            get("company?select=id,course_id,variant", false, what, null);
        } else if (what == TASKS) {
            get("company?select=task_deadline(id,title,due_date,team,task_status(status)),logistics_task_assignment(status,logistics_task(title,task_date,time_start,due_date))" + tasksOf(), true, what, null);
        } else if (what == LISTS) {
            get("company?select=inquiry(last_activity_at,last_activity_user_id,inquiry_read(last_read_at)),form(title,closes_at,form_response(id)),mashov(id,title)" + inquiries() +
                "&form.form_response.user_id=eq." + _uid + "&form.order=created_at.desc&form.limit=100" +
                "&mashov.is_active=eq.true&mashov.order=created_at.desc&mashov.limit=20", true, what, null);
        } else if (what == POLLS) {
            get("poll?select=id,title,poll_vote(id)" + polls(), false, what, null);
        } else if (what == MESSAGES) {
            get("message?select=title,content&or=" + _scope + "&or=(expires_at.is.null,expires_at.gt." + isoNow() + ")" +
                "&is_hidden=eq.false&order=created_at.desc&limit=5", false, what, null);
        } else if (what == PROGRESS) {
            var ids = [];
            for (var i = 0; i < _mashov.size(); i++) {
                ids.add(_mashov[i][0]);
            }
            post("/rest/v1/rpc/my_mashov_progress", { "p_mashov_ids" => ids }, null, what, null);
        } else if (what == TOMORROW || what == TEXT || what == SAVE) {
            later(what, null);
        } else {
            Direct.send(what, x);
        }
    }

    protected function took(what as Number, x, code as Number, data) as Boolean {
        var any = data as Object?;
        if (what == PROGRESS) {
            gotProgress(code, any);
        } else if (what == TOMORROW) {
            day("ev2", last());
        } else if (what == TEXT) {
            gotText();
        } else if (what == LISTS && code == 200 && any instanceof Dictionary) {
            gotLists(any);
        } else if ((what == MESSAGES || what == COMPANIES) && code == 200 && any instanceof Array) {
            if (what == COMPANIES) {
                gotCompanies(any);
                return false;
            }
            gotMessages(any);
        } else if (what != SAVE) {
            return Direct.took(what, x, code, data);
        }
        return true;
    }

    // The site refused one list, or it is too big: the last one stays, and the rest is shown. No answer at all is another
    // matter: then the whole fetch is tried again.
    protected function without(what as Number, code as Number) as Boolean {
        if (code < 0 && code != -400 && code != Communications.NETWORK_RESPONSE_OUT_OF_MEMORY && code != Communications.NETWORK_RESPONSE_TOO_LARGE) {
            failed(code);
            return false;
        }
        var was = Saved.summary();
        var keys = (what == TASKS ? ["dt", "dtl", "lt", "ltl"] : what == LISTS ? ["inq", "fm", "fml", "mb", "mbl"] : what == POLLS ? ["pl", "pll"] : ["msg"]) as Array<String>;
        for (var i = 0; was != null && what > PAGES && i < keys.size(); i++) {
            if (was.get(keys[i]) != null) {
                _sum.put(keys[i], was.get(keys[i]));
            }
        }
        return Direct.without(what, code);
    }

    // ---------- scope ----------

    protected function scoped() as Void {
        // The course's companies change rarely.
        var kept = Application.Storage.getValue("scope");
        if (!_all && kept instanceof String && kept.find(_company) != null && Store.today().equals(Application.Storage.getValue("scopeD"))) {
            _scope = kept;
            rest();
        } else {
            begin([[COMPANIES, null]] as Array<Array>);
        }
    }

    protected function rest() as Void {
        _lanes = _slow ? 1 : 3;
        var todo = schedules();
        if (_paged) {
            _lanes = 1;         // in their order
        }
        todo.addAll([[TASKS, null], [LISTS, null], [POLLS, null], [MESSAGES, null]] as Array<Array>);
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

    // ---------- deadlines and logistics ----------

    protected function gotTasks(d as Dictionary) as Void {
        // Deadlines of my team (or of everyone) not marked done, by due date: [DD.MM, title].
        var dtl = [];
        var n = 0;
        var td = d["task_deadline"];
        if (td instanceof Array) {
            for (var i = 0; i < td.size(); i++) {
                var t = td[i];
                if (!(t instanceof Dictionary) || !due(t) || !(t["due_date"] instanceof String)) {
                    continue;
                }
                n++;
                if (dtl.size() < 8) {
                    var due = t["due_date"] as String;
                    dtl.add([due.substring(8, 10) + "." + due.substring(5, 7), line(t["title"], 48)]);
                }
            }
        }
        _sum.put("dt", n);
        _sum.put("dtl", dtl);

        // Logistics: by date, [DD.MM, HH:MM, title].
        var most = 8;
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

    private function gotLists(d as Dictionary) as Void {
        _sum.put("inq", unread(d["inquiry"]));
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

    // Polls shared with me that I have not voted in.
    protected function gotPolls(ps as Array) as Void {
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
        _sum.put("pll", pll);
    }

    // One in each step: cleaning five long ones at once takes too long for the watchdog.
    private function gotMessages(ms as Array) as Void {
        _sum.put("msg", []);
        _texts = ms;
        if (ms.size() > 0) {
            _todo.add([TEXT, null]);
        }
    }

    private function gotText() as Void {
        var m = _texts[0];
        _texts = _texts.slice(1, null);
        if (m instanceof Dictionary) {
            (_sum.get("msg") as Array).add([line(m["title"], 60), line(m["content"], 160)]);
        }
        if (_texts.size() > 0) {
            _todo.add([TEXT, null]);
        }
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

    // ---------- helpers ----------

    protected function isoNow() as String {
        var i = Gregorian.utcInfo(Time.now(), Time.FORMAT_SHORT);
        return (i.year as Number).format("%04d") + "-" + (i.month as Number).format("%02d") + "-" + (i.day as Number).format("%02d") +
            "T" + (i.hour as Number).format("%02d") + ":" + (i.min as Number).format("%02d") + ":00";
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
}
