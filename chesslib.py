"""Non-GUI pieces of the Fig application: dependency bootstrap, a light
board model (drawing + FEN tracking), SAN generation and the UCI engine
wrapper. Importing this module never touches Tk, so it can be tested alone.

Legality always comes from the Lua engine (``go perft 1``).
"""

import importlib
import os
import shutil
import subprocess
import sys
import threading

HERE = os.path.dirname(os.path.abspath(__file__))
START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"


# --------------------------------------------------------------------------
# Dependency bootstrap
# --------------------------------------------------------------------------
def ensure_module(mod, pip_name):
    """Import `mod`, pip-installing `pip_name` first if it is missing."""
    try:
        importlib.import_module(mod)
        return True
    except ImportError:
        pass
    for extra in ([], ["--user"], ["--break-system-packages"], ["--user", "--break-system-packages"]):
        try:
            r = subprocess.run([sys.executable, "-m", "pip", "install", "-q", pip_name] + extra,
                               capture_output=True, timeout=300)
        except Exception:  # noqa: BLE001
            return False
        if r.returncode == 0:
            importlib.invalidate_caches()
            try:
                importlib.import_module(mod)
                return True
            except ImportError:
                continue
    return False


def lupa_has_lua54():
    try:
        from lupa import lua54  # noqa: F401
        return True
    except Exception:  # noqa: BLE001
        return False


def find_system_lua(explicit=None):
    candidates = [explicit] if explicit else []
    candidates += ["lua5.4", "lua54", "lua-5.4", "lua"]
    for cand in candidates:
        path = shutil.which(cand) if cand else None
        if not path and cand and os.path.isfile(cand):
            path = cand
        if not path:
            continue
        try:
            out = subprocess.run([path, "-v"], capture_output=True, text=True, timeout=5)
            text = out.stdout + out.stderr
            if "Lua 5.4" in text or "Lua 5.5" in text:
                return path
        except Exception:  # noqa: BLE001
            continue
    return None


def engine_command(explicit=None):
    """Return the argv that starts the engine, or None."""
    lua = find_system_lua(explicit)
    if lua:
        return [lua, os.path.join(HERE, "main.lua")]
    if lupa_has_lua54() or (ensure_module("lupa", "lupa") and lupa_has_lua54()):
        return [sys.executable, os.path.join(HERE, "lua_runner.py")]
    return None


# --------------------------------------------------------------------------
# Light board model (drawing + FEN tracking; legality comes from the engine)
# --------------------------------------------------------------------------
def sq_to_rc(sq):
    """'e4' -> (row, col) with row 0 = rank 8."""
    return 8 - int(sq[1]), ord(sq[0]) - 97


def rc_to_sq(r, c):
    return chr(97 + c) + str(8 - r)


class Board:
    def __init__(self, fen=START_FEN):
        self.set_fen(fen)

    def copy(self):
        b = Board.__new__(Board)
        b.grid = [row[:] for row in self.grid]
        b.turn, b.castling, b.ep = self.turn, self.castling, self.ep
        b.halfmove, b.fullmove = self.halfmove, self.fullmove
        return b

    def set_fen(self, fen):
        parts = fen.split()
        self.grid = [[None] * 8 for _ in range(8)]
        for r, row in enumerate(parts[0].split("/")):
            c = 0
            for ch in row:
                if ch.isdigit():
                    c += int(ch)
                else:
                    self.grid[r][c] = ch
                    c += 1
        self.turn = parts[1]
        self.castling = parts[2]
        self.ep = parts[3]
        self.halfmove = int(parts[4])
        self.fullmove = int(parts[5])

    def fen(self):
        rows = []
        for row in self.grid:
            s, empty = "", 0
            for p in row:
                if p is None:
                    empty += 1
                else:
                    s += (str(empty) if empty else "") + p
                    empty = 0
            rows.append(s + (str(empty) if empty else ""))
        return "%s %s %s %s %d %d" % ("/".join(rows), self.turn, self.castling or "-",
                                      self.ep, self.halfmove, self.fullmove)

    def piece_at(self, sq):
        r, c = sq_to_rc(sq)
        return self.grid[r][c]

    def push(self, uci):
        fr, fc = sq_to_rc(uci[0:2])
        tr, tc = sq_to_rc(uci[2:4])
        piece = self.grid[fr][fc]
        target = self.grid[tr][tc]
        white = piece.isupper()
        up = piece.upper()
        capture = target is not None

        # en passant capture
        if up == "P" and uci[2:4] == self.ep and fc != tc and target is None:
            self.grid[fr][tc] = None
            capture = True
        # castling rook move
        if up == "K" and abs(tc - fc) == 2:
            if tc > fc:
                self.grid[tr][5], self.grid[tr][7] = self.grid[tr][7], None
            else:
                self.grid[tr][3], self.grid[tr][0] = self.grid[tr][0], None

        self.grid[fr][fc] = None
        if len(uci) == 5:
            piece = uci[4].upper() if white else uci[4].lower()
        self.grid[tr][tc] = piece

        # en passant target square
        self.ep = "-"
        if up == "P" and abs(tr - fr) == 2:
            self.ep = rc_to_sq((fr + tr) // 2, fc)

        # castling rights
        rights = self.castling
        if up == "K":
            rights = rights.replace("K", "").replace("Q", "") if white else rights.replace("k", "").replace("q", "")
        for sq, ch in (("a1", "Q"), ("h1", "K"), ("a8", "q"), ("h8", "k")):
            if uci[0:2] == sq or uci[2:4] == sq:
                rights = rights.replace(ch, "")
        self.castling = rights or "-"

        self.halfmove = 0 if (up == "P" or capture) else self.halfmove + 1
        if self.turn == "b":
            self.fullmove += 1
        self.turn = "b" if self.turn == "w" else "w"

    def king_square(self, color):
        k = "K" if color == "w" else "k"
        for r in range(8):
            for c in range(8):
                if self.grid[r][c] == k:
                    return rc_to_sq(r, c)
        return None

    def attacked(self, sq, by):
        """Is `sq` attacked by side `by` ('w' or 'b')?"""
        r, c = sq_to_rc(sq)
        white = by == "w"
        pawn = "P" if white else "p"
        pr = r + 1 if white else r - 1
        for dc in (-1, 1):
            if 0 <= pr < 8 and 0 <= c + dc < 8 and self.grid[pr][c + dc] == pawn:
                return True
        knight = "N" if white else "n"
        for dr, dc in ((1, 2), (2, 1), (-1, 2), (-2, 1), (1, -2), (2, -1), (-1, -2), (-2, -1)):
            rr, cc = r + dr, c + dc
            if 0 <= rr < 8 and 0 <= cc < 8 and self.grid[rr][cc] == knight:
                return True
        king = "K" if white else "k"
        for dr in (-1, 0, 1):
            for dc in (-1, 0, 1):
                rr, cc = r + dr, c + dc
                if (dr or dc) and 0 <= rr < 8 and 0 <= cc < 8 and self.grid[rr][cc] == king:
                    return True
        rook_like = ("R", "Q") if white else ("r", "q")
        bishop_like = ("B", "Q") if white else ("b", "q")
        for dirs, kinds in ((((1, 0), (-1, 0), (0, 1), (0, -1)), rook_like),
                            (((1, 1), (1, -1), (-1, 1), (-1, -1)), bishop_like)):
            for dr, dc in dirs:
                rr, cc = r + dr, c + dc
                while 0 <= rr < 8 and 0 <= cc < 8:
                    p = self.grid[rr][cc]
                    if p is not None:
                        if p in kinds:
                            return True
                        break
                    rr += dr
                    cc += dc
        return False

    def in_check(self, color=None):
        color = color or self.turn
        ksq = self.king_square(color)
        return ksq is not None and self.attacked(ksq, "b" if color == "w" else "w")

    def insufficient_material(self):
        minors = []
        for r in range(8):
            for c in range(8):
                p = self.grid[r][c]
                if p is None or p.upper() == "K":
                    continue
                if p.upper() in "PRQ":
                    return False
                minors.append((p.upper(), (r + c) % 2))
        if len(minors) <= 1:
            return True
        if all(m[0] == "B" for m in minors) and len({m[1] for m in minors}) == 1:
            return True
        return False

    def repetition_key(self):
        parts = self.fen().split()
        return " ".join(parts[:4])


# --------------------------------------------------------------------------
# Engine wrapper
# --------------------------------------------------------------------------
class EngineError(Exception):
    pass


class Engine:
    """Talks UCI to the Lua engine. All calls block; the GUI runs them on a
    worker thread so the window stays responsive."""

    def __init__(self, cmd):
        kwargs = {}
        if os.name == "nt":
            kwargs["creationflags"] = 0x08000000  # CREATE_NO_WINDOW
        self.proc = subprocess.Popen(
            cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, text=True, bufsize=1,
            cwd=HERE, **kwargs)
        self.lock = threading.Lock()
        self._send("uci")
        self._read_until(lambda l: l == "uciok")
        # Analysis wants a real search with an evaluation for every position,
        # so opening-book replies are switched off (tablebases stay on: they
        # give exact endgame scores).
        self._send("setoption name OwnBook value false")
        # Analysis has no opponent to share the CPU with: search on several
        # cores (the engine's parallel search), leaving one core free.
        cores = os.cpu_count() or 1
        self.threads = max(1, min(4, cores - 1 if cores > 2 else cores))
        self._send("setoption name Threads value %d" % self.threads)
        self._send("isready")
        self._read_until(lambda l: l == "readyok")

    def _send(self, line):
        try:
            self.proc.stdin.write(line + "\n")
            self.proc.stdin.flush()
        except (BrokenPipeError, OSError):
            raise EngineError("The engine process has exited.")

    def _read_until(self, pred, on_line=None):
        while True:
            line = self.proc.stdout.readline()
            if not line:
                raise EngineError("The engine process has exited.")
            line = line.strip()
            if on_line:
                on_line(line)
            if pred(line):
                return line

    @staticmethod
    def _pos_cmd(start_fen, moves):
        cmd = "position fen " + start_fen
        if moves:
            cmd += " moves " + " ".join(moves)
        return cmd

    def new_game(self):
        with self.lock:
            self._send("ucinewgame")
            self._send("isready")
            self._read_until(lambda l: l == "readyok")

    def legal_moves(self, start_fen, moves):
        with self.lock:
            self._send(self._pos_cmd(start_fen, moves))
            self._send("go perft 1")
            self._send("isready")
            out = []

            def grab(line):
                if ":" in line and not line.startswith(("info", "Nodes")):
                    mv = line.split(":")[0].strip()
                    if 4 <= len(mv) <= 5:
                        out.append(mv)

            self._read_until(lambda l: l == "readyok", grab)
            return out

    def set_option(self, name, value):
        with self.lock:
            self._send("setoption name %s value %s" % (name, value))
            self._send("isready")
            self._read_until(lambda l: l == "readyok")

    def search(self, start_fen, moves, depth=None, movetime=None, on_info=None):
        """Run one bounded search. Returns (bestmove|None, last_info_line|None).
        `on_info` receives every ``info ... score`` line while it runs."""
        parts = ["go"]
        if depth:
            parts.append("depth %d" % depth)
        if movetime:
            parts.append("movetime %d" % movetime)
        if len(parts) == 1:
            parts.append("movetime 1000")
        last = [None]
        with self.lock:
            self._send(self._pos_cmd(start_fen, moves))
            self._send(" ".join(parts))

            def grab(line):
                if line.startswith("info") and " score " in line:
                    last[0] = line
                    if on_info:
                        on_info(line)

            line = self._read_until(lambda l: l.startswith("bestmove"), grab)
        toks = line.split()
        best = toks[1] if len(toks) > 1 and toks[1] != "0000" else None
        return best, last[0]

    def best_move(self, start_fen, moves, mode, value, on_info=None):
        kw = {"depth": value} if mode == "depth" else {"movetime": value}
        return self.search(start_fen, moves, on_info=on_info, **kw)[0]

    def kill(self):
        """Hard-stop the engine process (used to abort a long search; the
        caller must start a fresh Engine afterwards)."""
        try:
            self.proc.kill()
        except Exception:  # noqa: BLE001
            pass

    def quit(self):
        try:
            self._send("quit")
            self.proc.wait(timeout=2)
        except Exception:  # noqa: BLE001
            try:
                self.proc.kill()
            except Exception:  # noqa: BLE001
                pass


# --------------------------------------------------------------------------
# SAN helper
# --------------------------------------------------------------------------
def make_san(board, uci, legal):
    """Standard algebraic notation for `uci` in `board` (before the move).
    Check / mate suffixes are added later, once the next position is known."""
    piece = board.piece_at(uci[:2])
    up = piece.upper()
    frm, to = uci[:2], uci[2:4]
    if up == "K" and abs(ord(frm[0]) - ord(to[0])) == 2:
        return "O-O" if to[0] > frm[0] else "O-O-O"
    capture = board.piece_at(to) is not None or (up == "P" and to == board.ep and frm[0] != to[0])
    if up == "P":
        san = (frm[0] + "x" if capture else "") + to
        if len(uci) == 5:
            san += "=" + uci[4].upper()
        return san
    others = [m for m in legal
              if m[2:4] == to and m[:2] != frm and board.piece_at(m[:2]) == piece]
    dis = ""
    if others:
        if all(o[0] != frm[0] for o in others):
            dis = frm[0]
        elif all(o[1] != frm[1] for o in others):
            dis = frm[1]
        else:
            dis = frm
    return up + dis + ("x" if capture else "") + to




def san_to_uci(board, san, legal):
    """Find the legal move (UCI) whose SAN equals `san` (check marks ignored).
    Returns None when nothing matches."""
    from analysis import normalise_san
    want = normalise_san(san)
    for m in legal:
        if normalise_san(make_san(board, m, legal)) == want:
            return m
    return None


_KN = ((1, 2), (2, 1), (-1, 2), (-2, 1), (1, -2), (2, -1), (-1, -2), (-2, -1))
_ROOK_D = ((1, 0), (-1, 0), (0, 1), (0, -1))
_BISH_D = ((1, 1), (1, -1), (-1, 1), (-1, -1))


def _sources(board, piece, to):
    """Squares of other `piece`s that could pseudo-legally reach `to`
    (pins ignored). Only used to disambiguate SAN inside engine PV lines."""
    up = piece.upper()
    r, c = sq_to_rc(to)
    out = []
    if up == "N":
        for dr, dc in _KN:
            rr, cc = r + dr, c + dc
            if 0 <= rr < 8 and 0 <= cc < 8 and board.grid[rr][cc] == piece:
                out.append(rc_to_sq(rr, cc))
    elif up in "BRQ":
        dirs = {"B": _BISH_D, "R": _ROOK_D, "Q": _ROOK_D + _BISH_D}[up]
        for dr, dc in dirs:
            rr, cc = r + dr, c + dc
            while 0 <= rr < 8 and 0 <= cc < 8:
                p = board.grid[rr][cc]
                if p is not None:
                    if p == piece:
                        out.append(rc_to_sq(rr, cc))
                    break
                rr += dr
                cc += dc
    return out


def pv_to_san(board, pv, limit=10):
    """Convert a UCI principal variation to SAN starting from `board`
    (which is not modified). Returns a list like ['Nf3', 'Nc6', 'Bb5+']."""
    b = board.copy()
    out = []
    for uci in pv[:limit]:
        frm, to = uci[:2], uci[2:4]
        piece = b.piece_at(frm)
        if piece is None:
            break
        legal = [s + to for s in _sources(b, piece, to)] + [uci]
        san = make_san(b, uci, legal)
        b.push(uci)
        if b.in_check():
            san += "+"
        out.append(san)
    return out
