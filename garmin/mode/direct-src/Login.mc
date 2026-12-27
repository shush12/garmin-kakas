// The direct build's login: a session of kakas.org's Supabase that belongs to this watch alone. It
// starts with a sign-in on the phone (SignIn.mc), or with a token compiled in by tools/direct.mjs.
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
        if (Mode.TEST_ACCESS.length() > 0 || newSeed()) {
            return true;
        }
        return Application.Storage.getValue("refresh") != null && Application.Storage.getValue("rtDead") != true;
    }

    // A compiled-in token that was not used yet.
    function newSeed() as Boolean {
        return Mode.SEED.length() > 0 && !Mode.SEED.equals(Application.Storage.getValue("seedUsed"));
    }
}

(:background)
module Session {
    const LOCK_SECONDS = 90;    // how long a refresh in flight keeps others from starting one

    var _waiting = null;        // who waits for the refresh in flight, in this process
    var _since = 0;

    function fresh() as Boolean {
        var s = Application.Storage;
        if (Mode.TEST_ACCESS.length() > 0) {
            // A simulator test build: a borrowed short-lived access token, so no real login is used up.
            s.setValue("access", Mode.TEST_ACCESS);
            s.setValue("accessExp", Time.now().value() + 3000);
            s.setValue("uid", Mode.TEST_UID);
            return true;
        }
        var exp = s.getValue("accessExp");
        return !Login.newSeed() && s.getValue("access") != null && s.getValue("uid") instanceof String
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
        RollKept.synced = 0;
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
        if (Login.newSeed()) {
            s.setValue("refresh", Mode.SEED);
            s.setValue("seedUsed", Mode.SEED);
            s.deleteValue("access");
            s.deleteValue("rtDead");
            s.deleteValue("rtLock");
            Session.forgetAccount();                    // nothing from an earlier login
        }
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
            Mode.URL + "/auth/v1/token?grant_type=refresh_token",
            { "refresh_token" => rt },
            {
                :method => Communications.HTTP_REQUEST_METHOD_POST,
                :headers => { "apikey" => Mode.ANON, "Content-Type" => Communications.REQUEST_CONTENT_TYPE_JSON },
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

// What the summary (Direct.mc) and the roll call (DirectRoll.mc) share: an access token first,
// and requests to the site's tables with it.
(:background)
class DirectBase {
    var since = 0;                          // when the last request was sent
    var dead = false;                       // given up on: an answer that still comes is not used

    protected var _company = "";
    protected var _step = "";               // the request on its way, for error messages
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

    protected function uid() as String {
        return Application.Storage.getValue("uid") as String;
    }

    protected function auth() as Dictionary {
        var h = { "apikey" => Mode.ANON, "Authorization" => "Bearer " + Application.Storage.getValue("access") };
        // The site sends the active company on every REST call, and its policies read it.
        if (_company.length() > 0) {
            h.put("x-acting-company", _company);
        }
        return h;
    }

    // GET /rest/v1/<path>. `one`: the answer is a single row (the object Accept header), else a
    // list. Lists come as Arrays although the SDK's callback type does not name them.
    protected function get(path as String, one as Boolean, cb as Method) as Void {
        since = Time.now().value();
        var h = auth();
        h.put("Accept", one ? "application/vnd.pgrst.object+json" : "application/json");
        Communications.makeWebRequest(Mode.URL + "/rest/v1/" + path, null,
            { :method => Communications.HTTP_REQUEST_METHOD_GET, :headers => h, :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON },
            cb);
    }

    protected function post(path as String, body as Dictionary, prefer as String?, cb as Method) as Void {
        since = Time.now().value();
        var h = auth();
        h.put("Content-Type", Communications.REQUEST_CONTENT_TYPE_JSON);
        if (prefer != null) {
            h.put("Prefer", prefer);
        }
        Communications.makeWebRequest(Mode.URL + path, body,
            { :method => Communications.HTTP_REQUEST_METHOD_POST, :headers => h, :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON },
            cb);
    }

    // A 401 on data means the access token was refused: get a new one once, and start over.
    protected function refusedToken(code as Number) as Boolean {
        if (code == 401 && !_retried && Mode.TEST_ACCESS.length() == 0) {
            _retried = true;
            Application.Storage.deleteValue("access");
            Session.renew(self);
            return true;
        }
        return false;
    }

    // An answer to use: true, or this has ended with its error.
    protected function ok(code as Number, data, list as Boolean) as Boolean {
        if (refusedToken(code)) {
            return false;
        }
        var good = code == 200 && data != null && (list ? (data as Object) instanceof Array : data instanceof Dictionary);
        if (!good) {
            failed(code == 200 ? -400 : code);
        }
        return good;
    }

    // ---------- my own row, for the roll call ----------

    // The whole row, as the site reads it: whether I may count depends on several of its fields.
    protected function askMe(all as Boolean, cb as Method) as Void {
        _step = "u";
        get("users?select=" + (all ? "*" : "id,company_id,team,role,permissions_role,position,display_name") + "&id=eq." + uid(), true, cb);
    }

    // Keeps what the roll call needs of it. "ok": the site's rule for who may count (the server's
    // mayCount()): course staff only look, and there has to be a team to count.
    protected function keepMe(d as Dictionary) as Dictionary {
        var team = d["team"];
        var name = d["display_name"] instanceof String ? d["display_name"] : d["full_name"];
        var may = "admin".equals(d["role"])
            || ["ktzin_kaksia", "segel_rohav"].indexOf(d["permissions_role"]) >= 0
            || ["kaah", "platoon_commander", "samam", "samap", "samsap"].indexOf(d["position"]) >= 0;
        var user = {
            "t" => Time.now().value(),
            "co" => d["company_id"] instanceof String ? d["company_id"] : "",
            "team" => team instanceof String ? team : "",
            "name" => name instanceof String ? name : "",
            "cmd" => "platoon_commander".equals(d["position"]) ? 1 : 0,
            "ok" => may && team instanceof String && (team as String).length() > 0 ? 1 : 0
        };
        Application.Storage.setValue("rme", user as Dictionary<String, Application.PropertyValueType>);
        return user;
    }
}
