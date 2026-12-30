// The sign-in's address as a QR code, for a phone that does not show the notification (SignIn.mc).
// One size only, all that is needed: version 9 (53 squares), error correction L, up to 230 bytes, mask 0.
// Made in steps (Ticks), as it is too much work for one.
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;

class Qr {
    const N = 53;
    private const BLOCK = 116;      // bytes of data in each of the two blocks, and what is added to them
    private const EXTRA = 30;
    private const FORMAT = 0x77C4;  // L with mask 0, and version 9: both with their own correction bits
    private const VERSION = 0x09A99;

    private var _text as String;
    private var _data as ByteArray = [] as ByteArray;
    private var _extra as ByteArray = new [2 * EXTRA]b;
    private var _exp as ByteArray = new [255]b;
    private var _log as ByteArray = new [256]b;
    private var _gen as Array<Number> = [41, 173, 145, 152, 216, 31, 179, 182, 50, 48, 110, 86, 239, 96, 222, 125, 42, 173, 226, 193, 224, 130, 156, 37, 251, 216, 238, 40, 192, 180];
    private var _m as ByteArray = new [N * N]b;     // 0 light, 1 dark; 2 and 3: the same, of the frame
    private var _runs as ByteArray = []b;           // what to draw: row, from, how many
    private var _phase as Number = 0;
    private var _at as Number = 0;
    private var _bit as Number = 0;
    private var _ready as Boolean = false;

    function initialize(text as String) {
        _text = text;
        next();
    }

    private function next() as Void {
        Ticks.start(:qr, Ticks.LEAST, self, :step, false);
    }

    // Public for the timer.
    function step() as Void {
        var more = false;
        if (_phase == 0) {
            pack();
        } else if (_phase == 1) {
            more = correct();
        } else if (_phase == 2) {
            frame();
        } else if (_phase == 3) {
            more = fill();
        } else {
            more = lines();
        }
        if (!more) {
            _phase++;
            _at = 0;
        }
        if (_phase < 5) {
            next();
        } else {
            _ready = true;
            _m = []b;
            WatchUi.requestUpdate();
        }
    }

    private function pack() as Void {
        var x = 1;
        for (var i = 0; i < 255; i++) {
            _exp[i] = x;
            _log[x] = i;
            x = x << 1;
            x = x > 255 ? x ^ 0x11D : x;
        }
        var t = _text.toUtf8Array() as Array<Number>;
        var n = t.size();
        _data = new [2 * BLOCK]b;
        var left = 0x40 | (n >> 4);     // "bytes", and how many; all that follows is half a byte aside
        _data[0] = left;
        left = n & 15;
        for (var i = 0; i < n; i++) {
            _data[i + 1] = (left << 4) | (t[i] >> 4);
            left = t[i] & 15;
        }
        _data[n + 1] = left << 4;
        for (var i = n + 2; i < 2 * BLOCK; i++) {
            _data[i] = (i - n) % 2 == 0 ? 0xEC : 0x11;
        }
    }

    // Reed-Solomon, a few bytes at a time.
    private function correct() as Boolean {
        var end = _at + 12;
        for (; _at < end && _at < 2 * BLOCK; _at++) {
            var o = _at < BLOCK ? 0 : EXTRA;
            var f = (_data[_at] as Number) ^ (_extra[o] as Number);
            var l = f == 0 ? -1 : _log[f] as Number;
            for (var j = 0; j < EXTRA; j++) {
                var was = j < EXTRA - 1 ? _extra[o + j + 1] as Number : 0;
                _extra[o + j] = l < 0 ? was : was ^ (_exp[(l + _gen[j]) % 255] as Number);
            }
        }
        return _at < 2 * BLOCK;
    }

    private function put(x as Number, y as Number, dark as Boolean) as Void {
        _m[y * N + x] = dark ? 3 : 2;
    }

    // What every code of this size has.
    private function frame() as Void {
        var corners = [[3, 3], [N - 4, 3], [3, N - 4]];
        for (var i = 0; i < 3; i++) {
            square(corners[i][0], corners[i][1], 4, 3);
        }
        for (var i = 8; i < N - 8; i++) {
            put(i, 6, i % 2 == 0);
            put(6, i, i % 2 == 0);
        }
        var c = [[6, 26], [26, 6], [26, 26], [26, 46], [46, 26], [46, 46]];
        for (var i = 0; i < 6; i++) {
            square(c[i][0], c[i][1], 2, 0);
        }
        for (var i = 0; i < 15; i++) {
            var on = ((FORMAT >> i) & 1) == 1;
            // Beside the corners, twice.
            if (i < 8) {
                put(8, i < 6 ? i : i + 1, on);
                put(N - 1 - i, 8, on);
            } else {
                put(i == 8 ? 7 : 14 - i, 8, on);
                put(8, N - 15 + i, on);
            }
        }
        put(8, N - 8, true);
        for (var i = 0; i < 18; i++) {
            var on = ((VERSION >> i) & 1) == 1;
            put(N - 11 + i % 3, i / 3, on);
            put(i / 3, N - 11 + i % 3, on);
        }
    }

    // Rings around a point: light and dark by turns (`light`: the second light one, of a corner's).
    private function square(x as Number, y as Number, r as Number, light as Number) as Void {
        for (var j = -r; j <= r; j++) {
            for (var i = -r; i <= r; i++) {
                var d = i.abs() > j.abs() ? i.abs() : j.abs();
                if (x + i >= 0 && y + j >= 0 && x + i < N && y + j < N) {
                    put(x + i, y + j, light == 0 ? d != 1 : d != 2 && d != 4);
                }
            }
        }
    }

    // The bytes in turn from each block, in pairs of columns, up and down from the right.
    private function fill() as Boolean {
        for (var k = 0; k < 2; k++, _at++) {
            var x = N - 1 - 2 * _at;
            x = x <= 6 ? x - 1 : x;
            for (var i = 0; i < 2 * N; i++) {
                var y = _at % 2 == 0 ? N - 1 - i / 2 : i / 2;
                var p = y * N + x - i % 2;
                if (_m[p] as Number > 1) {
                    continue;
                }
                var b = _bit >> 3;
                var v = 0;
                if (b < 2 * BLOCK) {
                    v = _data[b % 2 * BLOCK + b / 2] as Number;
                } else if (b < 2 * (BLOCK + EXTRA)) {
                    b -= 2 * BLOCK;
                    v = _extra[b % 2 * EXTRA + b / 2] as Number;
                }
                v = (v >> (7 - (_bit & 7))) & 1;
                _bit++;
                _m[p] = (x - i % 2 + y) % 2 == 0 ? 1 - v : v;
            }
        }
        return _at < (N - 1) / 2;
    }

    private function lines() as Boolean {
        for (var k = 0; k < 6 && _at < N; k++, _at++) {
            var from = -1;
            for (var x = 0; x <= N; x++) {
                var dark = x < N && (_m[_at * N + x] as Number) % 2 == 1;
                if (dark && from < 0) {
                    from = x;
                } else if (!dark && from >= 0) {
                    _runs.addAll([_at, from, x - from]b);
                    from = -1;
                }
            }
        }
        return _at < N;
    }

    function ready() as Boolean {
        return _ready;
    }

    // How large a square is: the code's corners stay inside a round screen, with some white around them.
    static function size() as Number {
        return Ui.rect ? Ui.width / 61 : (Ui.width * 0.7071 / 56).toNumber();
    }

    // In black, its middle at the screen's.
    function draw(dc as Dc) as Void {
        var k = size();
        var x = (dc.getWidth() - N * k) / 2;
        var y = (dc.getHeight() - N * k) / 2;
        var r = _runs;
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        for (var i = 0; i < r.size(); i += 3) {
            dc.fillRectangle(x + (r[i + 1] as Number) * k, y + (r[i] as Number) * k, (r[i + 2] as Number) * k, k);
        }
    }
}
