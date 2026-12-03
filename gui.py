#!/usr/bin/env python3
"""Fig Analysis Board - a dark analysis board for the
Fig UCI engine.

    python3 gui.py                      # just run it
    python3 gui.py --lua /path/to/lua   # optional: force a specific Lua 5.4

* Analysis board: move either side, step through moves, branch off new lines.
* Live engine: evaluation, depth, nodes/s and the best line, with a search
  depth you choose from 1 to 64 and an optional time limit. A running search
  can be stopped at any time (the engine process is restarted, so even a very
  deep search never locks the board).
* Game Review: every position is searched to the depth you choose, then each
  move is labelled Brilliant ... Blunder, with accuracy, an estimated rating,
  an evaluation graph and board badges.
* Import PGN / FEN (paste or file), copy FEN, copy / save PGN with evals.

The Lua engine is the single source of truth for move legality.
Piece images: "cburnett" set by Colin M. L. Burnett (see assets/pieces).
"""

import argparse
import datetime
import json
import os
import queue
import sys
import threading
import time
import tkinter as tk
import tkinter.font as tkfont
from tkinter import filedialog, messagebox, ttk

import analysis as A
from chesslib import (HERE, START_FEN, Board, Engine, engine_command, ensure_module,
                      make_san, pv_to_san, rc_to_sq, san_to_uci, sq_to_rc)

PIECE_DIR = os.path.join(HERE, "assets", "pieces")
SETTINGS_PATH = os.path.join(os.path.expanduser("~"), ".fig_gui.json")
GLYPHS = {"K": "\u265A", "Q": "\u265B", "R": "\u265C", "B": "\u265D", "N": "\u265E", "P": "\u265F"}

MAX_DEPTH = 64            # config.max_depth of the Lua engine
HASH_MB = 128

# ---- palette (chess.com dark) ----------------------------------------------
BG = "#312e2b"
PANEL = "#262421"
CARD = "#2b2926"
BTN = "#3d3a37"
BTN_HI = "#4a4743"
GREEN = "#81b64c"
GREEN_HI = "#93c95d"
TEXT = "#ffffff"
SOFT = "#c3c2c1"
DIM = "#989795"

# (light, dark, last-move light, last-move dark)
THEMES = {
    "Green": ("#ebecd0", "#739552", "#f5f682", "#b9ca43"),
    "Brown": ("#f0d9b5", "#b58863", "#cdd26a", "#aaa23a"),
    "Blue": ("#dee3e6", "#8ca2ad", "#a9d3e8", "#6ba5c4"),
    "Purple": ("#efefef", "#8877b7", "#d6c6ef", "#a897d4"),
    "Wood": ("#e8c897", "#a8794d", "#d9d27a", "#b0a44a"),
    "Gray": ("#e8e8e8", "#7d8796", "#d6d99a", "#a5a86a"),
}
CHECK_COLOR = "#e8504a"
MARK_COLOR = "#eb6150"
ARROW_COLOR = "#e8a23a"
HOVER_COLOR = "#f4f4f0"
BOARD_EDGE = "#262421"
BOARD_SHADOW = "#1f1d1b"
BEST_ARROW = "#81b64c"

# search time limits (label -> milliseconds, None = until the depth is reached)
TIME_LIMITS = {"No limit": None, "2 s": 2000, "5 s": 5000, "10 s": 10000, "30 s": 30000,
               "60 s": 60000, "5 min": 300000}

START_COUNTS = {"P": 8, "N": 2, "B": 2, "R": 2, "Q": 1}
PIECE_VALUE = {"P": 1, "N": 3, "B": 3, "R": 5, "Q": 9}


def load_settings():
    try:
        with open(SETTINGS_PATH, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:  # noqa: BLE001
        return {}


def save_settings(d):
    try:
        with open(SETTINGS_PATH, "w", encoding="utf-8") as f:
            json.dump(d, f)
    except Exception:  # noqa: BLE001
        pass


def clamp_depth(value, default):
    try:
        return max(1, min(MAX_DEPTH, int(float(value))))
    except (TypeError, ValueError):
        return default


class FlatButton(tk.Label):
    """A flat, hoverable button (ttk buttons look wrong on a dark theme)."""

    def __init__(self, master, text, command, bg=BTN, fg=TEXT, hover=BTN_HI, font=None, padx=10, pady=6, **kw):
        super().__init__(master, text=text, bg=bg, fg=fg, padx=padx, pady=pady, cursor="hand2",
                         font=font or ("TkDefaultFont", 10, "bold"), **kw)
        self._bg, self._hover, self._cmd = bg, hover, command
        self.bind("<Enter>", lambda _e: self.configure(bg=self._hover) if self["state"] != "disabled" else None)
        self.bind("<Leave>", lambda _e: self.configure(bg=self._bg))
        self.bind("<Button-1>", lambda _e: self._cmd() if self["state"] != "disabled" else None)

    def set_bg(self, bg, hover):
        self._bg, self._hover = bg, hover
        self.configure(bg=bg)

    def enable(self, on):
        self.configure(state="normal" if on else "disabled", fg=TEXT if on else DIM,
                       cursor="hand2" if on else "arrow")


class App:
    BAR_W = 22        # eval bar width
    GAP = 8
    BH = 40           # player bar height

    def __init__(self, root, cmd, have_pil):
        self.root = root
        self.cmd = cmd
        self.have_pil = have_pil
        self.settings = load_settings()
        root.title("Fig Analysis Board")
        root.configure(bg=BG)
        root.minsize(980, 680)
        root.geometry("1180x780")

        # ---- engine / jobs ----
        self.engine = None
        self.events = queue.Queue()
        self.jobs = queue.Queue()
        self.run_lock = threading.Lock()
        self.running = None            # kind of the job the worker is executing
        self.need_restart = False
        self.game_id = 0
        self.live_token = 0
        self.review_id = 0

        # ---- game model ----
        self.start_fen = START_FEN
        self.moves, self.sans = [], []
        self.boards = [Board(START_FEN)]
        self.legal_cache = {}
        self.view = 0
        self.cls, self.evals, self.bests = [], [], []
        self.acc = None
        self.reviewing = False
        self.review_note = {}
        self.result_code = "*"
        self.title_text = ""

        # ---- view state ----
        self.flipped = False
        self.selected = None
        self.drag = None
        self.anim = None
        self.best_arrow = None
        self.arrows, self.marks = set(), set()
        self.right_from = None
        self.live = {"text": "--", "depth": 0, "pv": [], "nodes": 0, "nps": 0}
        self.eval_frac = 0.5
        self.eval_label = "0.0"

        self.show_legal = tk.BooleanVar(value=self.settings.get("legal", True))
        self.show_coords = tk.BooleanVar(value=self.settings.get("coords", True))
        self.show_evalbar = tk.BooleanVar(value=self.settings.get("evalbar", True))
        self.show_badges = tk.BooleanVar(value=self.settings.get("badges", True))
        self.animate = tk.BooleanVar(value=self.settings.get("animate", True))
        self.show_arrow = tk.BooleanVar(value=self.settings.get("bestarrow", True))
        self.theme = tk.StringVar(value=self.settings.get("theme", "Green"))
        self.engine_on = tk.BooleanVar(value=False)
        self.live_depth = tk.StringVar(value=str(clamp_depth(self.settings.get("live_depth", 20), 20)))
        self.live_time = tk.StringVar(value=self.settings.get("live_time", "No limit"))
        self.rev_depth = tk.StringVar(value=str(clamp_depth(self.settings.get("rev_depth", 14), 14)))
        self.rev_time = tk.StringVar(value=self.settings.get("rev_time", "10 s"))
        for var in (self.live_time, self.rev_time):
            if var.get() not in TIME_LIMITS:
                var.set("No limit")
        self.S = 64
        self.ox = self.oy = 0
        self._init_render_state()

        self.src_images, self.img_cache, self.small_cache = {}, {}, {}
        self.font_family = self._pick_font()
        if have_pil:
            self._load_images()

        self._build_menu()
        self._build_ui()
        self._bind_keys()
        root.protocol("WM_DELETE_WINDOW", self.on_close)
        threading.Thread(target=self._worker, daemon=True).start()
        root.after(60, self._start_engine)
        root.after(30, self._poll)

    # ======================================================================
    # resources
    # ======================================================================
    def _pick_font(self):
        available = set(tkfont.families())
        for f in ("Segoe UI Symbol", "Apple Symbols", "DejaVu Sans", "Noto Sans Symbols2",
                  "FreeSerif", "Arial Unicode MS", "Symbola"):
            if f in available:
                return f
        return "TkDefaultFont"

    def _load_images(self):
        from PIL import Image
        try:
            for color in "wb":
                for p in "KQRBNP":
                    self.src_images[color + p] = Image.open(
                        os.path.join(PIECE_DIR, color + p + ".png")).convert("RGBA")
        except Exception:  # noqa: BLE001
            self.src_images = {}
            self.have_pil = False

    @staticmethod
    def _code(piece):
        return ("w" if piece.isupper() else "b") + piece.upper()

    def piece_image(self, piece, size, small=False, lifted=False):
        """A PhotoImage of the piece at `size` pixels, resampled once per size
        with LANCZOS from the 256 px source. `lifted` adds a soft drop shadow
        (used for the piece under the mouse while dragging)."""
        if not self.have_pil or not self.src_images:
            return None
        cache = self.small_cache if small else self.img_cache
        key = (self._code(piece), size, lifted)
        img = cache.get(key)
        if img is None:
            from PIL import Image, ImageTk
            im = self.src_images[key[0]].resize((size, size), Image.LANCZOS)
            if lifted:
                im = self._with_shadow(im)
            img = cache[key] = ImageTk.PhotoImage(im)
        return img

    @staticmethod
    def _with_shadow(im):
        from PIL import Image, ImageFilter
        size = im.size[0]
        pad = max(4, size // 7)
        out = Image.new("RGBA", (size + 2 * pad, size + 2 * pad), (0, 0, 0, 0))
        alpha = im.getchannel("A").point(lambda a: a * 0.45)
        shadow = Image.new("RGBA", im.size, (0, 0, 0, 255))
        shadow.putalpha(alpha)
        layer = Image.new("RGBA", out.size, (0, 0, 0, 0))
        layer.paste(shadow, (pad + size // 24, pad + size // 14))
        out = Image.alpha_composite(out, layer.filter(ImageFilter.GaussianBlur(max(1.5, size / 28))))
        out.alpha_composite(im, (pad, pad))
        return out

    def _save_settings(self):
        save_settings({
            "theme": self.theme.get(), "legal": self.show_legal.get(), "coords": self.show_coords.get(),
            "evalbar": self.show_evalbar.get(), "badges": self.show_badges.get(),
            "animate": self.animate.get(), "bestarrow": self.show_arrow.get(),
            "live_depth": self.get_live_depth(), "live_time": self.live_time.get(),
            "rev_depth": self.get_rev_depth(), "rev_time": self.rev_time.get(),
        })

    def get_live_depth(self):
        return clamp_depth(self.live_depth.get(), 20)

    def get_rev_depth(self):
        return clamp_depth(self.rev_depth.get(), 14)

    # ======================================================================
    # UI construction
    # ======================================================================
    def _build_menu(self):
        m = tk.Menu(self.root)
        game = tk.Menu(m, tearoff=0)
        game.add_command(label="Reset board", accelerator="Ctrl+N", command=self.reset_board)
        game.add_command(label="Undo last move", accelerator="Ctrl+Z", command=self.undo_move)
        game.add_command(label="Flip board", accelerator="F", command=self.flip)
        game.add_separator()
        game.add_command(label="Import PGN / FEN (paste)...", command=self.import_dialog)
        game.add_command(label="Open PGN file...", command=self.open_pgn)
        game.add_command(label="Copy FEN", command=self.copy_fen)
        game.add_command(label="Copy PGN", command=self.copy_pgn)
        game.add_command(label="Save PGN...", command=self.save_pgn)
        game.add_separator()
        game.add_command(label="Quit", command=self.on_close)
        m.add_cascade(label="Game", menu=game)

        view = tk.Menu(m, tearoff=0)
        for name in THEMES:
            view.add_radiobutton(label=name, variable=self.theme, value=name, command=self._prefs_changed)
        view.add_separator()
        for label, var in (("Show legal moves", self.show_legal), ("Show coordinates", self.show_coords),
                           ("Show evaluation bar", self.show_evalbar),
                           ("Best-move arrow (engine on)", self.show_arrow),
                           ("Move badges (after review)", self.show_badges),
                           ("Animate moves", self.animate)):
            view.add_checkbutton(label=label, variable=var, command=self._prefs_changed)
        m.add_cascade(label="Board", menu=view)

        helpm = tk.Menu(m, tearoff=0)
        helpm.add_command(label="Keyboard shortcuts", command=self.show_help)
        m.add_cascade(label="Help", menu=helpm)
        self.root.config(menu=m)

    def _prefs_changed(self):
        self._save_settings()
        self._layout_canvas()
        self.draw()

    def _build_ui(self):
        self.root.columnconfigure(0, weight=1)
        self.root.rowconfigure(0, weight=1)

        self.canvas = tk.Canvas(self.root, bg=BG, highlightthickness=0)
        self.canvas.grid(row=0, column=0, sticky="nsew")
        self.canvas.bind("<Configure>", self._on_resize)
        self.canvas.bind("<ButtonPress-1>", self.on_press)
        self.canvas.bind("<B1-Motion>", self.on_drag)
        self.canvas.bind("<ButtonRelease-1>", self.on_release)
        for n in (2, 3):
            self.canvas.bind("<ButtonPress-%d>" % n, self.on_rpress)
            self.canvas.bind("<ButtonRelease-%d>" % n, self.on_rrelease)

        side = tk.Frame(self.root, bg=PANEL, width=420)
        side.grid(row=0, column=1, sticky="ns")
        side.grid_propagate(False)
        side.rowconfigure(5, weight=1)
        side.columnconfigure(0, weight=1)
        self.side = side
        self._style()

        tk.Label(side, text="\u2316  Analysis", bg=PANEL, fg=TEXT, font=("TkDefaultFont", 14, "bold"),
                 anchor="w").grid(row=0, column=0, sticky="ew", padx=16, pady=(12, 6))

        # --- engine card
        top = tk.Frame(side, bg=CARD)
        top.grid(row=1, column=0, sticky="ew", padx=12, pady=(0, 6))
        top.columnconfigure(1, weight=1)
        self.a_eval = tk.Label(top, text="--", bg=CARD, fg=TEXT, font=("TkDefaultFont", 22, "bold"), width=6,
                               anchor="w")
        self.a_eval.grid(row=0, column=0, rowspan=2, padx=(12, 6), pady=8)
        self.a_depth = tk.Label(top, text="Engine is off", bg=CARD, fg=DIM, anchor="w")
        self.a_depth.grid(row=0, column=1, sticky="ew", pady=(8, 0))
        self.a_pv = tk.Label(top, text="Turn the engine on to see the best line.", bg=CARD, fg=SOFT, anchor="w",
                             justify="left", wraplength=240)
        self.a_pv.grid(row=1, column=1, sticky="ew", pady=(0, 8))
        self.engine_chk = tk.Checkbutton(top, text="Engine", variable=self.engine_on, command=self.toggle_engine,
                                         bg=CARD, fg=TEXT, selectcolor=BTN, activebackground=CARD,
                                         activeforeground=TEXT, highlightthickness=0, bd=0,
                                         font=("TkDefaultFont", 10, "bold"))
        self.engine_chk.grid(row=0, column=2, rowspan=2, padx=10)

        # --- live settings
        ls = tk.Frame(side, bg=PANEL)
        ls.grid(row=2, column=0, sticky="ew", padx=12, pady=(0, 4))
        tk.Label(ls, text="Depth", bg=PANEL, fg=DIM).pack(side="left", padx=(4, 4))
        self._spin(ls, self.live_depth).pack(side="left")
        tk.Label(ls, text="Max time", bg=PANEL, fg=DIM).pack(side="left", padx=(12, 4))
        ttk.Combobox(ls, textvariable=self.live_time, values=list(TIME_LIMITS), state="readonly", width=9,
                     style="Dark.TCombobox").pack(side="left")
        FlatButton(ls, "Apply", self.apply_live_settings, pady=3, padx=10).pack(side="left", padx=(10, 0))
        FlatButton(ls, "Stop", self.stop_engine_search, pady=3, padx=10).pack(side="left", padx=(6, 0))

        self.feedback = tk.Label(side, text="", bg=PANEL, fg=TEXT, anchor="w", justify="left", wraplength=390,
                                 font=("TkDefaultFont", 11, "bold"))
        self.feedback.grid(row=3, column=0, sticky="ew", padx=16, pady=(0, 2))

        # --- review
        rv = tk.Frame(side, bg=PANEL)
        rv.grid(row=4, column=0, sticky="ew", padx=12, pady=(2, 4))
        rv.columnconfigure(0, weight=1)
        self.review_btn = FlatButton(rv, "\u2605  Game Review", self.start_review, bg=GREEN, hover=GREEN_HI, pady=7)
        self.review_btn.grid(row=0, column=0, sticky="ew", padx=(0, 6))
        tk.Label(rv, text="Depth", bg=PANEL, fg=DIM).grid(row=0, column=1)
        self._spin(rv, self.rev_depth).grid(row=0, column=2, padx=(4, 6))
        ttk.Combobox(rv, textvariable=self.rev_time, values=list(TIME_LIMITS), state="readonly", width=8,
                     style="Dark.TCombobox").grid(row=0, column=3)
        self.progress = ttk.Progressbar(rv, style="Green.Horizontal.TProgressbar", maximum=100)
        self.progress.grid(row=1, column=0, columnspan=3, sticky="ew", pady=(6, 0))
        self.cancel_btn = FlatButton(rv, "Cancel", self.cancel_review, pady=2)
        self.cancel_btn.grid(row=1, column=3, pady=(6, 0))
        self.progress.grid_remove()
        self.cancel_btn.grid_remove()
        self.rv_text = tk.Label(rv, text="", bg=PANEL, fg=DIM, anchor="w")
        self.rv_text.grid(row=2, column=0, columnspan=4, sticky="ew")

        # --- middle: graph, summary, moves
        mid = tk.Frame(side, bg=PANEL)
        mid.grid(row=5, column=0, sticky="nsew", padx=12, pady=(2, 0))
        mid.rowconfigure(2, weight=1)
        mid.columnconfigure(0, weight=1)
        self.graph = tk.Canvas(mid, height=78, bg=CARD, highlightthickness=0)
        self.graph.grid(row=0, column=0, sticky="ew", pady=(0, 6))
        self.graph.bind("<Button-1>", self._graph_click)
        self.graph.bind("<Configure>", lambda _e: self.draw_graph())
        self.summary = tk.Frame(mid, bg=CARD)
        self.summary.grid(row=1, column=0, sticky="ew", pady=(0, 6))
        self.moves_wrap, self.moves_txt = self._make_move_list(mid)
        self.moves_wrap.grid(row=2, column=0, sticky="nsew")
        self.opening_lbl = tk.Label(mid, text="", bg=PANEL, fg=DIM, font=("TkDefaultFont", 9, "italic"), anchor="w")
        self.opening_lbl.grid(row=3, column=0, sticky="ew", pady=(3, 0))

        nav = tk.Frame(side, bg=PANEL)
        nav.grid(row=6, column=0, sticky="ew", padx=12, pady=(4, 2))
        for i in range(4):
            nav.columnconfigure(i, weight=1)
        for i, (txt, fn) in enumerate((("\u23EE", lambda: self.goto(0)), ("\u25C0", lambda: self.goto(self.view - 1)),
                                       ("\u25B6", lambda: self.goto(self.view + 1)),
                                       ("\u23ED", lambda: self.goto(len(self.moves))))):
            FlatButton(nav, txt, fn, font=("TkDefaultFont", 12, "bold")).grid(row=0, column=i, sticky="ew", padx=2)
        act = tk.Frame(side, bg=PANEL)
        act.grid(row=7, column=0, sticky="ew", padx=12, pady=(2, 12))
        for i in range(5):
            act.columnconfigure(i, weight=1)
        for i, (txt, fn) in enumerate((("Flip", self.flip), ("Undo", self.undo_move), ("Reset", self.reset_board),
                                       ("Copy PGN", self.copy_pgn), ("Import", self.import_dialog))):
            FlatButton(act, txt, fn).grid(row=0, column=i, sticky="ew", padx=2)

        self.refresh_analysis()

    def _style(self):
        st = ttk.Style()
        try:
            st.theme_use("clam")
        except tk.TclError:
            pass
        st.configure("Dark.TCombobox", fieldbackground=BTN, background=BTN, foreground=TEXT,
                     arrowcolor=TEXT, selectbackground=BTN, selectforeground=TEXT, borderwidth=0)
        st.map("Dark.TCombobox", fieldbackground=[("readonly", BTN)], foreground=[("readonly", TEXT)])
        st.configure("Green.Horizontal.TProgressbar", troughcolor=BTN, background=GREEN, borderwidth=0)
        st.configure("Vertical.TScrollbar", background=BTN, troughcolor=PANEL, borderwidth=0, arrowcolor=SOFT)
        self.root.option_add("*TCombobox*Listbox.background", BTN)
        self.root.option_add("*TCombobox*Listbox.foreground", TEXT)

    def _spin(self, parent, var):
        return tk.Spinbox(parent, from_=1, to=MAX_DEPTH, textvariable=var, width=3, bg=BTN, fg=TEXT,
                          buttonbackground=BTN, insertbackground=TEXT, highlightthickness=0, bd=0,
                          justify="center", font=("TkDefaultFont", 11, "bold"), command=self._depth_edited)

    def _depth_edited(self):
        self._save_settings()

    def _make_move_list(self, parent):
        wrap = tk.Frame(parent, bg=CARD)
        wrap.rowconfigure(0, weight=1)
        wrap.columnconfigure(0, weight=1)
        txt = tk.Text(wrap, bg=CARD, fg=TEXT, bd=0, highlightthickness=0, wrap="word", cursor="arrow",
                      font=("TkDefaultFont", 11), padx=8, pady=6, state="disabled", height=6, width=10,
                      spacing1=2, spacing3=2)
        sb = ttk.Scrollbar(wrap, command=txt.yview)
        txt.configure(yscrollcommand=sb.set)
        txt.grid(row=0, column=0, sticky="nsew")
        sb.grid(row=0, column=1, sticky="ns")
        txt.tag_configure("num", foreground=DIM)
        return wrap, txt

    def _bind_keys(self):
        r = self.root
        r.bind("<Control-n>", lambda _e: self.reset_board())
        r.bind("<Control-z>", lambda _e: self.undo_move())
        r.bind("<Command-z>", lambda _e: self.undo_move())
        r.bind("<Left>", lambda _e: self.goto(self.view - 1))
        r.bind("<Right>", lambda _e: self.goto(self.view + 1))
        r.bind("<Home>", lambda _e: self.goto(0))
        r.bind("<End>", lambda _e: self.goto(len(self.moves)))
        r.bind("f", lambda _e: self.flip())

    def show_help(self):
        messagebox.showinfo("Shortcuts", "Left / Right   step through moves\nHome / End   first / last position\n"
                            "F   flip board\nCtrl+N   reset board\nCtrl+Z   undo last move\n\n"
                            "Right-click a square: mark it\nRight-drag: draw an arrow\nLeft-click: clear marks\n\n"
                            "Depth goes up to %d. Stop interrupts a running search." % MAX_DEPTH)

    # ======================================================================
    # board rendering
    #
    # The canvas is drawn in layers, each addressed by a tag. A layer is only
    # rebuilt when the state it shows has changed:
    #   static   board frame + 64 squares (size / flip / theme)
    #   coord    rank and file letters
    #            square colours (last move, selection, check, marks) are
    #            changed in place with itemconfigure, never recreated
    #   piece    the pieces (rebuilt when the position or hidden squares change)
    #   ovl      legal-move targets, review badge, arrows (a handful of items)
    #   hover    outline of the square under a dragged piece
    #   float    the piece being dragged or animated, moved with canvas.move
    #   bar      evaluation bar (its fill is moved, not rebuilt)
    #   pbar     player bars, keyed on their contents
    # Dragging and move animation never redraw the board: they move one item.
    # ======================================================================
    STACK = ("coord", "piece", "ovl", "hover", "float")
    ANIM_SECONDS = 0.16

    def _init_render_state(self):
        self._static_key = self._piece_key = self._pbar_key = self._bar_geom = None
        self._sq_items, self._sq_colors = {}, {}
        self._float = None              # {"kind": "drag"|"anim", "x": .., "y": ..}
        self._hover_sq = None
        self._press_xy = (0, 0)
        self._bar_shown = 0.5
        self._bar_job = None
        self._resize_job = None
        self._pending_size = (0, 0)
        self.redraw_stats = {"full": 0, "overlay": 0, "static": 0, "pieces": 0, "pbar": 0}

    def _on_resize(self, e):
        # Configure events arrive in bursts while the window is dragged; lay
        # the board out once per burst instead of once per event.
        self._pending_size = (e.width, e.height)
        if self._resize_job is None:
            self._resize_job = self.root.after(15, self._apply_resize)

    def _apply_resize(self):
        self._resize_job = None
        self._layout_canvas(*self._pending_size)
        self.draw()

    def _layout_canvas(self, w=None, h=None):
        w = w or self.canvas.winfo_width()
        h = h or self.canvas.winfo_height()
        bar = (self.BAR_W + self.GAP) if self.show_evalbar.get() else 0
        S = max(24, min((w - bar - 28) // 8, (h - 2 * self.BH - 28) // 8))
        if S != self.S:
            self.S = S
            self.img_cache.clear()
        total_w = 8 * S + bar
        self.ox = (w - total_w) // 2 + bar
        self.oy = (h - 8 * S) // 2

    def _sq_xy(self, sq):
        r, c = sq_to_rc(sq)
        if self.flipped:
            r, c = 7 - r, 7 - c
        return self.ox + c * self.S, self.oy + r * self.S

    def _sq_center(self, sq):
        x, y = self._sq_xy(sq)
        return x + self.S // 2, y + self.S // 2

    def _square_at(self, x, y):
        S = self.S
        c, r = (x - self.ox) // S, (y - self.oy) // S
        if not (0 <= c < 8 and 0 <= r < 8):
            return None
        if self.flipped:
            r, c = 7 - r, 7 - c
        return rc_to_sq(int(r), int(c))

    @staticmethod
    def _blend(c1, c2, t):
        a = [int(c1[i:i + 2], 16) for i in (1, 3, 5)]
        b = [int(c2[i:i + 2], 16) for i in (1, 3, 5)]
        return "#%02x%02x%02x" % tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))

    def cur_board(self):
        return self.boards[self.view]

    def legal_now(self):
        return self.legal_cache.get(self.view, [])

    def _draw_piece_at(self, cx, cy, piece, size=None, tags=(), lifted=False):
        size = size or self.S
        img = self.piece_image(piece, size, lifted=lifted)
        if img is not None:
            self.canvas.create_image(cx, cy, image=img, tags=tags)
            return
        # no Pillow: a Unicode glyph with a contrasting outline
        glyph = GLYPHS[piece.upper()]
        fill = "#ffffff" if piece.isupper() else "#1a1a1a"
        edge = "#1a1a1a" if piece.isupper() else "#e8e8e8"
        font = (self.font_family, int(size * (0.74 if lifted else 0.68)))
        if lifted:
            self.canvas.create_text(cx + 2, cy + 4, text=glyph, font=font, fill="#1c1a18", tags=tags)
        for dx, dy in ((-1, 0), (1, 0), (0, -1), (0, 1)):
            self.canvas.create_text(cx + dx, cy + dy, text=glyph, font=font, fill=edge, tags=tags)
        self.canvas.create_text(cx, cy, text=glyph, font=font, fill=fill, tags=tags)

    # ---- entry points ------------------------------------------------------------
    def draw(self, drag_pos=None):
        """Bring the whole board up to date. Cheap when little has changed:
        only the layers whose inputs differ from the last call are touched."""
        self.redraw_stats["full"] += 1
        self._render_static()
        self._render_squares()
        self._render_pieces()
        self._render_overlays()
        self._render_evalbar()
        self._render_player_bars()
        self._restack()
        if drag_pos is not None and self._float is not None:
            self._float_to(*drag_pos)

    def draw_overlays(self):
        """Engine info lines only change the best-move arrow and the eval bar."""
        self.redraw_stats["overlay"] += 1
        self._render_overlays()
        self._render_evalbar()
        self._restack()

    def _restack(self):
        for tag in self.STACK:
            self.canvas.tag_raise(tag)

    # ---- layers --------------------------------------------------------------------
    def _render_static(self):
        theme = self.theme.get()
        key = (self.S, self.ox, self.oy, self.flipped, theme, self.show_coords.get())
        if key == self._static_key:
            return
        self._static_key = key
        self._piece_key = None                       # pieces must sit above new squares
        self.redraw_stats["static"] += 1
        cv, S = self.canvas, self.S
        light_c, dark_c = THEMES[theme][:2]
        cv.delete("static")
        cv.delete("coord")
        self._sq_items, self._sq_colors = {}, {}
        pad = max(4, S // 12)
        cv.create_rectangle(self.ox - pad + 2, self.oy - pad + 4, self.ox + 8 * S + pad + 2,
                            self.oy + 8 * S + pad + 4, fill=BOARD_SHADOW, outline="", tags="static")
        cv.create_rectangle(self.ox - pad, self.oy - pad, self.ox + 8 * S + pad, self.oy + 8 * S + pad,
                            fill=BOARD_EDGE, outline="", tags="static")
        font = ("TkDefaultFont", max(7, S // 6), "bold")
        for r in range(8):
            for c in range(8):
                rr, cc = (7 - r, 7 - c) if self.flipped else (r, c)
                sq = rc_to_sq(rr, cc)
                light = (rr + cc) % 2 == 0
                color = light_c if light else dark_c
                x0, y0 = self.ox + c * S, self.oy + r * S
                self._sq_items[sq] = cv.create_rectangle(x0, y0, x0 + S, y0 + S, fill=color, outline="",
                                                         tags="static")
                self._sq_colors[sq] = color
                if self.show_coords.get():
                    tc = dark_c if light else light_c
                    if c == 0:
                        cv.create_text(x0 + 3, y0 + 2, text=str(8 - rr), fill=tc, anchor="nw", font=font,
                                       tags="coord")
                    if r == 7:
                        cv.create_text(x0 + S - 3, y0 + S - 1, text=chr(97 + cc), fill=tc, anchor="se",
                                       font=font, tags="coord")

    def _square_color(self, sq, light, last, check_sq):
        light_c, dark_c, last_l, last_d = THEMES[self.theme.get()]
        color = light_c if light else dark_c
        if sq in last or sq == self.selected:
            color = last_l if light else last_d
        if sq in self.marks:
            color = self._blend(color, MARK_COLOR, 0.75)
        if sq == check_sq:
            color = self._blend(color, CHECK_COLOR, 0.8)
        return color

    def _render_squares(self):
        board = self.cur_board()
        check_sq = board.king_square(board.turn) if board.in_check() else None
        last_mv = self.moves[self.view - 1] if self.view > 0 else None
        last = {last_mv[:2], last_mv[2:4]} if last_mv else set()
        cv = self.canvas
        for sq, item in self._sq_items.items():
            r, c = sq_to_rc(sq)
            color = self._square_color(sq, (r + c) % 2 == 0, last, check_sq)
            if self._sq_colors.get(sq) != color:
                cv.itemconfigure(item, fill=color)
                self._sq_colors[sq] = color

    def _hidden_squares(self):
        hide = set()
        if self.drag and self._float is not None and self._float["kind"] == "drag":
            hide.add(self.drag[0])
        if self.anim:
            hide.add(self.anim["frm"])
        return frozenset(hide)

    def _render_pieces(self):
        board = self.cur_board()
        hide = self._hidden_squares()
        key = (tuple(map(tuple, board.grid)), hide, self.S, self.ox, self.oy, self.flipped)
        if key == self._piece_key:
            return
        self._piece_key = key
        self.redraw_stats["pieces"] += 1
        cv, S = self.canvas, self.S
        cv.delete("piece")
        for r in range(8):
            for c in range(8):
                rr, cc = (7 - r, 7 - c) if self.flipped else (r, c)
                piece = board.grid[rr][cc]
                if piece and rc_to_sq(rr, cc) not in hide:
                    self._draw_piece_at(self.ox + c * S + S // 2, self.oy + r * S + S // 2, piece, tags="piece")

    def _render_overlays(self):
        cv, S = self.canvas, self.S
        cv.delete("ovl")
        board = self.cur_board()
        sel = self.selected
        if sel and self.show_legal.get():
            for m in self.legal_now():
                if m[:2] != sel or len(m) == 5 and m[4] != "q":
                    continue
                sq = m[2:4]
                x, y = self._sq_center(sq)
                shade = self._blend(self._sq_colors.get(sq, "#808080"), "#000000", 0.22)
                if board.piece_at(sq):
                    w = max(3, S // 11)
                    inset = w // 2 + 1
                    cv.create_oval(x - S // 2 + inset, y - S // 2 + inset, x + S // 2 - inset, y + S // 2 - inset,
                                   outline=shade, width=w, tags="ovl")
                else:
                    rad = max(5, S // 6)
                    cv.create_oval(x - rad, y - rad, x + rad, y + rad, fill=shade, outline="", tags="ovl")

        # move badge (after review)
        if self.show_badges.get() and self.view > 0 and self.view - 1 < len(self.cls) and self.cls[self.view - 1]:
            key = self.cls[self.view - 1]
            bx, by = self._sq_xy(self.moves[self.view - 1][2:4])
            rad = max(8, S // 5)
            cx, cy = bx + S - rad + 2, by + rad - 2
            cv.create_oval(cx - rad + 1, cy - rad + 2, cx + rad + 1, cy + rad + 2, fill=BOARD_SHADOW, outline="",
                           tags="ovl")
            cv.create_oval(cx - rad, cy - rad, cx + rad, cy + rad, fill=A.CLASSES[key][2], outline="#ffffff",
                           width=2, tags="ovl")
            cv.create_text(cx, cy, text=A.CLASSES[key][1], fill="#ffffff",
                           font=(self.font_family, max(7, int(rad * 0.95)), "bold"), tags="ovl")

        for a, b in self.arrows:
            self._arrow(a, b, ARROW_COLOR)
        if self.best_arrow and self.engine_on.get() and self.show_arrow.get():
            self._arrow(self.best_arrow[0], self.best_arrow[1], BEST_ARROW)

    def _arrow(self, a, b, color):
        if a == b:
            return
        S = self.S
        (x1, y1), (x2, y2) = self._sq_center(a), self._sq_center(b)
        # start a little way out of the origin square, as chess.com does
        dx, dy = x2 - x1, y2 - y1
        dist = max(1.0, (dx * dx + dy * dy) ** 0.5)
        off = S * 0.28
        self.canvas.create_line(x1 + dx / dist * off, y1 + dy / dist * off, x2, y2, fill=color,
                                width=max(6, S // 6), arrow="last",
                                arrowshape=(S * 0.38, S * 0.38, S * 0.17), capstyle="round", tags="ovl")

    def _render_evalbar(self):
        cv = self.canvas
        if not self.show_evalbar.get():
            if self._bar_geom is not None:
                cv.delete("bar")
                self._bar_geom = None
            return
        geom = (self.S, self.ox, self.oy, self.flipped)
        if geom != self._bar_geom:
            self._bar_geom = geom
            cv.delete("bar")
            x0 = self.ox - self.GAP - self.BAR_W
            y0, h = self.oy, 8 * self.S
            cv.create_rectangle(x0, y0, x0 + self.BAR_W, y0 + h, fill="#403d39", outline="", tags="bar")
            cv.create_rectangle(x0, y0, x0 + self.BAR_W, y0, fill="#f2f2f2", outline="", tags=("bar", "barfill"))
            cv.create_line(x0, y0 + h // 2, x0 + self.BAR_W, y0 + h // 2, fill="#8a8784", tags=("bar", "barmid"))
            cv.create_text(x0, y0, text="", font=("TkDefaultFont", 7, "bold"), tags=("bar", "barlabel"))
            self._bar_shown = self.eval_frac
        if self.animate.get() and abs(self.eval_frac - self._bar_shown) > 0.003:
            if self._bar_job is None:
                self._bar_job = self.root.after(16, self._tween_bar)
        else:
            self._bar_shown = self.eval_frac
        self._place_bar()

    def _tween_bar(self):
        self._bar_job = None
        if self._bar_geom is None:
            return
        d = self.eval_frac - self._bar_shown
        if abs(d) <= 0.003:
            self._bar_shown = self.eval_frac
        else:
            self._bar_shown += d * 0.22
            self._bar_job = self.root.after(16, self._tween_bar)
        self._place_bar()

    def _place_bar(self):
        cv, W = self.canvas, self.BAR_W
        x0 = self.ox - self.GAP - W
        y0, h = self.oy, 8 * self.S
        f = self._bar_shown
        if self.flipped:       # white on top
            cv.coords("barfill", x0, y0, x0 + W, y0 + h * f)
        else:
            cv.coords("barfill", x0, y0 + h * (1 - f), x0 + W, y0 + h)
        white_adv = self.eval_frac >= 0.5
        at_top = (white_adv == self.flipped)
        ty, anchor = (y0 + 4, "n") if at_top else (y0 + h - 4, "s")
        cv.coords("barlabel", x0 + W // 2, ty)
        cv.itemconfigure("barlabel", text=self.eval_label, anchor=anchor,
                         fill="#403d39" if white_adv else "#f2f2f2")

    def _material(self, board):
        counts = {"w": dict.fromkeys("PNBRQ", 0), "b": dict.fromkeys("PNBRQ", 0)}
        for row in board.grid:
            for p in row:
                if p and p.upper() != "K":
                    counts["w" if p.isupper() else "b"][p.upper()] += 1
        lost = {col: {k: max(0, START_COUNTS[k] - counts[col][k]) for k in START_COUNTS} for col in "wb"}
        val = {col: sum(PIECE_VALUE[k] * counts[col][k] for k in START_COUNTS) for col in "wb"}
        return lost, val["w"] - val["b"]

    def _render_player_bars(self):
        board = self.cur_board()
        key = (tuple(map(tuple, board.grid)), board.turn, self.flipped, self.title_text, self.S, self.ox, self.oy)
        if key == self._pbar_key:
            return
        self._pbar_key = key
        self.redraw_stats["pbar"] += 1
        self.canvas.delete("pbar")
        self._draw_player_bars()

    def _draw_player_bars(self):
        cv = self.canvas
        S = self.S
        board = self.cur_board()
        lost, diff = self._material(board)
        top_color = "w" if self.flipped else "b"
        bot_color = "b" if self.flipped else "w"
        turn = board.turn
        pad = max(4, S // 12)
        for color, y in ((top_color, self.oy - self.BH - pad), (bot_color, self.oy + 8 * S + pad)):
            x0 = self.ox
            cy = y + self.BH // 2
            name = "White" if color == "w" else "Black"
            if self.title_text and "|" in self.title_text:
                names = self.title_text.split("|")
                name = (names[0] if color == "w" else names[1]).strip() or name
            to_move = turn == color
            cv.create_rectangle(x0 + 2, cy - 15, x0 + 32, cy + 15, fill="#ececec" if color == "w" else "#4a4743",
                                outline=GREEN if to_move else "#5c5955", width=2 if to_move else 1, tags="pbar")
            king = "K" if color == "w" else "k"
            img = self.piece_image(king, 24, small=True)
            if img is not None:
                cv.create_image(x0 + 17, cy, image=img, tags="pbar")
            else:
                cv.create_text(x0 + 17, cy, text=GLYPHS["K"], fill="#1a1a1a" if color == "w" else "#f0f0f0",
                               font=(self.font_family, 15), tags="pbar")
            cv.create_text(x0 + 42, cy - 8, text=name, fill=TEXT if to_move else SOFT, anchor="w",
                           font=("TkDefaultFont", 11, "bold"), tags="pbar")
            captured_from = "b" if color == "w" else "w"
            x = x0 + 42
            for k in "QRBNP":
                n = lost[captured_from][k]
                for _ in range(n):
                    p = k if captured_from == "w" else k.lower()
                    img = self.piece_image(p, 18, small=True)
                    if img is not None:
                        cv.create_image(x + 8, cy + 9, image=img, tags="pbar")
                    else:
                        cv.create_text(x + 6, cy + 9, text=GLYPHS[k], fill=SOFT, font=(self.font_family, 10),
                                       tags="pbar")
                    x += 7 if k == "P" else 11
                if n:
                    x += 4
            adv = diff if color == "w" else -diff
            if adv > 0:
                cv.create_text(x + 8, cy + 9, text="+%d" % adv, fill=DIM, anchor="w",
                               font=("TkDefaultFont", 9, "bold"), tags="pbar")
            if to_move:
                cv.create_oval(x0 + 8 * S - 12, cy - 4, x0 + 8 * S - 4, cy + 4, fill=GREEN, outline="", tags="pbar")

    # ---- floating piece (drag and animation) ---------------------------------------
    def _lift(self, piece, x, y, kind):
        self.canvas.delete("float")
        self._float = {"kind": kind, "x": x, "y": y}
        lifted = kind == "drag"
        self._draw_piece_at(x, y, piece, size=int(self.S * 1.06) if lifted else self.S, tags="float",
                            lifted=lifted)

    def _float_to(self, x, y):
        f = self._float
        if f is None:
            return
        self.canvas.move("float", x - f["x"], y - f["y"])
        f["x"], f["y"] = x, y

    def _set_hover(self, sq):
        if sq == self._hover_sq:
            return
        self._hover_sq = sq
        cv = self.canvas
        cv.delete("hover")
        if sq is not None:
            x, y = self._sq_xy(sq)
            w = max(2, self.S // 20)
            cv.create_rectangle(x + w // 2, y + w // 2, x + self.S - w // 2, y + self.S - w // 2,
                                outline=HOVER_COLOR, width=w, tags="hover")
            cv.tag_raise("float")

    def _drop_float(self):
        self.canvas.delete("float")
        self.canvas.delete("hover")
        self._float = None
        self._hover_sq = None

    # ======================================================================
    # model helpers
    # ======================================================================
    def _reset_model(self, fen):
        self.start_fen = fen
        self.moves, self.sans = [], []
        self.boards = [Board(fen)]
        self.legal_cache = {}
        self.view = 0
        self.invalidate_review()
        self.reviewing = False
        self.result_code = "*"
        self.title_text = ""
        self.selected = None
        self.best_arrow = None
        self.arrows, self.marks = set(), set()
        self.anim = None
        self.drag = None
        self._drop_float()
        self.eval_frac, self.eval_label = 0.5, "0.0"
        self.live = {"text": "--", "depth": 0, "pv": [], "nodes": 0, "nps": 0}
        self.refresh_moves()
        self.refresh_analysis()

    def invalidate_review(self):
        self.cls, self.evals, self.bests, self.acc = [], [], [], None
        self.review_note = {}

    def reset_board(self, fen=None):
        self.cancel_review(quiet=True)
        self.game_id += 1
        self.interrupt_engine()
        self._reset_model(fen or START_FEN)
        self.ensure_legal(0)
        self.live_update()
        self.draw()

    def goto(self, ply):
        if not self.moves and ply != 0:
            return
        ply = max(0, min(len(self.moves), ply))
        if ply == self.view:
            return
        self.view = ply
        self.selected = None
        self.refresh_moves()
        self.ensure_legal(ply)
        self.live_update()
        self.refresh_analysis()
        self.draw()

    def undo_move(self):
        if not self.moves or self.anim or self.reviewing:
            return
        self._truncate(len(self.moves) - 1)
        self.view = len(self.moves)
        self.live_update()

    def _truncate(self, ply):
        del self.moves[ply:], self.sans[ply:], self.boards[ply + 1:]
        for k in [k for k in self.legal_cache if k > ply]:
            del self.legal_cache[k]
        self.invalidate_review()
        self.view = min(self.view, ply)
        self.selected = None
        self.refresh_moves()
        self.refresh_analysis()
        self.ensure_legal(self.view)
        self.draw()

    def ensure_legal(self, ply, then=None):
        if ply in self.legal_cache:
            if then:
                then()
            return
        gid = self.game_id
        snap = list(self.moves[:ply])
        start = self.start_fen

        def done(legal):
            if gid != self.game_id:
                return
            self.legal_cache[ply] = legal
            if then:
                then()
            self.draw()

        self._job(lambda: self.engine.legal_moves(start, snap), done, lambda: gid == self.game_id)

    def flip(self):
        self.flipped = not self.flipped
        self.draw()

    # ======================================================================
    # engine job plumbing (single worker thread, restartable engine)
    # ======================================================================
    def _start_engine(self):
        try:
            self.engine = Engine(self.cmd)
            self.engine.set_option("Hash", HASH_MB)
        except Exception as e:  # noqa: BLE001
            messagebox.showerror("Engine error", "Could not start the Lua engine:\n%s" % e)
            self.root.destroy()
            return
        self.ensure_legal(0)

    def _job(self, fn, cb, valid=None, kind="quick"):
        self.jobs.put((fn, cb, valid or (lambda: True), kind))

    def _restart_engine(self):
        try:
            self.engine = Engine(self.cmd)
            self.engine.set_option("Hash", HASH_MB)
        except Exception as e:  # noqa: BLE001
            self.events.put(("error", "Could not restart the engine: %s" % e, None))
        with self.run_lock:
            self.need_restart = False

    def _worker(self):
        while True:
            fn, cb, valid, kind = self.jobs.get()
            if self.need_restart:
                self._restart_engine()
            try:
                if not valid():
                    self.events.put(("skip", None, None))
                    continue
                with self.run_lock:
                    self.running = kind
                res = fn()
                with self.run_lock:
                    self.running = None
                self.events.put(("done", cb, res))
            except Exception as e:  # noqa: BLE001
                with self.run_lock:
                    self.running = None
                    aborted = self.need_restart
                if aborted:
                    self._restart_engine()
                    self.events.put(("skip", None, None))
                else:
                    self.events.put(("error", str(e), None))

    def interrupt_engine(self):
        """Abort a running live/review search by killing the engine process.
        The worker notices, starts a fresh engine and carries on."""
        with self.run_lock:
            if self.running in ("live", "review") and self.engine is not None and not self.need_restart:
                self.need_restart = True
                self.engine.kill()
                return True
        return False

    def _poll(self):
        try:
            while True:
                kind, a, b = self.events.get_nowait()
                if kind == "done":
                    a(b)
                elif kind == "error":
                    self.reviewing = False
                    self._review_ui(False)
                    messagebox.showerror("Engine error", a)
                elif kind == "info":
                    self._on_info(a, b)
                elif kind == "progress":
                    rid, i, n = a
                    if rid == self.review_id and self.reviewing:
                        self.progress.configure(value=100.0 * i / max(1, n))
                        self.rv_text.configure(text="Reviewing... position %d of %d" % (i, n))
        except queue.Empty:
            pass
        self.root.after(30, self._poll)

    # ======================================================================
    # mouse input
    # ======================================================================
    def can_move(self):
        return (self.engine is not None and self.anim is None and self.view == len(self.moves)
                and self.view in self.legal_cache and not self.reviewing)

    def _targets(self, frm):
        return [m for m in self.legal_now() if m[:2] == frm]

    def on_press(self, e):
        self.arrows, self.marks = set(), set()
        if not self.can_move() and not (self.view < len(self.moves) and self.view in self.legal_cache
                                        and not self.reviewing):
            self.draw()
            return
        sq = self._square_at(e.x, e.y)
        if sq is None:
            return
        piece = self.cur_board().piece_at(sq)
        if self.selected and sq != self.selected:
            if any(m[2:4] == sq for m in self._targets(self.selected)):
                self._try_move(self.selected, sq)
                return
        own = piece is not None and piece.isupper() == (self.cur_board().turn == "w")
        if own and self._targets(sq):
            self.selected = sq
            self.drag = (sq, piece)
            self._press_xy = (e.x, e.y)
        else:
            self.selected = None
        self.draw()

    def on_drag(self, e):
        if not self.drag:
            return
        if self._float is None:
            px, py = self._press_xy
            if abs(e.x - px) + abs(e.y - py) < 4:      # hand jitter: still a click
                return
            self._lift(self.drag[1], e.x, e.y, "drag")
            self._render_pieces()                      # hide the origin square once
            self._restack()
        self._float_to(e.x, e.y)
        self._set_hover(self._square_at(e.x, e.y))

    def on_release(self, e):
        if not self.drag:
            return
        sq, _piece = self.drag
        self.drag = None
        dragged = self._float is not None
        self._drop_float()
        dest = self._square_at(e.x, e.y)
        if dest and dest != sq and any(m[2:4] == dest for m in self._targets(sq)):
            # a dropped piece is already where it is going: no slide animation
            self._try_move(sq, dest, animate=self.animate.get() and not dragged)
        else:
            self.draw()

    def on_rpress(self, e):
        self.right_from = self._square_at(e.x, e.y)
        self.selected = None

    def on_rrelease(self, e):
        to = self._square_at(e.x, e.y)
        frm, self.right_from = self.right_from, None
        if frm is None or to is None:
            return
        if frm == to:
            self.marks ^= {frm}
        else:
            self.arrows ^= {(frm, to)}
        self.draw()

    def _try_move(self, frm, to, animate=None):
        cands = [m for m in self._targets(frm) if m[2:4] == to]
        if not cands:
            return
        if len(cands[0]) == 5:
            move = frm + to + self._ask_promotion(self.cur_board().turn)
            if move not in cands:
                move = frm + to + "q"
        else:
            move = cands[0]
        self.play_move(move, animate=self.animate.get() if animate is None else animate)

    def _ask_promotion(self, color):
        win = tk.Toplevel(self.root)
        win.title("Promote to")
        win.configure(bg=CARD)
        win.transient(self.root)
        win.resizable(False, False)
        choice = tk.StringVar(value="q")
        refs = []
        row = tk.Frame(win, bg=CARD)
        row.pack(padx=10, pady=10)
        for key in ("q", "r", "b", "n"):
            piece = key.upper() if color == "w" else key
            img = self.piece_image(piece, 72, small=True)
            refs.append(img)

            def pick(k=key):
                choice.set(k)
                win.destroy()

            if img is not None:
                btn = tk.Button(row, image=img, command=pick, bg=BTN, activebackground=BTN_HI, relief="flat", bd=0)
            else:
                btn = tk.Button(row, text=GLYPHS[key.upper()], font=(self.font_family, 36), command=pick)
            btn.pack(side="left", padx=4)
        win.protocol("WM_DELETE_WINDOW", lambda: (choice.set("q"), win.destroy()))
        win.update_idletasks()
        win.grab_set()
        self.root.wait_window(win)
        return choice.get()

    # ---- playing a move on the board ---------------------------------------------
    def play_move(self, uci, animate=False):
        self.selected = None
        if animate:
            piece = self.cur_board().piece_at(uci[:2])
            self.anim = {"piece": piece, "frm": uci[:2], "to": uci[2:4], "t0": time.perf_counter()}
            self._lift(piece, *self._sq_center(uci[:2]), "anim")
            self.draw()                                # hides the origin square, clears targets
            self._animate(uci, self.game_id)
        else:
            self._commit_move(uci)

    def _animate(self, uci, gid):
        """Time-based slide (ease-out cubic): the frame rate only changes how
        smooth it looks, never how long it takes. Each frame moves one item."""
        if gid != self.game_id or not self.anim:
            self._drop_float()
            return
        t = (time.perf_counter() - self.anim["t0"]) / self.ANIM_SECONDS
        if t >= 1.0:
            self.anim = None
            self._drop_float()
            self._commit_move(uci)
            return
        k = 1 - (1 - t) ** 3
        (x1, y1), (x2, y2) = self._sq_center(self.anim["frm"]), self._sq_center(self.anim["to"])
        self._float_to(x1 + (x2 - x1) * k, y1 + (y2 - y1) * k)
        self.root.after(8, lambda: self._animate(uci, gid))

    def _commit_move(self, uci):
        if self.view < len(self.moves):            # branch off from the middle of the line
            self._truncate(self.view)
        board = self.boards[-1]
        legal = self.legal_cache.get(len(self.moves), [])
        san = make_san(board, uci, legal)
        nb = board.copy()
        nb.push(uci)
        self.boards.append(nb)
        self.moves.append(uci)
        self.sans.append(san)
        self.view = len(self.moves)
        self.best_arrow = None
        self.invalidate_review()
        self.refresh_moves()
        self.refresh_analysis()
        self.draw()
        ply = self.view
        self.ensure_legal(ply, then=lambda: self._mark_check(ply))
        self.live_update()

    def _mark_check(self, ply):
        if ply != len(self.moves) or not self.sans:
            return
        if self.sans[-1][-1] not in "+#" and self.boards[-1].in_check():
            self.sans[-1] += "#" if not self.legal_cache.get(ply) else "+"
            self.refresh_moves()

    # ======================================================================
    # move list & analysis panel
    # ======================================================================
    def refresh_moves(self):
        txt = self.moves_txt
        txt.configure(state="normal")
        txt.delete("1.0", "end")
        for t in list(txt.tag_names()):
            if t.startswith("m") or t.startswith("cl"):
                txt.tag_delete(t)
        b0 = self.boards[0]
        num = b0.fullmove
        white = b0.turn == "w"
        for i, san in enumerate(self.sans):
            if white or i == 0:
                txt.insert("end", ("%d." % num) if white else ("%d..." % num), "num")
                txt.insert("end", " ")
            tag = "m%d" % (i + 1)
            txt.insert("end", san, tag)
            key = self.cls[i] if i < len(self.cls) else None
            if key in ("brilliant", "great", "inaccuracy", "mistake", "miss", "blunder"):
                txt.insert("end", A.CLASSES[key][1], ("cl%d" % i,))
                txt.tag_configure("cl%d" % i, foreground=A.CLASSES[key][2])
                txt.tag_configure(tag, foreground=A.CLASSES[key][2])
            txt.insert("end", "  ")
            txt.tag_bind(tag, "<Button-1>", lambda _e, p=i + 1: self.goto(p))
            txt.tag_bind(tag, "<Enter>", lambda _e: txt.configure(cursor="hand2"))
            txt.tag_bind(tag, "<Leave>", lambda _e: txt.configure(cursor="arrow"))
            if not white:
                num += 1
            white = not white
            if white:
                txt.insert("end", "\n")
        if self.view > 0:
            txt.tag_configure("m%d" % self.view, background="#4b4845", underline=True)
            try:
                txt.see("m%d.first" % self.view)
            except tk.TclError:
                pass
        txt.configure(state="disabled")
        op = A.opening_name(self.sans[:12])
        self.opening_lbl.configure(text=("\u2263 " + op[0]) if op else "")
        self.draw_graph()

    def refresh_analysis(self):
        if self.engine_on.get():
            if self.live.get("depth"):
                self.a_eval.configure(text=self.live["text"])
                nps = self.live.get("nps", 0)
                nodes = self.live.get("nodes", 0)
                extra = "  \u2022  %s nodes" % self._human(nodes) if nodes else ""
                extra += "  \u2022  %s n/s" % self._human(nps) if nps else ""
                self.a_depth.configure(text="Depth %d/%d%s" % (self.live["depth"], self.get_live_depth(), extra))
                self.a_pv.configure(text=" ".join(self.live["pv"]) or "...")
        else:
            self.a_eval.configure(text="--")
            self.a_depth.configure(text="Engine is off")
            self.a_pv.configure(text="Turn the engine on to see the best line.")
        v = self.view
        if v > 0 and v - 1 < len(self.cls) and self.cls[v - 1]:
            key = self.cls[v - 1]
            name = A.CLASSES[key][0]
            note = self.review_note.get(v, "")
            self.feedback.configure(text="%s is %s %s%s" % (self.sans[v - 1], "an" if name[0] in "AEIOU" else "a",
                                    name.lower() if key != "book" else "book move",
                                    ("\n" + note) if note else ""), fg=A.CLASSES[key][2])
        else:
            self.feedback.configure(text="")
        for w in self.summary.winfo_children():
            w.destroy()
        if self.acc:
            self._build_summary()
        self.review_btn.enable(bool(self.moves) and not self.reviewing)

    @staticmethod
    def _human(n):
        n = int(n)
        if n >= 1_000_000:
            return "%.1fM" % (n / 1_000_000)
        if n >= 1000:
            return "%.1fk" % (n / 1000)
        return str(n)

    def _build_summary(self):
        s = self.summary
        for i in range(3):
            s.columnconfigure(i, weight=1)
        names = (("White", "w"), ("Black", "b"))
        for col, (name, _k) in enumerate(names, start=1):
            tk.Label(s, text=name, bg=CARD, fg=SOFT, font=("TkDefaultFont", 10, "bold")).grid(row=0, column=col,
                                                                                             pady=(6, 0))
        tk.Label(s, text="Accuracy", bg=CARD, fg=DIM).grid(row=1, column=0, sticky="w", padx=8)
        for col, (_n, key) in enumerate(names, start=1):
            tk.Label(s, text="%.1f" % self.acc[key], bg="#ffffff" if key == "w" else "#4a4743",
                     fg="#262421" if key == "w" else "#ffffff", font=("TkDefaultFont", 13, "bold"),
                     padx=10, pady=2).grid(row=1, column=col, pady=3)
        tk.Label(s, text="Est. rating", bg=CARD, fg=DIM).grid(row=2, column=0, sticky="w", padx=8)
        for col, (_n, key) in enumerate(names, start=1):
            tk.Label(s, text=str(A.estimated_rating(self.acc[key])), bg=CARD, fg=TEXT).grid(row=2, column=col)
        row = 3
        for k in A.CLASS_ORDER:
            cw, cb = self.acc["counts"]["w"].get(k, 0), self.acc["counts"]["b"].get(k, 0)
            if not (cw or cb):
                continue
            tk.Label(s, text="%s %s" % (A.CLASSES[k][1], A.CLASSES[k][0]), bg=CARD, fg=A.CLASSES[k][2],
                     anchor="w").grid(row=row, column=0, sticky="w", padx=8)
            tk.Label(s, text=str(cw), bg=CARD, fg=TEXT).grid(row=row, column=1)
            tk.Label(s, text=str(cb), bg=CARD, fg=TEXT).grid(row=row, column=2)
            row += 1
        tk.Frame(s, bg=CARD, height=4).grid(row=row, column=0)

    # ---- eval graph ----------------------------------------------------------------
    def draw_graph(self):
        g = self.graph
        g.delete("all")
        w, h = g.winfo_width(), g.winfo_height()
        if w < 20:
            return
        g.create_rectangle(0, 0, w, h, fill="#3a3835", outline="")
        n = len(self.evals)
        if n < 2:
            g.create_text(w // 2, h // 2, text="Run Game Review to see the evaluation graph", fill=DIM)
            return
        xs = [i * (w - 1) / (n - 1) for i in range(n)]
        pts = [(xs[i], h - (A.win_chance(cp if cp is not None else 0) / 100.0) * h) for i, cp in enumerate(self.evals)]
        poly = [(0, h)] + pts + [(w, h)]
        g.create_polygon([c for p in poly for c in p], fill="#f2f2f2", outline="")
        g.create_line(0, h / 2, w, h / 2, fill="#7a7773")
        g.create_line([c for p in pts for c in p], fill="#bdbdbd")
        x = xs[min(self.view, n - 1)]
        g.create_line(x, 0, x, h, fill=GREEN, width=2)
        for i in range(1, n):
            k = self.cls[i - 1] if i - 1 < len(self.cls) else None
            if k in ("blunder", "mistake", "miss", "brilliant", "great"):
                g.create_oval(xs[i] - 3, pts[i][1] - 3, xs[i] + 3, pts[i][1] + 3, fill=A.CLASSES[k][2], outline="")

    def _graph_click(self, e):
        n = len(self.evals)
        if n < 2:
            return
        w = max(1, self.graph.winfo_width() - 1)
        self.goto(int(round(e.x / w * (n - 1))))

    # ======================================================================
    # live analysis
    # ======================================================================
    def toggle_engine(self):
        if self.engine_on.get():
            if self.reviewing:
                self.engine_on.set(False)
                return
            self.live_update()
        else:
            self.live_token += 1
            self.interrupt_engine()
            self.best_arrow = None
            self.live = {"text": "--", "depth": 0, "pv": [], "nodes": 0, "nps": 0}
            self.refresh_analysis()
            self.draw()

    def apply_live_settings(self):
        self.live_depth.set(str(self.get_live_depth()))
        self._save_settings()
        self.live_update()
        self.refresh_analysis()

    def stop_engine_search(self):
        """Stop the running search; the best result so far stays on screen."""
        self.live_token += 1
        self.interrupt_engine()
        if self.engine_on.get():
            self.a_depth.configure(text="Stopped at depth %d" % self.live.get("depth", 0))

    def live_update(self):
        self.live_token += 1
        token = self.live_token
        self.interrupt_engine()                       # drop any search still running
        if not (self.engine_on.get() and self.engine and not self.reviewing):
            return
        ply = self.view
        snap = list(self.moves[:ply])
        start = self.start_fen
        depth = self.get_live_depth()
        ms = TIME_LIMITS.get(self.live_time.get())
        self.live = {"text": "...", "depth": 0, "pv": [], "nodes": 0, "nps": 0}
        self.a_eval.configure(text="...")
        self.a_depth.configure(text="Thinking...")
        self.a_pv.configure(text="")

        def on_info(line):
            self.events.put(("info", ("live", token, ply), line))

        def task():
            return self.engine.search(start, snap, depth=depth, movetime=ms, on_info=on_info)

        def done(res):
            if token != self.live_token:
                return
            if res[0] is None:
                self.live = {"text": "--", "depth": 0, "pv": [], "nodes": 0, "nps": 0}
                self.a_eval.configure(text="--")
                self.a_depth.configure(text="No legal moves here")
                self.a_pv.configure(text="")
                return
            self.a_depth.configure(text="Done \u2022 depth %d" % self.live.get("depth", 0) +
                                   ("  \u2022  %s nodes" % self._human(self.live["nodes"]) if self.live.get("nodes") else ""))

        self._job(task, done, lambda: token == self.live_token and self.engine_on.get(), kind="live")

    def _on_info(self, token, line):
        _kind, tk_, ply = token
        if tk_ != self.live_token or not self.engine_on.get() or ply >= len(self.boards):
            return
        p = A.parse_info(line)
        if not p:
            return
        white = self.boards[ply].turn == "w"
        cp = A.to_white_cp(p["kind"], p["value"], white)
        mate = (p["value"] if white else -p["value"]) if p["kind"] == "mate" else None
        if ply == self.view:
            self.eval_frac = A.eval_fraction(cp)
            self.eval_label = A.short_eval(cp, mate)
            self.best_arrow = (p["pv"][0][:2], p["pv"][0][2:4]) if p["pv"] else None
        self.live = {"text": A.format_eval(p["kind"], p["value"], white), "depth": p.get("depth", 0),
                     "pv": pv_to_san(self.boards[ply], p["pv"], 10), "nodes": p.get("nodes", 0),
                     "nps": p.get("nps", 0)}
        self.refresh_analysis()
        self.draw_overlays()

    # ======================================================================
    # game review
    # ======================================================================
    def _review_ui(self, active):
        if active:
            self.progress.grid()
            self.cancel_btn.grid()
        else:
            self.progress.grid_remove()
            self.cancel_btn.grid_remove()

    def start_review(self):
        if self.reviewing or not self.moves or self.engine is None:
            return
        depth, cap = self.get_rev_depth(), TIME_LIMITS.get(self.rev_time.get())
        self.rev_depth.set(str(depth))
        self._save_settings()
        self.review_id += 1
        rid = self.review_id
        gid = self.game_id
        self.reviewing = True
        self.engine_on.set(False)
        self.live_token += 1
        self.interrupt_engine()
        self.best_arrow = None
        self.live = {"text": "--", "depth": 0, "pv": [], "nodes": 0, "nps": 0}
        self._review_ui(True)
        self.progress.configure(value=0)
        self.rv_text.configure(text="Reviewing at depth %d..." % depth)
        start, moves = self.start_fen, list(self.moves)
        boards = [b.copy() for b in self.boards]

        def task():
            evals, bests = [], []
            n = len(moves) + 1
            for i in range(n):
                if rid != self.review_id:
                    return None
                b = boards[i]
                best, info = self.engine.search(start, moves[:i], depth=depth, movetime=cap)
                if best is None:                                  # checkmate / stalemate
                    cp = (-A.MATE_CP if b.turn == "w" else A.MATE_CP) if b.in_check() else 0
                    evals.append(cp)
                    bests.append(None)
                else:
                    p = A.parse_info(info) if info else None
                    evals.append(A.to_white_cp(p["kind"], p["value"], b.turn == "w") if p else 0)
                    bests.append(best)
                self.events.put(("progress", (rid, i + 1, n), None))
            return evals, bests

        def done(res):
            if rid != self.review_id or gid != self.game_id or res is None:
                return
            self.reviewing = False
            self._review_ui(False)
            self.apply_review(*res)
            self.rv_text.configure(text="Review complete (depth %d)." % depth)
            self.goto(0)
            self.refresh_moves()
            self.refresh_analysis()
            self.draw()

        self._job(task, done, lambda: rid == self.review_id and gid == self.game_id, kind="review")

    def cancel_review(self, quiet=False):
        if not self.reviewing:
            return
        self.review_id += 1            # makes the running task and its callback stale
        self.reviewing = False
        self.interrupt_engine()
        self._review_ui(False)
        self.rv_text.configure(text="" if quiet else "Review cancelled.")
        self.refresh_analysis()

    def apply_review(self, evals, bests):
        self.evals, self.bests = evals, bests
        n = len(self.moves)
        cls, notes = [], {}
        accs = {"w": [], "b": []}
        counts = {"w": {}, "b": {}}
        prev_cls = None
        for i in range(n):
            b = self.boards[i]
            white = b.turn == "w"
            side = "w" if white else "b"
            before, after = evals[i], evals[i + 1]
            played = self.moves[i]
            is_best = played == bests[i]
            book = A.is_book_move(self.sans, i)
            sac = False
            if i + 2 <= n:
                sign = 1 if white else -1
                d = sign * (A.material_balance(self.boards[i + 2].grid) - A.material_balance(b.grid))
                sac = d <= -200
            capture = b.piece_at(played[2:4]) is not None
            only = is_best and not capture and 20 <= A.mover_win(before, white) <= 45
            key = A.classify_move(before, after, white, played_is_best=is_best, is_book=book,
                                  sacrifice=sac, was_only_move=only, gap_to_second=20)
            key = A.refine_miss(key, prev_cls, before, white)
            cls.append(key)
            prev_cls = key
            counts[side][key] = counts[side].get(key, 0) + 1
            wb, wa = A.mover_win(before, white), A.mover_win(after, white)
            accs[side].append(100.0 if book else A.move_accuracy(wb, wa))
            if key in ("inaccuracy", "mistake", "miss", "blunder") and bests[i]:
                notes[i + 1] = "Best was %s." % make_san(b, bests[i], self.legal_cache.get(i, [bests[i]]))
        self.cls = cls
        self.review_note = notes
        self.acc = {"w": A.game_accuracy(accs["w"]), "b": A.game_accuracy(accs["b"]), "counts": counts}

    # ======================================================================
    # FEN / PGN
    # ======================================================================
    def copy_fen(self):
        self.root.clipboard_clear()
        self.root.clipboard_append(self.cur_board().fen())
        self.rv_text.configure(text="FEN copied to clipboard")

    def build_pgn(self):
        w, b = "?", "?"
        if self.title_text and "|" in self.title_text:
            w, b = [x.strip() or "?" for x in self.title_text.split("|")[:2]]
        hdr = [("Event", "Fig analysis"), ("Site", "Fig GUI"),
               ("Date", datetime.date.today().strftime("%Y.%m.%d")), ("Round", "-"),
               ("White", w), ("Black", b), ("Result", self.result_code)]
        if self.start_fen != START_FEN:
            hdr += [("SetUp", "1"), ("FEN", self.start_fen)]
        op = A.opening_name(self.sans[:12])
        if op:
            hdr.append(("Opening", op[0]))
        text = "\n".join('[%s "%s"]' % kv for kv in hdr) + "\n\n"
        b0 = self.boards[0]
        parts, turn, num = [], b0.turn, b0.fullmove
        for i, san in enumerate(self.sans):
            if turn == "w":
                parts.append("%d. %s" % (num, san))
            else:
                parts.append(("%d... %s" % (num, san)) if i == 0 else san)
                num += 1
            if i + 1 < len(self.evals) and self.evals[i + 1] is not None:
                parts.append("{[%%eval %.2f]}" % (self.evals[i + 1] / 100.0))
            turn = "b" if turn == "w" else "w"
        parts.append(self.result_code)
        return text + " ".join(parts) + "\n"

    def copy_pgn(self):
        self.root.clipboard_clear()
        self.root.clipboard_append(self.build_pgn())
        self.rv_text.configure(text="PGN copied to clipboard")

    def save_pgn(self):
        path = filedialog.asksaveasfilename(defaultextension=".pgn", filetypes=[("PGN", "*.pgn")],
                                            initialfile="fig_game.pgn")
        if path:
            with open(path, "w", encoding="utf-8") as f:
                f.write(self.build_pgn())
            self.rv_text.configure(text="Saved " + os.path.basename(path))

    def open_pgn(self):
        path = filedialog.askopenfilename(filetypes=[("PGN / FEN", "*.pgn *.fen *.txt"), ("All files", "*.*")])
        if not path:
            return
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as f:
                self.import_text(f.read())
        except OSError as e:
            messagebox.showerror("Open", str(e))

    def import_dialog(self):
        win = tk.Toplevel(self.root)
        win.title("Import PGN or FEN")
        win.configure(bg=PANEL)
        win.transient(self.root)
        tk.Label(win, text="Paste a PGN game or a FEN position:", bg=PANEL, fg=TEXT).pack(anchor="w", padx=12,
                                                                                         pady=(12, 4))
        txt = tk.Text(win, width=70, height=14, bg=CARD, fg=TEXT, insertbackground=TEXT, bd=0)
        txt.pack(padx=12)
        txt.focus_set()
        try:
            clip = self.root.clipboard_get()
            if clip and len(clip) < 20000:
                txt.insert("1.0", clip)
        except tk.TclError:
            pass

        def go():
            data = txt.get("1.0", "end").strip()
            win.destroy()
            self.import_text(data)

        FlatButton(win, "Import", go, bg=GREEN, hover=GREEN_HI).pack(pady=12)

    def import_text(self, text):
        text = text.strip()
        if not text or self.engine is None:
            return
        if "[" not in text and text.count("/") == 7 and len(text.split()) >= 4:
            fen = text.split("\n")[0].strip()
            if len(fen.split()) == 4:
                fen += " 0 1"
            try:
                Board(fen)
            except Exception:  # noqa: BLE001
                messagebox.showerror("Import", "That FEN could not be parsed.")
                return
            self.reset_board(fen)
            return
        games = A.split_pgn_games(text)
        if not games:
            messagebox.showerror("Import", "No PGN game found.")
            return
        headers, sans, result = A.parse_pgn(games[0])
        if not sans:
            messagebox.showerror("Import", "The PGN has no moves.")
            return
        fen = headers.get("FEN", START_FEN)
        try:
            Board(fen)
        except Exception:  # noqa: BLE001
            messagebox.showerror("Import", "The PGN's FEN could not be parsed.")
            return
        self.cancel_review(quiet=True)
        self.game_id += 1
        self.interrupt_engine()
        gid = self.game_id
        self._reset_model(fen)
        self.result_code = result
        if headers.get("White") or headers.get("Black"):
            self.title_text = "%s | %s" % (headers.get("White", "White"), headers.get("Black", "Black"))
        self.rv_text.configure(text="Importing %d moves..." % len(sans))

        def task():
            board = Board(fen)
            moves, out_sans, boards, legal_by_ply = [], [], [board.copy()], {}
            for i, san in enumerate(sans):
                legal = self.engine.legal_moves(fen, moves)
                legal_by_ply[i] = legal
                uci = san_to_uci(board, san, legal)
                if uci is None:
                    return ("error", "Could not read move %d: %s" % (i + 1, san))
                out_sans.append(make_san(board, uci, legal))
                board.push(uci)
                moves.append(uci)
                boards.append(board.copy())
            legal_by_ply[len(moves)] = self.engine.legal_moves(fen, moves)
            return ("ok", (moves, out_sans, boards, legal_by_ply))

        def done(res):
            if gid != self.game_id:
                return
            self.rv_text.configure(text="")
            if res[0] == "error":
                messagebox.showerror("Import", res[1])
                return
            moves, out_sans, boards, legal_by_ply = res[1]
            self.moves, self.sans, self.boards = moves, out_sans, boards
            self.legal_cache = legal_by_ply
            for i in range(len(moves)):
                if boards[i + 1].in_check() and out_sans[i][-1] not in "+#":
                    self.sans[i] += "#" if not legal_by_ply[i + 1] else "+"
            self.view = len(moves)
            self.refresh_moves()
            self.refresh_analysis()
            self.live_update()
            self.draw()

        self._job(task, done, lambda: gid == self.game_id)

    # ======================================================================
    def on_close(self):
        self.review_id += 1
        self._save_settings()
        if self.engine:
            self.engine.quit()
        self.root.destroy()


def main():
    ap = argparse.ArgumentParser(description="Fig Analysis Board")
    ap.add_argument("--lua", help="optional path to a Lua 5.4 executable")
    args = ap.parse_args()

    root = tk.Tk()
    root.withdraw()
    splash = tk.Toplevel(root)
    splash.title("Fig")
    splash.configure(bg=PANEL)
    tk.Label(splash, text="Setting up Fig...", bg=PANEL, fg=TEXT, padx=40, pady=24,
             font=("TkDefaultFont", 13)).pack()
    splash.update()

    have_pil = ensure_module("PIL", "pillow")
    cmd = engine_command(args.lua or os.environ.get("LUA"))
    splash.destroy()

    if not cmd:
        messagebox.showerror("Lua not available",
                             "Could not find Lua 5.4 and could not install the embedded Lua "
                             "(the 'lupa' Python package).\n\nFix: run  pip install lupa  or install "
                             "Lua 5.4, or start with  python gui.py --lua /path/to/lua")
        sys.exit(1)
    root.deiconify()
    App(root, cmd, have_pil)
    root.mainloop()


if __name__ == "__main__":
    main()
