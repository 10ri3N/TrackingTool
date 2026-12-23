-- 対象が画面の外へ出る・隠れる・別の場面になる時の追跡。画面の外は、実物と同じく端の画素が伸びて見える
local C = require("trk_core"); local ffi = require("ffi")
ffi.cdef("uint32_t GetTickCount(void);"); local k32 = ffi.load("kernel32"); local function clock() return tonumber(k32.GetTickCount()) end
local sin, cos, floor, abs = math.sin, math.cos, math.floor, math.abs
local W, H = 640, 360
local function hash(x, y, s) local h = sin(x * 127.1 + y * 311.7 + s * 74.7) * 43758.5453; return h - floor(h) end
local function noise(x, y, s)
  local i, j = floor(x), floor(y); local u, v = x - i, y - j; u = u * u * (3 - 2 * u); v = v * v * (3 - 2 * v)
  return (hash(i, j, s) * (1 - u) + hash(i + 1, j, s) * u) * (1 - v) + (hash(i, j + 1, s) * (1 - u) + hash(i + 1, j + 1, s) * u) * v
end
local SEED, SOFT = 0, false
local function tex(x, y, s) s = s + SEED * 100
  if SOFT then return math.max(0, math.min(1, (.3 * noise(x / 60, y / 60, s) + .35 * noise(x / 20, y / 20, s + 1) + .35 * noise(x / 8, y / 8, s + 2) - .5) * 1.6 + .5)) end
  return .3 * noise(x / 23, y / 23, s) + .35 * noise(x / 9, y / 9, s + 1) + .25 * noise(x / 5, y / 5, s + 2) + .05 end
-- S.m(f)=対象の動き、S.half=対象の大きさの半分 (外は背景)、S.cut(f)=別の場面
local function world(S) return function(f, tiles, h, k)
  local m = C.invert(S.m(f)); local a = math.rad(m.r); local c, s = m.s * cos(a), m.s * sin(a); local r = {}
  for t, p in ipairs(tiles) do
    local b, o = ffi.new("float[?]", (2 * h + 1) ^ 2), 0
    local pc, ps = k * p[4] * cos(p[3]), k * p[4] * sin(p[3])
    for j = -h, h do for i = -h, h do
      local x = math.max(-W / 2, math.min(W / 2, p[1] + i * pc - j * ps)); local y = math.max(-H / 2, math.min(H / 2, p[2] + i * ps + j * pc))
      local u, v = c * x - s * y + m.x, s * x + c * y + m.y; local z
      if S.cut and S.cut(f) then z = tex(x, y, 40) elseif abs(u) < S.half and abs(v) < S.half then z = tex(u, v, 1) else z = tex(x + f * .7, y, 20) end
      b[o] = z + (hash(x, y, f + .37) - .5) * .02; o = o + 1
    end end
    r[t] = b
  end
  return r
end end
local function run(name, S, pts, n, ref, back, plim, opt)  -- back=このコマからは全部の点が追えているはず。plim=予測した位置の許容誤差
  local obj = pts; pts = {}; for i, p in ipairs(obj) do pts[i] = { C.map(S.m(ref), p[1], p[2]) } end   -- 対象の上の位置 → 画面
  local o = { conf = .75, adapt = 1, fail = 2, w = W, h = H }; for k, v in pairs(opt or {}) do o[k] = v end
  local J, F, c = C.job(n, { { f = ref, p = pts } }, 50, 140, o), world(S), 0
  local t = clock()
  repeat local e = C.advance(J, F); c = c + 1
    if c % 13 == 0 and not e then local K = C.job(n, J.keys, 50, 140, o); assert(C.restore(K, C.dump(J))); J = K end
  until e
  local R, bad, worst, pw, late, lost = C.finish(J), 0, 0, 0, 0, 0
  for f = 0, n - 1 do for i, p in ipairs(pts) do
    local wx, wy = C.map(C.invert(S.m(ref)), p[1], p[2]); local x, y = C.map(S.m(f), wx, wy); local q = R[f][i]
    local e = math.sqrt((q[1] - x) ^ 2 + (q[2] - y) ^ 2)
    if q[4] == 0 then worst = math.max(worst, e); if e > 3 or S.cut and S.cut(f) then bad = bad + 1 end else lost = lost + 1; pw = math.max(pw, e) end
    if back and f >= back and (q[4] ~= 0 or e > 3) then late = late + 1 end
  end end
  local ok = bad == 0 and late == 0 and pw <= (plim or 1e9)
  print(("%s %-24s wrong %d  not back %d  worst %.2f  predicted %d (worst %.1f)  %.0f ms/frame"):format(ok and "OK " or "NG ", name, bad, late, worst, lost, pw, (clock() - t) / n))
  if not ok then FAILED = true end
end
local function mv(x, y, r, s) return { x = x, y = y, r = r or 0, s = s or 1 } end
local one = { { 0, 0 } }
run("leave and return", { half = 90, m = function(f) return mv(200 + 260 * sin(f / 25), 20) end }, one, 100, 0, 78)
run("return elsewhere", { half = 90, m = function(f) if f < 45 then return mv(f * 10, 0) end return mv(-420 + (f - 45) * 9, -90) end }, one, 90, 0, 70)
run("return turned", { half = 90, m = function(f) if f < 45 then return mv(f * 10, 0) end return mv(420 - (f - 45) * 9, 80, 8, 1.08) end }, one, 90, 0, 70)
run("never returns", { half = 90, m = function(f) return mv(f * 8, f) end }, one, 100, 0)
run("other scene between", { half = 90, cut = function(f) return f >= 25 and f < 55 end, m = function(f) if f < 40 then return mv(f, 0) end return mv(-150 + f, 70) end }, one, 80, 0, 58)
run("seen only in the middle", { half = 90, m = function(f) return mv(-520 + f * 10, 0) end }, { { 0, 0 } }, 105, 52)
local quad = { { -70, -60 }, { 70, -60 }, { 70, 60 }, { -70, 60 } }
run("4 points, half outside", { half = 120, m = function(f) return mv(290 * sin(f / 32), 0, f * .1) end }, quad, 101, 0, 96, 4)
run("4 points, all outside", { half = 120, m = function(f) return mv(460 * sin(f / 32), 0) end }, quad, 101, 0, 98)
run("every frame update", { half = 90, m = function(f) return mv(200 + 260 * sin(f / 25), 20) end }, one, 100, 0, 78, nil, { adapt = 2 })
SOFT = true                                             -- なめらかで似た所の多い模様、速い動き
for i = 1, 3 do SEED = i
  local cut = function(f) return f >= 38 and f < 50 end
  local function m(f) if f < 40 then return mv(f * 18, -40) end return mv(-560 + (f - 45) * 14, 60) end
  run("soft, 4 points " .. i, { half = 150, cut = cut, m = m }, { { -100, -80 }, { 100, -80 }, { 100, 80 }, { -100, 80 } }, 95, 0, 80)
  run("soft, 2 points " .. i, { half = 150, cut = cut, m = m }, { { -100, -40 }, { 100, 40 } }, 95, 0, 80)
  run("soft, 1 point " .. i, { half = 150, cut = cut, m = m }, { { 0, 0 } }, 95, 0, 80)
end
if FAILED then error("NG") end
