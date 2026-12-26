-- 本体の代わりの obj で trk_host.lua を通しで動かす: 実際の動画を解析 → 正解と比較 → 適用の座標
local ffi = require("ffi"); local floor = math.floor
local T = DATA
local W, H, N = 1920, 1080, 90
local fh = assert(io.open(T .. "gray.raw", "rb"))
local truth = {}; do local s = io.open(T .. "truth.json"):read("*a"); local v = {}; for q in s:gmatch("[%-%d%.e]+") do v[#v + 1] = tonumber(q) end
  for f = 0, N - 1 do truth[f] = {}; for i = 0, 3 do truth[f][i + 1] = { v[f * 8 + i * 2 + 1], v[f * 8 + i * 2 + 2] } end end end
local clock, frames, posts = 0, {}, 0
local SLOW, loads, seeks = false, 0, 0                -- SLOW=離れたコマへ飛ぶのに 0.9 秒かかる重い動画
global = {}
local buf, tile, tw, th, anchors, shaders = {}, nil, 0, 0, 0, {}
local V = { ["動画ファイル"] = { ["ファイル"] = DATA .. "test.mp4", ["再生速度"] = 100 } }
local track, saving = {}, false
local function base(o) for k, v in pairs({ ox = 0, oy = 0, rz = 0, sx = 1, sy = 1, alpha = 1, cx = 0, cy = 0, x = 0, y = 0 }) do o[k] = v end; return o end
local obj; obj = base({ w = W, h = H, framerate = 30, totalframe = N, totaltime = 3, frame_s = 0, frame = 0, scene_id = 0, effect_layer = 1, screen_w = W, screen_h = H,
  getinfo = function(n) if n == "saving" then return saving elseif n == "clock" then clock = clock + .02; return clock end end,
  getoption = function(n, a) if n == "gui" then return true elseif n == "section_num" then return 1 elseif n == "script_name" then return STACK and STACK[AT + (a or 0)] or "" end end,
  getvalue = function(a, b, c)
    if V[a] then if b == "再生位置" then return c end; return V[a][b] end
    local k = a:match("^track%.(.+)"); if k then return track[k] end
    return ({ layer1 = true, ["layer1.frame_s"] = 0, ["layer1.x"] = 100, ["layer1.y"] = -50, ["layer1.zoom"] = 50, ["layer1.rz"] = 0 })[a]
  end,
  load = function(k, file, t) if k == "text" then TEXT = file end; if k == "movie" then local f = floor(t * 30 + .5); if SLOW then if f == buf.object + 1 or f == buf.object then clock = clock + .03 else clock = clock + .9; seeks = seeks + 1 end end; buf.object = f end end,
  copybuffer = function(d, s) buf[d] = buf[s] end, clearbuffer = function(n, w, h) if n == "cache:trk_t" then tw, th = w, h elseif n == "object" then obj.w, obj.h = w, h end end,
  setfont = function() end, setanchor = function() anchors = anchors + 1 return 1 end,
  pixelshader = function(name, target, res, c)
    shaders[#shaders + 1] = { name, c }
    if name ~= "trk_tile" then return end
    assert(#c <= 72 and tw <= 16384, "trk_tile は 16 か所まで") -- 本物のシェーダーの t[16] と同じ上限
    local f = buf.object; if not frames[f] then fh:seek("set", f * W * H); frames[f] = fh:read(W * H) end
    local px, n, k = ffi.cast("const uint8_t*", frames[f]), c[3], c[4]; tile = ffi.new("uint8_t[?]", tw * th * 4)
    local function at(x, y) x = math.max(0, math.min(W - 1.001, x - .5)); y = math.max(0, math.min(H - 1.001, y - .5)); local i, j = floor(x), floor(y); local u, v, o = x - i, y - j, j * W + i
      return (px[o] * (1 - u) + px[o + 1] * u) * (1 - v) + (px[o + W] * (1 - u) + px[o + W + 1] * u) * v end
    for y = 0, th - 1 do for x = 0, tw - 1 do
      local i = floor(x / n); local cx, cy, zx, zy = c[9 + i * 4], c[10 + i * 4], c[11 + i * 4], c[12 + i * 4]; local gx, gy = (x - i * n - (n - 1) / 2) * k, (y - (n - 1) / 2) * k
      local X, Y = cx + zx * gx - zy * gy, cy + zy * gx + zx * gy
      local v = (at(X - .5, Y - .5) + at(X + .5, Y - .5) + at(X - .5, Y + .5) + at(X + .5, Y + .5)) / 4; local o = (y * tw + x) * 4
      tile[o] = floor(v); tile[o + 1] = floor((v - floor(v)) * 255 + .5)
    end end
  end,
  -- 本体の画素データは Lua の片付けで消える。受け取った側が持ち続けていないと、読む途中で中身が変わる
  getpixeldata = function() local d = ffi.gc(tile, function(p) ffi.fill(p, ffi.sizeof(p), 0xAA); DROPPED = (DROPPED or 0) + 1 end); tile = nil; ARM = true; return d, tw, th end })
do local new = ffi.new; ffi.new = function(...) if ARM then ARM = false; collectgarbage(); collectgarbage() end; return new(...) end end
local host = require("trk_host"); local core = require("trk_core")
local dir = T:gsub("/", "\\") .. "mock\\"
local P = { dir = dir, mode = 4, run = true, ref = 0, fw = 50, sw = 140, chan = 0, inner = true, adapt = 1, conf = 75, fail = 2, out = 0, smooth = 0, no = 1, show = true, info = false }
local function check(name, pts, ref, lim)                 -- pts=正解の四角形の中の位置 (0～1)
  P.ref = ref
  local H0
  for i, q in ipairs(pts) do track["x" .. i], track["y" .. i] = q[1], q[2] end
  buf.object = 40 -- 最初に映っているコマ
  local draws = 0; repeat base(obj); obj.w, obj.h = W, H; obj.frame = 40; host.tracker(obj, P); draws = draws + 1 until global["trk_0_1_0_1"] ~= "" or draws > 400
  assert(buf.object == obj.frame, "解析後に元のコマへ戻っていない")
  local key = global["trk_0_1_0_1"]:match("^%x+"); assert(key, name .. ": 終わらない")
  local s = io.open(dir .. "cache\\" .. key .. ".trk"):read("*a"); local worst, lost, sum = 0, 0, 0
  local f = 0; for l in s:gmatch("[^\n]+") do local v = {}; for q in l:gmatch("[%-%d%.]+") do v[#v + 1] = tonumber(q) end
    if #v > 4 then for i = 1, 4 do local e = math.sqrt((v[i * 4 - 2] - truth[v[1]][i][1]) ^ 2 + (v[i * 4 - 1] - truth[v[1]][i][2]) ^ 2); worst = math.max(worst, e); sum = sum + e / 360; if v[i * 4 + 1] > 0 then lost = lost + 1 end end end end
  print(("%s %s: mean %.2f worst %.2f px, lost %d, %d draws"):format(worst < lim and "OK " or "NG ", name, sum, worst, lost, draws)); if worst >= lim then FAILED = true end
end
check("corners forward", truth[0], 0, 1.5)
-- 適用: 動画が 50%・(100,-50) に置かれている時、置いた位置から追従する物が正解の動きと合うか
local function apply(how, x, y, f) base(obj); obj.w, obj.h, obj.x, obj.y, obj.effect_layer, obj.frame = 200, 100, x, y, 2, f; shaders = {}
  host.apply(obj, { dir = dir, lay = 1, no = 1, how = how, pt = 1, pos = true, rot = true, zoom = true, head = false, hide = false }); obj.effect_layer = 1 end
local function scr(p) return 100 + p[1] * .5, -50 + p[2] * .5 end
local function near(a, b, e, n) print((math.abs(a - b) < e and "OK  " or "NG  ") .. n, a, b); if math.abs(a - b) >= e then FAILED = true end end
apply(1, 0, 0, 70); local ex, ey = scr(truth[70][1]); near(obj.ox, ex, 2, "attach x"); near(obj.oy, ey, 2, "attach y")
local m = core.motion(truth[0], truth[70], true, true); local cx, cy = -260, -60; local sx, sy = scr({ cx, cy })
apply(0, sx, sy, 70); ex, ey = scr({ core.map(m, cx, cy) }); near(obj.ox + sx, ex, 2, "follow x"); near(obj.oy + sy, ey, 2, "follow y"); near(obj.rz, m.r, .4, "follow rot"); near(obj.sx, m.s, .01, "follow zoom")
apply(2, 0, 0, 70); local c = shaders[1][2]; ex, ey = scr(truth[70][3]); local w = c[13] * ex + c[14] * ey + c[15]
near((c[5] * ex + c[6] * ey + c[7]) / w, 1, .02, "pin u"); near((c[9] * ex + c[10] * ey + c[11]) / w, 1, .02, "pin v"); near(obj.ox - obj.w / 2, c[1], 1e-6, "pin origin")
P.out = 1; base(obj); obj.w, obj.h, obj.frame = W, H, 70; host.tracker(obj, P); local px, py = core.map({ x = obj.ox, y = obj.oy, r = obj.rz, s = obj.sx }, truth[70][1][1], truth[70][1][2]); 
-- 四角は台形にもゆがむので、正解の点から求めた回転・拡大・移動だけを打ち消した位置と比べる
ex, ey = core.map(core.invert(core.motion(truth[0], truth[70], true, true)), truth[70][1][1], truth[70][1][2]); near(px, ex, 1.5, "stabilize x"); near(py, ey, 1.5, "stabilize y")
-- 複数のトラッカー: まとめて解析できるか。change=途中で点を動かす、same=番号が全部同じ、two=別のオブジェクトにもある
local function many(name, change, same, two, conf, auto)
  P.out, P.mode, P.ref, SLOW, clock, seeks = 0, 1, 0, true, 0, 0
  local draws, got, notes, checked = 0, nil, 0, {}
  local function key_of(i) return global[("trk_0_%d_0_%d"):format(two and i > 2 and 5 or 1, same and 1 or i)] end
  buf.object = 40
  repeat
    draws, got, notes = draws + 1, 0, 0
    for i = 1, 4 do
      local q = truth[0][i]; local Q = {}; for k, v in pairs(P) do Q[k] = v end; Q.no, Q.conf = same and 1 or auto and 0 or i, conf
      -- 間に別の効果が挟まっていても、上から順に 1, 2, 3, 4 になること
      STACK, AT = { "", "他の効果", "トラッカー", "", "トラッカー", "他の効果", "トラッカー", "トラッカー", "" }, ({ 3, 5, 7, 8 })[i]
      track.x1, track.y1 = q[1] + (change and draws > 2 and i == 2 and .01 or 0), q[2]
      base(obj); obj.w, obj.h, obj.frame, obj.effect_id, obj.effect_layer = W, H, 40, i, two and i > 2 and 5 or 1
      shaders = {}; host.tracker(obj, Q); for _, v in ipairs(shaders) do if v[1] == "trk_note" then notes = notes + 1 end end
      if key_of(i) ~= "" then got = got + 1
        if not same then
          local k = key_of(i):match("^%x+")
          local function text(d) local h = io.open(d .. "cache\\" .. k .. ".trk", "rb"); if not h then return "" end; local t = h:read("*a"); h:close(); return t end
          if not checked[k] then                         -- 1 つずつ解析した時と、結果が 1 文字も違わないこと
            checked[k] = true; local keep = global; global = {}; local c, sk = clock, seeks
            package.loaded.trk_host = nil; local alone = require("trk_host"); package.loaded.trk_host = host; Q.dir = dir .. "solo"
            for _ = 1, 60 do base(obj); obj.w, obj.h, obj.frame = W, H, 40; alone.tracker(obj, Q); if text(Q.dir) ~= "" then break end end
            global, clock, seeks = keep, c, sk
            if #text(dir) < 1000 or text(dir) ~= text(Q.dir) then print("NG  1 つずつの時と結果が違う", i); FAILED = true end
          end
        end
      end
    end
    if notes > (two and 2 or 1) then print("NG  知らせが重なる", notes); FAILED = true end
    assert(buf.object == 40, "元のコマへ戻っていない")
  until got == 4 or draws >= 60
  local ok = got == 4 and draws < 30
  print(("%s %s: %d/4 done, %d draws, %.0f s, %d seeks"):format(ok and "OK " or "NG ", name, got, draws, clock, seeks)); if not ok then FAILED = true end
  local h = io.open(dir .. "cache\\pending"); if h then local left = h:read("*a"); h:close(); if #left > 0 and ok then print("NG  途中経過が残った", left); FAILED = true end end
  if auto and ok then                                    -- 適用側の自動: レイヤー 2, 3, 4, 5, 6 → 番号 1, 2, 3, 4, 1
    for l = 2, 6 do
      base(obj); obj.w, obj.h, obj.effect_layer, obj.frame = 200, 100, l, 70
      host.apply(obj, { dir = dir, lay = 1, no = 0, how = 1, pt = 1, pos = true, rot = true, zoom = true, head = false, hide = false })
      local ax, ay = obj.ox, obj.oy; base(obj); obj.w, obj.h, obj.effect_layer, obj.frame = 200, 100, l, 70
      host.apply(obj, { dir = dir, lay = 1, no = (l - 2) % 4 + 1, how = 1, pt = 1, pos = true, rot = true, zoom = true, head = false, hide = false })
      if ax ~= obj.ox or ay ~= obj.oy or ax == 0 then print("NG  適用側の自動", l); FAILED = true end
    end
    print("OK  auto number")
  end
  STACK = nil
  obj.effect_id, obj.effect_layer, P.mode, SLOW, track.x1, track.y1 = nil, 1, 4, false, nil, nil
end
many("4 trackers", false, false, false, 73)
do -- 解析前に、基準と違うコマを見ている時だけ案内を出す
  local r, o, s, f, i = P.run, P.out, P.show, P.ref, P.info; P.run, P.out, P.show, P.info = false, 0, true, false
  local function say(ref, frame) TEXT = nil; P.ref = ref; base(obj); obj.w, obj.h, obj.frame = W, H, frame; host.tracker(obj, P); return TEXT end
  local a, b, c = say(0, 30), say(30, 30), say(30, 0)
  local ok = a and a:find("0 です", 1, true) and a:find("30 に", 1, true) and not b and c and c:find("0 に", 1, true)
  print((ok and "OK " or "NG ") .. " 基準フレームの案内"); if not ok then FAILED = true end
  -- 自動: 点を動かしたコマが基準になり、読み直した後も残ること
  io.open(dir .. "points.txt", "wb"):close()
  local frames, x, y, T, id = {}, track.x1, track.y1, host, obj.effect_id
  obj.effect_id = 900
  local function at(h, frame, dx, run) track.x1, track.y1 = (x or 0) + dx, y or 0; P.ref, P.auto, P.run = 0, true, run or false; base(obj); obj.w, obj.h, obj.frame = W, H, frame; TEXT = nil; h.tracker(obj, P); return P.ref end
  local got = { at(host, 10, 0), at(host, 40, 5), at(host, 41, 6), at(host, 70, 6), at(host, 0, 0), at(host, 3, 6) }   -- 最初 / 動かす / 続けて動かす / 見るだけ / 元に戻す / やり直す
  local want = { 0, 40, 41, 41, 0, 41 }
  package.loaded.trk_host = nil; local h2 = require("trk_host"); obj.effect_id = 901
  got[7] = at(h2, 5, 6); want[7] = 41                    -- 開き直した後
  saving = true; got[8] = at(h2, 9, 20); want[8] = 0; saving = false   -- 書き出し中は覚えない
  ok = true; for k = 1, 8 do if got[k] == (k == 5 and got[k] or want[k]) then else ok = false end end
  print((ok and "OK " or "NG ") .. " 点を置いたコマを基準にする " .. table.concat(got, " ")); if not ok then FAILED = true end
  package.loaded.trk_host = T; track.x1, track.y1, obj.effect_id = x, y, id; io.open(dir .. "points.txt", "wb"):close()
  P.run, P.out, P.show, P.ref, P.info, P.auto = r, o, s, f, i, false
end
many("4 trackers, one moved", true, false, false, 72)
many("4 trackers, same number", false, true, false, 71)
many("2 objects", false, false, true, 70)
many("auto numbers", false, false, false, 69, true)
P.out = 0; SLOW = true; clock, seeks = 0, 0; P.conf = 74; check("heavy video", truth[0], 0, 1.5); print(("%s heavy video: %.0f s, %d seeks"):format(seeks < 30 and "OK " or "NG ", clock, seeks)); if seeks >= 30 then FAILED = true end; SLOW = false; P.conf = 75
saving = true; check("corners from last frame (export)", truth[89], 89, 1.5)
if FAILED then error("NG") end
