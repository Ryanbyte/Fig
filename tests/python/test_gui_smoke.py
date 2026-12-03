"""Headless smoke test of the analysis-board logic: fake Tk + pure-Python engine."""
import os
import sys
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", ".."))

import fake_tk  # noqa: E402

fake_tk.install()
import gui  # noqa: E402
from pygen import FakeEngine  # noqa: E402


def make_app(engine=None):
    root = fake_tk._Tk()
    app = gui.App(root, ["fake"], have_pil=False)
    app.engine = engine or FakeEngine()
    app.animate.set(False)
    gui.Engine = lambda cmd: FakeEngine()          # what a restart creates
    return app


def pump(app, cond, timeout=20.0):
    t0 = time.time()
    while time.time() - t0 < timeout:
        app._poll()
        if cond():
            return True
        time.sleep(0.005)
    return False


def play_some(app, n):
    for _ in range(n):
        assert pump(app, app.can_move)
        app.play_move(app.legal_now()[0])
        pump(app, lambda: app.view in app.legal_cache)


class AnalysisBoard(unittest.TestCase):
    def test_only_analysis_no_play_features(self):
        app = make_app()
        for name in ("start_game", "bot_move", "resign", "offer_draw", "hint", "takeback", "show_setup"):
            self.assertFalse(hasattr(app, name), name)

    def test_moves_fork_undo(self):
        app = make_app()
        app.reset_board()
        pump(app, lambda: 0 in app.legal_cache)
        play_some(app, 4)
        self.assertEqual(len(app.moves), 4)
        app.goto(2)
        pump(app, lambda: 2 in app.legal_cache)
        app.play_move(app.legal_now()[-1])
        self.assertEqual(len(app.moves), 3)
        app.undo_move()
        self.assertEqual(len(app.moves), 2)

    def test_depth_beyond_10_is_passed_to_engine(self):
        eng = FakeEngine()
        app = make_app(eng)
        app.live_depth.set("30")
        app.live_time.set("No limit")
        app.engine_on.set(True)
        app.live_update()
        self.assertTrue(pump(app, lambda: app.live.get("depth") == 1))
        self.assertIn((30, None), eng.depths)
        app.live_depth.set("999")
        self.assertEqual(app.get_live_depth(), 64)       # clamped to the engine maximum
        app.live_depth.set("abc")
        self.assertEqual(app.get_live_depth(), 20)
        app.rev_depth.set("40")
        self.assertEqual(app.get_rev_depth(), 40)

    def test_running_search_can_be_interrupted(self):
        eng = FakeEngine(slow=True)
        app = make_app(eng)
        app.engine_on.set(True)
        app.live_update()
        self.assertTrue(pump(app, lambda: eng.searching))
        app.stop_engine_search()
        self.assertTrue(eng.killed)
        # worker recovers with a fresh engine and serves new jobs
        app.engine_on.set(False)
        got = []
        app._job(lambda: app.engine.legal_moves(gui.START_FEN, []), lambda r: got.append(r))
        self.assertTrue(pump(app, lambda: got), "worker did not recover")
        self.assertEqual(len(got[0]), 20)
        self.assertIsNot(app.engine, eng)

    def test_review_deep_cancel_and_complete(self):
        eng = FakeEngine(slow=True)
        app = make_app(eng)
        app.engine = FakeEngine()
        app.reset_board()
        pump(app, lambda: 0 in app.legal_cache)
        play_some(app, 6)
        app.engine = eng
        app.rev_depth.set("25")
        app.start_review()
        self.assertTrue(pump(app, lambda: eng.searching))
        app.cancel_review()
        self.assertFalse(app.reviewing)
        self.assertTrue(eng.killed)
        # now a full review with the fast fake engine
        gui.Engine = lambda cmd: FakeEngine()
        got = []
        app._job(lambda: 1, lambda r: got.append(r))
        pump(app, lambda: got)
        app.start_review()
        self.assertTrue(pump(app, lambda: app.acc is not None, 30))
        self.assertEqual(len(app.cls), len(app.moves))
        self.assertIn((25, 10000), app.engine.depths)

    def test_pgn_roundtrip_and_fen(self):
        app = make_app()
        app.reset_board()
        pump(app, lambda: 0 in app.legal_cache)
        play_some(app, 8)
        app.start_review()
        self.assertTrue(pump(app, lambda: app.acc is not None, 30))
        pgn = app.build_pgn()
        self.assertIn("[%eval", pgn)
        sans = list(app.sans)
        app.import_text(pgn)
        self.assertTrue(pump(app, lambda: app.sans == sans, 30))
        app.import_text("8/8/4k3/8/8/4K3/4P3/8 w - - 0 1")
        self.assertEqual(app.start_fen.split()[0], "8/8/4k3/8/8/4K3/4P3/8")


if __name__ == "__main__":
    unittest.main()
