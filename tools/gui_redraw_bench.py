#!/usr/bin/env python3
"""Count canvas work done by the analysis board for typical interactions.

Runs the GUI headlessly on the fake Tk used by the tests, with a canvas that
counts every call, and drives the same scripted scenario for each gui module
given on the command line (default: ./gui.py).

    python3 tools/gui_redraw_bench.py                    # current gui.py
    python3 tools/gui_redraw_bench.py old_gui.py gui.py  # compare two versions

The numbers are canvas items created / canvas calls made, which is what Tk
spends its time on (each created item is allocated, laid out and drawn).
Glyph pieces are used (no Pillow), so one piece = 5 text items; with Pillow
installed a piece is a single image item, which shrinks both columns.
"""
import importlib.util
import os
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tests", "python"))
sys.path.insert(0, ROOT)

import fake_tk  # noqa: E402

tk = fake_tk.install()


class Ev:
    def __init__(self, x, y):
        self.x, self.y = x, y


class CountingCanvas(fake_tk._Widget):
    def __init__(self, *a, **kw):
        super().__init__(*a, **kw)
        self.creates = 0
        self.calls = 0

    def __getattr__(self, name):
        if name.startswith("__"):
            raise AttributeError(name)

        def f(*a, **k):
            self.calls += 1
            if name.startswith("create_"):
                self.creates += 1
            return None
        return f


tk.Canvas = CountingCanvas


def load(path, tag):
    spec = importlib.util.spec_from_file_location("gui_%s" % tag, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def run(path, tag):
    gui = load(path, tag)
    from pygen import FakeEngine
    app = gui.App(fake_tk._Tk(), ["fake"], have_pil=False)
    app.engine = FakeEngine()
    app.animate.set(False)
    app._layout_canvas(900, 760)
    app.ensure_legal(0)
    t0 = time.time()
    while app.view not in app.legal_cache and time.time() - t0 < 10:
        app._poll()
        time.sleep(0.002)
    cv = app.canvas
    app.draw()
    rows = []

    def measure(label, fn, n=1):
        c0, k0 = cv.creates, cv.calls
        t = time.perf_counter()
        for i in range(n):
            fn(i)
        dt = (time.perf_counter() - t) / n * 1e6
        rows.append((label, (cv.creates - c0) / n, (cv.calls - k0) / n, dt))

    S = app.S
    x0, y0 = app._sq_xy("e2")
    x0, y0 = x0 + S // 2, y0 + S // 2
    measure("redraw, nothing changed", lambda i: app.draw(), 20)
    measure("press on e2 (select)", lambda i: app.on_press(Ev(x0, y0)))
    measure("drag motion (per event)", lambda i: app.on_drag(Ev(x0 + 5 + i % 7, y0 - i * S // 20)), 40)
    app.drag = None
    if hasattr(app, "_drop_float"):
        app._drop_float()
    app.selected = None
    app.draw()
    app.engine_on.set(True)
    info = "info depth 12 score cp 31 nodes 120000 nps 400000 pv e2e4 e7e5 g1f3"
    token = ("live", app.live_token, app.view)
    measure("engine info line", lambda i: app._on_info(token, info), 20)
    app.engine_on.set(False)

    # one animation frame: start a slide and time the frames the old code drew
    def anim_frame(i):
        if hasattr(app, "_float_to"):
            if app._float is None:
                app._lift("P", x0, y0, "anim")
            app._float_to(x0, y0 - i)
        else:
            app.anim = {"piece": "P", "frm": "e2", "to": "e4", "t": i % 9}
            app.draw()
            app.anim = None
    measure("animation frame", anim_frame, 20)
    return rows


def main():
    paths = sys.argv[1:] or [os.path.join(ROOT, "gui.py")]
    results = [(p, run(p, i)) for i, p in enumerate(paths)]
    for p, rows in results:
        print("== %s" % os.path.relpath(p))
        print("  %-26s %10s %10s %10s" % ("interaction", "created", "calls", "us/op"))
        for label, created, calls, us in rows:
            print("  %-26s %10.1f %10.1f %10.0f" % (label, created, calls, us))


if __name__ == "__main__":
    main()
