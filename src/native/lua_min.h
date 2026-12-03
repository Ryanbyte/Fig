/*
 * Minimal declarations of the Lua C API used by fig_core.c.
 *
 * Only functions whose signatures and semantics are IDENTICAL in Lua 5.3 and
 * Lua 5.4 (stock builds, default luaconf.h: lua_Integer = long long,
 * lua_Number = double) are declared here. That has two benefits:
 *   - the module builds with nothing but a C compiler (no Lua headers needed);
 *   - one compiled module loads in both Lua 5.3 and Lua 5.4.
 * The module is built without linking against liblua: the Lua API symbols are
 * resolved from the host interpreter when the module is loaded.
 *
 * Do not add functions that differ between versions (lua_newuserdata vs
 * lua_newuserdatauv, lua_resume, lua_setcstacklimit, ...).
 */
#ifndef FIG_LUA_MIN_H
#define FIG_LUA_MIN_H

#include <stddef.h>
#include <stdint.h>

typedef struct lua_State lua_State;
typedef long long lua_Integer;
typedef double lua_Number;
typedef intptr_t lua_KContext;
typedef int (*lua_CFunction)(lua_State *L);
typedef int (*lua_KFunction)(lua_State *L, int status, lua_KContext ctx);

typedef struct luaL_Reg {
  const char *name;
  lua_CFunction func;
} luaL_Reg;

#define LUA_TNIL 0
#define LUA_TBOOLEAN 1
#define LUA_TNUMBER 3
#define LUA_TSTRING 4
#define LUA_TTABLE 5
#define LUA_TFUNCTION 6

/* LUAI_MAXSTACK is 1000000 in both 5.3 and 5.4 (default luaconf.h) */
#define LUA_REGISTRYINDEX (-1000000 - 1000)
#define lua_upvalueindex(i) (LUA_REGISTRYINDEX - (i))

int lua_gettop(lua_State *L);
void lua_settop(lua_State *L, int idx);
void lua_pushvalue(lua_State *L, int idx);
int lua_type(lua_State *L, int idx);
lua_Integer lua_tointegerx(lua_State *L, int idx, int *isnum);
lua_Number lua_tonumberx(lua_State *L, int idx, int *isnum);
int lua_toboolean(lua_State *L, int idx);
const char *lua_tolstring(lua_State *L, int idx, size_t *len);
void *lua_touserdata(lua_State *L, int idx);
void lua_pushnil(lua_State *L);
void lua_pushinteger(lua_State *L, lua_Integer n);
void lua_pushboolean(lua_State *L, int b);
const char *lua_pushstring(lua_State *L, const char *s);
void lua_pushlightuserdata(lua_State *L, void *p);
void lua_pushcclosure(lua_State *L, lua_CFunction fn, int n);
int lua_getfield(lua_State *L, int idx, const char *k);
void lua_setfield(lua_State *L, int idx, const char *k);
int lua_rawgeti(lua_State *L, int idx, lua_Integer n);
void lua_rawseti(lua_State *L, int idx, lua_Integer n);
void lua_createtable(lua_State *L, int narr, int nrec);
void lua_callk(lua_State *L, int nargs, int nresults, lua_KContext ctx, lua_KFunction k);

void luaL_setfuncs(lua_State *L, const luaL_Reg *l, int nup);
int luaL_error(lua_State *L, const char *fmt, ...);
void luaL_checktype(lua_State *L, int arg, int t);
lua_Integer luaL_checkinteger(lua_State *L, int arg);

#define lua_pop(L, n) lua_settop(L, -(n) - 1)
#define lua_tointeger(L, i) lua_tointegerx(L, (i), NULL)
#define lua_tonumber(L, i) lua_tonumberx(L, (i), NULL)
#define lua_call(L, n, r) lua_callk(L, (n), (r), 0, NULL)
#define lua_newtable(L) lua_createtable(L, 0, 0)
#define lua_isnil(L, n) (lua_type(L, (n)) == LUA_TNIL)

#endif
