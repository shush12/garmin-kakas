// What the glance and the app show of the summary, and the texts they share. Apart from Store, since the background
// loads all of that, and has no memory to spare for what it does not use.
import Toybox.Lang;

(:glance)
module Show {
    // Today's summary, but more than an hour old (the phone has not been reachable), or half an
    // hour late if the user set to fetch less often.
    function old(sum) as Boolean {
        if (sum == null || !Store.today().equals(sum.get("day"))) {
            return false;
        }
        var upd = Store.minutes(sum.get("upd"));
        var late = Store.every() + 30;
        return upd >= 0 && Store.nowMinutes() - upd > (late > 60 ? late : 60);
    }

    // What the glance says when it has no event to show.
    function nextLine(sum) as String {
        if (!Store.linked()) {
            return "פתחו כדי לחבר את הקקסיה";
        }
        if (sum == null) {
            return "ממתין לנתונים…";
        }
        return Store.today().equals(sum.get("day")) ? "אין עוד אירועים" : "עוד לא עודכן היום";
    }

    // The events to show first, as their places in `ev`: all that are on now, the first to end
    // first (so what lasts all day comes last); if none is, the next one, with any that start
    // at the same time. Empty if there are no more today. With "skip breaks" on, a break or a
    // meal gives way to a real event, on now or later, but not to the lights out at the day's end: in the evening
    // dinner is what is next.
    function current(ev as Array, now as Number) as Array<Number> {
        var real = pick(ev, now, Store.skipOn());
        return real.size() > 0 ? real : pick(ev, now, false);
    }

    function pick(ev as Array, now as Number, skip as Boolean) as Array<Number> {
        var on = [] as Array<Number>;
        var next = [] as Array<Number>;
        var first = 9999;
        for (var i = 0; i < ev.size(); i++) {
            var e = ev[i] as Array;
            var start = Store.minutes(e[0]);
            if (start < 0 || Store.isOver(e, now) || (skip && (Store.filler(e) || lightsOut(e)))) {
                continue;
            }
            if (start <= now) {
                var at = on.size();
                on.add(i);
                while (at > 0 && Store.endOf(ev[on[at - 1]] as Array) > Store.endOf(e)) {
                    on[at] = on[at - 1];
                    at--;
                }
                on[at] = i;
            } else if (start < first) {
                first = start;
                next = [i] as Array<Number>;
            } else if (start == first) {
                next.add(i);
            }
        }
        return on.size() > 0 ? on : next;
    }

    // A length of time in minutes: "דקה", "38 דק׳", "שעה", "1:25 שע׳".
    function span(n as Number) as String {
        if (n == 1) {
            return "דקה";
        }
        var nb = (0xA0 as Number).toChar().toString();  // keeps the number with its unit
        if (n < 60) {
            return n + nb + "דק׳";
        }
        return n == 60 ? "שעה" : (n / 60) + ":" + (n % 60).format("%02d") + nb + "שע׳";
    }

    function isNow(e as Array, now as Number) as Boolean {
        var start = Store.minutes(e[0]);
        return start >= 0 && start <= now && !Store.isOver(e, now);
    }

    function lightsOut(e as Array) as Boolean {
        return e[2] instanceof String && (e[2] as String).find("כיבוי אור") != null;
    }

    function num(d, key as String) as Number {
        var v = d == null ? null : d.get(key);
        return v instanceof Number ? v : 0;
    }

    // All that is open, in one number.
    function total(sum) as Number {
        return num(sum, "inq") + num(sum, "lt") + num(sum, "dt") + num(sum, "mb") + num(sum, "pl") + num(sum, "fm");
    }
}
