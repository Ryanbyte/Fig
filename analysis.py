"""Pure-Python helpers for the Fig GUI (no Tk, no engine needed).

Everything here is deterministic and unit-testable:

* converting engine scores to win chances / evaluation-bar fractions,
* move classification (Brilliant ... Blunder) and accuracy percentages,
* a small opening-name table,
* PGN import (headers + SAN movetext) using a legal-move callback.
"""

import math
import re

# --------------------------------------------------------------------------
# Scores
# --------------------------------------------------------------------------
MATE_CP = 10000


def parse_info(line):
    """Parse a UCI ``info`` line. Returns a dict or None.

    Keys: depth, kind ('cp'|'mate'), value (int, side-to-move perspective),
    nodes, nps, time, pv (list of UCI moves).
    """
    toks = line.split()
    if not toks or toks[0] != "info" or "score" not in toks:
        return None
    out = {"pv": []}
    try:
        i = toks.index("score")
        out["kind"] = toks[i + 1]
        out["value"] = int(toks[i + 2])
        if out["kind"] not in ("cp", "mate"):
            return None
        for key in ("depth", "nodes", "nps", "time", "multipv"):
            if key in toks:
                out[key] = int(toks[toks.index(key) + 1])
        if "pv" in toks:
            out["pv"] = toks[toks.index("pv") + 1:]
    except (ValueError, IndexError):
        return None
    return out


def to_white_cp(kind, value, white_to_move):
    """Engine score (side to move) -> centipawns from White's view.
    Mates become +-(MATE_CP - plies-ish) so they sort correctly."""
    if kind == "mate":
        v = (MATE_CP - min(abs(value), 99)) * (1 if value > 0 else -1)
    else:
        v = value
    return v if white_to_move else -v


def win_chance(cp):
    """White's winning chance 0..100 from a white-view centipawn score
    (the logistic used by lichess)."""
    cp = max(-MATE_CP, min(MATE_CP, cp))
    return 50 + 50 * (2 / (1 + math.exp(-0.00368208 * cp)) - 1)


def eval_fraction(cp):
    """Evaluation-bar fill (0..1 = fraction of the bar that is White's)."""
    return win_chance(cp) / 100.0


def format_eval(kind, value, white_to_move):
    """Human text like '+0.34', '-1.20', 'M3', '-M2' (white view)."""
    if kind == "mate":
        wm = value if white_to_move else -value
        return ("M%d" if wm > 0 else "-M%d") % abs(wm)
    cp = value if white_to_move else -value
    return "%+.2f" % (cp / 100.0)


def short_eval(cp, mate=None):
    """Compact label for the eval bar (white view)."""
    if mate is not None:
        return "M%d" % abs(mate)
    return "%.1f" % abs(cp / 100.0)


# --------------------------------------------------------------------------
# Classification
# --------------------------------------------------------------------------
CLASSES = {
    "brilliant": ("Brilliant", "!!", "#1baca6"),
    "great": ("Great move", "!", "#5c8bb0"),
    "best": ("Best", "\u2605", "#81b64c"),
    "excellent": ("Excellent", "\u2713", "#96bc4b"),
    "good": ("Good", "\u2713", "#a3b18a"),
    "book": ("Book", "\u2263", "#a88865"),
    "inaccuracy": ("Inaccuracy", "?!", "#f7c631"),
    "mistake": ("Mistake", "?", "#e58f2a"),
    "miss": ("Miss", "\u2715", "#ee6b55"),
    "blunder": ("Blunder", "??", "#ca3431"),
}
CLASS_ORDER = ["brilliant", "great", "best", "excellent", "good", "book",
               "inaccuracy", "mistake", "miss", "blunder"]

PIECE_CP = {"P": 100, "N": 300, "B": 300, "R": 500, "Q": 900, "K": 0}


def mover_win(cp_white, white_moved):
    """Mover's winning chance (0..100) given a white-view score."""
    w = win_chance(cp_white)
    return w if white_moved else 100 - w


def classify_move(before_cp, after_cp, white_moved, played_is_best=False,
                  is_book=False, sacrifice=False, was_only_move=False,
                  gap_to_second=0):
    """Classify a move from white-view scores before and after it.

    before_cp: engine eval of the position before the move (best play).
    after_cp:  engine eval of the position after the move actually played.
    Returns a key of CLASSES.
    """
    if is_book:
        return "book"
    loss = mover_win(before_cp, white_moved) - mover_win(after_cp, white_moved)
    loss = max(0.0, loss)
    after_mover = mover_win(after_cp, white_moved)
    before_mover = mover_win(before_cp, white_moved)

    if played_is_best or loss < 0.5:
        if sacrifice and after_mover > 45 and before_mover < 98:
            return "brilliant"
        if was_only_move and gap_to_second > 15:
            return "great"
        return "best"
    if loss < 2.0:
        return "excellent"
    if loss < 5.0:
        return "good"
    if loss < 10.0:
        return "inaccuracy"
    if loss < 20.0:
        # "Miss": the opponent just erred and the mover failed to cash in.
        return "mistake"
    return "blunder"


def refine_miss(cls, prev_cls_of_opponent, before_cp, white_moved):
    """Upgrade mistake/blunder to 'miss' when the mover had a winning
    position that was thrown away right after an opponent error."""
    if cls in ("mistake", "blunder") and prev_cls_of_opponent in ("mistake", "blunder", "inaccuracy"):
        if mover_win(before_cp, white_moved) > 75:
            return "miss"
    return cls


def move_accuracy(win_before, win_after):
    """Lichess' per-move accuracy from the mover's win chances."""
    if win_after >= win_before:
        return 100.0
    d = win_before - win_after
    a = 103.1668 * math.exp(-0.04354 * d) - 3.1669
    return max(0.0, min(100.0, a + 1))


def game_accuracy(per_move):
    """Average of a list of per-move accuracies (0 -> 100)."""
    if not per_move:
        return 100.0
    arith = sum(per_move) / len(per_move)
    # harmonic mean penalises single big mistakes
    harm = len(per_move) / sum(1.0 / max(a, 1.0) for a in per_move)
    return max(0.0, min(100.0, (arith + harm) / 2))


def estimated_rating(accuracy):
    """Very rough 'game rating' from accuracy (chess.com shows something
    similar). Purely heuristic."""
    return int(max(100, min(3000, 100 + (accuracy / 100.0) ** 2.2 * 2700)))


# --------------------------------------------------------------------------
# Openings (small table keyed by the space-joined SAN prefix)
# --------------------------------------------------------------------------
OPENINGS = {
    "e4": "King's Pawn Game",
    "e4 e5": "Open Game",
    "e4 e5 Nf3": "King's Knight Opening",
    "e4 e5 Nf3 Nc6": "King's Knight Opening",
    "e4 e5 Nf3 Nc6 Bb5": "Ruy Lopez",
    "e4 e5 Nf3 Nc6 Bb5 a6": "Ruy Lopez: Morphy Defense",
    "e4 e5 Nf3 Nc6 Bc4": "Italian Game",
    "e4 e5 Nf3 Nc6 Bc4 Bc5": "Italian Game: Giuoco Piano",
    "e4 e5 Nf3 Nc6 Bc4 Nf6": "Italian Game: Two Knights Defense",
    "e4 e5 Nf3 Nc6 d4": "Scotch Game",
    "e4 e5 Nf3 Nf6": "Petrov's Defense",
    "e4 e5 Nf3 d6": "Philidor Defense",
    "e4 e5 f4": "King's Gambit",
    "e4 e5 Nc3": "Vienna Game",
    "e4 c5": "Sicilian Defense",
    "e4 c5 Nf3": "Sicilian Defense: Open",
    "e4 c5 Nf3 d6": "Sicilian Defense: Najdorf/Dragon Setup",
    "e4 c5 Nf3 Nc6": "Sicilian Defense: Old Sicilian",
    "e4 c5 Nf3 e6": "Sicilian Defense: French Variation",
    "e4 c5 c3": "Sicilian Defense: Alapin",
    "e4 e6": "French Defense",
    "e4 e6 d4 d5": "French Defense: Normal",
    "e4 c6": "Caro-Kann Defense",
    "e4 c6 d4 d5": "Caro-Kann Defense: Main Line",
    "e4 d5": "Scandinavian Defense",
    "e4 d6": "Pirc Defense",
    "e4 g6": "Modern Defense",
    "e4 Nf6": "Alekhine's Defense",
    "d4": "Queen's Pawn Game",
    "d4 d5": "Closed Game",
    "d4 d5 c4": "Queen's Gambit",
    "d4 d5 c4 e6": "Queen's Gambit Declined",
    "d4 d5 c4 dxc4": "Queen's Gambit Accepted",
    "d4 d5 c4 c6": "Slav Defense",
    "d4 Nf6": "Indian Defense",
    "d4 Nf6 c4 g6": "King's Indian Defense",
    "d4 Nf6 c4 e6": "Indian Game: Queen's Indian/Nimzo Setup",
    "d4 Nf6 c4 e6 Nc3 Bb4": "Nimzo-Indian Defense",
    "d4 Nf6 Bg5": "Trompowsky Attack",
    "d4 f5": "Dutch Defense",
    "c4": "English Opening",
    "c4 e5": "English Opening: Reversed Sicilian",
    "Nf3": "Zukertort Opening",
    "Nf3 d5": "Zukertort Opening: Queen's Pawn",
    "f4": "Bird's Opening",
    "b3": "Nimzo-Larsen Attack",
    "g3": "King's Fianchetto Opening",
}


def opening_name(sans):
    """Longest known opening matching the start of `sans`, or None.
    Returns (name, plies_matched)."""
    best = None
    sans = [s.rstrip("+#") for s in sans]
    for n in range(1, min(len(sans), 12) + 1):
        key = " ".join(sans[:n])
        if key in OPENINGS:
            best = (OPENINGS[key], n)
    return best


def is_book_move(sans, index):
    """Is the move at `index` (0-based) still within known opening theory?"""
    return " ".join(s.rstrip("+#") for s in sans[:index + 1]) in OPENINGS


# --------------------------------------------------------------------------
# PGN import
# --------------------------------------------------------------------------
_TAG = re.compile(r'^\s*\[(\w+)\s+"(.*)"\]\s*$')


def split_pgn_games(text):
    """Split a multi-game PGN into single-game strings."""
    games, cur = [], []
    seen_moves = False
    for line in text.replace("\r\n", "\n").split("\n"):
        if _TAG.match(line):
            if seen_moves:
                games.append("\n".join(cur))
                cur, seen_moves = [], False
            cur.append(line)
        else:
            if line.strip():
                seen_moves = True
            cur.append(line)
    if any(l.strip() for l in cur):
        games.append("\n".join(cur))
    return games


def parse_pgn(text):
    """Return (headers dict, list of SAN tokens, result string)."""
    headers = {}
    body = []
    for line in text.replace("\r\n", "\n").split("\n"):
        m = _TAG.match(line)
        if m:
            headers[m.group(1)] = m.group(2)
        else:
            body.append(line)
    movetext = " ".join(body)
    movetext = re.sub(r"\{[^}]*\}", " ", movetext)            # comments
    movetext = re.sub(r";[^\n]*", " ", movetext)
    while re.search(r"\([^()]*\)", movetext):                   # variations
        movetext = re.sub(r"\([^()]*\)", " ", movetext)
    movetext = re.sub(r"\$\d+", " ", movetext)                  # NAGs
    movetext = re.sub(r"\d+\.(\.\.)?", " ", movetext)           # move numbers
    result = headers.get("Result", "*")
    sans = []
    for tok in movetext.split():
        if tok in ("1-0", "0-1", "1/2-1/2", "*"):
            result = tok
            continue
        tok = tok.rstrip("!?")
        if tok:
            sans.append(tok)
    return headers, sans, result


def normalise_san(s):
    return s.replace("0-0-0", "O-O-O").replace("0-0", "O-O").rstrip("+#!?")


# --------------------------------------------------------------------------
# Material helper used for "sacrifice" detection (Brilliant moves)
# --------------------------------------------------------------------------
def material_balance(grid):
    """White minus Black material in centipawns for an 8x8 grid of FEN chars."""
    total = 0
    for row in grid:
        for p in row:
            if p:
                v = PIECE_CP[p.upper()]
                total += v if p.isupper() else -v
    return total
