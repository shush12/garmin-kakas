// The app's one timer. A watch gives an app three at most, and one more does not throw: it closes the app
// ("Too Many Timers Error", which no try catches). So the clock, what is to run in a moment, and the steps
// of long work (DirectBase.later()) all wait here for the same one, and only a glide has its own.
// The app only: the background has no timers.
import Toybox.Lang;
import Toybox.System;
import Toybox.Timer;

module Ticks {
    const LEAST = 50;       // ms: a timer cannot be shorter

    var _list as Array<Array> = [] as Array<Array>;     // [when, what to call, its key or null, every (or 0), its object]
    var _timer as Timer.Timer? = null;
    var _ear as Ticker? = null;

    // Calls `what` of `owner` in `ms`, once or each time. One with the same key, if it waits, gives way.
    function start(key as Symbol?, ms as Number, owner as Object, what as Symbol, again as Boolean) as Void {
        for (var i = _list.size() - 1; key != null && i >= 0; i--) {
            if (_list[i][2] == key) {
                _list.remove(_list[i]);
            }
        }
        _list.add([System.getTimer() + ms, new Lang.Method(owner, what), key, again ? ms : 0, owner]);
        arm();
    }

    function arm() as Void {
        if (_timer == null) {
            _timer = new Timer.Timer();
            _ear = new Ticker();
        }
        var next = first();
        (_timer as Timer.Timer).stop();
        if (next >= 0) {
            var ms = (_list[next][0] as Number) - System.getTimer();
            (_timer as Timer.Timer).start((_ear as Ticker).method(:onTimer), ms > LEAST ? ms : LEAST, false);
        }
    }

    // The one due first. (By differences: the watch's milliseconds wrap round.)
    function first() as Number {
        var at = -1;
        for (var i = 0; i < _list.size(); i++) {
            if (at < 0 || (_list[i][0] as Number) - (_list[at][0] as Number) < 0) {
                at = i;
            }
        }
        return at;
    }

    // One at a time, however late: the watch stops an app that works too long without a pause.
    function run() as Void {
        var i = first();
        if (i >= 0 && (_list[i][0] as Number) - System.getTimer() <= 5) {
            var it = _list[i];
            if (it[3] as Number > 0) {
                it[0] = System.getTimer() + (it[3] as Number);
            } else {
                _list.remove(it);
            }
            arm();
            (it[1] as Method).invoke();
        } else {
            arm();
        }
    }
}

// A module has no method() to give the timer.
class Ticker {
    function initialize() {
    }

    function onTimer() as Void {
        Ticks.run();
    }
}

// A step of our own in a list of requests: it comes to onAnswer() like an answer, in a moment.
class Later {
    private var _to as DirectBase;
    private var _context as Array;

    function initialize(to as DirectBase, context as Array) {
        _to = to;
        _context = context;
    }

    function go() as Void {
        _to.onAnswer(200, null, _context);
    }
}
