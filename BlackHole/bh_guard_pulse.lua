-- BH Guard | GTNH 2.9.0 | OpenOS, Lua 5.2. No dependencies outside OpenOS.
-- Запуск: bh_guard.lua probe  /  bh_guard.lua setup  /  bh_guard.lua
local argv={...}
local SEED="gregtech:gt.metaitem.01"
local META=32418
local FLUID="molten.spacetime"
local MC="multimachine.blackholecompressor"
local ROOT="/home"
local CFG=ROOT.."/bh_guard.cfg"
local JOURNAL=ROOT.."/bh_guard.journal"
local AGE=84             -- first rising edge is already one stability check
local LOOK=4             -- exact sum of the next four successful drains
local MAXDOSE=1048576    -- explicit operating limit; no unbounded spending
local function int(x,lo,hi) return type(x)=="number" and x==math.floor(x) and x>=lo and x<=hi end
local function unerr(v,why) return assert(v,why) end
local SEC="§"
local PFX="GT5U.infodata.hatch."
local ONLINE=PFX.."crafting_input_me.bus.online"
local OFF=PFX.."crafting_input_me.bus.offline"
local SHOW=PFX.."crafting_input_me.show_pattern."
local HEAD=PFX.."internal_inventory"
local SLOT=HEAD..".slot"
local function positive(s)
  -- Integer groups, comma/decimal, NNBSP/NBSP, decimal SI suffix or exp.
  local t=s:gsub(" ",""):gsub(" ",""):gsub("[ ,%.']","")
  local n,e=t:match("^(%d+)[eE][%+%-]?(%d+)$")
  if n then return n:find("[1-9]")~=nil end
  n=t:match("^(%d+)[kKMGTPE]?$")
  if not n then return nil end
  return n:find("[1-9]")~=nil
end
local function demand(lines)
  if type(lines)~="table" then return nil,"нет строк сенсора" end
  local stage,seen,busy=0,false,false
  for i=1,#lines do
    local l=lines[i]
    if type(l)~="string" then return nil,"не строка сенсора" end
    if l:sub(1,#OFF)==OFF then return nil,"буфер МЭ не в сети" end
    if stage==0 then
      if l==ONLINE then stage=1 end
    elseif stage==1 then
      if l~=SHOW.."enable" and l~=SHOW.."disabled" then return nil,"неизвестный заголовок схем" end
      stage=2
    elseif stage==2 then
      if l~=HEAD then return nil,"нет заголовка содержимого" end
      stage=3
    else
      if l:sub(1,#SLOT)==SLOT and l:find(SEC.."9",#SLOT+1,true) then
        seen=true
      else
        local v=l:match("^.+: "..SEC.."[6b](.-)"..SEC.."r$")
        if not v or not seen then return nil,"неизвестная строка: "..l end
        local yes=positive(v)
        if yes==nil then return nil,"неизвестное число: "..v end
        busy=busy or yes
      end
    end
  end
  if stage~=3 then return nil,"нет структуры Crafting Input Buffer (ME) 2.9.0" end
  return busy
end
-- Inverse mass balance. Each stage contains exactly thirty successful drains;
-- no machine pulse or failed transfer ever advances it.
local function quota(used)
  if not int(used,0,2^48) then return nil,"нарушен баланс жидкости" end
  local dose,left,done=1,used,0
  while left>=30*dose do
    left=left-30*dose;done=done+30
    dose=dose*2
    if dose>MAXDOSE then return nil,"достигнут лимит дозы "..MAXDOSE.." мБ/с" end
  end
  if left%dose~=0 then return nil,"баланс не соответствует полным дозам" end
  local n=left/dose
  local target=math.min(LOOK,30-n)*dose+math.max(0,LOOK-(30-n))*math.min(dose*2,MAXDOSE)
  return dose,target,done+n
end
local function fresh()
  return {phase="locked",note="Запуск: состояние дыры ещё не подтверждено",pulses=0,
    put=0,used=0,level=0,dose=1,target=0,aa=nil,bb=nil,lastRise=-math.huge,
    lastEdge=-math.huge,due=0,lastPaint=-math.huge}
end
local function lock(s,msg)
  s.phase="locked";s.note=msg;s.confirm=nil;s.idle=nil
end
local function label(x) return x==true and "ЕСТЬ" or (x==false and "пусто" or "?") end
local function exactproxy(c,a,t)
  if not a or c.type(a)~=t then error("не найден "..t..": "..tostring(a),0) end
  return assert(c.proxy(a),"компонент без прокси: "..a)
end
local function devices(c,t)
  local a={};for id in c.list(t,true) do a[#a+1]=id end;table.sort(a);return a
end
local function mname(c,id)
  local ok,v=pcall(c.invoke,id,"getName")
  return ok and tostring(v) or "?"
end
local function findMC(c,cfg,reset)
  if cfg.mc and c.type(cfg.mc)=="gt_machine" and mname(c,cfg.mc)==MC then return cfg.mc end
  if not reset then error("контроллер исчез или сменился; перепривяжи через setup",0) end
  local found={}
  for _,id in ipairs(devices(c,"gt_machine")) do
    if mname(c,id)==MC then found[#found+1]=id end
  end
  if #found==1 then return found[1] end
end
local function readCfg()
  local f=assert(io.open(CFG,"r"),"сначала выполни: bh_guard.lua setup")
  local c={};for l in f:lines() do local k,v=l:match("^([%w_]+)=(.+)$");if k then c[k]=tonumber(v) or v end end;f:close()
  for _,k in ipairs({"mc","a","b","rs","item","fluid"}) do assert(type(c[k])=="string","нет адреса "..k) end
  for _,k in ipairs({"rsSide","iSrc","iDst","fSrc","fDst"}) do assert(int(c[k],0,5),"сторона "..k) end
  assert(c.a~=c.b and c.a~=c.mc and c.b~=c.mc,"два разных буфера и контроллер обязательны")
  assert(c.iSrc~=c.iDst and c.fSrc~=c.fDst,"одинаковые стороны")
  if c.fluid==c.item then
    for _,i in ipairs({c.iSrc,c.iDst}) do assert(i~=c.fSrc and i~=c.fDst,"пересечение сторон") end
  end
  assert(c.robot=="off" or type(c.robot)=="string","привязка Weebo")
  return c
end
local function tank(tp,side)
  assert(tp.getTankCount(side)==1,"сторона "..side..": нужен ровно один бак")
  local f=tp.getFluidInTank(side,1)
  assert(type(f)=="table","нет снимка бака на стороне "..side)
  local cap=f.capacity or tp.getTankCapacity(side,1)
  local n=f.amount
  assert(int(n,0,2^48) and int(cap,1,2^48) and n<=cap,"неизвестен уровень/объём бака на стороне "..side)
  if n>0 then assert(f.name==FLUID,"в баке "..side.." не "..FLUID) end
  return n,cap
end
-- ME interface: six stocking tanks; fill returns fluid directly to its ME grid.
-- OC reads tank arrays 1-based but transferFluid(sourceTank) takes a 0-based index.
local function sourceTank(tp,side)
  local count=tp.getTankCount(side)
  if count==1 then local n,cap=tank(tp,side);return n,cap,1,false end
  assert(count==6 and tp.getInventoryName(side)=="tile.fluid_interface",
    "источник "..side..": нужен бак или МЭ жидкостный интерфейс с 6 баками")
  local all=tp.getFluidInTank(side)
  assert(type(all)=="table","нет полного снимка МЭ-интерфейса")
  local sum,cap,first=0,0,nil
  for i=1,6 do
    local f=all[i]
    assert(type(f)=="table" and int(f.amount,0,2^48) and int(f.capacity,1,2^48)
      and f.amount<=f.capacity,"не читается бак МЭ №"..i)
    if f.amount>0 or f.name~=nil then
      assert(f.name==FLUID,"МЭ-интерфейс: посторонняя жидкость в баке №"..i..": "..tostring(f.name))
    end
    if f.amount>0 then first=first or i end
    sum=sum+f.amount;cap=cap+f.capacity
  end
  assert(all[7]==nil,"число баков МЭ изменилось")
  return sum,cap,first,true
end
local function inv(tp,side,find)
  local n=tp.getInventorySize(side)
  assert(int(n,1,256),"сторона "..side..": нужен инвентарь от 1 до 256 слотов")
  local snapshot,base
  if n>9 and tp.getAllStacks then
    local all=assert(tp.getAllStacks(side),"нет снимка инвентаря")
    snapshot=all.getAll();assert(type(snapshot)=="table","снимок не читается")
    base=snapshot[0]~=nil and 0 or 1
  end
  local slot,count=nil,0
  for i=1,n do
    local st,e
    if snapshot then
      st=snapshot[i-1+base];assert(type(st)=="table","неполный снимок слотов")
      if next(st)==nil then st=nil end
    else st,e=tp.getStackInSlot(side,i) end
    assert(not e,"непрочитанный слот "..i..": "..tostring(e))
    if st then
      assert(type(st)=="table" and type(st.name)=="string" and int(st.size,0,2^31),"неизвестный стек")
      if st.size==0 then assert(st.name~=SEED or st.damage~=META,"неоднозначное нулевое семя в слоте") end
      if st.name==SEED then
        assert(int(st.damage,0,65535),"нет метаданных предмета GregTech")
        if st.damage==META then
          count=count+st.size;if not slot then slot=i end
          if find then return slot,count end
        elseif not find and st.damage>=32419 and st.damage<=32421 then error("в шине другой катализатор дыры",0) end
      end
    end
  end
  return slot,count
end
local function readbuf(c,id)
  exactproxy(c,id,"gt_machine")
  local v,e=demand(c.invoke(id,"getSensorInformation"))
  assert(v~=nil,id:sub(1,8)..": "..tostring(e))
  return v
end
local function buildHW(c,cfg)
  local h={}
  function h.rs() local n=exactproxy(c,cfg.rs,"redstone").getInput(cfg.rsSide)
    assert(int(n,0,15),"неизвестный сигнал Utility Hatch");return n end
  function h.buffers() return readbuf(c,cfg.a),readbuf(c,cfg.b) end
  function h.work() local id=findMC(c,cfg,false)
    local n=c.invoke(id,"getWorkMaxProgress");assert(int(n,0,2^31),"нет прогресса контроллера");return n end
  function h.bus() local _,n=inv(exactproxy(c,cfg.item,"transposer"),cfg.iDst,false);return n end
  function h.stock() return inv(exactproxy(c,cfg.item,"transposer"),cfg.iSrc,true) end
  function h.moveSeed(slot)
    return exactproxy(c,cfg.item,"transposer").transferItem(cfg.iSrc,cfg.iDst,1,slot)
  end
  function h.level() return tank(exactproxy(c,cfg.fluid,"transposer"),cfg.fDst) end
  function h.supply() return sourceTank(exactproxy(c,cfg.fluid,"transposer"),cfg.fSrc) end
  function h.rate()
    local x=exactproxy(c,cfg.fluid,"transposer")
    if not x.getFluidTransferRate then return nil end
    local n=x.getFluidTransferRate();assert(int(n,0,2^48),"неизвестна пропускная способность транспозера")
    return n
  end
  function h.fluid(n,back)
    assert(int(n,1,2^31-1),"некорректная доза")
    local tp=exactproxy(c,cfg.fluid,"transposer")
    local stock,_,slot,me=sourceTank(tp,cfg.fSrc)  -- проверка непосредственно перед переносом
    local ok,v
    if back then
      local level=tank(tp,cfg.fDst)
      n=math.min(n,level)
      if n==0 then return 0,"выделенный люк пуст" end
      ok,v=tp.transferFluid(cfg.fDst,cfg.fSrc,n)
    else
      n=math.min(n,stock)
      if n==0 then return 0,"запас пространства-времени иссяк" end
      if me then
        assert(slot and int(slot,1,6),"нет бака пространства-времени")
        ok,v=tp.transferFluid(cfg.fSrc,cfg.fDst,n,slot-1)
      else ok,v=tp.transferFluid(cfg.fSrc,cfg.fDst,n) end
    end
    if type(ok)=="number" and v==nil then v=ok
    elseif ok==false and (v==nil or type(v)=="string" or v==0) then return 0,tostring(v)
    elseif ok~=true then error("неоднозначный transferFluid: "..tostring(ok).."/"..tostring(v),0) end
    assert(int(v,0,n),"неизвестный объём transferFluid");return v
  end
  function h.robot(cmd)
    assert(cfg.robot~="off","Weebo отключён")
    local ok,e=exactproxy(c,cfg.robot,"tunnel").send(cmd);assert(ok==true,"Weebo: "..tostring(e or "неизвестный ответ"))
  end
  function h.gone()
    for _,id in ipairs(devices(c,"gt_machine")) do
      if id==cfg.mc then return false end
      local name=mname(c,id);if name=="?" or name==MC then return false end
    end
    return true
  end
  function h.newMC() return findMC(c,cfg,true) end
  function h.setMC(id) cfg.mc=id end
  function h.robotOn() return cfg.robot~="off" end
  h.cfg=cfg
  return h
end
local function finishWrite(f)
  assert(f:flush())
  local ok,err=f:close()
  assert(ok~=false and err==nil,err or "не удалось закрыть файл")
end
local function writeMark(text)
  local f=assert(io.open(JOURNAL,"a"),"недоступен журнал: "..JOURNAL)
  local line=text:gsub("[\r\n]"," ")
  local ok,err=f:write(line.."\n");assert(ok,err)
  finishWrite(f)
  -- No effect before durable intent. OpenOS/MC cannot promise atomic world saves.
end
local function lastMark()
  local f=io.open(JOURNAL,"r");if not f then return "(нет)" end
  local s;for l in f:lines() do s=l end;f:close();return s or "(пусто)"
end
local function phase(s,p,why,mark)
  mark(p..": "..why);s.phase=p;s.note=why;s.idle=nil
end
local function rise(s,t)
  s.lastRise=t
  if s.phase=="seed_wait" then
    s.first=t;s.pulses=1;s.phase="open";s.note="Получен первый импульс после семени"
  elseif s.phase=="open" then s.pulses=s.pulses+1
  elseif s.phase=="ready" or s.phase=="settle" or s.phase=="reclaim" then
    lock(s,"Обнаружена открытая дыра без ожидаемого открытия")
  end
end
local function confirm(s,h,t,mark)
  assert(s.phase=="locked","C/Y разрешены только при блокировке")
  assert(t-(s.born or t)>=8 and t-s.lastRise>=6 and h.rs()==0,"нужны 8 с после запуска, 6 с без импульсов и нулевой вход")
  assert(h.work()==0 and h.bus()==0,"контроллер занят или в шине есть семя")
  assert(h.level()==0,"очисти выделенный люк пространства-времени")
  h.buffers();assert(h.supply()>=LOOK,"нет начального запаса пространства-времени")
  assert(t-s.lastRise>=6 and h.rs()==0,"появился сигнал дыры")
  s.put,s.used,s.level,s.dose,s.target,s.pulses=0,0,0,1,0,0
  s.drains,s.lastMove,s.stock=0,nil,nil
  s.badSensors=nil;s.dead=nil;s.confirm=nil;s.first=nil;s.seedAt=nil;s.lastRise=-math.huge;s.fault=nil;s.holding=false
  phase(s,"ready","Закрытие подтверждено; ожидаю ингредиенты",mark)
end
local function sendCmd(s,h,t,mark,cmd,p)
  local function now() return s.clock and s.clock() or t end
  local function valid()
    if cmd=="BREAK_CONTROLLER" then
      if h.rs()~=0 then return false end
      local f=s.lastFall
      return s.phase=="open" and f and f>s.lastRise and now()-f<=0.38
    end
    h.buffers()
    if not h.gone() then s.goneAt=nil;s.highAt=nil;return false end
    local level=h.rs()
    local n=now()
    if level~=15 then s.highAt=nil end
    return s.phase=="broken" and n<=s.dead and s.goneAt and n-s.goneAt>=3
      and n-math.max(s.lastRise,s.lastChange or -math.huge)>=3
      and (s.quarantine and level==15 and s.highAt and n-s.highAt>=3
        or not s.quarantine and level==0)
  end
  if not valid() then return end
  local note="намерение "..cmd.."; не повторять автоматически"
  mark(p..": "..note)
  if not valid() then return end
  s.phase=p;s.note=note;s.idle=nil;t=now()
  s.dead=t+10;s.cmd=cmd;s.ack=false
  h.robot(cmd)
end
local function reply(s,msg)
  if (s.phase=="breaking" or s.phase=="placing") and type(msg)=="string" then
    local typ,cmd=msg:match("^([A-Z]+)|([^|]+)")
    if cmd==s.cmd and msg:sub(1,#typ+#cmd+1)==typ.."|"..cmd then
      if typ=="ACK" then s.ack=true
      elseif typ=="ERR" then lock(s,"Ошибка Weebo: "..msg) end
    end
  end
end
local function mass(s,h,t)
  local level,cap=h.level()
  local used=s.put-level
  assert(used>=s.used,"в люк налили извне; расчёт дозы недостоверен")
  local dose,target,count=quota(used);assert(dose,target)
  s.used,s.level,s.dose,s.target,s.drains=used,level,dose,target,count
  assert(cap>=dose,"доза больше вместимости одного люка")
  target=math.min(target,cap)
  if cap<s.target then s.note="Малый люк: запас менее четырёх доз" end
  local lack=target-level
  if lack>0 then
    local stock=h.supply();s.stock=stock
    if stock<lack then s.note="Мало пространства-времени: в источнике "..stock.." мБ" end
    local rate=h.rate and h.rate()
    if rate then assert(rate>=dose,"транспозер медленнее расхода: "..rate.." против "..dose.." мБ/с") end
    local ask=math.min(stock,lack,rate and math.max(1,math.floor(1.5*rate)) or lack)
    if ask>0 then
      local moved,e=h.fluid(ask)
      s.put=s.put+moved;s.lastMove=moved.."/"..ask.." мБ"
      if moved<ask then s.note="Неполная заливка "..moved.."/"..ask.." мБ: "..tostring(e or "повтор по уровню") end
      -- Never credit requested quantity. Re-read next pass: the BHC could drain mid-call.
    end
  end
end
local function step(s,h,t,mark)
  local p=s.phase
  if p=="locked" then return end
  if p=="breaking" or p=="placing" then
    if t>s.dead then lock(s,(p=="breaking" and "BREAK" or "PLACE")..": нет проверенного результата; осмотри Weebo");return end
    if not s.ack then return end
    if p=="breaking" then
      if not h.gone() then return end
      phase(s,"broken","BREAK подтверждён, контроллер физически исчез",mark)
      s.goneAt=t;s.highAt=nil;s.quarantine=nil;s.dead=t+12
    else
      local id=h.newMC();if not id then return end
      h.setMC(id)
      phase(s,"settle","PLACE подтверждён; проверяю новую машину",mark)
      s.placed=t
    end
    return
  elseif p=="broken" then
    if t>s.dead then lock(s,"Не подтверждено исчезновение импульсов после BREAK");return end
    if not h.gone() then s.goneAt=nil;s.highAt=nil;return end
    s.goneAt=s.goneAt or t
    local level=h.rs()
    if level==15 then s.highAt=s.highAt or t else s.highAt=nil end
    if t-s.goneAt>=3 and t-math.max(s.lastRise,s.lastChange or -math.huge)>=3
      and (level==0 or (s.highAt and t-s.highAt>=3)) then
      s.quarantine=(level~=0)
      sendCmd(s,h,t,mark,"PLACE_CONTROLLER","placing")
    end
    return
  elseif p=="settle" then
    if t-s.placed<8 then return end
    if s.quarantine then
      lock(s,"Weebo вернул контроллер, но после BREAK на Utility было 15. Проверь WAILA и линию.");return
    end
    if h.rs()~=0 or t-s.lastRise<6 or h.bus()~=0 or h.work()~=0 then
      lock(s,"После PLACE шина, сигнал или машина не в исходном состоянии");return
    end
    phase(s,"reclaim","Проверена новая машина; возврат собственного остатка",mark)
    return
  elseif p=="reclaim" then
    local n=h.level();local stock,cap,_,me=h.supply()
    assert(n<=s.put-s.used,"лишняя жидкость в люке после сброса")
    assert(h.rs()==0 and t-s.lastRise>=6,"есть сигнал в момент сброса")
    if n>0 then
      -- Свободное место буферных баков ME не является свободным местом сети AE.
      if not me then assert(cap-stock>=n,"нет места вернуть остаток из люка") end
      local moved=h.fluid(n,true);assert(moved>0,"не удалось вернуть остаток")
      s.put=s.put-moved;return
    end
    s.put,s.used,s.level,s.pulses,s.dose,s.target=0,0,0,0,1,0
    s.first=nil;s.seedAt=nil;s.holding=false;s.drains=0;s.lastMove=nil;s.stock=nil
    phase(s,"ready","Сброс Weebo проверен; ожидаю ингредиенты",mark);return
  elseif p=="seed_wait" then
    if t-s.seedAt>12 then lock(s,"Семя было отправлено, но нет импульса. Не повторяю");return end
    return
  end
  -- Refresh sensors even with ready queue all the time. During a known-open cycle
  -- a failed ME buffer stops robot actions, not the independent fluid support.
  local ok,a,b=pcall(h.buffers)
  if ok then s.aa,s.bb=a,b;s.bufErr=nil else s.aa,s.bb,s.bufErr=nil,nil,tostring(a) end
  local wok,w=pcall(h.work);s.work=wok and w or nil
  if p=="ready" then
    if not ok or not wok then lock(s,s.bufErr or tostring(w));return end
    if t-s.lastRise<6 or h.rs()>0 then lock(s,"Сигнал открытой дыры; выдача запрещена");return end
    if not (a or b) or w~=0 then return end
    if h.bus()>0 then lock(s,"Семя уже в шине; не дублирую");return end
    assert(h.level()==0 and h.supply()>=LOOK,"проверь пустой люк и запас пространства-времени")
    local slot=h.stock()
    if not slot then s.note="Нужен обычный Black Hole Seed (32418)";return end
    local a2,b2=h.buffers()
    if not (a2 or b2) or h.work()~=0 or h.bus()~=0 then return end
    if s.phase~="ready" or h.rs()>0 or t-s.lastRise<6 then lock(s,"Состояние изменилось перед выдачей");return end
    phase(s,"seed_wait","SEED_INTENT: одна попытка выдачи; до сверки не повторять",mark)
    s.seedAt=t
    if h.rs()~=0 or s.phase~="seed_wait" then lock(s,"Дыра открылась до выдачи; проверь шину");return end
    local freshSlot=h.stock()
    if not freshSlot or freshSlot~=slot then lock(s,"Изменился исходный слот семени");return end
    if s.phase~="seed_wait" or h.rs()~=0 then lock(s,"Обнаружен сигнал перед переносом; проверь шину");return end
    local moved=h.moveSeed(slot);assert(moved==1,"transferItem вернул "..tostring(moved).."; проверь шину")
    mark("SEED_SENT 1");s.note="Одно семя передано, ожидаю импульс Utility Hatch";return
  end
  assert(p=="open","неизвестная фаза "..tostring(p))
  local age=math.max(s.pulses,t-s.seedAt+1)
  local gap=t-s.lastRise
  if not s.holding and age>=AGE then s.holding=true;s.note="Удержание по фактическому уровню люка" end
  if s.holding then mass(s,h,t) else
    assert(h.level()==0,"в выделенном люке посторонняя жидкость: нарушен учёт")
  end
  if not ok or not wok then
    s.badSensors=s.badSensors or t
    if t-s.badSensors>12 then lock(s,"12 с нет данных МЭ/контроллера. Проверь машину; заливка остановлена");return end
  else s.badSensors=nil end
  if gap>12 then lock(s,"12 с без импульсов: автоматика остановлена. Проверь дыру по WAILA");return end
  if gap>3 then s.note="Нет свежих импульсов: семя и Weebo заблокированы; контроль люка сохранён" end
  if not ok or not wok or w~=0 or a or b or gap>2 then s.idle=nil else s.idle=s.idle or t end
  if s.holding and s.idle and t-s.idle>=5 then
    if not h.robotOn() then lock(s,"Буферы пусты, 5 с простоя. Заливка остановлена. Закрой дыру вручную");return end
    local a2,b2=h.buffers()
    if not a2 and not b2 and h.work()==0 and t-s.lastRise<=2 and s.phase=="open" then
      sendCmd(s,h,t,mark,"BREAK_CONTROLLER","breaking")
    end
  end
end
local function probe(c)
  print("Инвентаризация: только чтение; адреса не привязываются автоматически.")
  for _,id in ipairs(devices(c,"gt_machine")) do
    local name=mname(c,id);print("gt_machine "..id.."  "..name)
    local ok,lines=pcall(c.invoke,id,"getSensorInformation")
    if ok and type(lines)=="table" then
      local v,e=demand(lines);print("  Детектор МЭ: "..(v~=nil and label(v) or tostring(e)))
      if v~=nil or name:lower():find("craft") then
        for i=1,math.min(#lines,18) do print("  "..tostring(lines[i])) end
      end
    end
  end
  for _,id in ipairs(devices(c,"transposer")) do
    print("transposer "..id)
    local x=c.proxy(id)
    for side=0,5 do
      local _,n=pcall(x.getInventorySize,side);local _,k=pcall(x.getTankCount,side)
      if type(n)=="number" and n>0 or type(k)=="number" and k>0 then
        local _,nm=pcall(x.getInventoryName,side)
        local _,f=pcall(x.getFluidInTank,side,1)
        print(string.format("  %d: слоты=%s (%s), баков=%s, жидкость=%s",side,tostring(n or "-"),
          tostring(nm or "-"),tostring(k or "-"),type(f)=="table" and tostring(f.name or "(пусто)") or "-"))
        if k==6 then
          local good,all=pcall(x.getFluidInTank,side)
          if good and type(all)=="table" then
            for i=1,6 do local b=all[i]
              print("    бак "..i..": "..(type(b)=="table" and
                (tostring(b.name or "(пусто)").." "..tostring(b.amount).."/"..tostring(b.capacity).." мБ") or "?"))
            end
          else print("    нет полного снимка 6 баков") end
        end
      end
    end
  end
  for _,kind in ipairs({"redstone","tunnel"}) do
    for _,id in ipairs(devices(c,kind)) do print(kind.." "..id) end
  end
end
local function discover(c)
  local function unique(a,what)
    assert(#a==1,what..": найдено "..#a..". Выбери вручную через setup.")
    return a[1]
  end
  local mc,buf={},{}
  for _,id in ipairs(devices(c,"gt_machine")) do
    local name=mname(c,id)
    if name==MC then mc[#mc+1]=id
    elseif name=="hatch.crafting_input.me" then buf[#buf+1]=id end
  end
  assert(#buf==2,"Нужны ровно 2 входных МЭ-буфера. Найдено "..#buf..". Используй setup.")
  readbuf(c,buf[1]);readbuf(c,buf[2])
  local rs=devices(c,"redstone")
  local old="48d6c948-e3a0-4db2-b9dd-4a59ad676eb7"
  local rid
  for _,id in ipairs(rs) do if id==old then rid=id end end
  local cfg={mc=unique(mc,"Контроллер BHC"),a=buf[1],b=buf[2],
    rs=rid or unique(rs,"Redstone I/O"),rsSide=4}
  local ipairsFound,fpairsFound={},{}
  local function get(f,...)
    local ok,v=pcall(f,...)
    return ok and v or nil,ok
  end
  for _,id in ipairs(devices(c,"transposer")) do
    local tp=c.proxy(id);local is,it,fs,ft={},{},{},{}
    for side=0,5 do
      local name=get(tp.getInventoryName,side)
      local slots=get(tp.getInventorySize,side)
      local count,read=get(tp.getTankCount,side)
      if int(slots,1,256) and read and (count==nil or count==0) then
        if name=="tile.babyChest" or name=="tile.chest" then
          local slot=get(inv,tp,side,true);if slot then is[#is+1]=side end
        elseif name=="gt.blockmachines" then it[#it+1]=side end
      end
      if count==6 and name=="tile.fluid_interface" or count==1 and name~="gt.blockmachines" then
        local n=get(sourceTank,tp,side);if n and n>=LOOK then fs[#fs+1]=side end
      elseif count==1 and name=="gt.blockmachines" then
        local n=get(tank,tp,side);if n~=nil then ft[#ft+1]=side end
      end
    end
    for _,a in ipairs(is) do for _,b in ipairs(it) do
      if a~=b then ipairsFound[#ipairsFound+1]={id,a,b} end
    end end
    for _,a in ipairs(fs) do for _,b in ipairs(ft) do
      if a~=b then fpairsFound[#fpairsFound+1]={id,a,b} end
    end end
  end
  local i=unique(ipairsFound,"Пара сундук с семенами -> шина")
  local f=unique(fpairsFound,"Пара пространство-время -> люк")
  assert(i[1]~=f[1],"Совмещённый транспозер: используй setup")
  cfg.item,cfg.iSrc,cfg.iDst=table.unpack(i);cfg.fluid,cfg.fSrc,cfg.fDst=table.unpack(f)
  local tunnels=devices(c,"tunnel")
  assert(#tunnels<=1,"Несколько туннелей: используй setup")
  cfg.robot=tunnels[1] or "off"
  return cfg
end
local function setup(c,automatic)
  print("Во время настройки только чтение. Никаких переносов и команд Weebo.")
  local function choose(prompt,kind,optional)
    local ids=devices(c,kind)
    print(prompt)
    if optional then print("  0. Выключен (без автоматики сброса)") end
    for i,id in ipairs(ids) do print("  "..i..". "..id..(kind=="gt_machine" and "  "..mname(c,id) or "")) end
    assert(#ids>0 or optional,"нет компонентов "..kind)
    io.write("Номер: ");local n=tonumber(io.read())
    if optional and n==0 then return "off" end;return assert(ids[n],"номер не найден")
  end
  local function side(prompt,default)
    io.write(prompt..(default and " ["..default.."]" or "")..": ")
    local v=io.read();local n=v=="" and default or tonumber(v)
    assert(int(n,0,5),"сторона должна быть от 0 до 5");return n
  end
  local cfg
  if automatic then cfg=discover(c)
  else
  cfg={}
  cfg.mc=choose("Контроллер чёрной дыры","gt_machine");assert(mname(c,cfg.mc)==MC,"не контроллер BHC")
  cfg.a=choose("Первый буфер создания МЭ","gt_machine");cfg.b=choose("Второй буфер создания МЭ","gt_machine")
  assert(cfg.a~=cfg.b,"выбран один и тот же буфер")
  readbuf(c,cfg.a);readbuf(c,cfg.b)
  cfg.rs=choose("Redstone I/O от импульсного Utility Hatch","redstone")
  cfg.rsSide=side("Сторона Redstone I/O; в старой схеме 4",4)
  cfg.item=choose("Предметный транспозер у семян и шины","transposer")
  cfg.iSrc=side("Сторона запаса семян");cfg.iDst=side("Сторона обычной входной шины")
  cfg.fluid=choose("Жидкостный транспозер для пространства-времени","transposer")
  cfg.fSrc=side("Сторона бака-источника",0);cfg.fDst=side("Сторона выделенного люка",4)
  assert(cfg.iSrc~=cfg.iDst and cfg.fSrc~=cfg.fDst,"стороны источника и назначения совпали")
  if cfg.item==cfg.fluid then
    for _,n in ipairs({cfg.iSrc,cfg.iDst}) do assert(n~=cfg.fSrc and n~=cfg.fDst,"роли используют одну сторону") end
  end
  cfg.robot=choose("Парный туннель к проверенному Weebo (0 для отключения)","tunnel",true)
  end
  if cfg.robot~="off" then
    local k=0
    for _,id in ipairs(devices(c,"gt_machine")) do if mname(c,id)==MC then k=k+1 end end
    assert(k==1,"для сброса Weebo нужен только один BHC в этой сети OC")
  end
  local hw=buildHW(c,cfg);hw.work();hw.rs();hw.bus()
  assert(hw.stock(),"положи хотя бы одно обычное семя в источник и повтори setup")
  hw.level();assert(hw.supply()>=LOOK,"положи пространство-время в бак-источник")
  print("Семя 32418 найдено; баки (вкл. МЭ-интерфейс) и два МЭ-буфера читаются. Проверь стороны.")
  if automatic then
    print("BHC: "..cfg.mc)
    print("Буферы: "..cfg.a.." + "..cfg.b)
    print("Семена: "..cfg.item.." "..cfg.iSrc.." -> "..cfg.iDst)
    print("Жидкость: "..cfg.fluid.." "..cfg.fSrc.." -> "..cfg.fDst)
    print("Redstone: "..cfg.rs.." сторона "..cfg.rsSide.." (Utility в режиме Pulse)")
    print("Weebo: "..cfg.robot)
    print("Проверь: шина обычная предметная, люк только для пространства-времени, сигнал от этой машины.")
    if cfg.robot~="off" then print("SAVE также подтверждает, что Weebo возвращает свежий контроллер без NBT дыры.") end
    print("Не уверен? Выйди или используй setup, чтобы выбрать вручную.")
  elseif cfg.robot~="off" then
    print("Weebo должен ломать и возвращать ТОЛЬКО этот контроллер пустым, без NBT дыры.")
    io.write("Подтверждаешь проверку робота вручную? Введи WEEBO: ");assert(io.read()=="WEEBO","привязка отменена")
  end
  io.write("Сохранить привязку? Введи SAVE: ");assert(io.read()=="SAVE","привязка отменена")
  local fs=require("filesystem");local temp=CFG..".new"
  local f=assert(io.open(temp,"w"))
  for _,k in ipairs({"mc","a","b","rs","rsSide","item","iSrc","iDst","fluid","fSrc","fDst","robot"}) do
    assert(f:write(k.."="..cfg[k].."\n"))
  end
  finishWrite(f)
  if fs.exists(CFG) then
    local bak=CFG..".previous";if fs.exists(bak) then assert(fs.remove(bak)) end
    assert(fs.rename(CFG,bak))
  end
  assert(fs.rename(temp,CFG));print("Сохранено. Старт: bh_guard.lua")
end
local names={locked="БЛОКИРОВКА",ready="ГОТОВ",seed_wait="СЕМЯ ПЕРЕДАНО?",open="ДЫРА ОТКРЫТА",
 breaking="ОЖИДАНИЕ BREAK",broken="КОНТРОЛЛЕР СНЯТ",placing="ОЖИДАНИЕ PLACE",
 settle="ПРОВЕРКА ПОСЛЕ PLACE",reclaim="ВОЗВРАТ ОСТАТКА"}
local function monitor(term,un,s,t)
  local w,h=term.getViewport()
  assert(int(w,1,10000) and int(h,1,10000),"нужен активный экран OpenOS")
  local lines={"ЧЁРНАЯ ДЫРА   |   BH Guard 2.9   |   "..(names[s.phase] or "?"),
    "МЭ-1: "..label(s.aa).."    МЭ-2: "..label(s.bb).."    Рецепт: "..(s.work==nil and "?" or (s.work>0 and "идёт" or "простой")),
    "Utility: "..(s.rsLevel==nil and "?" or s.rsLevel).."   Импульсы: "..s.pulses.."   Семя: "..(s.seedAt and "попытка была" or "не выдавалось"),
    string.format("Люк: %d мБ   Ушло в машину: %d мБ",s.level,s.used),
    string.format("Следующая доза: %d мБ   Запас-цель: %d мБ",s.dose,s.target),
    "Передано/запрошено: "..(s.lastMove or "—").."   Успешные списания: "..(s.drains or 0),
    "Стабильность: "..(s.phase=="open" and t-s.lastRise<=2 and
      ("~"..math.max(0,math.min(100,100-s.pulses+(s.drains or 0))).."% по импульсам; точно: WAILA") or "смотри WAILA (Utility не измеряет %)"),
    "Удержание: "..(s.phase=="open" and s.holding and "включено" or (s.phase=="locked" and "остановлено" or "ожидание")).."   Порог: "..AGE.." циклов (~16%)",
    "Состояние: "..tostring(s.note)}
  if s.bufErr then lines[#lines+1]="МЭ: "..s.bufErr end
  if s.bootMark then lines[#lines+1]="До запуска: "..s.bootMark end
  if s.confirm and t<=s.confirm then
    lines[#lines+1]="WAILA: закрыта? Шина пуста? Только ты управляешь?"
    lines[#lines+1]="Y = подтверждаю закрытие и включаю автоматику"
  else lines[#lines+1]="C = подтвердить закрытую дыру | P = стоп | Q = выход" end
  -- Screen slices by Unicode characters, not UTF-8 bytes. No scrolling logs.
  local vis={}
  for _,line in ipairs(lines) do
    line=line:gsub("§.","")
    while un.len(line)>w do vis[#vis+1]=un.sub(line,1,w);line=un.sub(line,w+1) end
    vis[#vis+1]=line
  end
  for i=1,math.min(#vis,h) do
    if not s.prev or s.prev[i]~=vis[i] then term.setCursor(1,i);term.clearLine();term.write(vis[i],false) end
  end
  for i=#vis+1,math.min(s.rows or 0,h) do term.setCursor(1,i);term.clearLine() end
  s.rows=#vis;s.prev=vis
end
local function main()
  local c=require("component")
  if argv[1]=="probe" then return probe(c) end
  if argv[1]=="auto" then return setup(c,true) end
  if argv[1]=="setup" then return setup(c) end
  assert(not argv[1] or argv[1]=="run","Аргументы: auto, setup, probe или run")
  local cfg=readCfg();local h=buildHW(c,cfg)
  local computer=require("computer");local event=require("event");local term=require("term");local un=require("unicode")
  local s=fresh();s.clock=computer.uptime;s.born=computer.uptime();s.bootMark=lastMark()
  local function onRs(_,a,side,old,new)
    if a==cfg.rs and side==cfg.rsSide and type(new)=="number" then
      s.rsLevel=new
      if old~=new then s.lastChange=computer.uptime();if new~=15 then s.highAt=nil end end
      if old==15 and new==0 then s.lastFall=s.lastChange end
      if old==0 and new>0 then rise(s,computer.uptime()) end
    end
  end
  local function onMsg(_,localAddress,_,port,_,msg)
    if localAddress==cfg.robot and port==0 then reply(s,msg) end
  end
  local singleton="__bh_guard_singleton"
  assert(not package.loaded[singleton],"монитор уже работает");package.loaded[singleton]=true
  local ok,err=xpcall(function()
    event.listen("redstone_changed",onRs);event.listen("modem_message",onMsg)
    term.clear()
    local nextStep=0
    while true do
      local t=computer.uptime()
      if t>=nextStep then
        local good,why=pcall(function()
          s.rsLevel=h.rs()
          if s.phase=="locked" then
            local b,x,y=pcall(h.buffers);s.aa=nil;s.bb=nil;s.bufErr=nil;if b then s.aa,s.bb=x,y else s.bufErr=tostring(x) end
            local wk,ww=pcall(h.work);s.work=wk and ww or nil
            local l,n=pcall(h.level);if l then s.level=n end
          else step(s,h,t,writeMark) end
        end)
        if not good then lock(s,"СТОП: "..tostring(why)) end
        nextStep=computer.uptime()+0.20
      end
      t=computer.uptime()
      if t-s.lastPaint>=0.65 then monitor(term,un,s,t);s.lastPaint=t end
      local ev,_,ch=event.pull(math.max(0,math.min(0.20,nextStep-computer.uptime())))
      if ev=="interrupted" then break end
      if ev=="key_down" and type(ch)=="number" and ch>=0 and ch<128 then
        local key=string.char(ch):lower()
        if key=="q" then break
        elseif key=="p" then lock(s,"Остановлено вручную; заливка и Weebo не работают")
        elseif key=="c" and s.phase=="locked" then s.confirm=computer.uptime()+12
        elseif key=="y" and s.phase=="locked" and s.confirm and computer.uptime()<=s.confirm then
          s.confirm=nil;local yes,why=pcall(confirm,s,h,computer.uptime(),writeMark)
          if not yes then lock(s,tostring(why)) end
        end
        s.lastPaint=-math.huge
      end
    end
  end,function(e)return tostring(e) end)
  event.ignore("redstone_changed",onRs);event.ignore("modem_message",onMsg)
  package.loaded[singleton]=nil;term.clear();if not ok then error(err,0) end
  print("Монитор остановлен. Удержание не работает. Перед новым запуском нужна сверка.")
end
if argv[1]=="--unit" then return {fresh=fresh,step=step,confirm=confirm,rise=rise,reply=reply,lock=lock,
  quota=quota,demand=demand,buildHW=buildHW,ui=monitor} end
main()
