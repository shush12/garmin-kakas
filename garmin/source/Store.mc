// What the watch keeps: the last summary, plus the little clock helpers the glance and the page share. What only the app
// uses is in Saved, since the glance loads all of this file and has little memory.
import Toybox.Application;
import Toybox.Background;
import Toybox.Lang;
import Toybox.System;
import Toybox.Time;
import Toybox.Time.Gregorian;

(:background, :glance)
module Store {
    const REFRESH = 15;     // minutes between background runs, unless set to fetch less often

    // Is the user signed in?
    function linked() as Boolean {
        return Login.linked();
    }

    // The summary is kept in parts, because the glance and the background have only
    // 32 KB on the older watches (Forerunner 245 Music, 745, 945) and a full summary does not
    // fit there: "sum" is the app's last full summary, "lite" the background's since then
    // (today only, counts without lists), and "gl" the little the glance shows. "evs" is the whole day's
    // events, since the lite summary has only those still to come.
    function forget() as Void {
        drop();
        Application.Storage.deleteValue("sum");
        Application.Storage.deleteValue("lite");
        Application.Storage.deleteValue("gl");
        Application.Storage.deleteValue("evs");
        Application.Storage.deleteValue("got");
        Application.Storage.deleteValue("full");
    }

    // The full summary (Saved.summary() reads it) and its events(), until drop().
    var _sum = null;
    var _ev = null;

    function drop() as Void {
        _sum = null;
        _ev = null;
    }

    // What the glance reads: its own small copy. A watch that updated the app has none until
    // the next fetch: until then, "waiting for data". (Saved has the rest of the storage.)
    function glance() as Dictionary? {
        var g = Application.Storage.getValue("gl");
        return g instanceof Dictionary ? g : null;
    }

    // A new summary. Neither save loads the full one: the background could not. It has little room for a whole day
    // here, so nothing is in memory longer than it is needed.
    function save(d as Dictionary, lite as Boolean) as Void {
        drop();
        Application.Storage.setValue("got", Time.now().value());    // for Alerts.untilFetch()
        var prev = Application.Storage.getValue("gl");
        if (prev instanceof Dictionary) {
            prev.remove("ev");              // only its counts are needed
        }
        var ev = list(d, "ev");
        if (lite) {
            d.remove("ev");                 // "evs" has them
        }
        var all = [] as Array;
        for (var i = 0; i < ev.size(); i++) {
            all.add(pack(ev[i]));
            if (lite) {
                ev[i] = null;
            }
        }
        if (lite) {
            var a = Application.Storage.getValue("evs");
            if (a instanceof Dictionary && sameDay(a, d)) {
                all = keepPast(list(a, "ev"), all);
            }
            a = null;
        }
        Application.Storage.setValue("evs", { "day" => d.get("day"), "ev" => all } as Dictionary<String, Application.PropertyValueType>);
        Application.Storage.setValue("gl", glanceOf(d, prev instanceof Dictionary ? prev : null, all));
        if (lite) {
            Application.Storage.setValue("lite", d);
        } else {
            Application.Storage.setValue("full", Time.now().value());
            Application.Storage.setValue("sum", d);
            Application.Storage.deleteValue("lite");
        }
    }

    // An event in "evs" is one text, "08:3009:15aTitle": start, end, kind and title, without the location, which only
    // "sum" has. As arrays, a day of 30 needed more memory to save than the background has. (Up to 1.6.2 they were.)
    function pack(e) as String {
        if (e instanceof String) {
            return e;
        }
        var a = e as Array;
        var kind = a.size() > 4 && a[4] instanceof String && (a[4] as String).length() == 1 ? a[4] as String : " ";
        return five(a[0]) + five(a[1]) + kind + a[2];
    }

    function five(v) as String {
        return v instanceof String && v.length() == 5 ? v : "     ";
    }

    function unpack(v) as Array {
        if (!(v instanceof String)) {
            return v as Array;
        }
        var out = [v.substring(0, 5), v.substring(5, 10), v.substring(11, v.length()), "", v.substring(10, 11)] as Array<String>;
        for (var i = 0; i < 5; i++) {
            if (i != 2 && out[i].find(" ") == 0) {
                out[i] = "";
            }
        }
        return out;
    }

    // "evs", with its events as arrays, or null.
    function whole() as Dictionary? {
        var a = Application.Storage.getValue("evs");
        if (!(a instanceof Dictionary)) {
            return null;
        }
        var ev = list(a, "ev");
        for (var i = 0; i < ev.size(); i++) {
            ev[i] = unpack(ev[i]);
        }
        return a;
    }

    // The background's counts, which come after its events. One that failed stays as it was.
    function count(d as Dictionary) as Void {
        var to = ["lite", "gl"];
        for (var i = 0; i < to.size(); i++) {
            var was = Application.Storage.getValue(to[i]);
            if (was instanceof Dictionary) {
                var keys = d.keys();
                for (var k = 0; k < keys.size(); k++) {
                    was.put(keys[k], d.get(keys[k]));
                }
                Application.Storage.setValue(to[i], was as Dictionary<String, Application.PropertyValueType>);
            }
        }
        drop();
    }

    // How many of the next events the glance gets: fewer where it has little memory.
    (:fullcolor) const GLANCE_EVENTS = 10;
    (:fewcolor) const GLANCE_EVENTS = 6;

    // The glance's keys, and the next events as [start, end, title], with the kind only for a
    // break or a meal. The glance has about 4 KB for all of it on the older watches, so a title
    // is cut to 32 characters (it has two short lines at most). A lite summary comes without
    // the counts, and never has some (feedback, "mb"): those stay as they were.
    function glanceOf(d as Dictionary, prev as Dictionary?, all as Array) as Dictionary {
        var g = {} as Dictionary<String, Object>;
        var keys = ["day", "upd", "inq", "lt", "dt", "mb", "pl", "fm"];
        for (var i = 0; i < keys.size(); i++) {
            var v = d.get(keys[i]);
            if (v == null && prev != null) {
                v = (prev as Dictionary).get(keys[i]);
            }
            if (v != null) {
                g.put(keys[i], v as Object);
            }
        }
        var now = nowMinutes();
        var out = [] as Array;
        for (var i = 0; i < all.size() && out.size() < GLANCE_EVENTS; i++) {
            var e = unpack(all[i]);
            if (!isOver(e, now)) {
                var title = e[2] as String;
                if (title.length() > 32) {
                    title = title.substring(0, 32) as String;
                }
                out.add(filler(e) ? [e[0], e[1], title, "", e[4]] : [e[0], e[1], title]);
            }
        }
        g.put("ev", out);
        return g;
    }

    function sameDay(a as Dictionary, b as Dictionary) as Boolean {
        var day = a.get("day");
        return day != null && day.equals(b.get("day"));
    }

    // How many of the events still to come the background reads: it has little memory.
    const LITE = 12;

    // The lite list is the next events, LITE at most: the ones already over stay from `old`, and if there may be more
    // than the background read, so do those after its last one. In their place by start time (both are sorted by it, and packed).
    function keepPast(old as Array, fresh as Array) as Array {
        var now = nowMinutes();
        var last = fresh.size() < LITE ? 9999 : minutes(fresh[fresh.size() - 1]);
        var out = [] as Array;
        var j = 0;
        for (var i = 0; i <= fresh.size(); i++) {
            var f = i < fresh.size() ? minutes(fresh[i]) : 9999;
            while (j < old.size()) {
                var o = pack(old[j]);
                var start = minutes(o);
                if (start > f) {
                    break;
                }
                if ((start >= last || isOver(unpack(o), now)) && !holds(fresh, o)) {
                    out.add(o);
                }
                j++;
            }
            if (i < fresh.size()) {
                out.add(fresh[i]);
            }
        }
        return out;
    }

    // Is there an event with the same start and title? Packed, all of them.
    function holds(list as Array, o as String) as Boolean {
        var start = o.substring(0, 5) as String;
        var title = o.substring(11, o.length()) as String;
        for (var i = 0; i < list.size(); i++) {
            var x = list[i] as String;
            if (start.equals(x.substring(0, 5)) && title.equals(x.substring(11, x.length()))) {
                return true;
            }
        }
        return false;
    }

    // The index in `list` of an event with the same start and title as `e`, or -1.
    function find(list as Array, e as Array) as Number {
        for (var i = 0; i < list.size(); i++) {
            var x = list[i] as Array;
            if ((e[0] as String).equals(x[0]) && (e[2] as String).equals(x[2])) {
                return i;
            }
        }
        return -1;
    }

    // Is there a way to the internet: the phone, or the watch's own (LTE)?
    function online() as Boolean {
        var ds = System.getDeviceSettings();
        return ds.phoneConnected || (ds has :connectionAvailable && ds.connectionAvailable);
    }

    // From the glance, which has no memory for the day's events: only makes sure that a
    // background run is set. The background and the app set the exact times (Alerts.scheduleNext).
    // With "only by hand", none set can be right: there may be no alert left today.
    function schedule() as Void {
        if (linked() && every() != 0 && Background.getTemporalEventRegisteredTime() == null) {
            Background.registerForTemporalEvent(new Time.Duration(REFRESH * 60));
        }
    }

    // ---------- settings, kept on the watch (the settings menu) ----------

    // Minutes between fetches, to save battery: 15 (unless set), 30, 60 or 180.
    // 0 is only by hand: nothing fetches until the user asks, not even opening the app.
    function every() as Number {
        var v = Application.Storage.getValue("sEvery");
        return v instanceof Number ? v : REFRESH;
    }

    // Minutes before an event to alert, 0 for no alerts. 5 unless set.
    function alertLead() as Number {
        var v = Application.Storage.getValue("sAlert");
        return v instanceof Number ? v : 5;
    }

    // Leave breaks, meals and prayers out of "next" and the alerts. On unless set.
    function skipOn() as Boolean {
        return Application.Storage.getValue("sSkip") != false;
    }

    // A wake-up with the day's first event, a while before it. On unless set.
    function briefOn() as Boolean {
        return Application.Storage.getValue("sBrief") != false;
    }

    // A break, a meal or prayers (the kind, ev[4], is from Direct).
    function filler(e as Array) as Boolean {
        return e.size() > 4 && ("b".equals(e[4]) || "m".equals(e[4]));
    }

    // The day's first event that counts (breaks and meals skipped when that is on), or null.
    function firstReal(ev as Array, skip as Boolean) as Array? {
        for (var i = 0; i < ev.size(); i++) {
            var e = ev[i] as Array;
            if (minutes(e[0]) >= 0 && !(skip && filler(e))) {
                return e;
            }
        }
        return null;
    }

    function today() as String {
        var i = Gregorian.info(Time.now(), Time.FORMAT_SHORT);
        return Lang.format("$1$-$2$-$3$", [i.year, (i.month as Number).format("%02d"), i.day.format("%02d")]);
    }

    function nowMinutes() as Number {
        var c = System.getClockTime();
        return c.hour * 60 + c.min;
    }

    // "08:30" to 510; anything else to -1.
    function minutes(s) as Number {
        if (!(s instanceof String) || s.length() < 5) {
            return -1;
        }
        var h = s.substring(0, 2).toNumber();
        var m = s.substring(3, 5).toNumber();
        return (h == null || m == null) ? -1 : h * 60 + m;
    }

    function list(d, key as String) as Array {
        var v = d == null ? null : d.get(key);
        return v instanceof Array ? v : [];
    }

    // The day's events to show: all of them, or without the prayers if the user hid those (in
    // the watch's menu). What is saved always has them, so turning it back is immediate.
    function events(sum) as Array {
        var kept = sum != null && sum == _sum;
        if (kept && _ev != null) {
            return _ev as Array;
        }
        var ev = list(sum, "ev");
        if (prayersHidden()) {
            ev = withoutPrayers(ev);
        }
        if (kept) {
            _ev = ev;
        }
        return ev;
    }

    function withoutPrayers(ev as Array) as Array {
        var out = [];
        for (var i = 0; i < ev.size(); i++) {
            if (!isPrayer(ev[i] as Array)) {
                out.add(ev[i]);
            }
        }
        return out;
    }

    function prayersHidden() as Boolean {
        return Application.Storage.getValue("noPray") == true;
    }

    // The site does not mark prayers, so they are told by the title. When in doubt an event
    // stays: a prayer shown is better than a lesson missed.
    function isPrayer(e as Array) as Boolean {
        if (!(e[2] instanceof String)) {
            return false;
        }
        var t = e[2] as String;
        if (t.find("תפיל") != null || t.find("שחרית") != null) {
            // Not a meal with a prayer, a lesson about one, or what comes after one.
            var keep = ["ארוח", "שיעור", "אחרי", "לאחר"];
            for (var i = 0; i < keep.size(); i++) {
                if (t.find(keep[i]) != null) {
                    return false;
                }
            }
            return true;
        }
        // These have other meanings too (a moderator, Arabic), so they must be the whole title:
        // "מנחה", "מנחה וערבית", "ערבית 19:30".
        if (t.length() > 24) {
            return false;
        }
        var chars = t.toCharArray();
        var word = "";
        var found = "";
        for (var i = 0; i <= chars.size(); i++) {
            var c = i < chars.size() ? chars[i].toNumber() : 0;
            if (c >= 0x5D0 && c <= 0x5EA) {
                word += chars[i];
            } else if (word.length() > 0) {
                if (!word.equals("מנחה") && !word.equals("ערבית") && !word.equals("וערבית") && !word.equals("מעריב") && !word.equals("ומעריב")) {
                    return false;
                }
                found = found.length() == 0 ? word : "+";
                word = "";
            }
        }
        // "ערבית" alone before the afternoon is an Arabic lesson.
        return found.length() > 0 && !(found.equals("ערבית") && minutes(e[0]) < 960);
    }

    // The minute an event ends, or -1 if it does not say. One that ends at midnight or after it
    // ("22:00" to "00:00") lasts to the end of the day.
    function end(e as Array) as Number {
        var start = minutes(e[0]);
        var m = minutes(e[1]);
        return m < 0 || m == start ? -1 : (m < start ? 1440 : m);
    }

    // The same, or an hour after its start if it does not say.
    function endOf(e as Array) as Number {
        var m = end(e);
        return m >= 0 ? m : minutes(e[0]) + 60;
    }

    // An event is over at its end, or an hour after its start if it has no end.
    function isOver(e as Array, now as Number) as Boolean {
        return (minutes(e[0]) >= 0 || minutes(e[1]) >= 0) && endOf(e) <= now;
    }
}
