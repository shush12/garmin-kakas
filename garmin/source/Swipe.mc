// A finger going sideways, for the screens that open and close by it. It counts as soon as the way is
// clear, not when the finger is lifted: waiting for that felt slow. The same finger still comes after
// that as a drag, a swipe and BACK, maybe to the screen it opened: echo() tells those apart.
import Toybox.Lang;
import Toybox.System;
import Toybox.WatchUi;

module Swipe {
    const ECHO = 450;       // how long after it counted the rest of a swipe may come, in ms
    const QUICK = 250;      // a finger that crossed a fifth of the screen in less is about to be lifted

    var _x = 0;
    var _y = 0;
    var _at = 0;            // when the finger came down
    var _down = false;      // it did, and has not counted yet
    var _acted = -10000;

    // Is this the rest of a swipe that has already counted?
    function echo() as Boolean {
        var ms = System.getTimer() - _acted;
        return ms >= 0 && ms < ECHO;
    }

    function acted() as Void {
        _acted = System.getTimer();
        _down = false;
    }

    // The screen it opens is ready. That may have taken long, and the rest of the swipe waited for it: late,
    // it would be a BACK that closes the new screen at once.
    function after() as Void {
        _acted = System.getTimer();
    }

    // -1: to the left, 1: to the right, once in a drag; else 0. `sure`: only a quick finger counts
    // before it is lifted (what opens cannot tell when it is).
    (:fullcolor)
    function way(evt as WatchUi.DragEvent, sure as Boolean) as Number {
        var t = evt.getType();
        var at = evt.getCoordinates();
        var ms = System.getTimer();
        if (t == WatchUi.DRAG_TYPE_START) {
            _x = at[0];
            _y = at[1];
            _at = ms;
            _down = true;
            _acted = -10000;        // a new finger
            return 0;
        }
        if (!_down) {
            if (echo()) {
                _acted = ms;        // still on the screen
            }
            return 0;
        }
        var stop = t == WatchUi.DRAG_TYPE_STOP;
        var dx = at[0] - _x;
        var dy = (at[1] - _y).abs();
        var far = dx.abs() > dy * 3 / 2 && dx.abs() > Ui.width / 12;
        if (dy > Ui.width / 12 && dy > dx.abs()) {
            _down = false;          // up or down, to its end
        }
        if (stop) {
            _down = false;
        }
        return far && (stop || !sure || (ms - _at < QUICK && dx.abs() > Ui.width / 5)) ? (dx < 0 ? -1 : 1) : 0;
    }
}
