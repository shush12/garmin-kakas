// The server build's stand-ins for the direct build's code (mode/direct-src), so the shared code
// compiles. They are never run here (Mode.DIRECT is false), and they keep the thousand-odd lines of
// the real ones out of the build everyone installs.
import Toybox.Lang;

(:background)
class Direct {
    var since = 0;
    var dead = false;

    function initialize(lite as Boolean, done as Method) {
    }

    function start() as Void {
    }
}

(:background)
class DirectRoll {
    var since = 0;
    var dead = false;

    function share() as Void {
    }

    function idle() as Boolean {
        return true;
    }

    function initialize(q as Dictionary, bg as Boolean, done as Method) {
    }

    function start() as Void {
    }
}

(:background, :glance)
module Login {
    function linked() as Boolean {
        return false;
    }
}

module RollKept {
    var again = false;
}

module SignIn {
    function listen(view as MainView) as Void {
    }

    function send(again as Boolean) as Void {
    }

    function out() as Void {
    }
}
