"""Run standalone Lua tests using Resolve's LuaJIT library without launching Resolve."""
import ctypes
import pathlib
import sys

lib = ctypes.CDLL('/Applications/DaVinci Resolve/DaVinci Resolve.app/Contents/Libraries/Fusion/libluajit-5.1.2.dylib')
lib.luaL_newstate.restype = ctypes.c_void_p
lib.luaL_openlibs.argtypes = [ctypes.c_void_p]
lib.luaL_loadstring.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
lib.lua_pcall.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]
lib.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
lib.lua_tolstring.restype = ctypes.c_char_p
lib.lua_close.argtypes = [ctypes.c_void_p]
root = pathlib.Path(__file__).resolve().parents[1]
test = root / 'tests' / (sys.argv[1] if len(sys.argv)>1 else 'timeline_regressions.lua')
source_path = pathlib.Path(sys.argv[2]) if len(sys.argv)>2 else root / 'TypeTrack.lua'
state = lib.luaL_newstate()
lib.luaL_openlibs(state)
source = f"arg={{[1]=[=[{source_path}]=]}}; dofile([=[{test}]=])".encode()
try:
    result = lib.luaL_loadstring(state, source) or lib.lua_pcall(state, 0, 0, 0)
    if result:
        raise RuntimeError(lib.lua_tolstring(state, -1, None).decode())
finally:
    lib.lua_close(state)
