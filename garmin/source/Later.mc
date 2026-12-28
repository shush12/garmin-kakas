// Work that needs no answer from the site, as a step of its own in a list of requests (DirectBase.later()).
// The watch stops an app that works too long at a time, whatever it was doing, so long work goes in steps.
// The app only: the background has no timers.
import Toybox.Lang;
import Toybox.Timer;

class Later {
    private var _to as DirectBase?;
    private var _context as Array;
    private var _timer as Timer.Timer = new Timer.Timer();

    function initialize(to as DirectBase, context as Array) {
        _to = to;
        _context = context;
    }

    // False if the watch has no timer left for it.
    function start() as Boolean {
        try {
            _timer.start(method(:go), 50, false);
            return true;
        } catch (e) {
            return false;
        }
    }

    function go() as Void {
        var to = _to as DirectBase;
        _to = null;             // it holds this one: the two would keep each other in memory
        to.onAnswer(200, null, _context);
    }
}
