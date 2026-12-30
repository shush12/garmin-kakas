// Signing in. The watch asks Garmin Connect to show the site's own Google
// sign-in on the phone. The site may only send people back to kakas.org, so it goes to a plain
// image there, which Garmin Connect catches, and gives the watch the one-time code in its address.
// The code is worth nothing without the verifier, which never leaves the watch until it trades the
// two for a session (PKCE). The session is the watch's own, not the browser's.
import Toybox.Application;
import Toybox.Communications;
import Toybox.Cryptography;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.StringUtil;
import Toybox.System;
import Toybox.Time;

module SignIn {
    const RETURN = "https://kakas.org/kks-logo.png";
    const KEEP = 600;       // seconds a verifier is used for: the user may close the app meanwhile

    var _in = null;
    var _busy = false;      // trading a code

    // Also gets an answer that came while the app was closed.
    function listen(view as MainView) as Void {
        _in = new SignInAnswer(view);
        Communications.registerForOAuthMessages((_in as SignInAnswer).method(:onMessage));
    }

    // Only the phone shows it, by Bluetooth: Wi-Fi does not help (Store.online()).
    function phone() as Boolean {
        return System.getDeviceSettings().phoneConnected;
    }

    // It was asked for a short while ago: maybe its answer is on its way.
    function waiting() as Boolean {
        var kept = Application.Storage.getValue("pkce");
        return kept instanceof Array && Time.now().value() - (kept[1] as Number) < KEEP;
    }

    // Asks for the sign-in on the phone. With the same verifier for a while, so an earlier notification is
    // as good as this one.
    function send() as Void {
        if (_busy) {
            return;
        }
        var now = Time.now().value();
        var verifier = waiting() ? (Application.Storage.getValue("pkce") as Array)[0] as String : text(Cryptography.randomBytes(32));
        Application.Storage.setValue("pkce", [verifier, now]);
        var hash = new Cryptography.Hash({ :algorithm => Cryptography.HASH_SHA256 });
        hash.update(StringUtil.convertEncodedString(verifier, {
            :fromRepresentation => StringUtil.REPRESENTATION_STRING_PLAIN_TEXT,
            :toRepresentation => StringUtil.REPRESENTATION_BYTE_ARRAY
        }) as ByteArray);
        Communications.makeOAuthRequest(
            Site.URL + "/auth/v1/authorize",
            { "provider" => "google", "redirect_to" => RETURN, "code_challenge" => text(hash.digest()), "code_challenge_method" => "s256" },
            RETURN,
            Communications.OAUTH_RESULT_TYPE_URL,
            { "code" => "code", "error" => "error" }
        );
    }

    // Base64 for a URL, with no padding.
    function text(bytes as ByteArray) as String {
        var c = (StringUtil.convertEncodedString(bytes, {
            :fromRepresentation => StringUtil.REPRESENTATION_BYTE_ARRAY,
            :toRepresentation => StringUtil.REPRESENTATION_STRING_BASE64
        }) as String).toCharArray();
        var out = "";
        for (var i = 0; i < c.size(); i++) {
            if (c[i] == '+') {
                out += "-";
            } else if (c[i] == '/') {
                out += "_";
            } else if (c[i] != '=' && c[i] != '\n' && c[i] != '\r') {
                out += c[i];
            }
        }
        return out;
    }

    // Disconnects the watch: ends its session on the site if it can, and forgets it here.
    function out() as Void {
        var s = Application.Storage;
        var access = s.getValue("access");
        if (access instanceof String && Store.online()) {
            Communications.makeWebRequest(Site.URL + "/auth/v1/logout?scope=local", {}, {
                :method => Communications.HTTP_REQUEST_METHOD_POST,
                :headers => { "apikey" => Site.ANON, "Authorization" => "Bearer " + access, "Content-Type" => Communications.REQUEST_CONTENT_TYPE_JSON },
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            }, (_in as SignInAnswer).method(:onOut));
        }
        var keys = ["refresh", "access", "accessExp", "uid", "rtLock", "rtDead", "pkce"];
        for (var i = 0; i < keys.size(); i++) {
            s.deleteValue(keys[i]);
        }
        Session.forgetAccount();
    }
}

class SignInAnswer {
    private var _view as MainView;

    function initialize(view as MainView) {
        _view = view;
    }

    function onMessage(m as Communications.OAuthMessage) as Void {
        var d = m.data as Dictionary?;
        var code = d != null ? d["code"] : null;
        var kept = Application.Storage.getValue("pkce");
        if (Store.linked() || SignIn._busy) {
            return;     // from an older notification
        }
        if (!(code instanceof String) || (code as String).length() == 0 || !(kept instanceof Array)) {
            _view.signIn("ההתחברות לא הושלמה.");
            return;
        }
        SignIn._busy = true;
        _view.signIn("מתחבר…");
        Communications.makeWebRequest(
            Site.URL + "/auth/v1/token?grant_type=pkce",
            { "auth_code" => code, "code_verifier" => kept[0] },
            {
                :method => Communications.HTTP_REQUEST_METHOD_POST,
                :headers => { "apikey" => Site.ANON, "Content-Type" => Communications.REQUEST_CONTENT_TYPE_JSON },
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            method(:onSession)
        );
    }

    function onSession(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null) as Void {
        SignIn._busy = false;
        if (code == 200 && data instanceof Dictionary && data["refresh_token"] instanceof String && data["access_token"] instanceof String) {
            var s = Application.Storage;
            var user = data["user"];
            var was = s.getValue("uid");
            if (was == null || !(user instanceof Dictionary) || !(was as Object).equals(user["id"])) {
                Session.forgetAccount();        // nothing from another account
            }
            Session.keep(data);
            s.deleteValue("pkce");
            _view.signedIn();
        } else {
            _view.signIn("ההתחברות נכשלה (" + code + ").");
        }
    }

    function onOut(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null) as Void {
    }
}
