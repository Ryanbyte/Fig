"""Slow, simple pure-Python legal move generator + fake UCI engine, used only
by the GUI smoke test (the real engine is the Lua one)."""
import os
import random
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
from chesslib import Board, rc_to_sq, sq_to_rc  # noqa: E402

KN = ((1, 2), (2, 1), (-1, 2), (-2, 1), (1, -2), (2, -1), (-1, -2), (-2, -1))
KG = tuple((a, b) for a in (-1, 0, 1) for b in (-1, 0, 1) if a or b)
RD = ((1, 0), (-1, 0), (0, 1), (0, -1))
BD = ((1, 1), (1, -1), (-1, 1), (-1, -1))


def pseudo(b):
    white = b.turn == "w"
    out = []
    for r in range(8):
        for c in range(8):
            p = b.grid[r][c]
            if not p or p.isupper() != white:
                continue
            up = p.upper()
            fs = rc_to_sq(r, c)

            def add(rr, cc):
                out.append(fs + rc_to_sq(rr, cc))

            if up == "P":
                d = -1 if white else 1
                start = 6 if white else 1
                last = 0 if white else 7
                rr = r + d
                if 0 <= rr < 8 and b.grid[rr][c] is None:
                    if rr == last:
                        out.extend(fs + rc_to_sq(rr, c) + x for x in "qrbn")
                    else:
                        add(rr, c)
                        if r == start and b.grid[r + 2 * d][c] is None:
                            add(r + 2 * d, c)
                for dc in (-1, 1):
                    cc = c + dc
                    if 0 <= rr < 8 and 0 <= cc < 8:
                        t = b.grid[rr][cc]
                        if (t and t.isupper() != white) or rc_to_sq(rr, cc) == b.ep:
                            if rr == last:
                                out.extend(fs + rc_to_sq(rr, cc) + x for x in "qrbn")
                            else:
                                add(rr, cc)
            elif up in "NK":
                for dr, dc in (KN if up == "N" else KG):
                    rr, cc = r + dr, c + dc
                    if 0 <= rr < 8 and 0 <= cc < 8:
                        t = b.grid[rr][cc]
                        if t is None or t.isupper() != white:
                            add(rr, cc)
            else:
                dirs = {"B": BD, "R": RD, "Q": RD + BD}[up]
                for dr, dc in dirs:
                    rr, cc = r + dr, c + dc
                    while 0 <= rr < 8 and 0 <= cc < 8:
                        t = b.grid[rr][cc]
                        if t is None:
                            add(rr, cc)
                        else:
                            if t.isupper() != white:
                                add(rr, cc)
                            break
                        rr += dr
                        cc += dc
    return out


def legal(b):
    res = []
    for m in pseudo(b):
        nb = b.copy()
        nb.push(m)
        nb.turn = "b" if nb.turn == "w" else "w"      # check the mover's king
        if not nb.in_check():
            res.append(m)
    return res


class FakeEngine:
    """Same API as chesslib.Engine. With slow=True, search() blocks until
    kill() is called, then raises like the real engine does."""

    def __init__(self, slow=False):
        self.rng = random.Random(1)
        self.slow = slow
        self.killed = False
        self.searching = False
        self.depths = []

    def _board(self, fen, moves):
        b = Board(fen)
        for m in moves:
            b.push(m)
        return b

    def new_game(self):
        pass

    def set_option(self, *a):
        pass

    def legal_moves(self, fen, moves):
        return legal(self._board(fen, moves))

    def kill(self):
        self.killed = True

    def search(self, fen, moves, depth=None, movetime=None, on_info=None):
        self.depths.append((depth, movetime))
        if self.killed:
            raise RuntimeError("engine died")
        if self.slow:
            import time
            self.searching = True
            while not self.killed:
                time.sleep(0.01)
            raise RuntimeError("engine died")
        mv = legal(self._board(fen, moves))
        if not mv:
            return None, None
        best = self.rng.choice(mv)
        line = "info depth 1 score cp 20 nodes 10 nps 100 time 1 hashfull 0 pv " + best
        if on_info:
            on_info(line)
        return best, line

    def best_move(self, fen, moves, mode, value, on_info=None):
        return self.search(fen, moves)[0]

    def quit(self):
        pass
