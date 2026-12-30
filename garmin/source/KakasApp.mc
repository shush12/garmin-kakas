// Kakas for Garmin: a glance with the event now or next and what is open, and a home screen
// (the event now or next, open items, messages), each part opening its own screen.
// The watch reads kakas.org itself, as the user, who signs in on the phone (SignIn.mc).
import Toybox.Application;
import Toybox.Background;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.System;
import Toybox.WatchUi;

(:background, :glance)
class KakasApp extends Application.AppBase {
    private var _view = null;   // the home screen, while the app is open

    function initialize() {
        AppBase.initialize();
    }

    function onStart(state as Dictionary?) as Void {
    }

    (:typecheck([disableBackgroundCheck, disableGlanceCheck]))
    function onStop(state as Dictionary?) as Void {
        if (_view != null) {
            (_view as MainView).closed();
        }
    }

    (:typecheck([disableBackgroundCheck, disableGlanceCheck]))
    function getInitialView() as [Views] or [Views, InputDelegates] {
        Application.Storage.deleteValue("token");    // an earlier version's
        Alerts.scheduleNext();
        Alerts.renewGlance();   // by hand, opening the app does not fetch
        var view = new MainView();
        _view = view;
        SignIn.listen(view);
        return [view, new MainDelegate(view)];
    }

    (:typecheck(disableBackgroundCheck))
    function getGlanceView() as [GlanceView] or [GlanceView, GlanceViewDelegate] or Null {
        Store.schedule();
        return [new KakasGlance()];
    }

    (:typecheck(disableGlanceCheck), :fullcolor)
    function getServiceDelegate() as [ServiceDelegate] {
        return [new RollService()];     // sends a roll call first, if one waits
    }

    (:typecheck(disableGlanceCheck), :fewcolor)
    function getServiceDelegate() as [ServiceDelegate] {
        return [new KakasService()];
    }

    // The settings on the phone: the address of a sign-in (SignIn.mc). Also called for the glance.
    (:typecheck([disableBackgroundCheck, disableGlanceCheck]))
    function onSettingsChanged() as Void {
        if (_view != null) {
            SignIn.pasted();
        }
    }

    // The background already saved what it fetched: read it again and redraw what is open.
    (:typecheck([disableBackgroundCheck, disableGlanceCheck]))
    function onBackgroundData(data as PersistableType) as Void {
        if (_view != null) {
            (_view as MainView).reload();
        } else {
            Store.drop();
            WatchUi.requestUpdate();    // the glance
        }
    }
}

// Every 15 minutes, or as the user set, even when the app is closed: fetch a small summary and
// save it, so the glance is fresh the moment it is shown. Also runs just for an alert.
(:background)
class KakasService extends System.ServiceDelegate {
    function initialize() {
        ServiceDelegate.initialize();
    }

    private var _direct = null;

    function onTemporalEvent() as Void {
        // A next run is set before anything else, so a failed fetch does not stop the runs.
        Alerts.scheduleNext();
        // Not time to fetch (this run is for an alert), or no phone, where the request would only
        // wait to fail: work from the saved summary.
        if (Store.linked() && (Alerts.untilFetch() != 0 || !Store.online())) {
            Alerts.renewGlance();
            Alerts.run();
            Background.exit(null);
            return;
        }
        _direct = new Direct(method(:onDirect));
        (_direct as Direct).start();
    }

    // Alerts work from the saved summary, so they still come when the fetch failed.
    function onDirect(err as String?) as Void {
        if (Store.linked()) {
            Alerts.run();
        }
        Background.exit(err == null ? 200 : 0);
    }
}
