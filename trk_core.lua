-- トラッキング: 点の追跡の計算 (AviUtl2 に依存しない部分)
-- 映像は fetch(frame, tiles, half, step) で受け取る。tiles={{x,y,回転,拡大},..} を中心に step 画素おき (2*half+1)^2 点の明るさ (0～1) の配列を返す
-- 回転と拡大は「模様を覚えた時からどれだけ変わったか」。格子をその分だけ回して取るので、覚えた模様とそのまま比べられる
local ffi = require("ffi")
local floor, ceil, max, min, sqrt, abs = math.floor, math.ceil, math.max, math.min, math.sqrt, math.abs
local C = {}

-- 模様の大きさ fw と検索範囲 sw (画素) から、粗い探索と仕上げの標本の取り方を決める
function C.plan(fw, sw)
  sw = max(sw, fw + 4)
  local P = {}
  P.ck = max(1, min(sw / 72, fw / 9))                    -- 粗い探索の標本間隔
  P.cr = max(2, floor(fw / P.ck / 2 + 0.5))
  P.cs = P.cr + max(2, ceil((sw - fw) / P.ck / 2))
  P.fk = max(1, fw / 48)                                 -- 仕上げ
  P.fr = max(3, floor(fw / P.fk / 2 + 0.5))
  P.fd = ceil(P.ck / P.fk) + 1
  P.fs = P.fr + P.fd + 3
  P.fw, P.sw = fw, sw
  return P
end

-- 模様のうち比べる所を 1、比べない所を 0 にする。e=四角の角での 2 辺の向き (nil なら全部比べる)
local function mask(hr, k, e)
  local n, i0 = 2 * hr + 1, 0
  local w, sum = ffi.new("double[?]", n * n), 0
  for j = -hr, hr do for i = -hr, hr do
    local v = 1
    if e then                                            -- 辺そのものが手がかりなので、少し外側まで含める
      local x, y = i * k, j * k
      v = max(0, min(1, min(e[1] * y - e[2] * x, x * e[4] - y * e[3]) + 3))
    end
    w[i0] = v; sum = sum + v; i0 = i0 + 1
  end end
  return w, sum
end
local function normalize(a, hs, hr, wt, sum)             -- 中央 (2hr+1)^2 を取り出し、重み付きで平均 0・長さ 1 にする
  local n, w = 2 * hr + 1, 2 * hs + 1
  local t, s, k = ffi.new("double[?]", n * n), 0, 0
  for j = hs - hr, hs + hr do for i = hs - hr, hs + hr do local v = a[j * w + i]; t[k] = v; s = s + v * wt[k]; k = k + 1 end end
  local m, q = s / sum, 0
  for i = 0, k - 1 do t[i] = t[i] - m; q = q + wt[i] * t[i] * t[i] end
  q = sqrt(q)
  if q > 1e-9 then for i = 0, k - 1 do t[i] = t[i] / q end end
  return t, q
end
local function weighted(t, wt, k) local o = ffi.new("double[?]", k); for i = 0, k - 1 do o[i] = t[i] * wt[i] end; return o end

local function ncc(t, wt, sum, hr, a, hs, dx, dy)        -- t は重みを掛けたもの
  local n, w = 2 * hr + 1, 2 * hs + 1
  local s, q, c, k = 0, 0, 0, 0
  for j = 0, n - 1 do
    local o = (hs - hr + dy + j) * w + hs - hr + dx
    for i = 0, n - 1 do local v = a[o + i]; local u = v * wt[k]; s = s + u; q = q + u * v; c = c + v * t[k]; k = k + 1 end
  end
  local e = q - s * s / sum
  return e > 1e-9 and c / sqrt(e) or 0
end

local function search(t, wt, sum, hr, a, hs, r, near)             -- 整数位置の総当たり。同じくらい似ていれば近い方を選ぶ
  local b, bx, by, bv = -9, 0, 0, 0
  for y = -r, r do for x = -r, r do
    local v = ncc(t, wt, sum, hr, a, hs, x, y)
    local p = v - near * (x * x + y * y) / (r * r)
    if p > b then b, bx, by, bv = p, x, y, v end
  end end
  return bx, by, bv
end

-- 画素より細かい位置合わせ。位置と一緒に回転 g と拡大 z も求める。明るさとコントラストの変化は無視する
-- 模様の座標 p に対し、映像の A(z*回転(g)*p + (x,y)) を重ねる
local function solve4(H, b)                              -- 対称 4x4 を掃き出しで解く
  for i = 1, 4 do
    local d = H[i][i]; if d < 1e-12 then return nil end
    for j = i + 1, 4 do
      local q = H[j][i] / d
      if q ~= 0 then for k = i, 4 do H[j][k] = H[j][k] - q * H[i][k] end; b[j] = b[j] - q * b[i] end
    end
  end
  for i = 4, 1, -1 do for k = i + 1, 4 do b[i] = b[i] - H[i][k] * b[k] end; b[i] = b[i] / H[i][i] end
  return b
end
local function refine(T, a, hs, hr, x, y, turn)
  local t, wt, w = T.f, T.wf, 2 * hs + 1
  local x0, y0, g, z = x, y, 0, 1
  local best, bx, by, bg, bz = -1, x, y, 0, 1
  local lim, D = hs - 0.01, T.D
  local d1, d2, d3, d4 = D[0], D[1], D[2], D[3]
  for _ = 1, 20 do
    local co, si = z * math.cos(g), z * math.sin(g)
    local e = (abs(co) + abs(si)) * hr
    if abs(x) + e >= lim or abs(y) + e >= lim then
      if e >= lim - 1 then g, z = g * 0.5, 1 + (z - 1) * 0.5 end
      break
    end
    local s, q, c, k = 0, 0, 0, 0
    local e1, e2, e3, e4 = 0, 0, 0, 0
    for j = -hr, hr do
      for i = -hr, hr do
        local px, py = co * i - si * j + x + hs, si * i + co * j + y + hs
        local fx, fy = floor(px), floor(py); local u, v = px - fx, py - fy
        local o = fy * w + fx
        local A = (a[o] * (1 - u) + a[o + 1] * u) * (1 - v) + (a[o + w] * (1 - u) + a[o + w + 1] * u) * v
        local B = A * wt[k]; s = s + B; q = q + A * B; c = c + A * t[k]
        e1 = e1 + A * d1[k]; e2 = e2 + A * d2[k]; e3 = e3 + A * d3[k]; e4 = e4 + A * d4[k]
        k = k + 1
      end
    end
    local E = q - s * s / T.sf; if E < 1e-9 then break end
    local score = c / sqrt(E)
    if score > best then best, bx, by, bg, bz = score, x, y, g, z end
    if c <= 1e-9 then break end
    local b = { T.b[1] - e1 / c, T.b[2] - e2 / c, T.b[3] - e3 / c, T.b[4] - e4 / c }
    local H = {}
    for i = 1, 4 do H[i] = {}; for m = 1, 4 do H[i][m] = T.H[i][m] end; H[i][i] = H[i][i] * 1.0001 + 1e-9 end
    if not turn then for i = 3, 4 do for m = 1, 4 do H[i][m] = 0; H[m][i] = 0 end; H[i][i] = 1; b[i] = 0 end end
    b = solve4(H, b); if not b then break end
    local dx, dy, dg, dz = b[1], b[2], b[3] / hr, b[4] / hr
    local l = sqrt(dx * dx + dy * dy); if l > 1 then dx, dy = dx / l, dy / l end
    dg = max(-0.05, min(0.05, dg)); dz = max(-0.05, min(0.05, dz))
    x, y = x + co * dx - si * dy, y + si * dx + co * dy  -- 模様の側で求めた動きを映像の側へ
    g, z = g + dg, z * (1 + dz)
    if abs(x - x0) > 3 or abs(y - y0) > 3 or abs(g) > 0.3 or abs(z - 1) > 0.3 then break end
    if l < 0.002 and abs(b[3]) < 0.002 and abs(b[4]) < 0.002 then break end
  end
  return bx, by, best, bg, bz
end

-- 模様を覚える
local function learn(P, coarse, fine, edge)
  local T, q = {}, nil
  T.wc, T.sc = mask(P.cr, P.ck, edge); T.wf, T.sf = mask(P.fr, P.fk, edge)
  local c = normalize(coarse, P.cs, P.cr, T.wc, T.sc)
  T.c = weighted(c, T.wc, (2 * P.cr + 1) ^ 2)
  local f; f, q = normalize(fine, P.fs, P.fr, T.wf, T.sf)
  T.contrast = q / sqrt(T.sf)
  local hs, hr = P.fs, P.fr
  local w, n = 2 * hs + 1, 2 * hr + 1
  -- D[0..3] = 横ずれ・縦ずれ・回転・拡大で模様がどう変わるか (平均 0。回転と拡大は端の画素が動く量で表す)
  local D, k, len = {}, 0, max(q, 1e-9)
  for i = 0, 3 do D[i] = ffi.new("double[?]", n * n) end
  for j = -hr, hr do for i = -hr, hr do
    local o = (j + hs) * w + i + hs
    local gx, gy = (fine[o + 1] - fine[o - 1]) / 2 / len, (fine[o + w] - fine[o - w]) / 2 / len
    D[0][k] = gx; D[1][k] = gy; D[2][k] = (gy * i - gx * j) / hr; D[3][k] = (gx * i + gy * j) / hr; k = k + 1
  end end
  local H, b = { {}, {}, {}, {} }, {}
  local wt = T.wf
  for i = 0, 3 do
    local d, m = D[i], 0
    for q = 0, k - 1 do m = m + d[q] * wt[q] end; m = m / T.sf
    for q = 0, k - 1 do d[q] = d[q] - m end
  end
  local E = {}
  for i = 0, 3 do
    local d, v = weighted(D[i], wt, k), 0
    for q = 0, k - 1 do v = v + d[q] * f[q] end; b[i + 1] = v; E[i] = d
    for m = 0, 3 do local e, u = D[m], 0; for q = 0, k - 1 do u = u + d[q] * e[q] end; H[i + 1][m + 1] = u end
  end
  T.D, T.H, T.b, T.f = E, H, b, weighted(f, wt, k)
  -- のっぺりした所や、線だけの所は位置が決まらない
  local a, c = H[1][1], H[2][2]
  T.good = T.contrast > 0.004 and a * c - H[1][2] ^ 2 > 1e-4 * (a + c) * (a + c)
  return T
end
C.learn = learn

local function tiles(st) local r = {}; for i, p in ipairs(st) do r[i] = { p.x, p.y, p.r, p.s } end; return r end
-- 回した格子の上のずれ (マス目) を、映像の上の位置にする
local function move(m, x, y, k)
  local r, s = m[3], m[4]
  local c, d = k * s * math.cos(r), k * s * math.sin(r)
  return m[1] + c * x - d * y, m[2] + d * x + c * y
end
local function relearn(P, fetch, st, which)              -- which の点の模様を、覚えた時のコマから取り直す
  for i, p in ipairs(st) do
    if which[i] then
      local pos = { { p.tx, p.ty, 0, 1 } }
      p.T = learn(P, fetch(p.tf, pos, P.cs, P.ck)[1], fetch(p.tf, pos, P.fs, P.fk)[1], p.e)
    end
  end
end

-- 4 点で四角を追う時、角 i から隣の角への向き (四角の内側だけを比べるため)。凸な四角でなければ nil
local function edges(st, i)
  if #st ~= 4 then return nil end
  local turn
  for a = 1, 4 do
    local p, q, r = st[a], st[a % 4 + 1], st[(a + 1) % 4 + 1]
    local c = (q.x - p.x) * (r.y - q.y) - (q.y - p.y) * (r.x - q.x)
    if abs(c) < 1 or (turn and turn * c < 0) then return nil end
    turn = c
  end
  local p, n, m = st[i], st[i % 4 + 1], st[(i + 2) % 4 + 1]
  if turn < 0 then n, m = m, n end
  local a, b, c, d = n.x - p.x, n.y - p.y, m.x - p.x, m.y - p.y
  local u, v = sqrt(a * a + b * b), sqrt(c * c + d * d)
  return { a / u, b / u, c / v, d / v }
end

-- ---- 見失った点を、画面全体から探し直す
local function inside(opt, x, y, d)                      -- 画面の端から d 画素以上内側か
  return not opt.w or (abs(x) <= opt.w / 2 - d and abs(y) <= opt.h / 2 - d)
end
local function wide_step(P, opt) return max(1, P.fw / 9, max(opt.w, opt.h) / 700) end
local function wide_learn(P, fetch, p, k)                -- 全体を探すための粗い模様。今の回転・拡大での見え方にして取る
  local hr = max(2, floor(P.fw / k / 2 + 0.5))
  local c, s, e = math.cos(p.r), math.sin(p.r), p.e
  if e then e = { c * e[1] - s * e[2], s * e[1] + c * e[2], c * e[3] - s * e[4], s * e[3] + c * e[4] } end
  local W = { hr = hr, r = p.r, s = p.s }
  W.wt, W.sum = mask(hr, k, e)
  W.t = weighted(normalize(fetch(p.tf, { { p.tx, p.ty, -p.r, 1 / p.s } }, hr, k)[1], hr, hr, W.wt, W.sum), W.wt, (2 * hr + 1) ^ 2)
  p.W = W
end
-- 似ている順の候補 (離れた所だけ)。cx, cy, rad があれば、その周りだけを探す
local function wide_search(W, a, h, k, opt, cx, cy, rad)
  local x0, x1, y0, y1 = -opt.w / 2, opt.w / 2, -opt.h / 2, opt.h / 2
  if rad then x0, x1, y0, y1 = max(x0, cx - rad), min(x1, cx + rad), max(y0, cy - rad), min(y1, cy + rad) end
  x0, x1, y0, y1 = max(W.hr - h, ceil(x0 / k)), min(h - W.hr, floor(x1 / k)), max(W.hr - h, ceil(y0 / k)), min(h - W.hr, floor(y1 / k))
  local nx, ny = x1 - x0 + 1, y1 - y0 + 1
  if nx < 1 or ny < 1 then return {} end
  local v, o = ffi.new("float[?]", nx * ny), 0
  for y = y0, y1 do for x = x0, x1 do v[o] = ncc(W.t, W.wt, W.sum, W.hr, a, h, x, y); o = o + 1 end end
  local out = {}
  for _ = 1, 5 do
    local b, at = 0.4, -1
    for i = 0, o - 1 do if v[i] > b then b, at = v[i], i end end
    if at < 0 then break end
    local ax, ay = at % nx, floor(at / nx)
    out[#out + 1] = { (ax + x0) * k, (ay + y0) * k }
    for y = max(0, ay - W.hr), min(ny - 1, ay + W.hr) do for x = max(0, ax - W.hr), min(nx - 1, ax + W.hr) do v[y * nx + x] = -1 end end
  end
  return out
end

-- 動きの続きの位置のすぐ近くだけを見る。はっきり合う山があればその位置。無ければ nil (全体を探す)
local function nearby(P, p, a)
  local c, s, k = math.cos(p.r), math.sin(p.r), P.ck * p.s
  local lim = P.cs - P.cr - 3
  local ox, oy = floor((c * p.vx + s * p.vy) / k + 0.5), floor((c * p.vy - s * p.vx) / k + 0.5)
  if abs(ox) > lim or abs(oy) > lim then return nil end
  local T, b, bx, by = p.T, -9, 0, 0
  for y = -3, 3 do for x = -3, 3 do
    local v = ncc(T.c, T.wc, T.sc, P.cr, a, P.cs, ox + x, oy + y)
    if v > b then b, bx, by = v, x, y end
  end end
  if b < 0.95 or abs(bx) == 3 or abs(by) == 3 then return nil end
  return ox + bx, oy + by
end

-- 1 コマ進める。st=各点の状態、f=今のコマ。結果は st の x, y, score, flag (0=追えた 1=予測 2=停止)
function C.step(P, fetch, st, f, opt)
  local pre = tiles(st)
  local co = fetch(f, pre, P.cs, P.ck)
  local mid, good = {}, {}
  for i, p in ipairs(st) do
    if p.flag == 2 then mid[i] = { p.x, p.y, 0, 1 }
    else
      local x, y
      if p.flag == 0 then x, y = nearby(P, p, co[i]) end
      if not x then x, y = search(p.T.c, p.T.wc, p.T.sc, P.cr, co[i], P.cs, P.cs - P.cr, 0.03) end
      local mx, my = move(pre[i], x, y, P.ck)
      mid[i] = { mx, my, p.r, p.s }
    end
  end
  local fi = fetch(f, mid, P.fs, P.fk)
  local function finish(i, m, a)
    local T = st[i].T
    local x, y = search(T.f, T.wf, T.sf, P.fr, a, P.fs, P.fd, 0)
    local v, g, z; x, y, v, g, z = refine(T, a, P.fs, P.fr, x, y, opt.turn ~= false)
    x, y = move(m, x, y, P.fk)
    return { x = x, y = y, v = v, r = m[3] + g, s = m[4] * z }
  end
  for i, p in ipairs(st) do if p.flag ~= 2 then good[i] = finish(i, mid[i], fi[i]) end end
  for i, p in ipairs(st) do                              -- 見つからない時は、動きの続きの位置でもう一度探す
    if p.flag == 0 and good[i].v < opt.conf and (abs(p.vx) + abs(p.vy)) > P.ck then
      local m = { p.x + p.vx, p.y + p.vy, p.r, p.s }
      local x, y = search(p.T.c, p.T.wc, p.T.sc, P.cr, fetch(f, { m }, P.cs, P.ck)[1], P.cs, P.cs - P.cr, 0.03)
      m[1], m[2] = move(m, x, y, P.ck)
      local g = finish(i, m, fetch(f, { m }, P.fs, P.fk)[1])
      if g.v > good[i].v then good[i] = g end
    end
  end
  local again, any = {}, false
  local lost, from, to = {}, {}, {}                      -- from, to = 追えた点の前と今の位置
  -- よく似た別の物に移らないための確認。はっきり合った点 (sure) があれば、残りの点も同じ動きをしているはず
  local strict, s0, s1, m = opt.conf + (1 - opt.conf) * 0.6, {}, {}, nil
  for i, p in ipairs(st) do
    local g = good[i]
    if p.flag == 0 and g.v >= strict and inside(opt, g.x, g.y, 0) then s0[#s0 + 1] = { p.x, p.y }; s1[#s1 + 1] = { g.x, g.y } end
  end
  if #s0 > 0 then m = C.motion(s0, s1, true, true) end
  local function sound(p, g)
    if g.v < opt.conf or not inside(opt, g.x, g.y, 0) then return false end   -- 画面の外は端の色が伸びているだけ
    local x, y = p.x + p.vx, p.y + p.vy
    if m then x, y = C.map(m, p.x, p.y) end
    local d = sqrt((g.x - x) ^ 2 + (g.y - y) ^ 2)
    if p.flag == 0 then                                  -- 端に掛かる所では、本物が外へ出て別の物に当たりやすい
      return g.v >= strict or d <= P.fw / 4 or not m and inside(opt, x, y, P.fw / 2 * p.s)
    end
    if m then return d <= P.fw / 4 or g.v >= strict and d <= P.sw / 2 end
    return g.v >= strict
  end
  for i, p in ipairs(st) do
    if p.flag ~= 2 then
      local g = good[i]
      p.score = max(0, g.v)
      local ok
      if opt.fail == 0 then ok = g.v >= opt.conf else ok = sound(p, g) end
      if ok then from[#from + 1] = { p.x, p.y }; to[#to + 1] = { g.x, g.y } end
      if ok or opt.fail == 0 then
        local vx, vy = g.x - p.x, g.y - p.y
        if p.flag == 1 then vx, vy = p.vx, p.vy end      -- 隠れた後の飛びは速さに含めない
        -- 画面の端に掛かると、伸びた端の色に引かれて遅く見えるので、それまでの速さを保つ
        local whole = inside(opt, g.x, g.y, P.fw / 2 * p.s)
        local q = whole and 0.5 or 0.1
        p.vx, p.vy = p.vx * (1 - q) + vx * q, p.vy * (1 - q) + vy * q
        p.x, p.y, p.flag = g.x, g.y, 0
        if ok then p.r, p.s = g.r, max(0.2, min(5, g.s)) end
        -- 見た目が変わってきたら今の模様を覚え直す。変わらない間は最初の模様と比べ続けるので、ずれが積もらない
        if ok and whole and (opt.adapt == 2 or (opt.adapt == 1 and g.v < opt.conf + (1 - opt.conf) * 0.6)) then
          p.tf, p.tx, p.ty, p.r, p.s, p.W = f, p.x, p.y, 0, 1, nil; again[i] = true; any = true
        end
      elseif opt.fail == 1 then p.flag = 2
      else p.flag = 1; lost[#lost + 1] = p end
    end
  end
  if #lost > 0 then
    local function carry(from, to)                       -- 追えている点と同じ動きをさせる
      local m = C.motion(from, to, true, true)
      for _, p in ipairs(lost) do
        local x, y = C.map(m, p.x, p.y)
        p.vx, p.vy = max(-P.sw, min(P.sw, x - p.x)), max(-P.sw, min(P.sw, y - p.y))
        p.x, p.y, p.r, p.s = x, y, p.r + math.rad(m.r), max(0.2, min(5, p.s * m.s))
      end
    end
    if #from > 0 then carry(from, to)
    else                                                 -- 全部見えない間は同じ速さで進め、点どうしの形を保つ
      local vx, vy = 0, 0
      for _, p in ipairs(lost) do vx, vy = vx + p.vx / #lost, vy + p.vy / #lost end
      for _, p in ipairs(lost) do p.x, p.y, p.vx, p.vy = p.x + vx, p.y + vy, vx * 0.95, vy * 0.95 end
    end
    if opt.w and (#from == 0 or f % 4 == 0) then
      local k = wide_step(P, opt)
      for _, p in ipairs(lost) do                        -- 模様を覚えたコマの読み直しは、先にまとめて済ませる
        if not p.W or abs(p.W.r - p.r) > 0.1 or abs(p.W.s / p.s - 1) > 0.1 then wide_learn(P, fetch, p, k) end
      end
      local h = ceil(max(opt.w, opt.h) / 2 / k) + lost[1].W.hr
      -- 見つけた場所が本当なら、画面の中にあるはずの他の点も、その近くで見つかる
      local function agree(p, g)
        if #from > 0 then return true end
        local seen, alone = false, opt.conf + (1 - opt.conf) * 0.76   -- 裏付けがない時は、さらに厳しく
        for j, q in ipairs(st) do
          local x, y = q.x + g.x - p.x, q.y + g.y - p.y
          if q ~= p and q.flag == 1 and inside(opt, x, y, P.sw / 2) then
            local t = { x, y, q.r, q.s }
            local u, v = search(q.T.c, q.T.wc, q.T.sc, P.cr, fetch(f, { t }, P.cs, P.ck)[1], P.cs, P.cs - P.cr, 0.03)
            t[1], t[2] = move(t, u, v, P.ck)
            if finish(j, t, fetch(f, { t }, P.fs, P.fk)[1]).v >= opt.conf then return true end
            seen = true
          end
        end
        return not seen and g.v >= alone
      end
      local a, best, who = fetch(f, { { 0, 0, 0, 1 } }, h, k)[1], nil, nil
      -- 3 点以上を全部見失っている時は、半分ずつ交代で探す (1 点見つかれば、残りは次のコマで近くから見つかる)
      local half = #from == 0 and #st > 2
      for i, p in ipairs(st) do if p.flag == 1 and not (half and (i + f) % 2 == 1) then
        -- 一部の点が追えていれば、予測した位置の近くだけを探す
        local c = wide_search(p.W, a, h, k, opt, p.x, p.y, #from > 0 and P.sw * 1.5 or nil)
        local r = {}
        if #c > 0 then
          local m = {}; for n, q in ipairs(c) do m[n] = { q[1], q[2], p.r, p.s } end
          local cs = fetch(f, m, P.cs, P.ck)
          for n in ipairs(m) do
            local x, y = search(p.T.c, p.T.wc, p.T.sc, P.cr, cs[n], P.cs, min(P.cs - P.cr, ceil(k / P.ck) + 1), 0)
            m[n][1], m[n][2] = move(m[n], x, y, P.ck)
          end
          local fs = fetch(f, m, P.fs, P.fk)
          for n in ipairs(m) do r[n] = finish(i, m[n], fs[n]) end
          table.sort(r, function(u, v) return u.v > v.v end)
        end
        -- 離れた所へ飛ぶので、普段より厳しく見る。よく似た物が 2 つある時は決めない
        local g, second = r[1], -1
        for n = 2, #r do if abs(r[n].x - g.x) + abs(r[n].y - g.y) > P.fw / 4 then second = r[n].v; break end end
        if g and g.v >= strict and g.v - second > 0.05 and inside(opt, g.x, g.y, P.fw / 4) and (not best or g.v > best.v) and agree(p, g) then best, who = g, p end
      end end
      if best then                                       -- 一番確かな 1 点だけを採用し、残りの点はそこから近くを探す
        local x, y = who.x, who.y
        who.x, who.y, who.r, who.s, who.score, who.flag, who.vx, who.vy = best.x, best.y, best.r, max(0.2, min(5, best.s)), best.v, 0, 0, 0
        if #from == 0 then
          for _, p in ipairs(lost) do if p ~= who then p.x, p.y, p.vx, p.vy = p.x + best.x - x, p.y + best.y - y, 0, 0 end end
        end
      end
    end
  end
  if any then
    for i, p in ipairs(st) do if again[i] and opt.inner then p.e = edges(st, i) end end
    relearn(P, fetch, st, again)
  end
end

local function init(P, fetch, key, opt)
  local st = {}
  for i, q in ipairs(key.p) do st[i] = { x = q[1], y = q[2], vx = 0, vy = 0, r = 0, s = 1, tf = key.f, tx = q[1], ty = q[2], flag = 0, score = 1 } end
  if opt.inner then for i, p in ipairs(st) do p.e = edges(st, i) end end
  relearn(P, fetch, st, { true, true, true, true })
  return st
end

-- 仕事: keys={{f=コマ, p={{x,y},..}},..} (コマの順)。最初の key からは後ろ向きにも追う
function C.job(n, keys, fw, sw, opt)
  local J = { n = n, keys = keys, P = C.plan(fw, sw), opt = opt, seg = {}, si = 1, done = 0, total = 0, out = {} }
  local K = #keys
  for i, k in ipairs(keys) do
    local e = i < K and keys[i + 1].f or n - 1
    if e > k.f then J.seg[#J.seg + 1] = { key = i, from = k.f, to = e, dir = 1 } end
  end
  if keys[1].f > 0 then J.seg[#J.seg + 1] = { key = 1, from = keys[1].f, to = 0, dir = -1 } end
  for i, s in ipairs(J.seg) do J.total = J.total + abs(s.to - s.from); J.out[i] = {} end
  return J
end

function C.advance(J, fetch)                             -- 1 コマ分進める。終わったら true
  local s = J.seg[J.si]
  if not s then return true end
  if not J.st then
    J.st = init(J.P, fetch, J.keys[s.key], J.opt); J.f = s.from
    for i, p in ipairs(J.st) do if not p.T.good then J.flat = J.flat or i end end
  elseif not J.st[1].T then relearn(J.P, fetch, J.st, { true, true, true, true }) end   -- 途中から再開
  J.f = J.f + s.dir
  C.step(J.P, fetch, J.st, J.f, J.opt)
  local r = {}
  for i, p in ipairs(J.st) do r[i] = { p.x, p.y, p.score, p.flag } end
  J.out[J.si][abs(J.f - s.from)] = r
  J.done = J.done + 1
  if J.f == s.to then J.si = J.si + 1; J.st = nil end
  return J.si > #J.seg
end

-- 見失っていた間の予測は、また見つかった位置とずれる。ずれを間に割り振ってつなげる
local function bridge(J, out)
  local len, new = #out, {}
  for d = 1, len do new[d] = {}; for j, q in ipairs(out[d]) do new[d][j] = q end end
  for j = 1, #(out[1] or {}) do
    local d = 1
    while d <= len do
      if out[d][j][4] == 1 then
        local a = d; while d <= len and out[d][j][4] == 1 do d = d + 1 end
        if d <= len then
          local l, b = out[d - 1][j], out[d][j]
          local p = d - 2 >= a and out[d - 2][j] or l
          local ex, ey, n = b[1] - 2 * l[1] + p[1], b[2] - 2 * l[2] + p[2], d - a + 1
          local fit, r = true, {}
          for i = a, d - 1 do
            local q, u = out[i][j], (i - a + 1) / n
            r[i] = { q[1] + ex * u, q[2] + ey * u, q[3], 1 }
            -- 画面の外にいたはずの間に、画面の中を横切らせない
            if inside(J.opt, r[i][1], r[i][2], 0) and not inside(J.opt, q[1], q[2], 0) then fit = false end
          end
          if fit and sqrt(ex * ex + ey * ey) > max(J.P.sw * 2, n * J.P.sw / 8) then fit = false end   -- 別の場面から飛んだ時もつなげない
          if fit then for i = a, d - 1 do new[i][j] = r[i] end end
        end
      else d = d + 1 end
    end
  end
  return new
end

function C.finish(J)                                     -- 全コマの結果 R[コマ][点]={x,y,信頼度,状態}
  local R = {}
  for i, s in ipairs(J.seg) do
    local len = abs(s.to - s.from)
    local nk = s.dir == 1 and J.keys[s.key + 1]
    local out = bridge(J, J.out[i])
    for d = 1, len do
      local r = out[d]
      if nk then                                         -- 手で直した位置につながるよう、ずれを区間に均等に割り振る
        local e = out[len]; local q = {}
        for j = 1, #r do q[j] = { r[j][1] + (nk.p[j][1] - e[j][1]) * d / len, r[j][2] + (nk.p[j][2] - e[j][2]) * d / len, r[j][3], r[j][4] } end
        r = q
      end
      R[s.from + d * s.dir] = r
    end
  end
  for _, k in ipairs(J.keys) do local r = {}; for j, q in ipairs(k.p) do r[j] = { q[1], q[2], 1, 0 } end; R[k.f] = r end
  return R
end

-- ---- 保存 (途中経過も同じ形式。模様は覚えた時のコマから取り直す)
local function nums(s) local t = {}; for v in s:gmatch("%S+") do t[#t + 1] = tonumber(v) end; return t end
function C.dump(J)
  local o = { ("J %d %d %d %d"):format(J.si, J.done, J.f or 0, J.flat or 0) }
  for i, p in ipairs(J.st or {}) do o[#o + 1] = ("S %.17g %.17g %.17g %.17g %d %.17g %.17g %d %.6f %.17g %.17g"):format(p.x, p.y, p.vx, p.vy, p.tf, p.tx, p.ty, p.flag, p.score, p.r, p.s) .. (p.e and (" %.17g %.17g %.17g %.17g"):format(p.e[1], p.e[2], p.e[3], p.e[4]) or "") end
  for i = 1, #J.seg do for d, r in ipairs(J.out[i]) do
    if not r.line then                                   -- 一度作った行は使い回す (長い動画で遅くならないように)
      local l = { "O", i }
      for _, q in ipairs(r) do l[#l + 1] = ("%.4f %.4f %.4f %d"):format(q[1], q[2], q[3], q[4]) end
      r.line = table.concat(l, " ")
    end
    o[#o + 1] = r.line
  end end
  o[#o + 1] = "E"
  return table.concat(o, "\n")
end
function C.restore(J, s)
  if s:sub(-2) ~= "\nE" then return false end
  local st = {}
  for l in s:gmatch("[^\n]+") do
    local k, v = l:sub(1, 1), nums(l:sub(2))
    if k == "J" then J.si, J.done, J.f, J.flat = v[1], v[2], v[3], v[4] > 0 and v[4] or nil
    elseif k == "S" then st[#st + 1] = { x = v[1], y = v[2], vx = v[3], vy = v[4], tf = v[5], tx = v[6], ty = v[7], flag = v[8], score = v[9], r = v[10], s = v[11], e = v[12] and { v[12], v[13], v[14], v[15] } or nil }
    elseif k == "O" then
      local r = {}
      for i = 2, #v, 4 do r[#r + 1] = { v[i], v[i + 1], v[i + 2], v[i + 3] } end
      local o = J.out[v[1]]; if not o then return false end
      o[#o + 1] = r
    end
  end
  J.st = #st > 0 and st or nil
  return true
end

-- ---- 結果の利用
function C.at(R, n, f, smooth)                           -- コマ f の各点の位置。smooth=前後何コマで均すか
  f = max(0, min(n - 1, floor(f + 0.5)))
  local r = R[f]
  smooth = floor(smooth or 0)
  if smooth < 1 then return r end
  local o = {}
  for j = 1, #r do
    -- 前後を直線で当てはめる。端で片側に寄っても、等速の動きは遅れない
    local sw, sd, sdd, sx, sy, sdx, sdy = 0, 0, 0, 0, 0, 0, 0
    for d = -smooth, smooth do
      local q = R[f + d]
      if q then
        local w = 1 - (d / (smooth + 1)) ^ 2; q = q[j]
        sw = sw + w; sd = sd + w * d; sdd = sdd + w * d * d
        sx = sx + w * q[1]; sy = sy + w * q[2]; sdx = sdx + w * d * q[1]; sdy = sdy + w * d * q[2]
      end
    end
    local D = sw * sdd - sd * sd
    if D > 1e-9 then o[j] = { (sdd * sx - sd * sdx) / D, (sdd * sy - sd * sdy) / D, r[j][3], r[j][4] } else o[j] = r[j] end
  end
  return o
end

-- 基準のコマ a から今のコマ b への動き: p' = s*回転(r 度)*p + (x, y)
function C.motion(a, b, rot, zoom)
  local n = #a
  if n < 2 then return { x = b[1][1] - a[1][1], y = b[1][2] - a[1][2], r = 0, s = 1 } end
  local ax, ay, bx, by = 0, 0, 0, 0
  for i = 1, n do ax = ax + a[i][1] / n; ay = ay + a[i][2] / n; bx = bx + b[i][1] / n; by = by + b[i][2] / n end
  local c, d, q, e = 0, 0, 0, 0
  for i = 1, n do
    local x, y, u, v = a[i][1] - ax, a[i][2] - ay, b[i][1] - bx, b[i][2] - by
    c = c + x * u + y * v; d = d + x * v - y * u; q = q + x * x + y * y; e = e + u * u + v * v
  end
  local r = rot and math.atan2(d, c) or 0
  local s = 1
  if zoom and q > 1e-9 and e > 1e-9 then s = sqrt(c * c + d * d) / q; if not rot then s = sqrt(e / q) end end
  local co, si = s * math.cos(r), s * math.sin(r)
  return { x = bx - (co * ax - si * ay), y = by - (si * ax + co * ay), r = math.deg(r), s = s }
end
function C.map(m, x, y)
  local a = math.rad(m.r); local c, s = m.s * math.cos(a), m.s * math.sin(a)
  return c * x - s * y + m.x, s * x + c * y + m.y
end
function C.invert(m)
  local o = { x = 0, y = 0, r = -m.r, s = 1 / m.s }
  local x, y = C.map(o, m.x, m.y); o.x, o.y = -x, -y
  return o
end

-- 四角形 q (左上, 右上, 右下, 左下) → 画像の (0～1, 0～1) への射影。凸でなければ nil
function C.unproject(q)
  for i = 1, 4 do
    local a, b, c = q[i], q[i % 4 + 1], q[(i + 1) % 4 + 1]
    if (b[1] - a[1]) * (c[2] - b[2]) - (b[2] - a[2]) * (c[1] - b[1]) <= 1e-6 then return nil end
  end
  local x0, y0, x1, y1, x2, y2, x3, y3 = q[1][1], q[1][2], q[2][1], q[2][2], q[3][1], q[3][2], q[4][1], q[4][2]
  local sx, sy = x0 - x1 + x2 - x3, y0 - y1 + y2 - y3
  local dx1, dy1, dx2, dy2 = x1 - x2, y1 - y2, x3 - x2, y3 - y2
  local D = dx1 * dy2 - dx2 * dy1
  local g, h = (sx * dy2 - dx2 * sy) / D, (dx1 * sy - sx * dy1) / D
  local a, b, c = x1 - x0 + g * x1, x3 - x0 + h * x3, x0
  local d, e, f = y1 - y0 + g * y1, y3 - y0 + h * y3, y0
  -- 逆行列 (定数倍は無視してよいが、符号は正にそろえる)
  local m = { e - f * h, c * h - b, b * f - c * e, f * g - d, a - c * g, c * d - a * f, d * h - e * g, b * g - a * h, a * e - b * d }
  local cx, cy = (x0 + x1 + x2 + x3) / 4, (y0 + y1 + y2 + y3) / 4
  local w = m[7] * cx + m[8] * cy + m[9]
  for i = 1, 9 do m[i] = m[i] / w end
  return m
end
return C
