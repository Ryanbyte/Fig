"""Runs main.lua inside an embedded Lua 5.4 (the `lupa` package), so users do
not need a separate Lua installation. Behaves exactly like `lua5.4 main.lua`:
UCI on stdin/stdout. Used automatically by gui.py when no system Lua 5.4 is
found."""
import os
import sys

# The engine's search core is a C module (src/native/fig_core.c) that
# takes the Lua C API symbols from the host interpreter. Python loads
# extension modules with local symbol visibility, which would hide lupa's
# embedded Lua from it, so make lupa's symbols global before importing it.
if hasattr(sys, "setdlopenflags") and hasattr(os, "RTLD_GLOBAL"):
    sys.setdlopenflags(sys.getdlopenflags() | os.RTLD_GLOBAL)

from lupa import lua54  # noqa: E402


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    main_lua = os.path.join(here, "main.lua")
    lua = lua54.LuaRuntime(unpack_returned_tuples=True)
    extra = sys.argv[1:]
    lua.execute("arg = {[0] = ...}", main_lua.replace("\\", "/"))
    for i, a in enumerate(extra, 1):
        lua.execute("arg[%d] = ..." % i, a)
    with open(main_lua, "r", encoding="utf-8") as f:
        code = f.read()
    lua.execute(code)


if __name__ == "__main__":
    main()
