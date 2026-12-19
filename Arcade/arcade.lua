local component = require("component")
local computer = require("computer")
local event = require("event")
local filesystem = require("filesystem")
local keyboard = require("keyboard")
local term = require("term")
local unicode = require("unicode")

local WIDTH, HEIGHT = 160, 46
local COLUMNS, ROWS = 24, 16
local PAUSE_LIMIT = 45
local scoreFile = "/home/arcade/snake.record"
local color = {
  black = 0x090F1E, panel = 0x111E35, inner = 0x0C1628, line = 0x283C59,
  sky = 0x69C7FF, white = 0xF1F6FF, muted = 0xAABCD5,
  lime = 0xC6F56D, green = 0x78C957, tail = 0x479C54,
  amber = 0xFFBF66, coral = 0xFF8583,
  tiles = {0x0B1527, 0x0E1B30}, dimTiles = {0x0B1423, 0x0D1728}
}

local preview, secondaryAddress = false, nil
for _, arg in ipairs({...}) do
  if arg == "--preview" then preview = true
  elseif arg:match("^%-%-secondary=.+$") then secondaryAddress = arg:sub(13)
  else io.stderr:write("Аркада: параметры: [--preview] [--secondary=адрес]\n"); return end
end
local gpu = component.gpu
local primary = gpu and gpu.getScreen()
if not primary then io.stderr:write("Аркада: подключи экран к видеокарте.\n"); return end

local display = {snap = {}, keyboards = {}, precise = {}, selected = nil}
local fg, bg
local paletteSlots = {}
local arcadePalette = {
  color.black, color.panel, color.inner, color.line, color.sky, color.white,
  color.muted, color.lime, color.green, color.tail, color.amber, color.coral,
  color.tiles[1], color.tiles[2], color.dimTiles[1], color.dimTiles[2]
}
for i, rgb in ipairs(arcadePalette) do paletteSlots[rgb] = i - 1 end

function display.bind(address)
  if display.selected == address and gpu.getScreen() == address then return end
  -- A failed bind can leave the other player's screen bound. Never draw there.
  display.selected, fg, bg = nil, nil, nil
  local ok, reason = gpu.bind(address, false)
  assert(ok, tostring(reason or "Экран отключён"))
  display.selected = address
end

function display.inspect(address, isMain)
  assert(address and (isMain or address ~= primary), "Нужны два разных экрана")
  local s = assert(component.proxy(address), "Экран не найден")
  assert(s.type == "screen" or component.type(address) == "screen", "Это не экран")
  local w, h = s.getAspectRatio()
  assert(preview or (w == 5 and h == 3), "Нужен экран 5x3 (или --preview)")
  local ks = s.getKeyboards()
  assert(#ks > 0, "Подключи клавиатуру к экрану")
  if not isMain then
    assert(#ks == 1 and display.mainKeyCount == 1, "Нужна одна клавиатура на сторону")
    display.secondaryKey = ks[1]
    for _, k in ipairs(ks) do assert(not display.keyboards[k], "У экранов общая клавиатура") end
  end
  display.bind(address)
  local mw, mh = gpu.maxResolution()
  assert(mw >= WIDTH and mh >= HEIGHT and gpu.maxDepth() >= 8, "Нужны экран и видеокарта T3")
  if isMain then
    display.mainKeyCount, display.keyboards = #ks, {}
    for _, k in ipairs(ks) do display.keyboards[k] = true end
  end
  display.precise[address] = s.isPrecise and s.isPrecise() or false
end

function display.install(address)
  local s = display.snap[address]
  if s and s.installed then return end
  display.bind(address)
  if not s then
    s = {palette = {}}
    s.w, s.h = gpu.getResolution()
    if gpu.getViewport then s.vw, s.vh = gpu.getViewport() end
    s.depth = gpu.getDepth()
    s.fg, s.fgp = gpu.getForeground()
    s.bg, s.bgp = gpu.getBackground()
    if s.depth > 1 then
      for i = 0, 15 do s.palette[i] = gpu.getPaletteColor(i) end
    end
    display.snap[address] = s
  end
  gpu.setDepth(8)
  gpu.setResolution(WIDTH, HEIGHT)
  if gpu.setViewport then gpu.setViewport(WIDTH, HEIGHT) end
  local w, h = gpu.getResolution()
  assert(w == WIDTH and h == HEIGHT and gpu.getDepth() == 8, "Не удалось включить 160x46, T3")
  for i, rgb in ipairs(arcadePalette) do gpu.setPaletteColor(i - 1, rgb) end
  s.installed = true
  fg, bg = nil, nil
end

function display.restore(address)
  local s = display.snap[address]
  if not s then return end
  s.installed = false
  -- Keep the original snapshot if the component is temporarily unreachable.
  -- Reconnection or shutdown can then retry without capturing the game palette.
  if not pcall(display.bind, address) then return end
  local restored = true
  local function attempt(f,...)
    local ok, value, reason = pcall(f,...)
    if not ok or (value == nil and reason) then restored = false end
  end
  -- Clear private fleet information even when the previous resolution was identical.
  attempt(gpu.setBackground, 0x000000); attempt(gpu.fill, 1, 1, WIDTH, HEIGHT, " ")
  attempt(gpu.setDepth, s.depth)
  attempt(gpu.setResolution, s.w, s.h)
  if s.vw then attempt(gpu.setViewport, s.vw, s.vh) end
  for i, rgb in pairs(s.palette) do attempt(gpu.setPaletteColor, i, rgb) end
  attempt(gpu.setForeground, s.fg, s.fgp); attempt(gpu.setBackground, s.bg, s.bgp)
  if restored then display.snap[address] = nil end
  display.precise[address] = nil
  fg, bg = nil, nil
end

local function readable(reason)
  return (tostring(reason):match(":%d+: (.*)") or tostring(reason)):match("^[^\n]*")
end

function display.discover()
  local candidate, count = nil, 0
  for addr in component.list("screen", true) do
    if addr ~= primary and (not secondaryAddress or addr == secondaryAddress) then
      count, candidate = count + 1, addr
    end
  end
  if count == 0 then
    display.reason = secondaryAddress and "Указанный второй экран не найден" or "Подключи второй экран с клавиатурой"
  elseif count > 1 then
    display.reason = "Несколько экранов: укажи --secondary"
  else
    local ok, reason = pcall(function() display.inspect(candidate, false); display.install(candidate) end)
    if ok then display.secondary, display.reason = candidate, nil
    else display.restore(candidate); display.reason = readable(reason) end
  end
  display.bind(primary)
end

local function ink(foreground, background)
  if bg ~= background then
    local slot = paletteSlots[background]
    gpu.setBackground(slot or background, slot ~= nil)
    bg = background
  end
  if foreground and fg ~= foreground then
    local slot = paletteSlots[foreground]
    gpu.setForeground(slot or foreground, slot ~= nil)
    fg = foreground
  end
end

local function box(x, y, width, height, fill)
  ink(nil, fill)
  gpu.fill(x, y, width, height, " ")
end

local function label(x, y, value, foreground, background)
  ink(foreground or color.white, background or color.black)
  gpu.set(x, y, value)
end

local function frame(x, y, width, height, fill, border)
  box(x, y, width, height, border)
  box(x + 1, y + 1, width - 2, height - 2, fill)
end

local glyphs = {
  ["З"]="11110/00001/00001/01110/00001/00001/11110",
  ["М"]="10001/11011/10101/10101/10001/10001/10001",
  ["Е"]="11111/10000/10000/11110/10000/10000/11111",
  ["Й"]="01010/00100/10001/10011/10101/11001/10001",
  ["К"]="10001/10010/10100/11000/10100/10010/10001",
  ["А"]="01110/10001/10001/11111/10001/10001/10001",
  ["П"]="11111/10001/10001/10001/10001/10001/10001",
  ["У"]="10001/10001/10001/01111/00001/00010/11100",
  ["Н"]="10001/10001/10001/11111/10001/10001/10001",
  ["О"]="01110/10001/10001/10001/10001/10001/01110",
  ["Ц"]="10010/10010/10010/10010/10010/11111/00001",
  ["Р"]="11110/10001/10001/11110/10000/10000/10000",
  ["Т"]="11111/00100/00100/00100/00100/00100/00100",
  ["И"]="10001/10001/10011/10101/11001/10001/10001",
  [" "]="00000/00000/00000/00000/00000/00000/00000",
  ["0"]="01110/10001/10001/10101/10001/10001/01110",
  ["1"]="00100/01100/00100/00100/00100/00100/01110",
  ["2"]="01110/10001/00001/00010/00100/01000/11111",
  ["3"]="11110/00001/00001/01110/00001/00001/11110",
  ["4"]="00010/00110/01010/10010/11111/00010/00010",
  ["5"]="11111/10000/10000/11110/00001/00001/11110",
  ["6"]="01110/10000/10000/11110/10001/10001/01110",
  ["7"]="11111/00001/00010/00100/01000/01000/01000",
  ["8"]="01110/10001/10001/01110/10001/10001/01110",
  ["9"]="01110/10001/10001/01111/00001/00001/01110"
}
local halves = {["00"]=" ", ["10"]="▀", ["01"]="▄", ["11"]="█"}
local compactGlyphs = {
  ["К"]="1001/1010/1100/1000/1100/1010/1001",
  ["Т"]="1111/0100/0100/0100/0100/0100/0100",
  ["И"]="1001/1001/1011/1001/1101/1001/1001"
}

local function pixelText(x, y, value, foreground, background, scale)
  local rows = {"", "", "", "", "", "", ""}
  for index = 1, unicode.len(value) do
    local letter = unicode.sub(value, index, index)
    local compact = scale == 0 and compactGlyphs[letter]
    local row = 1
    for bits in (compact or glyphs[letter]):gmatch("[01]+") do
      if scale == 0 and not compact then bits = bits:sub(1, 2) .. bits:sub(4, 5) end
      rows[row] = rows[row] .. bits .. "0"
      row = row + 1
    end
  end
  if scale == 2 then
    for row, bits in ipairs(rows) do
      local pixels = bits:gsub("0", "  "):gsub("1", "██")
      label(x, y + row - 1, pixels, foreground, background)
    end
  else
    for row = 1, 7, 2 do
      local pixels = {}
      local bottom = rows[row + 1] or string.rep("0", #rows[row])
      for column = 1, #bottom do
        pixels[column] = halves[rows[row]:sub(column, column) .. bottom:sub(column, column)]
      end
      label(x, y + math.floor(row / 2), table.concat(pixels), foreground, background)
    end
  end
end

local function keycap(x, y, key, title)
  label(x, y, " " .. key .. " ", color.sky, color.panel)
  label(x + unicode.len(key) + 4, y, title, color.muted)
end

local function button(x, y, width, key, title, fill)
  box(x, y, width, 4, fill)
  label(x + 2, y + 1, " " .. key .. " ", color.white, color.black)
  label(x + #key + 6, y + 1, title, color.black, fill)
end

local function readScore(path)
  local file = io.open(path, "r")
  if not file then return 0 end
  local value = tonumber(file:read(16))
  file:close()
  return value and value >= 0 and value <= COLUMNS * ROWS - 4 and math.floor(value) or 0
end

local best = math.max(readScore(scoreFile), readScore(scoreFile .. ".tmp"))
local savedBest = readScore(scoreFile)
local saveFailed = false
local function saveScore()
  if best <= savedBest then return end
  filesystem.makeDirectory(filesystem.path(scoreFile))
  local temporary = scoreFile .. ".tmp"
  if readScore(temporary) ~= best then
    local file = io.open(temporary, "w")
    if not file then saveFailed = true; return end
    local flushed = file:write(tostring(best), "\n") and file:flush()
    local _, closeError = file:close()
    if not flushed or closeError then saveFailed = true; return end
  end
  if readScore(temporary) == best then
    if filesystem.exists(scoreFile) then filesystem.remove(scoreFile) end
    if filesystem.rename(temporary, scoreFile) then
      savedBest, saveFailed = best, false
      return
    end
  end
  saveFailed = true
end

local view, round = "menu", nil
local nextStep, pauseUntil = math.huge, math.huge
local lastSecond = -1

local function chrome(title, status)
  box(1, 1, WIDTH, HEIGHT, color.black)
  box(5, 2, 2, 2, color.sky)
  label(9, 2, title)
  if status then label(155 - unicode.len(status), 2, status, color.muted) end
  box(5, 5, 151, 1, color.panel)
  box(5, 5, 19, 1, color.line)
  box(5, 43, 151, 1, color.panel)
end

local selected, menuHint = 1, nil
local cards = {{x=5, y=8, w=74, h=29}, {x=82, y=8, w=74, h=29}}
local function inside(x, y, r)
  return x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h
end

local function drawLibrary()
  display.bind(primary)
  chrome("АРКАДА   /   БИБЛИОТЕКА", "ВЫБОР ИГРЫ")
  for i, card in ipairs(cards) do
    local x = card.x
    local accent = i == 1 and color.lime or color.sky
    frame(x, card.y, card.w, card.h, color.panel, selected == i and accent or color.line)
    box(x+1, 9, 72, 17, color.inner)
    if i == 1 then
      for n = 0, 12 do box(x+6+(n*17)%63, 11+(n*5)%12, 1, 1, color.line) end
      box(x+9, 20, 19, 2, color.tail); box(x+25, 16, 4, 6, color.green)
      box(x+25, 15, 20, 2, color.green); box(x+42, 15, 4, 5, color.lime)
      box(x+42, 18, 12, 2, color.lime); label(x+52,18,"▪",color.black,color.lime)
      label(x+60,18,"▄▀",color.amber,color.inner)
    else
      label(x+8,12,"·            ·                  ·",color.muted,color.inner)
      box(x+52,12,8,2,color.amber); box(x+20,16,6,2,color.line)
      box(x+30,14,2,5,color.muted); box(x+32,15,7,1,color.sky)
      box(x+22,18,22,2,color.muted); box(x+14,20,36,1,color.sky)
      box(x+16,21,32,1,color.sky); box(x+19,22,26,1,color.line)
      label(x+8,24,"~      ~~       ~       ~~       ~       ~~       ~",color.sky,color.inner)
    end
    label(x+4, 28, i == 1 and "01  /  ЗМЕЙКА" or "02  /  МОРСКОЙ БОЙ", color.white, color.panel)
    label(x+4, 30, i == 1 and "Собирай еду и не задевай хвост." or "Два капитана. Два экрана. Один флот на каждого.", color.muted, color.panel)
    if i == 1 then
      pixelText(x+50,28,("%02d"):format(best),color.lime,color.panel,1)
      label(x+50,33,"РЕКОРД",color.muted,color.panel)
    end
    label(x+4, 33, i == 1 and "1 ИГРОК   /   24×16"
      or display.secondary and "2 ИГРОКА   /   ЭКРАНЫ ГОТОВЫ" or unicode.sub(display.reason or "Нет второго экрана",1,63),
      i == 2 and not display.secondary and color.amber or accent, color.panel)
  end
  label(6,39,menuHint or (selected == 1 and "ЗМЕЙКА  /  Стрелки или WASD во время игры."
    or "МОРСКОЙ БОЙ  /  После запуска управление только мышью."), color.muted)
  keycap(5,45,"← →","Выбор"); keycap(37,45,"Enter / ЛКМ","Открыть"); if menuHint then keycap(87,45,"Q","Назад") end
end

local function waiting()
  chrome("АРКАДА   /   ВТОРОЙ ЭКРАН", "ОЖИДАНИЕ")
  frame(30,14,100,18,color.panel,color.line)
  label(37,20,"МОРСКОЙ БОЙ",color.sky,color.panel)
  label(37,24,"Выбери «Морской бой» в библиотеке на первом экране.",color.white,color.panel)
end

-- Bound calls can fail on a disappearing wall. Do not retry its draw on another screen.
local function onSecond(draw)
  local addr = display.secondary
  if not addr then return false end
  local ok, reason = pcall(function() display.bind(addr); draw() end)
  if not ok then
    display.selected = nil
    display.restore(addr)
    display.secondary, display.reason = nil, "Второй экран недоступен: " .. readable(reason)
  end
  display.bind(primary)
  return ok
end

local function cellId(x, y)
  return (y - 1) * COLUMNS + x
end

local function placeFood()
  local free = COLUMNS * ROWS - #round.body
  if free == 0 then round.food = nil; return end
  local index = math.random(free)
  for y = 1, ROWS do
    for x = 1, COLUMNS do
      if not round.occupied[cellId(x, y)] then
        index = index - 1
        if index == 0 then round.food = {x = x, y = y}; return end
      end
    end
  end
end

local function cell(x, y, kind, dim)
  local px, py = 7 + (x - 1) * 4, 8 + (y - 1) * 2
  local tiles = dim and color.dimTiles or color.tiles
  local empty = tiles[(x + y) % 2 + 1]
  if kind == "food" then
    local shade = dim and color.muted or color.amber
    local shine = dim and color.muted or color.white
    label(px, py, " ▀▀ ", shade, empty)
    label(px, py + 1, "▀██▀", shade, empty)
    label(px + 1, py, "▀", shine, empty)
  elseif kind then
    local shade = kind == "hit" and color.coral
      or kind == "head" and (dim and color.tail or color.lime)
      or (dim and color.line or color.green)
    local highlight = dim and shade or (kind == "head" and color.white or color.lime)
    box(px, py, 4, 2, shade)
    label(px, py, "▀▀▀▀", highlight, shade)
    if kind == "head" or kind == "hit" then
      local horizontal = round.dx ~= 0
      local eyeX = horizontal and (round.dx > 0 and px + 3 or px) or px + 1
      local eyeY = round.dy > 0 and py + 1 or py
      if horizontal then
        label(eyeX, py, "▄", color.black, shade)
        label(eyeX, py + 1, "▀", color.black, shade)
      else
        label(eyeX, eyeY, round.dy > 0 and "▄▄" or "▀▀", color.black, shade)
      end
    end
  else
    box(px, py, 4, 2, empty)
  end
end

local function elapsed(now)
  return round.played + (view == "playing" and now - round.resumed or 0)
end

local function drawClock(now)
  local seconds = math.floor(elapsed(now))
  if seconds ~= lastSecond then
    label(127, 36, ("%02d:%02d"):format(math.floor(seconds / 60), seconds % 60), color.white, color.panel)
    lastSecond = seconds
  end
end

local function drawScores()
  box(114, 11, 38, 7, color.panel)
  pixelText(114, 11, ("%02d"):format(round.score), color.white, color.panel, 2)
  box(114, 23, 38, 7, color.panel)
  pixelText(114, 23, ("%02d"):format(best), color.lime, color.panel, 2)
end

local function drawPauseTimer(now)
  local seconds = math.max(0, math.ceil(pauseUntil - now))
  if seconds ~= round.pauseSeconds then
    label(28, 24, ("Автомат освободится через %02d с"):format(seconds), color.muted, color.panel)
    round.pauseSeconds = seconds
  end
end

local function drawRound(now)
  local dim = view ~= "playing"
  chrome("ЗМЕЙКА", view == "playing" and "ПАРТИЯ ИДЁТ"
    or view == "paused" and "ПАРТИЯ НА ПАУЗЕ" or "ПАРТИЯ ЗАВЕРШЕНА")
  frame(6, 7, 98, 34, color.inner, color.line)
  local tiles = dim and color.dimTiles or color.tiles
  for y = 1, ROWS do
    local pair = y % 2 == 1 and "    ████" or "████    "
    local strip = string.rep(pair, COLUMNS / 2)
    label(7, 6 + y * 2, strip, tiles[2], tiles[1])
    label(7, 7 + y * 2, strip, tiles[2], tiles[1])
  end
  for _, x in ipairs({7, 101}) do
    label(x, 8, "▀▀", color.line, tiles[x == 7 and 1 or 2])
    label(x, 39, "▄▄", color.line, tiles[x == 7 and 2 or 1])
  end
  if round.food then cell(round.food.x, round.food.y, "food", dim) end
  for index = #round.body, 1, -1 do
    local point = round.body[index]
    cell(point.x, point.y, index == 1 and (round.crashed and "hit" or "head") or "body", dim)
  end
  if round.wall then
    local head = round.body[1]
    if round.wall.x < 1 or round.wall.x > COLUMNS then
      box(round.wall.x < 1 and 6 or 103, 8 + (head.y - 1) * 2, 1, 2, color.coral)
    else
      box(7 + (head.x - 1) * 4, round.wall.y < 1 and 7 or 40, 4, 1, color.coral)
    end
  end
  frame(110, 7, 46, 34, color.panel, color.line)
  label(114, 9, "СЧЁТ", color.muted, color.panel)
  box(114, 19, 38, 1, color.line)
  label(114, 21, "РЕКОРД", color.muted, color.panel)
  box(114, 31, 38, 1, color.line)
  label(114, 33, "ИГРОК", color.muted, color.panel)
  label(127, 33, unicode.sub(round.owner, 1, 24), color.white, color.panel)
  label(114, 36, "ВРЕМЯ", color.muted, color.panel)
  drawScores()
  lastSecond = -1
  drawClock(now)

  if not dim then
    keycap(5, 45, "↑↓←→ / WASD", "Ход")
    keycap(47, 45, "P", "Пауза")
    keycap(70, 45, "Q", "В меню")
    return
  end
  local paused = view == "paused"
  box(26, 17, 64, 18, color.black)
  frame(24, 15, 64, 18, color.panel, paused and color.sky or color.amber)
  pixelText(27, 17, paused and "ПАУЗА" or "КОНЕЦ ПАРТИИ", color.white, color.panel, paused and 2 or 0)
  if paused then
    round.pauseSeconds = nil
    drawPauseTimer(now)
  else
    label(28, 23, round.reason, color.muted, color.panel)
    if round.score > round.previousBest then
      label(28, 25, "НОВЫЙ РЕКОРД", color.lime, color.panel)
      label(46, 25, ("+%d к прошлому рекорду"):format(round.score - round.previousBest), color.muted, color.panel)
    end
    if saveFailed then label(28, 26, "Не удалось записать рекорд", color.coral, color.panel) end
  end
  button(28, 27, 32, paused and "P" or "ENTER", paused and "ПРОДОЛЖИТЬ" or "ЕЩЁ РАЗ", paused and color.sky or color.lime)
  label(65, 28, "Q  В МЕНЮ", color.muted, color.panel)
  keycap(5, 45, paused and "P" or "Enter", paused and "Продолжить" or "Ещё раз")
  keycap(47, 45, "Q", "В меню")
end

local function interval()
  return math.max(0.15, 0.25 - round.score * 0.008)
end

local function begin(owner, now)
  round = {
    owner = owner, body = {}, occupied = {}, dx = 1, dy = 0, score = 0,
    previousBest = best, played = 0, resumed = now
  }
  for x = 9, 6, -1 do
    round.body[#round.body + 1] = {x = x, y = 9}
    round.occupied[cellId(x, 9)] = true
  end
  placeFood()
  view = "playing"
  drawRound(now)
  round.resumed = computer.uptime()
  nextStep = round.resumed + 0.65
end

local function showLibrary()
  saveScore()
  view, round = "menu", nil
  onSecond(waiting)
  drawLibrary()
end

local function finish(now, reason, crashed)
  round.played = elapsed(now)
  round.reason, round.crashed = reason, crashed
  view = "result"
  saveScore()
  drawRound(now)
end

local function step(now)
  if round.turn then
    round.dx, round.dy = round.turn[1], round.turn[2]
    round.turn = nil
  end
  local head, tail = round.body[1], round.body[#round.body]
  local x, y = head.x + round.dx, head.y + round.dy
  if x < 1 or x > COLUMNS or y < 1 or y > ROWS then
    round.wall = {x = x, y = y}
    finish(now, "Столкновение со стеной", true)
    return
  end
  local eat = round.food.x == x and round.food.y == y
  if round.occupied[cellId(x, y)] and (eat or tail.x ~= x or tail.y ~= y) then
    finish(now, "Столкновение с хвостом", true)
    return
  end
  if not eat then
    round.body[#round.body] = nil
    round.occupied[cellId(tail.x, tail.y)] = nil
    cell(tail.x, tail.y)
  end
  table.insert(round.body, 1, {x = x, y = y})
  round.occupied[cellId(x, y)] = true
  cell(head.x, head.y, "body")
  cell(x, y, "head")
  if eat then
    round.score = round.score + 1
    best = math.max(best, round.score)
    placeFood()
    if not round.food then
      finish(now, "Поле заполнено!", false)
      return
    end
    cell(round.food.x, round.food.y, "food")
    drawScores()
  end
  nextStep = computer.uptime() + interval()
end

local key = keyboard.keys
local up, down, left, right = {0, -1}, {0, 1}, {-1, 0}, {1, 0}
local directions = {
  [key.up] = up, [key.w] = up, [key.down] = down, [key.s] = down,
  [key.left] = left, [key.a] = left, [key.right] = right, [key.d] = right
}
local held = {}

-- Battleship: a board stores only its owner's ships and the shots received.
-- The target renderer reads a ship only after a hit; empty water and intact ships
-- are indistinguishable on the opponent's display.
local sea = {idle = 300}
do
  local fleet = {4,3,3,2,2,2,1,1,1,1}
  local letters = {"А","Б","В","Г","Д","Е","Ж","З","И","К"}
  local boards = {{x=9,y=12,w=60,h=20}, {x=87,y=12,w=60,h=20}}
  local buttons = {
    first={x=7,y=37,w=24,h=3}, place={x=34,y=37,w=24,h=3},
    undo={x=61,y=37,w=24,h=3}, clear={x=88,y=37,w=24,h=3},
    auto={x=115,y=37,w=18,h=3}, ready={x=136,y=37,w=18,h=3},
    exit={x=130,y=43,w=25,h=3}
  }
  local function id(x,y) return (y-1)*10+x end
  local function coord(p) return p and (letters[p.x] .. p.y) or "—" end
  local function inGrid(x,y) return x>=1 and x<=10 and y>=1 and y<=10 end
  local function clicked(x,y,g)
    if inside(x,y,g) then return {x=1+math.floor((x-g.x)/6), y=1+math.floor((y-g.y)/2)} end
  end
  local function board()
    return {ships={}, cells={}, shots={}, left=0}
  end
  local function seat(name)
    return {name=name, field=board(), vertical=false, msg=nil}
  end
  local function reset(names)
    sea.seats = {seat(names and names[1]), seat(names and names[2])}
    sea.cache = {{}, {}}
    sea.phase, sea.turn, sea.winner = names and "setup" or "join", nil, nil
    sea.deadline = computer.uptime() + sea.idle
  end
  local function fits(b,x,y,n,v)
    if not n or not inGrid(x,y) or not inGrid(x+(v and 0 or n-1),y+(v and n-1 or 0)) then return false end
    for j=0,n-1 do
      local cx, cy = x+(v and 0 or j), y+(v and j or 0)
      for yy=math.max(1,cy-1),math.min(10,cy+1) do
        for xx=math.max(1,cx-1),math.min(10,cx+1) do
          if b.cells[id(xx,yy)] then return false end
        end
      end
    end
    return true
  end
  local function place(b,x,y,v)
    local n = fleet[#b.ships+1]
    if not fits(b,x,y,n,v) then return false end
    local ship = {parts={}, hits=0}
    for j=0,n-1 do
      local k = id(x+(v and 0 or j),y+(v and j or 0))
      b.cells[k], ship.parts[#ship.parts+1] = ship, k
    end
    b.ships[#b.ships+1], b.left = ship, b.left+n
    return true
  end
  local function undo(b)
    local ship = table.remove(b.ships)
    if ship then
      for _,k in ipairs(ship.parts) do b.cells[k]=nil end
      b.left=b.left-#ship.parts
    end
  end
  local function randomFleet()
    for attempt=1,8 do
      local b=board()
      for _=1,#fleet do
        for try=1,70 do
          if place(b,math.random(10),math.random(10),math.random(2)==1) then break end
        end
      end
      if #b.ships==#fleet then return b end
    end
    -- Bounded fallback. Never leave the player with an incomplete fleet.
    local b=board()
    for _,p in ipairs({{1,1},{6,1},{1,3},{5,3},{8,3},{1,5},{10,1},{4,5},{6,5},{8,5}}) do
      assert(place(b,p[1],p[2],false))
    end
    return b
  end
  local function controls(i)
    local s, other = sea.seats[i], sea.seats[3-i]
    local a = {}
    local function add(k,txt,enabled) a[k] = {txt, enabled~=false} end
    add("exit","В БИБЛИОТЕКУ",s.name~=nil or not other.name)
    if sea.phase=="join" then
      add("first",s.name and "МЕСТО ЗАНЯТО" or "ЗАНЯТЬ МЕСТО",not s.name)
    elseif sea.phase=="setup" then
      local editing = not s.ready
      add("first",s.vertical and "ПОВОРОТ: ВЕРТ." or "ПОВОРОТ: ГОР.",editing and #s.field.ships<#fleet)
      add("place","ПОСТАВИТЬ",editing and s.pick~=nil and #s.field.ships<#fleet)
      add("undo","ОТМЕНИТЬ",editing and #s.field.ships>0)
      add("clear","ОЧИСТИТЬ",editing and #s.field.ships>0)
      add("auto","АВТО",editing)
      add("ready",s.ready and "ИЗМЕНИТЬ" or "ГОТОВ",#s.field.ships==#fleet)
    elseif sea.phase=="armed" then add("first","НАЧАТЬ БОЙ")
    elseif sea.phase=="battle" then
      add("first","ОГОНЬ: " .. coord(s.aim),sea.turn==i and s.aim~=nil)
    elseif sea.phase=="result" then add("first",s.again and "ВЫ ГОТОВЫ" or "РЕВАНШ",not s.again) end
    return a
  end
  local function status(i)
    local s, o = sea.seats[i], sea.seats[3-i]
    if sea.phase=="join" then return s.name and "ОЖИДАНИЕ ВТОРОГО КАПИТАНА" or "СВОБОДНОЕ МЕСТО" end
    if sea.phase=="setup" then
      return s.ready and "ФЛОТ ГОТОВ  /  ОЖИДАНИЕ" or
        ("РАССТАНОВКА  /  КОРАБЛИ: %d ИЗ 10"):format(#s.field.ships)
    end
    if sea.phase=="armed" then return "ОБА ФЛОТА ГОТОВЫ" end
    if sea.phase=="result" then return sea.winner==i and "ПОБЕДА" or "ПОРАЖЕНИЕ" end
    return sea.turn==i and "ВАШ ХОД" or "ХОД СОПЕРНИКА"
  end
  local function help(i)
    local s = sea.seats[i]
    if s.msg then return s.msg end
    if sea.phase=="join" then return "Нажми «Занять место» на своём экране. Нужны два разных игрока." end
    if sea.phase=="setup" then
      local n=fleet[#s.field.ships+1]
      return s.ready and "Твой флот готов. Соперник заканчивает расстановку."
        or (n and ("Следующий корабль: %d пал.  /  ЛКМ на своём поле: примерить."):format(n)
        or "Все корабли на поле. Нажми «Готов».")
    end
    if sea.phase=="armed" then return "Всё готово. Нажми «Начать бой»." end
    if sea.phase=="result" then return "Все палубы поражены. Для реванша нужны оба капитана." end
    return sea.turn==i and "Выбери клетку на поле справа и подтверди кнопкой «Огонь»." or "Ожидай выстрела соперника."
  end
  local marks = {
    water={"  ·  │",color.muted,color.inner}, ship={"  ■  │",color.lime,color.inner},
    miss={"  o  │",color.sky,color.inner}, hit={"  ×  │",color.coral,color.inner},
    sunk={"  #  │",color.black,color.coral}, preview={"  +  │",color.black,color.lime},
    invalid={"  !  │",color.black,color.amber}, target={" [○] │",color.white,color.line}
  }
  local function line(x,y,w,txt,fgc,bgc)
    -- Clear the complete field, including any previous longer text.
    txt=unicode.sub(txt,1,w)
    label(x,y,txt .. string.rep(" ",math.max(0,w-unicode.len(txt))),fgc,bgc)
  end
  local function scaffold(i)
    chrome("МОРСКОЙ БОЙ   /   КАПИТАН 0"..i)
    for n,g in ipairs(boards) do
      frame(g.x-4,7,70,26,color.inner,color.line)
      label(g.x,8,n==1 and "СВОЙ ФЛОТ" or "МОИ ВЫСТРЕЛЫ",color.sky,color.inner)
      local heads={}
      for k=1,10 do heads[k]="  "..letters[k].."   " end
      label(g.x,10,table.concat(heads),color.muted,color.inner)
      for y=1,10 do
        local py=g.y+2*(y-1)
        label(g.x-3,py,("%2d"):format(y),color.muted,color.inner)
        label(g.x,py,string.rep(marks.water[1],10),color.muted,color.inner)
        label(g.x,py+1,string.rep("     │",10),color.line,color.inner)
      end
    end
    label(6,41,"■ корабль    + примерка    ! нельзя    o мимо    × попадание    # потоплен",color.muted)
    label(6,44,"ЛКМ  /  Бездействие 5 минут: возврат в библиотеку.",color.muted)
  end
  local function render(i)
    local c, s, o = sea.cache[i], sea.seats[i], sea.seats[3-i]
    if not c.init then scaffold(i); c.init=true end
    local function cached(k,val,write)
      if c[k]~=val then write(); c[k]=val end
    end
    local st = status(i)
    cached("status",st,function() line(8,4,87,st,color.white,color.black) end)
    local names = (s.name or "МЕСТО "..i) .. "   /   " .. (o.name or "НЕТ СОПЕРНИКА")
    cached("names",names,function() line(95,4,61,names,color.muted,color.black) end)
    local info=help(i)
    cached("info",info,function() line(6,34,148,info,color.white,color.black) end)
    local ps={}
    if sea.phase=="setup" and not s.ready and s.pick then
      local n=fleet[#s.field.ships+1]
      if n then
        local k=fits(s.field,s.pick.x,s.pick.y,n,s.vertical) and "preview" or "invalid"
        for j=0,n-1 do
          local x,y=s.pick.x+(s.vertical and 0 or j),s.pick.y+(s.vertical and j or 0)
          if inGrid(x,y) then ps[id(x,y)]=k end
        end
      end
    end
    for side,g in ipairs(boards) do
      local own=side==1
      local b=own and s.field or o.field
      for y=1,10 do for x=1,10 do
        local k=id(x,y)
        local m="water"
        if b.shots[k] then
          local ship=b.cells[k]
          m=not ship and "miss" or (ship.hits==#ship.parts and "sunk" or "hit")
        elseif own then
          m=ps[k] or (b.cells[k] and "ship" or "water")
        elseif sea.phase=="battle" and s.aim and x==s.aim.x and y==s.aim.y then m="target" end
        local slot=(side-1)*100+k
        if (c[slot] or "water")~=m then
          local v=marks[m]
          label(g.x+(x-1)*6,g.y+(y-1)*2,v[1],v[2],v[3])
          c[slot]=m
        end
      end end
    end
    local actions=controls(i)
    for k,r in pairs(buttons) do
      local a=actions[k]
      local tag=a and (a[1] .. (a[2] and "1" or "0")) or ""
      cached(k,tag,function()
        local bgc=a and (a[2] and (k=="exit" and color.panel or color.sky) or color.inner) or color.black
        box(r.x,r.y,r.w,r.h,bgc)
        if a then label(r.x+1,r.y+1,a[1],a[2] and (k=="exit" and color.white or color.black) or color.muted,bgc) end
      end)
    end
  end
  local function draw()
    display.bind(primary)
    render(1)
    if not onSecond(function() render(2) end) then
      menuHint = "Матч закрыт: второй экран недоступен."
      sea.seats,sea.cache=nil,nil
      showLibrary()
    end
  end
  function sea.open()
    reset()
    view="sea"
    draw()
  end
  function sea.close(reason)
    sea.seats,sea.cache=nil,nil
    menuHint=reason
    showLibrary()
  end
  local function fire(i)
    local s, o = sea.seats[i], sea.seats[3-i]
    if sea.turn~=i or not s.aim then return false end
    local k=id(s.aim.x,s.aim.y)
    if o.field.shots[k] then return false end
    local at=coord(s.aim)
    s.aim=nil
    o.field.shots[k]=true
    local ship=o.field.cells[k]
    local result
    if ship then
      ship.hits, o.field.left=ship.hits+1,o.field.left-1
      result=ship.hits==#ship.parts and "потоплен" or "попадание"
    else
      result="мимо"; sea.turn=3-i
    end
    s.msg="Твой выстрел: "..at.." / "..result.."."
    o.msg="Выстрел соперника: "..at.." / "..result.."."
    if o.field.left==0 then
      sea.phase,sea.winner="result",i
      s.msg="Победа! Последний корабль потоплен: "..at.."."
      o.msg="Поражение. Последний корабль потоплен: "..at.."."
    end
    return true
  end
  function sea.touch(address,x,y,name)
    local i=address==primary and 1 or address==display.secondary and 2 or nil
    if not i or not name then return end
    local s,o=sea.seats[i],sea.seats[3-i]
    if s.name and name~=s.name then return end
    local k
    for action,r in pairs(buttons) do if inside(x,y,r) then k=action; break end end
    local action=k and controls(i)[k]
    if k and (not action or not action[2]) then return end
    if k=="exit" then
      sea.close("Матч закрыт. Можно выбрать другую игру."); return
    elseif sea.phase=="join" and k=="first" then
      if o.name==name then return end
      s.name=name
      if o.name then sea.phase="setup" end
    elseif not s.name then return
    elseif sea.phase=="setup" then
      if k=="ready" then s.ready=not s.ready; s.pick=nil
      elseif s.ready then return
      elseif k=="first" then s.vertical=not s.vertical
      elseif k=="place" then
        if not place(s.field,s.pick.x,s.pick.y,s.vertical) then
          s.msg="Нельзя поставить: проверь край поля и зазор вокруг других кораблей."
          draw(); return
        end
        s.pick=nil
      elseif k=="undo" then undo(s.field); s.pick=nil
      elseif k=="clear" then s.field=board(); s.pick=nil
      elseif k=="auto" then s.field=randomFleet(); s.pick=nil
      else
        local p=clicked(x,y,boards[1])
        if not p or #s.field.ships>=#fleet then return end
        s.pick=p
      end
      s.msg=nil
      if s.ready and o.ready then sea.phase="armed" end
    elseif sea.phase=="armed" and k=="first" then
      sea.phase,sea.turn="battle",1
      s.msg,o.msg=nil,nil
    elseif sea.phase=="battle" and sea.turn==i then
      if k=="first" then if not fire(i) then return end
      else
        local p=clicked(x,y,boards[2])
        if not p then return end
        if o.field.shots[id(p.x,p.y)] then
          s.aim=nil; s.msg="По этой клетке уже стреляли."
        else s.aim=p; s.msg="Цель: "..coord(p)..". Подтверди выстрел." end
      end
    elseif sea.phase=="result" and k=="first" then
      s.again=true
      if o.again then reset({sea.seats[1].name,sea.seats[2].name}) end
    else return end
    sea.deadline=computer.uptime()+sea.idle
    draw()
  end
end

local function launch(player,now)
  menuHint=nil
  if selected==1 then begin(player,now)
  elseif display.secondary then sea.open()
  else menuHint="Морской бой недоступен. "..unicode.sub(display.reason or "Нет второго экрана",1,95); drawLibrary() end
end

local function input(code, player, repeated, now)
  if view=="sea" then return end
  if view=="menu" then
    if code==key.enter and not repeated then launch(player,now)
    elseif code==key.left or code==key.a or code==key.right or code==key.d then
      local dest=(code==key.left or code==key.a) and 1 or 2
      if dest~=selected or menuHint then selected,menuHint=dest,nil; drawLibrary() end
    elseif code==key.q and not repeated then selected,menuHint=1,nil; drawLibrary() end
    return
  elseif view=="result" then
    if code==key.enter and not repeated then begin(player,now)
    elseif code==key.q and not repeated then showLibrary() end
    return
  end
  if player ~= round.owner then return end
  if code == key.q and not repeated then
    showLibrary()
  elseif code == key.p and not repeated then
    if view == "playing" then
      round.played = elapsed(now)
      view, pauseUntil = "paused", now + PAUSE_LIMIT
      drawRound(now)
    else
      view, round.resumed = "playing", now
      drawRound(now)
      round.resumed = computer.uptime()
      nextStep = round.resumed + interval()
    end
  elseif view == "playing" and not round.turn then
    local direction = directions[code]
    if direction and direction[1] * round.dx + direction[2] * round.dy == 0 then round.turn = direction end
  end
end

local function touch(address,x,y,button,player,now)
  if button~=0 or type(x)~="number" or type(y)~="number" or (address~=primary and address~=display.secondary) then return end
  if display.precise[address] then x,y=math.floor(x)+1, math.floor(y)+1 end
  if x~=math.floor(x) or y~=math.floor(y) or x<1 or y<1 or x>WIDTH or y>HEIGHT then return end
  if type(player)~="string" or player=="" then player=nil end
  if view=="menu" and address==primary then
    for i,r in ipairs(cards) do
      if inside(x,y,r) then selected=i; launch(player or "Игрок",now); return end
    end
  elseif view=="sea" then sea.touch(address,x,y,player) end
end

local function topology(removed,address,kind)
  if kind~="screen" and kind~="keyboard" then return end
  if removed and address==primary then error("Основной экран отключён",0) end
  local lost=removed and (address==display.secondary or address==display.secondaryKey)
  if lost or not display.secondary or (kind=="keyboard" and removed and display.keyboards[address]) then
    local before=display.secondary
    if before then display.restore(before) end
    display.secondary,display.secondaryKey=nil,nil
    display.selected=nil
    display.inspect(primary,true)
    display.discover()
    if view=="sea" and (lost or before~=display.secondary) then
      sea.close("Состав экранов изменился. Матч закрыт.")
    else
      onSecond(waiting)
      if view=="menu" then drawLibrary() end
    end
  end
end

local oldBlink, oldBuffer, cursorX, cursorY
local function run()
  if term.getCursor then cursorX,cursorY=term.getCursor() end
  oldBlink=term.getCursorBlink()
  term.setCursorBlink(false)
  if gpu.getActiveBuffer and gpu.setActiveBuffer then
    oldBuffer=gpu.getActiveBuffer()
    if oldBuffer~=0 then gpu.setActiveBuffer(0) end
  end
  display.inspect(primary,true)
  display.install(primary)
  display.discover()
  math.randomseed(math.floor(computer.uptime()*1000))
  onSecond(waiting)
  drawLibrary()
  while true do
    local now=computer.uptime()
    local timeout=view=="playing" and math.max(0,nextStep-now)
      or view=="paused" and math.min(0.25,math.max(0,pauseUntil-now))
      or view=="sea" and math.max(0,sea.deadline-now) or nil
    local name,address,a,b,c,d=event.pull(timeout)
    now=computer.uptime()
    if name=="interrupted" then return end
    if name=="component_added" or name=="component_removed" then
      topology(name=="component_removed",address,a)
    elseif view=="sea" and now>=sea.deadline then
      sea.close("Матч закрыт после 5 минут бездействия.")
    elseif name=="touch" then touch(address,a,b,c,d,now)
    elseif (name=="key_down" or name=="key_up") and display.keyboards[address] and b then
      local player=type(c)=="string" and c~="" and c or "Игрок"
      local id=address..":"..player..":"..b
      if name=="key_up" then held[id]=nil
      else
        local repeated=held[id] and now-held[id]<0.8
        if b==key.enter or b==key.p or b==key.q then held[id]=now end
        input(b,player,repeated,now)
      end
    end
    now=computer.uptime()
    if view=="playing" then
      if now>=nextStep then step(now) end
      if view=="playing" then drawClock(computer.uptime()) end
    elseif view=="paused" then
      if now>=pauseUntil then showLibrary() else drawPauseTimer(now) end
    end
  end
end

local okay, reason=xpcall(run,debug.traceback)
pcall(saveScore)
-- Restore each reachable display independently; a dead wall cannot prevent the
-- console, selected buffer, cursor or the remaining wall from being restored.
for addr in pairs(display.snap) do if addr~=primary then display.restore(addr) end end
display.restore(primary)
display.selected=nil
pcall(display.bind,primary)
if oldBuffer~=nil and gpu.setActiveBuffer then pcall(gpu.setActiveBuffer,oldBuffer) end
if oldBlink~=nil then pcall(term.setCursorBlink,oldBlink) end
if cursorX then pcall(term.setCursor,cursorX,cursorY) end
if not okay then io.stderr:write("Аркада: "..tostring(reason).."\n") end
