-- トラッキング: AviUtl2 との橋渡し (動画の読み込み・解析の進行・表示・適用)
local ffi = require("ffi")
local core = require("trk_core")
local floor, ceil, max, min, abs = math.floor, math.ceil, math.max, math.min, math.abs
pcall(ffi.cdef, [[
int MultiByteToWideChar(unsigned int, uint32_t, const char*, int, wchar_t*, int);
int CreateDirectoryW(const wchar_t*, void*);
]])
pcall(ffi.cdef, [[ int DeleteFileW(const wchar_t*); uint32_t GetCurrentProcessId(void); uint32_t GetTickCount(void); ]])
pcall(ffi.cdef, [[
typedef struct { uint32_t attr, c0, c1, a0, a1, w0, w1, hi, lo; } TRK_FILEATTR;
int GetFileAttributesExW(const wchar_t*, int, void*);
void* FindWindowExW(void*, void*, const wchar_t*, const wchar_t*);
uint32_t GetWindowThreadProcessId(void*, uint32_t*);
void* GetMenu(void*); void* GetSubMenu(void*, int); int GetMenuItemCount(void*); uint32_t GetMenuItemID(void*, int);
int GetMenuStringW(void*, uint32_t, wchar_t*, int, uint32_t);
int WideCharToMultiByte(unsigned int, uint32_t, const wchar_t*, int, char*, int, const char*, int*);
int PostMessageW(void*, uint32_t, uintptr_t, intptr_t);
]])
pcall(ffi.cdef, [[ typedef struct { uint32_t size, time; } TRK_INPUT; int GetLastInputInfo(TRK_INPUT*); ]])
pcall(ffi.cdef, [[ void* GetForegroundWindow(void); ]])
local k32, u32 = ffi.load("kernel32"), ffi.load("user32")
local H = { log = {} }
local results, jobs = {}, {}                             -- jobs[キー] = 解析の途中。複数のトラッカーの分が並ぶ
local EFF = "トラッカー@トラッキング"
local SRC, POS, SPD = "動画ファイル", "再生位置", "再生速度"

local function wide(s)
  local n = k32.MultiByteToWideChar(65001, 0, s, #s, nil, 0)
  local b = ffi.new("wchar_t[?]", n + 1)
  k32.MultiByteToWideChar(65001, 0, s, #s, b, n)
  return b
end
local function size_of(path)
  local a = ffi.new("TRK_FILEATTR")
  if k32.GetFileAttributesExW(wide(path), 0, a) == 0 then return nil end
  return ("%.0f_%u_%u"):format(a.hi * 4294967296 + a.lo, a.w1, a.w0)
end
local function hash(s)
  local a, b = 5381, 52711
  for i = 1, #s do local c = s:byte(i); a = (a * 33 + c) % 4294967296; b = (b * 31 + c * 7) % 4294967296 end
  return ("%08x%08x"):format(a, b)
end
local function readall(p) local f = io.open(p, "rb"); if not f then return nil end; local s = f:read("*a"); f:close(); return s end
local function writeall(p, s) local f = io.open(p, "wb"); if not f then return false end; f:write(s); f:close(); return true end

-- 本体の「キャッシュを破棄」を 1 回送って描き直してもらう。解析の続きはその描画の中で進む
local command
local function find_command(m, depth)
  for i = 0, u32.GetMenuItemCount(m) - 1 do
    local sub = u32.GetSubMenu(m, i)
    if sub ~= nil then
      if depth < 2 then local r = find_command(sub, depth + 1); if r then return r end end
    else
      local w, c = ffi.new("wchar_t[256]"), ffi.new("char[1024]")
      local n = u32.GetMenuStringW(m, i, w, 256, 0x400)
      local t = ffi.string(c, k32.WideCharToMultiByte(65001, 0, w, n, c, 1023, nil, nil))
      local l = t:lower()
      if t:find("キャッシュを破棄", 1, true) or (l:find("cache", 1, true) and (l:find("clear", 1, true) or l:find("discard", 1, true) or l:find("purge", 1, true))) then
        return u32.GetMenuItemID(m, i)
      end
    end
  end
end

-- 描画の間、本体の操作画面は待たされる。描画の中から次の描画を直接頼むと、マウスやキーの操作に順番が回らなくなる。
-- そこで、独立した Lua を 1 つ別スレッドで動かし、操作が落ち着いてから頼む (スレッドは本体につき 1 つ)
local WAITER = [==[
local ffi, HWND, ID, NAME = require("ffi"), ...
jit.off(true, true)
ffi.cdef[[
typedef struct { uint32_t size, time; } LASTINPUT;
typedef struct { uint32_t size, flags; void* w[6]; int32_t rc[4]; } GUIINFO;
int GetLastInputInfo(LASTINPUT*); int GetGUIThreadInfo(uint32_t, GUIINFO*); short GetAsyncKeyState(int);
void* GetForegroundWindow(void); uint32_t GetWindowThreadProcessId(void*, uint32_t*); int IsWindowEnabled(void*);
int PostMessageW(void*, uint32_t, uintptr_t, intptr_t);
typedef struct { int32_t x, y; } PT; int GetCursorPos(PT*); void* WindowFromPoint(PT);
void* FindWindowExW(void*, void*, const wchar_t*, const wchar_t*); int IsWindowVisible(void*);
int GetClassNameW(void*, wchar_t*, int); long GetWindowLongW(void*, int);
void* GetMenu(void*); uint32_t GetMenuState(void*, uint32_t, uint32_t);
uint32_t GetTickCount(void); void Sleep(uint32_t); uint32_t GetCurrentProcessId(void);
uint32_t WaitForSingleObject(void*, uint32_t); void* OpenEventA(uint32_t, int, const char*);
]]
local k, u = ffi.load("kernel32"), ffi.load("user32")
local h = ffi.cast("void*", ffi.cast("uintptr_t", HWND))
local last, gui, pid = ffi.new("LASTINPUT", 8), ffi.new("GUIINFO"), ffi.new("uint32_t[1]")
gui.size = ffi.sizeof("GUIINFO")
local ev, drawing, me, ui = k.OpenEventA(0x100000, 0, NAME), k.OpenEventA(0x100000, 0, NAME .. "_drawing"), k.GetCurrentProcessId(), u.GetWindowThreadProcessId(h, nil)
local name = ffi.new("wchar_t[64]"); u.GetClassNameW(h, name, 64)
local class, point, posted = ffi.new("wchar_t[8]"), ffi.new("PT[1]"), 0
-- 頼んだ再描画では設定欄も作り直される。選択項目の一覧や数値の入力欄が開いている間に頼むと、
-- 本体が消えた欄を使って落ちるので、閉じるまで必ず待つ
local function editing()
  local w = nil
  repeat
    w = u.FindWindowExW(nil, w, name, nil)               -- 一覧は、本体と同じ種類の、枠の無い窓
    if w ~= nil and w ~= h and u.IsWindowVisible(w) ~= 0 and u.GetWindowThreadProcessId(w, nil) == ui
       and bit.band(u.GetWindowLongW(w, -16), 0xc40000) == 0 then return true end
  until w == nil
  gui.w[1] = nil
  if u.GetGUIThreadInfo(ui, gui) == 0 or gui.w[1] == nil or gui.w[1] == h or u.IsWindowVisible(gui.w[1]) == 0 then return false end
  return u.GetClassNameW(gui.w[1], class, 8) == 4 and class[0] == 69 and class[1] == 100 -- Edit
end
local function ours()                                    -- 本体が前面にあるか、マウスが本体の上にあるか
  u.GetWindowThreadProcessId(u.GetForegroundWindow(), pid)
  if pid[0] == me then return true end
  u.GetCursorPos(point); pid[0] = 0
  u.GetWindowThreadProcessId(u.WindowFromPoint(point[0]), pid)
  return pid[0] == me
end
local function working()                            -- 本体が操作されている最中か
  if u.IsWindowEnabled(h) == 0 then return true end      -- 保存画面などが開いている
  local m = u.GetMenu(h)                                 -- 書き出し中はメニューが使えず、頼んでも捨てられる
  for i = 0, 1 do
    local s = u.GetMenuState(m, i == 0 and ID or 0, i * 0x400)
    if s ~= 0xffffffff and bit.band(s, 3) ~= 0 then return true end
  end
  if editing() then return true end
  if u.GetGUIThreadInfo(ui, gui) ~= 0 and bit.band(gui.flags, 0x1e) ~= 0 then return true end -- メニュー、窓の移動
  return ours() and (u.GetAsyncKeyState(1) < 0 or u.GetAsyncKeyState(2) < 0)
end
RUN = ffi.cast("uint32_t (*)(void*)", function()
  while k.WaitForSingleObject(ev, 0xffffffff) == 0 do
    -- 描画の間のクリックは後で処理され、そこで一覧が開くことがある。前に頼んでから今までに操作があった時は、
    -- 画面が空いて操作が片付くまで置く。操作が無ければ、待たされている物も無いのですぐ頼める
    local free = k.GetTickCount()
    repeat
      k.Sleep(30)
      u.GetLastInputInfo(last)
      local now = k.GetTickCount()
      -- 待つ間に別の描画があれば、その終わりから数え直す。頼みは 1 回にまとめる
      local busy = k.WaitForSingleObject(drawing, 0) == 0
      if k.WaitForSingleObject(ev, 0) == 0 or busy then free = now end
      local touched = (last.time - posted) % 4294967296 < 2147483648 and ours()
      local quiet = not touched or ((now - free) % 4294967296 > 500 and (now - last.time) % 4294967296 > 500)
    until quiet and not busy and not working()
    posted = k.GetTickCount()
    u.PostMessageW(h, 0x111, ID, 0)
  end
  return 0
end)
return tonumber(ffi.cast("uintptr_t", RUN))
]==]
pcall(ffi.cdef, [[
void* luaL_newstate(void); void luaL_openlibs(void*); int luaL_loadstring(void*, const char*);
int lua_pcall(void*, int, int, int); double lua_tonumber(void*, int); const char* lua_tolstring(void*, int, size_t*);
void lua_pushnumber(void*, double); void lua_pushstring(void*, const char*);
void* CreateEventA(void*, int, int, const char*); void* OpenEventA(uint32_t, int, const char*); int SetEvent(void*); int ResetEvent(void*);
void* CreateThread(void*, size_t, void*, void*, uint32_t, uint32_t*); int CloseHandle(void*);
]])
local waiter, drawing
local function start_waiter()
  local name = "trk_waiter_" .. k32.GetCurrentProcessId()
  local ev = k32.OpenEventA(2, 0, name)
  if ev ~= nil then drawing = k32.OpenEventA(2, 0, name .. "_drawing"); return ev end -- 読み直した後も、前のものを使う
  local lib = ffi.load("luaJIT")
  local L = lib.luaL_newstate()
  assert(L ~= nil); lib.luaL_openlibs(L)
  assert(lib.luaL_loadstring(L, WAITER) == 0)
  ev, drawing = k32.CreateEventA(nil, 0, 0, name), k32.CreateEventA(nil, 1, 0, name .. "_drawing")
  lib.lua_pushnumber(L, tonumber(ffi.cast("uintptr_t", command[1]))); lib.lua_pushnumber(L, command[2]); lib.lua_pushstring(L, name)
  local ok = lib.lua_pcall(L, 3, 1, 0) == 0
  local t = ok and k32.CreateThread(nil, 0, ffi.cast("void*", ffi.cast("uintptr_t", lib.lua_tonumber(L, -1))), nil, 0, nil) or nil
  if t == nil then k32.CloseHandle(ev); error("waiter") end
  k32.CloseHandle(t)
  return ev
end
local function refresh()
  if not command then
    local pid, h = k32.GetCurrentProcessId(), nil
    repeat
      h = u32.FindWindowExW(nil, h, wide("aviutl2Manager"), nil)
      if h ~= nil then
        local p = ffi.new("uint32_t[1]"); u32.GetWindowThreadProcessId(h, p)
        local m = p[0] == pid and u32.GetMenu(h) or nil
        local id = m ~= nil and find_command(m, 0)
        if id then command = { h, id } end
      end
    until h == nil or command
  end
  if command then
    if waiter == nil then local ok, ev = pcall(start_waiter); waiter = ok and ev or false end
    if waiter then k32.SetEvent(waiter) end              -- 直接は頼まない (上の理由で落ちるため)
  end
  return command ~= nil
end

local function note(obj, text)                           -- 映像の上に知らせを出す
  local w, h = obj.w, obj.h
  obj.copybuffer("cache:trk_n", "object")
  obj.setfont("Yu Gothic UI", max(16, floor(h * 0.035)), 0, 0xffffff)
  obj.load("text", text)
  local mw, mh = obj.w, obj.h
  obj.copybuffer("cache:trk_m", "object")
  obj.copybuffer("object", "cache:trk_n")
  obj.pixelshader("trk_note", "object", { "object", "cache:trk_m" }, { w, h, mw, mh })
end

-- オブジェクトの時刻 → 素材の時刻
local function source_time(obj)
  local tt = obj.totaltime
  local v0 = tonumber(obj.getvalue(SRC, POS, 0)) or 0
  local ve = tonumber(obj.getvalue(SRC, POS, max(0, tt - 1e-3))) or v0
  if abs(ve - v0) > 1e-4 then return function(t) return tonumber(obj.getvalue(SRC, POS, t)) or v0 end end
  local sp = (tonumber(obj.getvalue(SRC, SPD)) or 100) / 100
  return function(t) return v0 + t * sp end
end

local held                                               -- 読んでいる画素データ。持っていないと Lua の片付けで消え、本体ごと落ちる
local function reader(obj, file, S, chan, at)            -- core が使う fetch を作る。at.now=今読んであるコマ (一緒に進める仕事で共有)
  local W, Ht = obj.w, obj.h
  local cw = ({ { 0.2126, 0.7152, 0.0722 }, { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 }, { 0, 0, 0 } })[chan + 1]
  local function read(f, tiles, h, k)
    if at.now ~= f then
      at.now = nil
      obj.load("movie", file, S(f / obj.framerate))
      if obj.w ~= W or obj.h ~= Ht then error("動画の大きさが違います。トラッカーを動画のすぐ下 (他の効果より上) に置いてください", 0) end
      at.now = f
    end
    local n, c = 2 * h + 1, #tiles
    local cb = { W, Ht, n, k, cw[1], cw[2], cw[3], chan == 4 and 1 or 0 }
    for _, p in ipairs(tiles) do
      cb[#cb + 1] = p[1] + W / 2; cb[#cb + 1] = p[2] + Ht / 2
      cb[#cb + 1] = p[4] * math.cos(p[3]); cb[#cb + 1] = p[4] * math.sin(p[3])
    end
    obj.clearbuffer("cache:trk_t", n * c, n)
    obj.pixelshader("trk_tile", "cache:trk_t", "object", cb, "copy", "clamp")
    held = obj.getpixeldata("cache:trk_t", "rgba")
    local px = ffi.cast("const uint8_t*", held)
    local out = {}
    for t = 0, c - 1 do
      local a, o = ffi.new("float[?]", n * n), 0
      for y = 0, n - 1 do
        local q = (y * n * c + t * n) * 4
        for x = 0, n - 1 do a[o] = (px[q] + px[q + 1] / 255) / 255; o = o + 1; q = q + 4 end
      end
      out[t + 1] = a
    end
    held = nil
    return out
  end
  return function(f, tiles, h, k)                        -- trk_tile が一度に扱えるのは 16 か所、横 16384 画素まで
    local most = max(1, min(16, floor(16384 / (2 * h + 1))))
    if #tiles <= most then return read(f, tiles, h, k) end
    local out = {}
    for a = 1, #tiles, most do
      local part = {}; for i = a, min(#tiles, a + most - 1) do part[#part + 1] = tiles[i] end
      for _, v in ipairs(read(f, part, h, k)) do out[#out + 1] = v end
    end
    return out
  end
end

-- ---- 点を置いたコマを覚える。設定欄の値はスクリプトから変えられないので、「この位置の点は何コマ目に置いたか」を
-- points.txt に残す。位置から引くので、元に戻す・複製・開き直しの後も合う
local placed, order, before = nil, {}, {}                -- placed[点の位置]=コマ、order=古い順、before[効果]=前に見た位置
local function points_file(dir) return dir .. "points.txt" end
local function put_place(key, f, drop)
  for i = #order, 1, -1 do if order[i] == key or order[i] == drop then table.remove(order, i) end end
  if drop and drop ~= key then placed[drop] = nil end
  order[#order + 1] = key; placed[key] = f
  while #order > 500 do placed[table.remove(order, 1)] = nil end
end
local function placed_frame(obj, P, file)                -- 基準のコマと、点を置いたコマが分かっているか
  if not P.auto then return P.ref, true end
  if not placed then
    placed = {}
    for k, f in (readall(points_file(P.dir)) or ""):gmatch("(%x+) (%d+)") do put_place(k, tonumber(f)) end
  end
  local moving, v = false, { file, P.mode }              -- moving = 中間点ごとに違う位置がある
  for i = 1, P.mode do
    for _, c in ipairs({ "track.x", "track.y" }) do
      local a = tonumber(obj.getvalue(c .. i, 0, 0)) or 0
      v[#v + 1] = ("%.3f"):format(a)
      for s = 1, (obj.getoption("section_num") or 1) - 1 do
        if abs((tonumber(obj.getvalue(c .. i, 0, s)) or a) - a) > 0.005 then moving = true end
      end
    end
  end
  local key, id = hash(table.concat(v, "|")), tostring(obj.effect_id)
  local b = before[id]
  if b and b.key ~= key and not placed[key] and not obj.getinfo("saving") and obj.getoption("gui") then
    -- 解析中や中間点での手直しは、基準のコマを変えない
    local f = (P.run or moving) and (placed[b.key] or P.ref) or max(0, min(max(1, obj.totalframe) - 1, obj.frame))
    local t = k32.GetTickCount()
    put_place(key, f, b.time and placed[b.key] == f and (t - b.time) % 4294967296 < 1000 and b.key or nil)   -- ドラッグの途中の位置は残さない
    local o = {}; for i, k in ipairs(order) do o[i] = k .. " " .. placed[k] end
    writeall(points_file(P.dir), table.concat(o, "\n"))
    before[id] = { key = key, time = t }
  elseif not b or b.key ~= key then before[id] = { key = key } end
  return placed[key] or P.ref, placed[key] ~= nil
end

-- 追跡する点と、中間点で手直しした位置
local function gather(obj, P)
  local n = max(1, obj.totalframe)
  local function pts(sec)
    local p = {}
    for i = 1, P.mode do
      p[i] = { tonumber(obj.getvalue("track.x" .. i, 0, sec)) or 0, tonumber(obj.getvalue("track.y" .. i, 0, sec)) or 0 }
    end
    return p
  end
  local ref = max(0, min(n - 1, P.ref))
  local base = pts(0)
  local keys, last, marks = { { f = ref, p = base } }, base, { [ref] = true }   -- marks = 点を置いてよいコマ (基準と中間点)
  for s = 1, (obj.getoption("section_num") or 1) - 1 do
    local p, same = pts(s), true
    for i = 1, #p do if abs(p[i][1] - last[i][1]) > 0.005 or abs(p[i][2] - last[i][2]) > 0.005 then same = false end end
    local t = tonumber(obj.getvalue("time", 0, s))
    if t then marks[max(0, min(n - 1, floor(t * obj.framerate + 0.5)))] = true end
    if not same and t then
      local f = max(0, min(n - 1, floor(t * obj.framerate + 0.5)))
      if f ~= ref then keys[#keys + 1] = { f = f, p = p } end
      last = p
    end
  end
  table.sort(keys, function(a, b) return a.f < b.f end)
  return keys, n, ref, marks
end

local function slot(scene, layer, start, no) return ("trk_%d_%d_%d_%s"):format(scene or 0, layer, start, no) end
local function load_result(dir, key, np)
  if results[key] then return results[key] end
  local s = readall(dir .. "cache\\" .. key .. ".trk")
  if not s or s:sub(-2) ~= "\nE" then return nil end
  local R = {}
  for l in s:gmatch("[^\n]+") do
    local v = {}
    for q in l:gmatch("[%d%.%-]+") do v[#v + 1] = tonumber(q) end
    if #v >= 5 then local r = {}; for i = 2, #v, 4 do r[#r + 1] = { v[i], v[i + 1], v[i + 2], v[i + 3] } end; R[v[1]] = r end
  end
  results[key] = R
  return R
end
local function save_result(dir, key, R, n)
  local o = {}
  for f = 0, n - 1 do
    local l = { f }
    for _, q in ipairs(R[f]) do l[#l + 1] = ("%.4f %.4f %.4f %d"):format(q[1], q[2], q[3], q[4]) end
    o[#o + 1] = table.concat(l, " ")
  end
  o[#o + 1] = "E"
  return writeall(dir .. "cache\\" .. key .. ".trk", table.concat(o, "\n"))
end

-- 時刻 since より後に、本体が操作されたか (本体が前面にある間のマウスとキー)
local input, owner = ffi.new("TRK_INPUT", 8), ffi.new("uint32_t[1]")
local function touched(since)
  if u32.GetLastInputInfo(ffi.cast("void*", input)) == 0 or (input.time - since) % 4294967296 >= 2147483648 then return false end
  owner[0] = 0; u32.GetWindowThreadProcessId(u32.GetForegroundWindow(), owner)
  return owner[0] == k32.GetCurrentProcessId()
end

-- ---- 解析の順番。複数のトラッカーがあっても、1 回の描画で進めるのは 1 つのオブジェクトの分だけ。
-- 同じオブジェクトのトラッカーは、同じコマを読んだついでにまとめて進める
local turn, seen, ran, told, owner_key = 0, {}, false, {}, {}
local function new_draw(who)                             -- 同じトラッカーがまた来たら、次の描画に入っている
  if seen[who] then turn, seen, ran, told = turn + 1, {}, false, {} end
  seen[who] = true
end
local function part_of(dir, key) return dir .. "cache\\" .. key .. ".part" end
-- 途中経過を残しているキーの一覧 (cache\pending)。古い物は消して、ファイルが溜まらないようにする
local function remember(dir, key, drop)
  local list, out = readall(dir .. "cache\\pending") or "", {}
  for k in list:gmatch("%x+") do if #k == 16 and k ~= key and k ~= drop then out[#out + 1] = k end end
  if key then out[#out + 1] = key end
  while #out > 20 do local k = table.remove(out, 1); if not jobs[k] then k32.DeleteFileW(wide(part_of(dir, k))) end end
  if drop then k32.DeleteFileW(wide(part_of(dir, drop))) end
  return writeall(dir .. "cache\\pending", table.concat(out, "\n"))
end
local function next_frame(J)
  local s = J.seg[J.si]
  return s and (J.st and J.f or s.from) + s.dir
end

-- 解析を進める。終わっていれば結果、途中なら nil と進み具合と件数
local function analyze(obj, P, key, keys, n, file, S, who, base)
  new_draw(who)
  local old = owner_key[who]
  owner_key[who] = key
  if old and old ~= key and jobs[old] then               -- 設定が変わった。前の途中経過は、他に使うトラッカーが無ければ捨てる
    local used = false
    for _, k in pairs(owner_key) do if k == old then used = true end end
    if not used then jobs[old] = nil; remember(P.dir, nil, old) end
  end
  local R = load_result(P.dir, key)
  if R then return R end
  local saving = obj.getinfo("saving")
  local J = jobs[key]
  if not J then
    local opt = { conf = P.conf / 100, adapt = P.adapt, fail = P.fail, inner = P.inner, w = obj.w, h = obj.h }
    J = core.job(n, keys, P.fw, P.sw, opt)
    local s = readall(part_of(P.dir, key))
    if not (s and core.restore(J, s)) then
      J = core.job(n, keys, P.fw, P.sw, opt)
      k32.CreateDirectoryW(wide(P.dir .. "cache"), nil)
      if not writeall(part_of(P.dir, key), core.dump(J)) then return nil, 0, "解析結果を保存できません: " .. P.dir .. "cache" end
    end
    remember(P.dir, key)
    J.key, J.base, J.chan, J.born = key, base, P.chan, turn
    jobs[key] = J
  end
  J.seen = turn
  for k, q in pairs(jobs) do if turn - q.seen > 50 then jobs[k] = nil end end   -- 消されたトラッカーの分 (途中経過はファイルに残る)
  -- 点をドラッグしている間は解析を始めない (同じ設定で 2 回目に描かれた時から始める)
  if not saving and (ran or J.born == turn) then
    if not ran then refresh() end
    return nil, J.done / max(1, J.total), nil, 1
  end
  ran = true
  local team = { J }                                     -- 一緒に進める仕事: 同じオブジェクトで、今も使われているもの
  for _, q in pairs(jobs) do if q ~= J and q.base == base and q.born < turn and q.seen >= turn - 1 then team[#team + 1] = q end end
  -- 画像の一時保存は合計 約120MB (4K で 1 枚) までなので、元の映像は保存せず、後で動画から読み直す
  local t0 = obj.getinfo("clock")
  if drawing then k32.SetEvent(drawing) end
  local ok, err = pcall(function()
    local at, left = {}, 0
    for _, q in ipairs(team) do q.fetch = reader(obj, file, S, q.chan, at); if next_frame(q) then left = left + 1 else q.fin = true end end
    local function step()                                -- 一番遅れている仕事を進め、次に同じコマを読む仕事も一緒に進める
      local lead
      for _, q in ipairs(team) do if not q.fin and (not lead or q.done < lead.done) then lead = q end end
      local f = next_frame(lead)
      for _, q in ipairs(team) do
        if not q.fin and next_frame(q) == f then q.fin = core.advance(q, q.fetch); q.moved = true; if q.fin then left = left - 1 end end
      end
    end
    -- 描画のたびに、離れた位置へ飛ぶ時間と描き直す時間がかかる (4K では合わせて 1 秒近い)。
    -- 細切れにすると遅いので、3 秒続けて進める。操作されたら 0.3 秒で切り上げる
    local tick = k32.GetTickCount()
    if left > 0 then step() end
    local t1 = obj.getinfo("clock")
    local short, long = t0 + 0.3, t1 + 3
    while left > 0 do
      local t = obj.getinfo("clock")
      if saving then if J.fin then break end
      elseif t >= long or t >= short and touched(tick) then break end
      step()
    end
  end)
  obj.load("movie", file, S(obj.frame / obj.framerate))
  if drawing then k32.ResetEvent(drawing) end
  if not ok then for _, q in ipairs(team) do jobs[q.key] = nil end; return nil, 0, tostring(err) end
  local sum = 0
  for _, q in ipairs(team) do
    q.fetch = nil
    sum = sum + q.done / max(1, q.total)
    if q.fin then
      local r = core.finish(q)
      results[q.key] = r; jobs[q.key] = nil
      save_result(P.dir, q.key, r, q.n); remember(P.dir, nil, q.key)
    elseif q.moved then writeall(part_of(P.dir, q.key), core.dump(q)); q.moved = nil end
  end
  refresh()                                              -- 続きを進める。終わった時は、先に描かれた物や書き出し後の画面にも反映させる
  return results[key], sum / #team, nil, #team
end

local COLOR = { 0xffd040, 0x40d0ff, 0xff70c0, 0x80ff70 }
local function box(obj, x, y, s, col, r, z)
  r, z = r or 0, (z or 1) * s / 2
  local c, d = z * math.cos(r), z * math.sin(r)
  obj.setanchor({ x - c + d, y - d - c, x + c + d, y + d - c, x + c - d, y + d + c, x - c - d, y - d + c }, 4, "loop", "color", col)
end

-- 番号が「自動」のトラッカーは、同じオブジェクトの中で上から何番目かを番号にする。戻り値は番号と、トラッカーの数
-- 無効にしたトラッカーも数える (一時的に切っても、他の番号がずれないように)
local function numbering(obj, no)
  local me, above, below = obj.getoption("script_name"), 0, 0
  if me and me ~= "" then
    for k = 1, 60 do                                     -- スクリプト以外の効果は空の名前になるので、途中で打ち切らない
      if obj.getoption("script_name", -k) == me then above = above + 1 end
      if obj.getoption("script_name", k) == me then below = below + 1 end
    end
  end
  return no > 0 and no or above + 1, above + below + 1
end

function H.tracker(obj, P)
  local file = obj.getvalue(SRC, "ファイル")
  if not file or file == "" then return note(obj, "トラッカーは動画ファイルのオブジェクトに直接かけてください") end
  local known; P.ref, known = placed_frame(obj, P, file)
  local keys, n, ref, marks = gather(obj, P)
  local S = source_time(obj)
  local no, total = numbering(obj, P.no)
  global[slot(obj.scene_id, obj.effect_layer, obj.frame_s, "n")] = total
  local f = max(0, min(n - 1, obj.frame))
  local gui = not obj.getinfo("saving") and obj.getoption("gui")
  local R, prog, err, key, count
  local base = slot(obj.scene_id, obj.effect_layer, obj.frame_s, 0)
  if P.run then
    local sz = size_of(file)
    if not sz then return note(obj, "素材の動画が見つかりません") end
    local id = { "v5", file, sz, obj.w, obj.h, ("%.6f"):format(obj.framerate), n, P.fw, P.sw, P.chan, P.adapt, P.conf, P.fail, tostring(P.inner) }
    for i = 0, 8 do id[#id + 1] = ("%.5f"):format(S((n - 1) * i / 8 / obj.framerate)) end
    for _, k in ipairs(keys) do id[#id + 1] = k.f; for _, q in ipairs(k.p) do id[#id + 1] = ("%.3f,%.3f"):format(q[1], q[2]) end end
    key = hash(table.concat(id, "|"))
    -- 番号が同じトラッカーが並んでいても取り違えないよう、効果ごとに見分ける
    R, prog, err, count = analyze(obj, P, key, keys, n, file, S, base .. "/" .. no .. "/" .. tostring(obj.effect_id), base)
    H.key = key
  end
  global[slot(obj.scene_id, obj.effect_layer, obj.frame_s, no)] = R and ("%s %d %d %d"):format(key, n, ref, P.smooth) or ""

  local m                                                -- 手ブレ補正の動き: 基準のコマの位置に点を留める
  if R and P.out == 1 then
    local a, b = R[ref], core.at(R, n, f, 0)
    if P.smooth > 0 then a = core.at(R, n, f, P.smooth) end   -- 平滑化ありなら、なめらかな動きは残して揺れだけ消す
    m = core.invert(core.motion(a, b, P.mode > 1, P.mode > 1))
  end
  -- 枠と軌跡は、補正で動かした後の映像に合わせる
  local function at(q) if m then return core.map(m, q[1], q[2]) end; return q[1], q[2] end

  if gui then
    local on_key = not P.run
    for _, k in ipairs(keys) do if k.f == f then on_key = true end end
    if on_key then
      for i = 1, P.mode do obj.setanchor(("x%d,y%d"):format(i, i), 0) end
    end
    local now = R and R[f] or (f == ref or not P.run) and keys[1].p or nil
    if P.show and now then
      local tr, tz = m and math.rad(m.r) or 0, m and m.s or 1
      for i, q in ipairs(now) do
        local x, y = at(q)
        box(obj, x, y, P.fw, (q[4] or 0) == 0 and COLOR[i] or 0xff3030, tr, tz)
        if on_key then box(obj, x, y, max(P.sw, P.fw + 4), 0x909090, tr, tz) end
        if R then
          local t = {}
          for d = max(0, f - 60), min(n - 1, f + 60) do t[#t + 1], t[#t + 2] = at(R[d][i]) end
          if #t >= 4 then obj.setanchor(t, #t / 2, "line", "color", COLOR[i]) end
        end
      end
      if P.mode == 4 then
        local t = {}; for i = 1, 4 do t[2 * i - 1], t[2 * i] = at(now[i]) end
        obj.setanchor(t, 4, "loop", "color", 0xffffff)
      end
    end
  end

  if err then return note(obj, "解析できません: " .. err) end
  if P.run and not R then
    if told[base] then return end                        -- 知らせは、1 つの映像に 1 つだけ
    told[base] = true
    return note(obj, ("トラッキング解析中… %d%%"):format(floor(prog * 100)) .. (count > 1 and ("（%d 件まとめて）"):format(count) or ""))
  end
  if m then
    local x, y = core.map(m, 0, 0)
    obj.ox, obj.oy, obj.rz = obj.ox + x, obj.oy + y, obj.rz + m.r
    obj.sx, obj.sy = obj.sx * m.s, obj.sy * m.s
  elseif gui and P.show and not P.run and not marks[f] then   -- 別のコマで点を置くと、基準のコマでの位置として扱われて大きくずれる
    note(obj, not P.auto and ("「基準フレーム」が %d です。ここで点を置くなら %d に変えてください"):format(ref, f)
      or known and ("点はフレーム %d に置いてあります。ここで動かすと、このコマが基準になります"):format(ref)
      or "ここで点を置くと、このコマが基準になります")
  elseif gui and P.show and P.info then
    local s = ("フレーム %d / 基準 %d"):format(f, ref)
    if R then for i, q in ipairs(R[f]) do s = s .. ("   点%d %.1f, %.1f (%d%%)"):format(i, q[1], q[2], floor(q[3] * 100 + 0.5)) .. (q[4] > 0 and " 見失い" or "") end end
    note(obj, s)
  end
end

function H.apply(obj, P)
  local L = "layer" .. P.lay
  local gui = not obj.getinfo("saving") and obj.getoption("gui")
  local function miss(t) if gui then note(obj, t) end end
  if P.lay == obj.effect_layer or not obj.getvalue(L) then return miss("レイヤー" .. P.lay .. "に動画がありません") end
  local start = tonumber(obj.getvalue(L .. ".frame_s")) or 0
  local no = P.no
  if no < 1 then                                         -- 自動: 動画に近いレイヤーから順に 1, 2, 3…。数が足りなければ 1 に戻る
    no = (abs(obj.effect_layer - P.lay) - 1) % max(1, tonumber(global[slot(obj.scene_id, P.lay, start, "n")]) or 1) + 1
  end
  local info = global[slot(obj.scene_id, P.lay, start, no)]
  local key, n, ref, smooth = tostring(info or ""):match("^(%x+) (%d+) (%d+) (%d+)$")
  if not key then return miss("レイヤー" .. P.lay .. "のトラッカー" .. no .. "で「解析」をオンにしてください") end
  n, ref, smooth = tonumber(n), tonumber(ref), tonumber(smooth)
  local R = load_result(P.dir, key)
  if not R then return end
  local f = max(0, min(n - 1, obj.frame_s + obj.frame - start))
  local base = P.head and max(0, min(n - 1, obj.frame_s - start)) or ref
  local b = core.at(R, n, f, smooth)
  local lost = true                                      -- 1 点でも追えていれば、残りの点の位置も分かる
  for _, q in ipairs(R[f]) do if q[4] == 0 then lost = false end end
  if P.hide and lost then obj.alpha = 0; return end
  -- 動画自身の位置・拡大・回転を通して画面の座標にする
  local function V(k) return tonumber(obj.getvalue(L .. "." .. k)) end
  local v = { x = V("x") or 0, y = V("y") or 0, r = V("rz") or 0, s = (V("zoom") or 100) / 100 }
  local function screen(p) local o = {}; for i, q in ipairs(p) do o[i] = { core.map(v, q[1], q[2]) } end; return o end
  b = screen(b)

  if P.how == 2 then                                     -- コーナーピン
    if #b < 4 then return miss("コーナーピンには、トラッカーの種類「4点」が必要です") end
    local m = core.unproject(b)
    if not m then return miss("4点が 左上→右上→右下→左下 の順に並んでいません") end
    local x0, y0, x1, y1 = 1e9, 1e9, -1e9, -1e9
    for _, q in ipairs(b) do x0 = min(x0, q[1]); y0 = min(y0, q[2]); x1 = max(x1, q[1]); y1 = max(y1, q[2]) end
    local lx, ly = obj.screen_w, obj.screen_h            -- 画面から大きくはみ出す分は描かない
    x0, y0, x1, y1 = floor(max(x0, -lx)) - 1, floor(max(y0, -ly)) - 1, ceil(min(x1, lx)) + 1, ceil(min(y1, ly)) + 1
    if x1 - x0 < 3 or y1 - y0 < 3 then obj.alpha = 0; return end
    local w, h = obj.w, obj.h
    obj.copybuffer("cache:trk_o", "object")
    obj.clearbuffer("object", x1 - x0, y1 - y0)
    obj.pixelshader("trk_pin", "object", "cache:trk_o", { x0, y0, w, h, m[1], m[2], m[3], 0, m[4], m[5], m[6], 0, m[7], m[8], m[9], 0 }, "copy", "clamp")
    obj.ox, obj.oy = obj.ox + (x0 + x1) / 2, obj.oy + (y0 + y1) / 2
    obj.cx, obj.cy = 0, 0
    return
  end
  local a = screen(core.at(R, n, base, smooth))
  local m = core.motion(a, b, P.rot, P.zoom)
  if P.how == 1 then                                     -- 点に吸着: 自分の位置は点からのずれになる
    local x, y = 0, 0
    if P.pt >= 1 and b[P.pt] then x, y = b[P.pt][1], b[P.pt][2]
    else for _, q in ipairs(b) do x = x + q[1] / #b; y = y + q[2] / #b end end
    -- 自分の位置 (ずれ) も一緒に回転・拡大する
    local px, py = obj.x, obj.y
    local qx, qy = core.map({ x = 0, y = 0, r = m.r, s = m.s }, px, py)
    obj.ox, obj.oy = obj.ox + x + qx - px, obj.oy + y + qy - py
  else                                                   -- 追従: 基準のコマで置いた位置から、映像と一緒に動く
    if not P.pos then m.x, m.y = 0, 0; local cx, cy = 0, 0
      for _, q in ipairs(a) do cx = cx + q[1] / #a; cy = cy + q[2] / #a end
      local qx, qy = core.map(m, cx, cy); m.x, m.y = cx - qx, cy - qy end
    local x, y = core.map(m, obj.x, obj.y)
    obj.ox, obj.oy = obj.ox + x - obj.x, obj.oy + y - obj.y
  end
  obj.rz = obj.rz + m.r
  obj.sx, obj.sy = obj.sx * m.s, obj.sy * m.s
end
return H
