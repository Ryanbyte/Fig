import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
import analysis as A  # noqa: E402
from chesslib import Board, pv_to_san, san_to_uci  # noqa: E402


class TestScores(unittest.TestCase):
    def test_parse_info(self):
        p = A.parse_info("info depth 8 score cp 34 nodes 1200 nps 50000 time 24 pv e2e4 e7e5")
        self.assertEqual((p["depth"], p["kind"], p["value"], p["pv"]), (8, "cp", 34, ["e2e4", "e7e5"]))
        self.assertEqual(A.parse_info("info depth 3 score mate -2 pv a1a2")["value"], -2)
        self.assertIsNone(A.parse_info("info string hello"))
        self.assertIsNone(A.parse_info("bestmove e2e4"))

    def test_white_view_and_format(self):
        self.assertEqual(A.to_white_cp("cp", 50, False), -50)
        self.assertGreater(A.to_white_cp("mate", 3, True), 9000)
        self.assertLess(A.to_white_cp("mate", 3, False), -9000)
        self.assertEqual(A.format_eval("cp", 34, False), "-0.34")
        self.assertEqual(A.format_eval("mate", 2, False), "-M2")

    def test_win_chance_monotonic_and_symmetric(self):
        self.assertAlmostEqual(A.win_chance(0), 50)
        self.assertAlmostEqual(A.win_chance(250) + A.win_chance(-250), 100)
        self.assertLess(A.win_chance(100), A.win_chance(200))


class TestClassify(unittest.TestCase):
    def test_levels(self):
        c = A.classify_move
        self.assertEqual(c(30, 25, True, played_is_best=True), "best")
        self.assertEqual(c(30, -400, True), "blunder")
        self.assertEqual(c(30, -120, True), "mistake")
        self.assertEqual(c(30, -60, True), "inaccuracy")
        self.assertEqual(c(30, 10, True), "excellent")
        self.assertEqual(c(30, 25, True, is_book=True), "book")

    def test_black_perspective(self):
        # black blunders: white-view score jumps up a lot
        self.assertEqual(A.classify_move(0, 500, False), "blunder")
        self.assertEqual(A.classify_move(0, -500, False, played_is_best=True), "best")

    def test_brilliant_and_miss(self):
        self.assertEqual(A.classify_move(40, 40, True, played_is_best=True, sacrifice=True), "brilliant")
        self.assertEqual(A.refine_miss("blunder", "blunder", 400, True), "miss")
        self.assertEqual(A.refine_miss("blunder", "best", 400, True), "blunder")

    def test_accuracy(self):
        self.assertEqual(A.move_accuracy(50, 60), 100.0)
        self.assertLess(A.move_accuracy(80, 20), 20)
        self.assertEqual(A.game_accuracy([]), 100.0)
        self.assertLess(A.game_accuracy([100, 100, 10]), A.game_accuracy([100, 100, 70]))


class TestOpeningsAndPgn(unittest.TestCase):
    def test_opening_ignores_check_marks(self):
        self.assertEqual(A.opening_name("e4 e5 Nf3 Nc6 Bb5 a6 Ba4".split())[0], "Ruy Lopez: Morphy Defense")
        self.assertEqual(A.opening_name(["e4", "c5+"]), ("Sicilian Defense", 2))

    def test_parse_pgn(self):
        h, s, r = A.parse_pgn('[Event "x"]\n[Result "1-0"]\n\n1. e4 {c} e5 2. Nf3 (2. f4) $1 Nc6 3. Bb5 1-0')
        self.assertEqual(s, ["e4", "e5", "Nf3", "Nc6", "Bb5"])
        self.assertEqual((h["Event"], r), ("x", "1-0"))
        self.assertEqual(len(A.split_pgn_games('[Event "a"]\n\n1. e4 e5 1-0\n\n[Event "b"]\n\n1. d4 *\n')), 2)


class TestChesslib(unittest.TestCase):
    def test_pv_san_and_disambiguation(self):
        b = Board()
        self.assertEqual(pv_to_san(b, "e2e4 e7e5 g1f3 b8c6 f1b5".split()), ["e4", "e5", "Nf3", "Nc6", "Bb5"])
        b = Board("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
        self.assertEqual(pv_to_san(b, ["a1d1", "h8f8", "d1d8"]), ["Rd1", "Rf8", "Rd8+"])
        b = Board("4k3/8/8/8/8/8/8/R4R1K w - - 0 1")
        self.assertEqual(pv_to_san(b, ["a1d1"])[0], "Rad1")

    def test_san_to_uci(self):
        b = Board()
        self.assertEqual(san_to_uci(b, "Nf3", ["g1f3", "b1c3", "e2e4"]), "g1f3")
        self.assertIsNone(san_to_uci(b, "Nf6", ["g1f3"]))


if __name__ == "__main__":
    unittest.main()
