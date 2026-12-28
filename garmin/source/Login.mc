// The login: a session of kakas.org's Supabase that belongs to this watch alone. It starts with a
// sign-in on the phone (SignIn.mc).
//
// In Storage: "refresh" (single use: each refresh brings the next one), "access" and "accessExp",
// "uid", "rtLock" (when a refresh was sent) and "rtDead" (the site refused the token).
import Toybox.Application;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.System;
import Toybox.Time;

(:background, :glance)
module Login {
    function linked() as Boolean {
        return Application.Storage.getValue("refresh") != null && Application.Storage.getValue("rtDead") != true;
    }
}

(:background)
module Session {
    const LOCK_SECONDS = 90;    // how long a refresh in flight keeps others from starting one

    var _waiting = null;        // who waits for the refresh in flight, in this process
    var _since = 0;

    function fresh() as Boolean {
        var s = Application.Storage;
        var exp = s.getValue("accessExp");
        return s.getValue("access") != null && s.getValue("uid") instanceof String
            && exp instanceof Number && Time.now().value() <= exp - 120;
    }

    // Tells `who` once there is a new access token. The summary and the roll call may both need
    // one: the second waits for the first one's.
    function renew(who as DirectBase) as Void {
        var now = Time.now().value();
        if (_waiting != null && now - _since < LOCK_SECONDS) {
            (_waiting as Array).add(who);
            return;
        }
        _waiting = [who];
        _since = now;
        new Refresh().start();
    }

    function done(err as Number or String or Null) as Void {
        var all = _waiting as Array?;
        _waiting = null;
        for (var i = 0; all != null && i < all.size(); i++) {
            var who = all[i] as DirectBase;
            if (err == null) {
                who.ready();
            } else {
                who.failed(err);
            }
        }
    }

    // A session the site just gave. Its refresh token before anything else: the old one is used up.
    function keep(d as Dictionary) as Void {
        var s = Application.Storage;
        s.setValue("refresh", d["refresh_token"] as String);
        s.setValue("access", d["access_token"] as String);
        var ttl = d["expires_in"];
        s.setValue("accessExp", Time.now().value() + (ttl instanceof Number ? ttl : 3600));
        var user = d["user"];
        if (user instanceof Dictionary && user["id"] instanceof String) {
            s.setValue("uid", user["id"] as String);
        }
        s.deleteValue("rtLock");
        s.deleteValue("rtDead");
    }

    // What belongs to the account and not only to the session.
    function forgetAccount() as Void {
        Store.forget();
        Application.Storage.deleteValue("scope");
        Application.Storage.deleteValue("rme");
        Application.Storage.deleteValue("rcn");
        RollKept.base = null;
        Application.Storage.deleteValue("rcs");
    }
}

// One refresh. The background and the app are separate processes and may both want one: a lock in
// Storage lets only one be in flight. A refused token is marked dead and never sent again, since
// reusing a used one can make Supabase end the whole session: the user signs in again.
(:background)
class Refresh {
    private var _again = false;     // it got no answer and was sent again

    function initialize() {
    }

    private function token() as String? {
        var s = Application.Storage;
        var t = s.getValue("refresh");
        return s.getValue("rtDead") != true && t instanceof String ? t : null;
    }

    function start() as Void {
        var rt = token();
        if (rt == null) {
            Session.done("נדרשת התחברות מחדש");
            return;
        }
        var lock = Application.Storage.getValue("rtLock");
        var now = Time.now().value();
        if (!_again && lock instanceof Number && now >= lock && now - lock < Session.LOCK_SECONDS) {
            Session.done("מתחבר ברקע, נסו שוב עוד רגע");
            return;
        }
        Application.Storage.setValue("rtLock", now);
        Communications.makeWebRequest(
            Site.URL + "/auth/v1/token?grant_type=refresh_token",
            { "refresh_token" => rt },
            {
                :method => Communications.HTTP_REQUEST_METHOD_POST,
                :headers => { "apikey" => Site.ANON, "Content-Type" => Communications.REQUEST_CONTENT_TYPE_JSON },
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            method(:onAnswer)
        );
    }

    function onAnswer(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null) as Void {
        if (Application.Storage.getValue("refresh") == null) {
            Session.done("נדרשת התחברות מחדש");         // disconnected meanwhile
        } else if (code == 200 && data instanceof Dictionary && data["refresh_token"] instanceof String) {
            Session.keep(data);
            Session.done(null);
        } else if (code == 400 || code == 401) {
            Application.Storage.setValue("rtDead", true);
            Application.Storage.deleteValue("rtLock");
            Session.done("נדרשת התחברות מחדש");
        } else if (code <= 0 && !_again) {
            // No answer: Supabase may have rotated the token without us hearing. It accepts the
            // same token again for a few seconds, so ask again right away (lock kept).
            _again = true;
            start();
        } else {
            Application.Storage.deleteValue("rtLock");
            Session.done(code);
        }
    }
}

// What the summary (Direct.mc) and the roll calls (DirectRoll.mc, Company.mc) share: an access token
// first, then a list of requests to the site, a few out at once, since each takes a second or more over
// Bluetooth. A subclass says what each request is (send()), takes its answer in (took()), and what comes
// when all of them are done (next()).
(:background)
class DirectBase {
    private const AGAIN = -1;               // no request: the wait for room in the phone's queue is over

    var since = 0;                          // when the last request was sent, or answered
    var dead = false;                       // given up on: an answer that still comes is not used

    protected var _company = "";
    protected var _step = "";               // the request that failed, for error messages
    protected var _todo as Array<Array> = [];   // [what, its index or id] still to send
    protected var _out = 0;                 // requests that are out, and how many may be
    protected var _lanes = 3;
    private var _run = 0;                   // an answer to an earlier list is not for this one
    private var _pumping = false;           // sending: an answer may come before that returns
    private var _on = false;                // the list has not ended, well or not
    private var _full = 0;                  // times the phone's queue had no room for even one
    private var _retried = false;           // a data call got 401 and the token was refreshed

    function initialize() {
    }

    function start() as Void {
        since = Time.now().value();
        if (Session.fresh()) {
            ready();
        } else {
            Session.renew(self);
        }
    }

    // There is an access token: start, or start over.
    function ready() as Void {
    }

    // The end of it: a response code, or a text for the user.
    function failed(why as Number or String) as Void {
    }

    protected function send(what as Number, x) as Void {
    }

    // False: nothing more to do here (it failed, or another list has begun).
    protected function took(what as Number, x, code as Number, data) as Boolean {
        return true;
    }

    protected function next() as Void {
    }

    // The user has the answer already: what is left may wait for another time.
    protected function quiet() as Boolean {
        return false;
    }

    protected function begin(todo as Array<Array>) as Void {
        stop();
        _todo = todo;
        _on = true;
        pump();
    }

    // Answers that still come are not waited for.
    protected function stop() as Void {
        _run++;
        _on = false;
        _out = 0;
        _todo = [] as Array<Array>;
    }

    private function pump() as Void {
        if (_pumping) {
            return;         // the loop below goes on
        }
        _pumping = true;
        while (_out < _lanes && _todo.size() > 0) {
            var it = _todo[0];
            _todo = _todo.slice(1, null);
            _out++;
            send(it[0] as Number, it[1]);
        }
        _pumping = false;
        if (_out == 0 && _on) {
            next();
        }
    }

    function onAnswer(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null, context as Object) as Void {
        var c = context as Array;
        if (dead || c[0] != _run) {
            return;
        }
        since = Time.now().value();
        _out--;
        if (c[1] == AGAIN) {
            pump();
            return;
        }
        if (code == Communications.BLE_QUEUE_FULL && (_out > 0 || (_full < 30 && System.getSystemStats().totalMemory > 100000))) {
            _todo = ([[c[1], c[2]]] as Array<Array>).addAll(_todo) as Array<Array>;
            // (The background, by its memory, has no timers to wait with.)
            _lanes = _out;          // too many at once for this phone: wait for the others
            if (_out == 0) {
                _full++;            // all of them another one's (the summary's, while the roll call opens)
                _lanes = 1;
                _out = 1;
                later(AGAIN, null);
            }
            return;
        }
        if (code == 401 && quiet()) {
            return;
        }
        if (code == 401 && !_retried) {
            // The access token was refused: get a new one once, and start over (ready()).
            _retried = true;
            stop();
            Application.Storage.deleteValue("access");
            Session.renew(self);
            return;
        }
        if (took(c[1] as Number, c[2], code, data)) {
            pump();
        }
    }

    // Work of our own as a step of the list, for send(): it comes to took() like an answer, in a moment. Else
    // it is done with the step before it, and long work at once is what the watchdog stops. In the app only.
    (:typecheck(disableBackgroundCheck))
    protected function later(what as Number, x) as Void {
        Ticks.start(null, what == AGAIN ? 500 : Ticks.LEAST, new Later(self, [_run, what, x]), :go, false);
    }

    protected function uid() as String {
        return Application.Storage.getValue("uid") as String;
    }

    // GET /rest/v1/<path>. `one`: the answer is a single row (the object Accept header), else a list.
    protected function get(path as String, one as Boolean, what as Number, x) as Void {
        request(Communications.HTTP_REQUEST_METHOD_GET, "/rest/v1/" + path, null, null, one, what, x);
    }

    protected function post(path as String, body as Dictionary, prefer as String?, what as Number, x) as Void {
        request(Communications.HTTP_REQUEST_METHOD_POST, path, body, prefer, false, what, x);
    }

    private function request(how as Communications.HttpRequestMethod, path as String, body as Dictionary?, prefer as String?, one as Boolean, what as Number, x) as Void {
        since = Time.now().value();
        var h = { "apikey" => Site.ANON, "Authorization" => "Bearer " + Application.Storage.getValue("access") };
        // The site sends the active company on every REST call, and its policies read it.
        if (_company.length() > 0) {
            h.put("x-acting-company", _company);
        }
        if (body != null) {
            h.put("Content-Type", Communications.REQUEST_CONTENT_TYPE_JSON);
        } else {
            h.put("Accept", one ? "application/vnd.pgrst.object+json" : "application/json");
        }
        if (prefer != null) {
            h.put("Prefer", prefer);
        }
        Communications.makeWebRequest(Site.URL + path, body,
            { :method => how, :headers => h, :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON },
            new Reply(self, [_run, what, x]).method(:onAnswer));
    }

    // ---------- my own row: company, team, arrays, and my role ----------

    protected function askMe(what as Number) as Void {
        get("users?select=company_id,team,role,permissions_role,position,display_name,course_array_member(array_id)&id=eq." + uid(), true, what, null);
    }

    // Keeps what is needed of it. "ok": the site's rule for who may count (course staff only look).
    // "all": the company commander's deputies, who see every team (Company.mc).
    protected function keepMe(d as Dictionary) as Dictionary {
        var may = "admin".equals(d["role"])
            || ["ktzin_kaksia", "segel_rohav"].indexOf(d["permissions_role"]) >= 0
            || ["kaah", "platoon_commander", "samam", "samap", "samsap"].indexOf(d["position"]) >= 0;
        var arrays = [] as Array<String>;
        var am = d["course_array_member"];
        if (am instanceof Array) {
            for (var i = 0; i < am.size(); i++) {
                var a = am[i];
                if (a instanceof Dictionary && a["array_id"] instanceof String) {
                    arrays.add(a["array_id"] as String);
                }
            }
        }
        var user = {
            "t" => Time.now().value(),
            "co" => d["company_id"] instanceof String ? d["company_id"] : "",
            "team" => d["team"] instanceof String ? d["team"] : "",
            "name" => d["display_name"] instanceof String ? d["display_name"] : "",
            "ar" => arrays,
            "cmd" => "platoon_commander".equals(d["position"]) ? 1 : 0,
            "all" => ["samap", "samsap"].indexOf(d["position"]) >= 0 ? 1 : 0,
            "ok" => may && d["company_id"] instanceof String ? 1 : 0
        };
        Application.Storage.setValue("rme", user as Dictionary<String, Application.PropertyValueType>);
        return user;
    }
}

// Takes one request's answer, and says whose it is. Not with the request's own `:context`: when the phone's
// queue is full, the watch answers at once, before makeWebRequest() returns, and leaves the context out. A
// callback that expects it closes the app then ("Not Enough Arguments Error").
(:background)
class Reply {
    private var _to as DirectBase;
    private var _context as Array;

    function initialize(to as DirectBase, context as Array) {
        _to = to;
        _context = context;
    }

    function onAnswer(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null) as Void {
        _to.onAnswer(code, data, _context);
    }
}
