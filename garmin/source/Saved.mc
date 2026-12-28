// The parts of the storage only the app itself uses. Without an annotation, so that neither the
// glance nor the background loads them: on the older watches the two share 28 KB (the glance
// there loads the background's code as well).
import Toybox.Application;
import Toybox.Lang;

module Saved {
    // The app's view: the full summary, updated by the background's lite one of the same day.
    // From a later day, the lists stay as they were until the next full one, but for the schedules.
    //
    // Reading it from flash is slow and the screens ask for it on every draw, so it is kept in
    // memory until something new is saved: drop(). (The background is another process: what
    // it saves comes with onBackgroundData.)
    function summary() as Dictionary? {
        if (Store._sum == null) {
            Store._sum = load();
        }
        return Store._sum;
    }

    function load() as Dictionary? {
        var s = Application.Storage.getValue("sum");
        var l = Application.Storage.getValue("lite");
        if (!(l instanceof Dictionary)) {
            return s instanceof Dictionary ? s : null;
        }
        var a = Application.Storage.getValue("evs");
        if (a instanceof Dictionary && Store.sameDay(a, l)) {
            l.put("ev", Store.list(a, "ev"));
        }
        if (!(s instanceof Dictionary)) {
            return l;
        }
        if (!Store.sameDay(s, l)) {
            s.remove("ev");
            s.remove("ev2");
        }
        // The locations are only in the full one.
        var full = Store.list(s, "ev");
        var ev = Store.list(l, "ev");
        for (var i = 0; i < ev.size(); i++) {
            var e = ev[i] as Array;
            var j = Store.find(full, e);
            if (j >= 0 && e.size() > 3 && (full[j] as Array).size() > 3) {
                e[3] = (full[j] as Array)[3];
            }
        }
        var keys = l.keys();
        for (var i = 0; i < keys.size(); i++) {
            s.put(keys[i], l.get(keys[i]));
        }
        return s;
    }

    function hidePrayers(hide as Boolean) as Void {
        Application.Storage.setValue("noPray", hide);
        Store._ev = null;
    }
}
