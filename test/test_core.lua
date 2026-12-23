-- 答えの分かる合成映像で精度を測る
local C = require("trk_core"); local ffi = require("ffi")
ffi.cdef("uint32_t GetTickCount(void);"); local k32 = ffi.load("kernel32"); local function clock() return tonumber(k32.GetTickCount()) / 1000 end
local sin, cos, floor = math.sin, math.cos, math.floor
local function hash(x, y, s) local h = sin(x * 127.1 + y * 311.7 + s * 74.7) * 43758.5453; return h - floor(h) end
local function noise(x, y, s)
  local i, j = floor(x), floor(y); local u, v = x - i, y - j; u = u * u * (3 - 2 * u); v = v * v * (3 - 2 * v)
  return (hash(i, j, s) * (1 - u) + hash(i + 1, j, s) * u) * (1 - v) + (hash(i, j + 1, s) * (1 - u) + hash(i + 1, j + 1, s) * u) * v
end
local function tex(x, y) return .25 * noise(x / 23, y / 23, 1) + .3 * noise(x / 9, y / 9, 2) + .25 * noise(x / 4, y / 4, 3) + .1 end
local function world(S) -- S(f) = 動き。occ(f,x,y)=手前の物
  return function(f, tiles, h, k)
    local m = C.invert(S.m(f)); local r = {}
    local a = math.rad(m.r); local c, s = m.s * cos(a), m.s * sin(a)
    for t, p in ipairs(tiles) do
      local b, o = ffi.new("float[?]", (2 * h + 1) ^ 2), 0
      for j = -h, h do for i = -h, h do
        local pc, ps = k * p[4] * cos(p[3]), k * p[4] * sin(p[3]); local x, y = p[1] + i * pc - j * ps, p[2] + i * ps + j * pc
        local v = S.occ and S.occ(f, x, y) and noise(x / 6, y / 6, 9) or tex(c * x - s * y + m.x, s * x + c * y + m.y)
        v = v * (S.gain and S.gain(f) or 1) + (hash(x, y, f + .37) - .5) * (S.noise or 0)
        b[o] = floor(v * 65280 + .5) / 65280; o = o + 1
      end end
      r[t] = b
    end
    return r
  end
end
local function run(name, S, pts, n, ref, fw, sw, opt, lim, keys)
  local o = { conf = .8, adapt = 1, fail = 2 }; for k, v in pairs(opt or {}) do o[k] = v end
  local J = C.job(n, keys or { { f = ref, p = pts } }, fw, sw, o); local F = world(S)
  local t, c = clock(), 0
  repeat
    local e = C.advance(J, F); c = c + 1
    if c % 17 == 0 and not e then local K = C.job(n, J.keys, fw, sw, o); assert(C.restore(K, C.dump(J))); J = K end -- 途中で保存と再開
  until e
  local R = C.finish(J); local worst, sum, cnt, lost, low = 0, 0, 0, 0, 1
  for f = 0, n - 1 do for i, p in ipairs(pts) do
    local wx, wy = C.map(C.invert(S.m(ref)), p[1], p[2]); local x, y = C.map(S.m(f), wx, wy)
    local q = R[f][i]; local e = math.sqrt((q[1] - x) ^ 2 + (q[2] - y) ^ 2)
    if q[4] == 0 then worst = math.max(worst, e); sum = sum + e; cnt = cnt + 1 else lost = lost + 1 end; low = math.min(low, q[3])
  end end
  local ok = worst < lim
  print(("%s %-26s mean %.3f worst %.3f px  predicted %d  min score %.2f  %.1f ms/frame"):format(ok and "OK " or "NG ", name, sum / cnt, worst, lost, low, (clock() - t) * 1000 / n))
  if not ok then FAILED = true end
  return R
end
local two = { { -150, -80 }, { 170, 60 } }
run("pan", { m = function(f) return { x = f * 3.37, y = -f * 1.21, r = 0, s = 1 } end }, { { 10, 20 } }, 100, 0, 40, 100, nil, .15)
run("shake+noise", { noise = .06, m = function(f) return { x = 18 * sin(f * .9), y = 14 * sin(f * 1.3), r = 0, s = 1 } end }, two, 100, 40, 40, 110, nil, .4)
run("rotate+zoom", { noise = .02, m = function(f) return { x = 60 * sin(f / 30), y = f * .5, r = f * .5, s = 1 + f * .006 } end }, two, 100, 0, 40, 100, nil, .5)
run("every frame", { noise = .02, m = function(f) return { x = f * 2, y = 0, r = 0, s = 1 } end }, two, 60, 0, 40, 100, { adapt = 2 }, 1)
run("backward", { noise = .02, m = function(f) return { x = f * 4, y = 0, r = 0, s = 1 } end }, two, 80, 79, 40, 100, nil, .25)
run("brightness", { gain = function(f) return 1 + .5 * sin(f / 9) end, m = function(f) return { x = f * 2, y = f, r = 0, s = 1 } end }, two, 80, 0, 40, 100, nil, .15)
run("large feature", { noise = .03, m = function(f) return { x = f * 7.3, y = f * 2.1, r = 0, s = 1 } end }, two, 60, 0, 160, 360, nil, .3)
run("small feature", { noise = .02, m = function(f) return { x = f * 1.7, y = f * 1.1, r = 0, s = 1 } end }, two, 60, 0, 16, 60, nil, .4)
run("occlusion", { noise = .02, occ = function(f, x, y) return x > 40 + f * 3 and x < 100 + f * 3 and f > 20 and f < 40 end, m = function(f) return { x = f * 3 , y = f * .8, r = 0, s = 1 } end }, { { 50, 0 } }, 80, 0, 40, 110, nil, 1.5)
local S = { noise = .02, m = function(f) return { x = f * 2, y = 0, r = 0, s = 1 } end }
local R = run("correction", S, { { 0, 0 } }, 60, 0, 40, 100, nil, 9, { { f = 0, p = { { 0, 0 } } }, { f = 30, p = { { 68, 0 } } } })
assert(math.abs(R[30][1][1] - 68) < 1e-9 and math.abs(R[15][1][1] - 34) < .2 and math.abs(R[59][1][1] - 126) < .2)
-- 座標の計算
local m = { x = 5, y = -7, r = 33, s = 1.4 }
local a, b = { { 1, 2 }, { 50, -9 } }, {}; for i, p in ipairs(a) do b[i] = { C.map(m, p[1], p[2]) } end
local g = C.motion(a, b, true, true); assert(math.abs(g.x - 5) < 1e-9 and math.abs(g.y + 7) < 1e-9 and math.abs(g.r - 33) < 1e-9 and math.abs(g.s - 1.4) < 1e-9)
local x, y = C.map(C.invert(m), C.map(m, 12, 34)); assert(math.abs(x - 12) < 1e-9 and math.abs(y - 34) < 1e-9)
local Q = { { -100, -50 }, { 120, -70 }, { 90, 80 }, { -130, 40 } }; local h = C.unproject(Q)
for i, e in ipairs({ { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } }) do
  local p = Q[i]; local w = h[7] * p[1] + h[8] * p[2] + h[9]
  assert(w > 0 and math.abs((h[1] * p[1] + h[2] * p[2] + h[3]) / w - e[1]) < 1e-9 and math.abs((h[4] * p[1] + h[5] * p[2] + h[6]) / w - e[2]) < 1e-9)
end
assert(C.unproject({ Q[1], Q[3], Q[2], Q[4] }) == nil)
print("math OK"); if FAILED then error("NG") end
