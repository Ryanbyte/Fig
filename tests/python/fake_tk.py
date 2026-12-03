"""A tiny stand-in for tkinter, just enough to construct and drive the GUI's
App class headlessly in tests (no display, no real widgets)."""
import sys
import types


class _Var:
    def __init__(self, master=None, value=None, **_kw):
        self._v = value

    def get(self):
        return self._v

    def set(self, v):
        self._v = v


class _Widget:
    def __init__(self, *a, **kw):
        self._opts = dict(kw)
        self._children = []
        self._text = ""

    def __getitem__(self, k):
        return self._opts.get(k, "normal")

    def configure(self, *a, **kw):
        self._opts.update(kw)

    config = configure

    def winfo_children(self):
        return list(self._children)

    def winfo_width(self):
        return 700

    def winfo_height(self):
        return 700

    def winfo_x(self):
        return 0

    def tag_names(self):
        return []

    def get(self, *a):
        return ""

    def __getattr__(self, name):
        if name.startswith("__"):
            raise AttributeError(name)
        return lambda *a, **k: None


class _Tk(_Widget):
    pass


def install():
    tk = types.ModuleType("tkinter")
    for n in ("Frame", "Label", "Canvas", "Text", "Menu", "Checkbutton", "Button", "Toplevel", "Entry", "Spinbox"):
        setattr(tk, n, type(n, (_Widget,), {}))
    tk.Tk = _Tk
    tk.StringVar = _Var
    tk.BooleanVar = _Var
    tk.TclError = type("TclError", (Exception,), {})
    font = types.ModuleType("tkinter.font")
    font.families = lambda: ["DejaVu Sans"]
    ttk = types.ModuleType("tkinter.ttk")
    for n in ("Combobox", "Progressbar", "Scrollbar", "Style"):
        setattr(ttk, n, type(n, (_Widget,), {}))
    mb = types.ModuleType("tkinter.messagebox")
    mb.showinfo = mb.showerror = lambda *a, **k: None
    mb.askyesno = lambda *a, **k: True
    fd = types.ModuleType("tkinter.filedialog")
    tk.font, tk.ttk, tk.messagebox, tk.filedialog = font, ttk, mb, fd
    sys.modules.update({"tkinter": tk, "tkinter.font": font, "tkinter.ttk": ttk,
                        "tkinter.messagebox": mb, "tkinter.filedialog": fd})
    return tk
