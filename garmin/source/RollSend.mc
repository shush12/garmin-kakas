// The background's part of the roll call (Roll.mc): sends a count made without the phone once it
// is back, also when the app is closed. Not on the older watches, where the glance loads the
// background's code too and has no memory left: there the count is sent when the app opens.
import Toybox.Application;
import Toybox.Background;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.Time;

(:background, :fullcolor)
module RollSend {
    // Is there a count that the site does not have yet? Not if an answer
    // waits for the app ("rca"), or the app has to check whose team it is ("rcd").
    function waiting() as Boolean {
        var q = Application.Storage.getValue("rcq");
        // Nor what the background has no memory for (a team of 40): that is for the app.
        return q instanceof Dictionary && !(q.get("t") as Object).equals(Application.Storage.getValue("rcx")) && Application.Storage.getValue("rca") == null && Application.Storage.getValue("rcd") == null
            && Time.now().value() - (q.get("t") as Number) < 43200;
    }
}

(:background, :fullcolor)
class RollService extends KakasService {
    private var _q = null;
    private var _direct = null;

    function initialize() {
        KakasService.initialize();
    }

    function onTemporalEvent() as Void {
        // With the app open, the app sends what was just changed.
        if (!RollSend.waiting() || !Store.linked() || !Store.online()
            || Time.now().value() - ((Application.Storage.getValue("rcq") as Dictionary).get("t") as Number) < 10) {
            KakasService.onTemporalEvent();
            return;
        }
        var q = Application.Storage.getValue("rcq") as Dictionary;
        q.put("now", Time.now().value());
        _q = q;
        _direct = new DirectRoll(q, true, method(:onRoll));
        (_direct as DirectRoll).start();
    }

    // The app takes the answer in (Roll.settle()).
    function onRoll(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null) as Void {
        if (code == 200 && data instanceof Dictionary) {
            Application.Storage.setValue("rca", { "q" => _q, "a" => data } as Dictionary<String, Application.PropertyValueType>);
        } else if (code == Communications.NETWORK_RESPONSE_OUT_OF_MEMORY || code == Communications.NETWORK_RESPONSE_TOO_LARGE) {
            Application.Storage.setValue("rcx", (_q as Dictionary).get("t") as Number);
        }
        _q = null;
        // Its many requests leave too little of the run's 30 seconds for the summary's: that is for
        // the next run.
        Alerts.renewGlance();
        Alerts.run();
        Background.exit(null);
    }
}
