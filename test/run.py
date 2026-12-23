"""AviUtl2 付属の luaJIT.dll で Lua を実行する: python run.py test_core.lua [テスト動画のフォルダ]"""
import ctypes as C, os, sys, pathlib
here = pathlib.Path(__file__).parent; os.chdir(here.parent)
L = C.CDLL(r"C:\Program Files\AviUtl2\luaJIT.dll"); P = C.c_void_p
L.luaL_newstate.restype = P; L.lua_tolstring.restype = C.c_char_p; L.lua_tolstring.argtypes = [P, C.c_int, P]
L.luaL_loadstring.argtypes = [P, C.c_char_p]
s = P(L.luaL_newstate()); L.luaL_openlibs(s)
data = (sys.argv[2] if sys.argv[2:] else 'test/data').replace('\\', '/').rstrip('/') + '/'
src = ('DATA=%r ' % data).encode() + b'package.path="./?.lua;"..package.path io.stdout:setvbuf("no")\n' + (here / sys.argv[1]).read_bytes()
r = L.luaL_loadstring(s, src) or L.lua_pcall(s, 0, 0, 0)
if r: print("ERROR", L.lua_tolstring(s, -1, None).decode("utf-8", "replace")); sys.exit(1)
