// The finished picture of a screen, kept to show again. The watch draws a screen anew when it slides in
// or out (twice), and copying a picture is much quicker than drawing it.
import Toybox.Graphics;
import Toybox.Lang;

(:fullcolor)
class Frame {
    private var _ref as BufferedBitmapReference? = null;
    private var _key as String? = null;
    private var _of = null;
    private var _off = false;       // no room for one on this watch

    function initialize() {
    }

    // Is the picture kept the one of `key` and the summary `of`?
    function holds(key as String, of) as Boolean {
        return key.equals(_key) && of == _of && bitmap() != null;
    }

    private function bitmap() as BufferedBitmap? {
        return _ref == null ? null : (_ref as BufferedBitmapReference).get() as BufferedBitmap?;
    }

    function show(dc as Dc) as Void {
        var b = bitmap();
        if (b != null) {
            dc.drawBitmap(0, 0, b);
        }
    }

    // Where to draw a new one, or null: straight on the screen, then.
    function begin() as Dc? {
        _key = null;
        if (_off || !(Graphics has :createBufferedBitmap)) {
            return null;
        }
        var b = bitmap();
        if (b == null) {
            try {
                _ref = Graphics.createBufferedBitmap({ :width => Ui.width, :height => Ui.height });
                b = bitmap();
            } catch (e) {
                _off = true;
            }
        }
        return b == null ? null : b.getDc();
    }

    function done(key as String, of) as Void {
        _key = key;
        _of = of;
    }
}

// The older watches have no memory for it, and nothing slides there.
(:fewcolor)
class Frame {
    function initialize() {
    }

    function holds(key as String, of) as Boolean {
        return false;
    }

    function show(dc as Dc) as Void {
    }

    function begin() as Dc? {
        return null;
    }

    function done(key as String, of) as Void {
    }
}
