"""シェーダーのコンパイルと Lua の構文だけを確認する(映像の確認はしない)"""
import ctypes as C, re, pathlib
t = (pathlib.Path(__file__).parent/"../@トラッキング.anm2").read_text("utf-8")
d = C.WinDLL("d3dcompiler_47"); hr = 0
for name, h in re.findall(r"--\[\[pixelshader@(\w+):\n(.*?)\]\]", t, re.S):
    h = h.encode(); code, err = C.c_void_p(), C.c_void_p()
    e = d.D3DCompile(h, C.c_size_t(len(h)), None, None, None, name.encode(), b"ps_5_0", 0, 0, C.byref(code), C.byref(err)); hr = hr or e
    if err:
        vt = C.cast(C.cast(err, C.POINTER(C.c_void_p))[0], C.POINTER(C.c_void_p))
        print(C.string_at(C.WINFUNCTYPE(C.c_void_p, C.c_void_p)(vt[3])(err)).decode())
    print("HLSL", name, "OK" if e == 0 else hex(e & 0xffffffff))
L = C.CDLL(r"C:\Program Files\AviUtl2\luaJIT.dll"); L.luaL_newstate.restype = C.c_void_p
L.lua_tolstring.restype = C.c_char_p
s = C.c_void_p(L.luaL_newstate()); r = 0
for part in re.split(r"(?m)^@\S+\n", t)[1:]: r = r or L.luaL_loadstring(s, part.encode())
for f in ("trk_core.lua", "trk_host.lua"): r = r or L.luaL_loadstring(s, (pathlib.Path(__file__).parent.parent/f).read_bytes())
print("Lua", "OK" if r == 0 else L.lua_tolstring(s, -1, None))
raise SystemExit(bool(hr or r))
