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
local letSmallScreen = (...) == "--preview"
local scoreFile = "/home/arcade/snake.record"
local color = {
  black = 0x090F1E, panel = 0x111E35, inner = 0x0C1628, line = 0x283C59,
  sky = 0x69C7FF, white = 0xF1F6FF, muted = 0xAABCD5,
  lime = 0xC6F56D, green = 0x78C957, tail = 0x479C54,
  amber = 0xFFBF66, coral = 0xFF8583,
  tiles = {0x0B1527, 0x0E1B30}, dimTiles = {0x0B1423, 0x0D1728}
}

local gpu = component.gpu
local screenAddress = gpu and gpu.getScreen()
if not screenAddress then
  io.stderr:write("Аркада: подключи экран к видеокарте.\n")
  return
end
local screen = component.proxy(screenAddress)
local screenWidth, screenHeight = screen.getAspectRatio()
local maxWidth, maxHeight = gpu.maxResolution()
local keypads = screen.getKeyboards()
if maxWidth < WIDTH or maxHeight < HEIGHT or gpu.maxDepth() < 8 then
  io.stderr:write("Аркада: нужны экран и видеокарта T3.\n")
  return
end
if not letSmallScreen and (screenWidth ~= 5 or screenHeight ~= 3) then
  io.stderr:write(("Аркада: нужен экран 5x3, сейчас %sx%s. Для пробы используй --preview.\n")
    :format(screenWidth, screenHeight))
  return
end
if #keypads == 0 then
  io.stderr:write("Аркада: подключи клавиатуру к экрану.\n")
  return
end

local keyboards = {}
for _, address in ipairs(keypads) do keyboards[address] = true end
local oldWidth, oldHeight = gpu.getResolution()
local oldDepth = gpu.getDepth()
local oldForeground, oldForegroundPalette = gpu.getForeground()
local oldBackground, oldBackgroundPalette = gpu.getBackground()
local oldBlink = term.getCursorBlink()
local fg, bg
local paletteSlots, previousPalette = {}, {}

-- T3 maps dark RGB shades to a coarse fixed palette unless we select custom slots.
local arcadePalette = {
  color.black, color.panel, color.inner, color.line, color.sky, color.white,
  color.muted, color.lime, color.green, color.tail, color.amber, color.coral,
  color.tiles[1], color.tiles[2], color.dimTiles[1], color.dimTiles[2]
}

local function installPalette()
  for index, rgb in ipairs(arcadePalette) do
    local slot = index - 1
    previousPalette[slot] = gpu.getPaletteColor(slot)
    gpu.setPaletteColor(slot, rgb)
    paletteSlots[rgb] = slot
  end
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

local function drawLibrary()
  chrome("ИГРЫ")
  frame(5, 7, 101, 34, color.inner, color.sky)
  local bands = {0x111F39, 0x142743, 0x193350, 0x1B3B58, 0x142841}
  for index, shade in ipairs(bands) do
    box(6, 8 + (index - 1) * 4, 99, 4, shade)
  end
  for index = 1, 25 do
    local x, y = 8 + (index * 37) % 94, 9 + (index * 13) % 13
    box(x, y, index % 5 == 0 and 2 or 1, 1, index % 3 == 0 and 0x497491 or 0x2B4D69)
  end
  for x = 7, 99, 4 do
    local ridge = 23 - math.floor((x * 7) % 13 / 4)
    box(x, ridge, 4, 29 - ridge, 0x111F33)
  end
  local trail = {
    {16,23},{22,23},{28,23},{34,23},{34,20},{34,17},{40,17},{46,17},
    {52,17},{52,20},{52,23},{58,23},{64,23},{70,23},{70,20},{70,17},{76,17},{82,17}
  }
  for _, point in ipairs(trail) do box(point[1] + 2, point[2] + 1, 6, 3, 0x091625) end
  for index, point in ipairs(trail) do
    box(point[1], point[2], 6, 3, index < 5 and color.tail or index < 14 and color.green or color.lime)
  end
  label(86, 17, "▪", color.black, color.lime)
  box(93, 17, 4, 2, color.amber)
  label(94, 17, "▀", color.white, color.amber)
  box(6, 29, 99, 11, 0x0D192B)
  box(11, 30, 12, 1, color.sky)
  pixelText(11, 32, "ЗМЕЙКА", color.white, 0x0D192B, 2)

  frame(111, 7, 45, 34, color.panel, color.line)
  label(115, 10, "ЗМЕЙКА", color.white, color.panel)
  label(115, 12, "Собирай еду, уворачивайся", color.muted, color.panel)
  label(115, 13, "от стен и собственного хвоста.", color.muted, color.panel)
  box(115, 15, 37, 1, color.line)
  label(115, 17, "РЕКОРД АВТОМАТА", color.muted, color.panel)
  pixelText(115, 19, ("%02d"):format(best), color.lime, color.panel, 2)
  button(115, 34, 37, "ENTER", "ИГРАТЬ", color.sky)
  keycap(5, 45, "Enter", "Начать партию")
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
    local shade = dim and 0x896C4C or color.amber
    local shine = dim and 0xB99D70 or color.white
    label(px, py, " ▀▀ ", shade, empty)
    label(px, py + 1, "▀██▀", shade, empty)
    label(px + 1, py, "▀", shine, empty)
  elseif kind then
    local shade = kind == "hit" and color.coral
      or kind == "head" and (dim and 0x749850 or color.lime)
      or (dim and 0x35583C or color.green)
    local highlight = dim and shade or (kind == "head" and 0xE4FFA0 or 0xABEA76)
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
    label(x, 8, "▀▀", 0x416283, tiles[x == 7 and 1 or 2])
    label(x, 39, "▄▄", 0x416283, tiles[x == 7 and 2 or 1])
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

local function input(code, player, repeated, now)
  if view == "menu" or view == "result" then
    if code == key.enter and not repeated then begin(player, now)
    elseif view == "result" and code == key.q and not repeated then showLibrary() end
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
    if direction and direction[1] * round.dx + direction[2] * round.dy == 0 then
      round.turn = direction
    end
  end
end

local function run()
  gpu.setDepth(8)
  installPalette()
  gpu.setResolution(WIDTH, HEIGHT)
  term.setCursorBlink(false)
  math.randomseed(math.floor(computer.uptime() * 1000))
  drawLibrary()
  while true do
    local now = computer.uptime()
    local timeout = view == "playing" and math.max(0, nextStep - now)
      or view == "paused" and math.min(0.25, math.max(0, pauseUntil - now)) or nil
    local name, address, _, code, username = event.pull(timeout)
    now = computer.uptime()
    if name == "interrupted" then return end
    if (name == "key_down" or name == "key_up") and keyboards[address] and code then
      local player = type(username) == "string" and username or "Игрок"
      local id = address .. ":" .. player .. ":" .. code
      if name == "key_up" then
        held[id] = nil
      else
        local repeated = held[id] and now - held[id] < 0.8
        if code == key.enter or code == key.p or code == key.q then held[id] = now end
        input(code, player, repeated, now)
      end
    end
    now = computer.uptime()
    if view == "playing" then
      if now >= nextStep then step(now) end
      if view == "playing" then drawClock(computer.uptime()) end
    elseif view == "paused" then
      if now >= pauseUntil then showLibrary() else drawPauseTimer(now) end
    end
  end
end

local okay, reason = xpcall(run, debug.traceback)
pcall(saveScore)
pcall(function()
  for slot, rgb in pairs(previousPalette) do gpu.setPaletteColor(slot, rgb) end
  gpu.setDepth(oldDepth)
  gpu.setResolution(oldWidth, oldHeight)
  gpu.setForeground(oldForeground, oldForegroundPalette)
  gpu.setBackground(oldBackground, oldBackgroundPalette)
  term.setCursorBlink(oldBlink)
  term.write("\27[2J\27[H")
end)
if not okay then io.stderr:write("Аркада: " .. tostring(reason) .. "\n") end
