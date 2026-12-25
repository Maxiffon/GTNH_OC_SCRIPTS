-- BH Guard Cycle Recover | GTNH 2.9.0 | OpenOS, Lua 5.2; separate from the original.
-- Запуск: lua /home/bh_guard_cycle_recover.lua ; конфигурация прежняя.
local argv={...}
local SEED="gregtech:gt.metaitem.01"
local META=32418
local FLUID="molten.spacetime"
local MC="multimachine.blackholecompressor"
local ROOT="/home"
local CFG=ROOT.."/bh_guard.cfg"
local JOURNAL=ROOT.."/bh_guard_cycle_recover.journal"
local CYCLE,ENDCOUNT,BUDGET=420,420,491490 -- max game seconds, backup drain count, soft mB budget
local AGE=84             -- first rising edge is already one stability check
local LOOK=4             -- exact sum of the next four successful drains
local MAXDOSE=1048576    -- explicit operating limit; no unbounded spending
local BREAK_WAIT,ARM_TTL,EDGE_SAMPLE,EDGE_FRESH,EDGE_POLL=12,2,0.15,0.38,0.05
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
    if dose>MAXDOSE then return nil,"аварийный предел "..MAXDOSE.." мБ/с превышен; возможна потеря текущего рецепта" end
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
  if s.phase=="placing" then s.awaitReplacement=true end
  s.phase="locked";s.note=msg;s.confirm=nil;s.idle=nil
  s.breakArmedAt=nil;s.breakHigh=nil
  if s.block then local ok,err=pcall(s.block);if not ok then s.note=s.note.."; прямая команда СТОП недоступна: "..tostring(err) end end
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
  if not reset then
    if cfg.mc and c.type(cfg.mc)=="gt_machine" and mname(c,cfg.mc)==MC then return cfg.mc end
    error("контроллер исчез или сменился; нужна сверка",0)
  end
  local found={}
  for _,id in ipairs(devices(c,"gt_machine")) do
    local name=mname(c,id)
    if name=="?" then return nil end
    if name==MC then found[#found+1]=id end
  end
  if #found==1 then return found[1] end
end
local function readCfg()
  local f=assert(io.open(CFG,"r"),"без основной конфигурации /home/bh_guard.cfg. Сначала настрой прежний BH Guard")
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
-- Read the separate sidecar only. No edits to the old bindings or robot program.
local function validateCycle(cfg)
  assert(cfg.robot~="off","для сброса нужен подключённый Weebo")
  return cfg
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
  local now=require("computer").uptime
  local wanted,requestID,requestAt,requestOK=nil,nil,-math.huge,false
  local function boundMC()
    if cfg.mc and c.type(cfg.mc)=="gt_machine" and mname(c,cfg.mc)==MC then return cfg.mc end
  end
  function h.rs() local n=exactproxy(c,cfg.rs,"redstone").getInput(cfg.rsSide)
    assert(int(n,0,15),"неизвестный сигнал Utility Hatch");return n end
  function h.buffers() return readbuf(c,cfg.a),readbuf(c,cfg.b) end
  function h.work() local id=findMC(c,cfg,false)
    local n=c.invoke(id,"getWorkMaxProgress");assert(int(n,0,2^31),"нет прогресса контроллера");return n end
  function h.progress()
    local n=c.invoke(findMC(c,cfg,false),"getWorkProgress")
    assert(int(n,0,2^31),"нет текущего прогресса рецепта");return n
  end
  function h.allowed()
    local v=c.invoke(findMC(c,cfg,false),"isWorkAllowed")
    assert(type(v)=="boolean","нет обратной связи isWorkAllowed");return v
  end
  -- Computronics 1.9.13-GTNH queues setWorkAllowed on the server-thread START
  -- phase. It returns void. Intention and confirmed physical state are separate.
  function h.gate(run)
    assert(type(run)=="boolean","неизвестный режим управления")
    local id=boundMC()
    if not id then
      assert(not run,"нет привязанного BHC для ПУСК")
      wanted,requestID,requestAt,requestOK=false,nil,-math.huge,false
      return -- no controller to stop while Weebo is holding it
    end
    local t=now()
    local changed=wanted~=run or requestID~=id
    local retry=false
    if not run and not changed and t-requestAt>=1 then
      local ok,v=pcall(h.allowed)
      retry=not requestOK or not ok or v~=false
    end
    if not changed and not retry then return end
    -- Queue STOP even if readback already false when previous intention was RUN:
    -- a still-pending RUN can otherwise apply after a premature apparent STOP.
    wanted,requestID,requestAt,requestOK=run,id,t,false
    local v,err=c.invoke(id,"setWorkAllowed",run)
    assert(err==nil and v~=false,"setWorkAllowed: "..tostring(err or v))
    requestOK=true
  end
  function h.gateOK(run)
    if wanted~=run then return false end
    local id=boundMC()
    if not id then return run==false and h.gone() end
    return requestID==id and requestOK and (run or now()-requestAt>=0.25)
  end
  -- For an already-qualified BHC, avoid repeating getName for every direct
  -- callback in the narrow falling-pulse window. Address and STOP intent pin
  -- the controller. No ME reads, transfers or disk writes in this function.
  function h.breakOK()
    local id=cfg.mc
    if wanted~=false or requestID~=id or not requestOK or now()-requestAt<0.25 or c.type(id)~="gt_machine" then
      return false,"нет действующего подтверждения СТОП","gate"
    end
    if c.invoke(id,"getName")~=MC then return false,"сменился тип контроллера","gate" end
    local w=c.invoke(id,"getWorkMaxProgress")
    local p=c.invoke(id,"getWorkProgress")
    local a=c.invoke(id,"isWorkAllowed")
    if a~=false then return false,"контроллер не в СТОП","gate" end
    if not int(w,0,2^31) or not int(p,0,2^31) then return false,"неизвестный прогресс","sensor" end
    if w~=0 or p~=0 then return false,"рецепт ещё не завершён","active" end
    return true
  end
  function h.checkControl()
    local id=findMC(c,cfg,false)
    -- OpenOS component proxy callbacks are callable tables, not Lua functions.
    local callback=exactproxy(c,id,"gt_machine").setWorkAllowed
    local mt=type(callback)=="table" and getmetatable(callback) or nil
    assert(type(callback)=="function" or (type(mt)=="table" and type(mt.__call)=="function"),
      "адаптер не предоставляет setWorkAllowed")
    h.work();h.progress();h.allowed()
  end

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
  elseif s.phase=="ready" or s.phase=="gate_test_run" or s.phase=="gate_test_stop" or s.phase=="settle" or s.phase=="reclaim" then
    lock(s,"Обнаружена открытая дыра без ожидаемого открытия")
  end
end
local function confirm(s,h,t,mark)
  assert(s.phase=="locked","C/Y разрешены только при блокировке")
  assert(t-(s.born or t)>=8 and t-s.lastRise>=6 and h.rs()==0,"нужны 8 с после запуска, 6 с без импульсов и нулевой вход")
  h.gate(false);assert(h.gateOK(false) and h.allowed()==false,"BHC ещё не подтвердил СТОП; убери крышку управления/рычаг")
  assert(h.work()==0 and h.progress()==0 and h.bus()==0,"контроллер занят или в шине есть семя")
  assert(h.level()==0,"очисти выделенный люк пространства-времени")
  h.buffers();assert(h.supply()>=LOOK,"нет начального запаса пространства-времени")
  assert(t-s.lastRise>=6 and h.rs()==0,"появился сигнал дыры")
  s.put,s.used,s.level,s.dose,s.target,s.pulses=0,0,0,1,0,0
  s.drains,s.lastMove,s.stock=0,nil,nil
  s.badSensors=nil;s.dead=nil;s.confirm=nil;s.first=nil;s.seedAt=nil;s.lastRise=-math.huge;s.fault=nil;s.holding=false
  s.retire=nil;s.elapsed=nil;s.gateFault=nil;s.awaitReplacement=nil;s.blockAt=nil;s.stopIdle=nil;s.stopSeen=nil;s.gateTested=false;s.permitAt=nil;s.warn=nil;s.problem=nil;s.override=nil;s.errAt=nil
  s.breakIntent=nil;s.breakWaitSince=nil;s.breakArmedAt=nil;s.breakHigh=nil;s.breakStatus=nil;s.breakReject=nil
  phase(s,"ready","Закрытие подтверждено; до заказа BHC в СТОП",mark)
end
-- BREAK is prepared outside the redstone timing window. Never infer an
-- actual falling edge from a queued signal whose timestamp is receipt time.
local function current(s,t) return s.clock and s.clock() or t end
local function disarmBreak(s,why)
  s.breakArmedAt=nil;s.breakHigh=nil;s.breakStatus=why;s.breakReject=why
end
local function breakCheck(s,h)
  local ok,valid,why,kind=pcall(h.breakOK)
  if not ok then
    disarmBreak(s,"BREAK: прямое чтение не удалось: "..tostring(valid))
    return false
  end
  if not valid then
    disarmBreak(s,"BREAK: "..tostring(why))
    if kind=="gate" then s.gateFault=true;s.stopSeen=false end
    if kind=="active" then s.breakWaitSince=nil;s.stopIdle=nil end
    return false
  end
  return true
end
local function armBreak(s,h,t,mark)
  if s.phase~="open" or not s.retire or s.gateFault or not s.stopSeen then return end
  if not h.robotOn() then s.breakStatus="BREAK: нет Weebo; нужен ручной сброс";return end
  if not s.breakWaitSince or current(s,t)-s.breakWaitSince>=BREAK_WAIT then return end
  local ok,a,b=pcall(h.buffers)
  if not ok or type(a)~="boolean" or type(b)~="boolean" then
    s.breakStatus="BREAK: нет достоверных данных МЭ";return
  end
  local snapshotAt=current(s,t)
  -- Durable intent belongs to this cycle, not to an individual pulse;
  -- a miss may be retried, a tunnel send may NOT. On reboot C/Y is still
  -- mandatory and is refused for an open or unknown hole.
  if not s.breakIntent then
    mark("BREAK_INTENT: намерение BREAK_CONTROLLER; только при свежем спаде и подтверждённом СТОП/простое")
    s.breakIntent=true
  end
  -- Redo the direct gate/work checks AFTER potentially slow journal flush.
  if not breakCheck(s,h) then return end
  if s.phase~="open" or s.gateFault or not s.stopSeen then return end
  if current(s,t)-s.breakWaitSince>=BREAK_WAIT then return end
  if current(s,t)-snapshotAt>=ARM_TTL then
    s.breakStatus="BREAK: устарели данные МЭ за время подготовки";return
  end
  s.breakArmedAt=snapshotAt;s.breakHigh=nil
  s.breakStatus=s.breakReject or "BREAK: готов; жду фактический сигнал 15 → 0"
end
local function pollBreak(s,h,t,mark)
  if not s.breakArmedAt then return end
  if s.phase~="open" or s.gateFault or not s.retire or not s.stopSeen or not s.breakIntent then
    disarmBreak(s,"BREAK: состояние изменилось; повторная проверка");return
  end
  if current(s,t)-s.breakWaitSince>=BREAK_WAIT or current(s,t)-s.breakArmedAt>=ARM_TTL then
    disarmBreak(s,s.breakReject or "BREAK: нет пригодного прямого спада; повторная проверка");return
  end
  local before=current(s,t)
  local rs=h.rs();s.rsLevel=rs
  -- A high sample can only be as recent as the START of its callback.
  -- Real low after a recent direct high avoids trusting delayed OC events.
  if rs==15 then s.breakHigh=before;return end
  local high=s.breakHigh;s.breakHigh=nil
  if rs~=0 or not high then return end
  if current(s,t)-high>EDGE_SAMPLE+1e-6 then
    s.breakStatus="BREAK: запоздалое чтение спада; жду следующий";s.breakReject=s.breakStatus;return
  end
  -- Fast path: three direct bound-controller reads, then the current
  -- redstone input immediately before the single tunnel dispatch.
  if not breakCheck(s,h) then return end
  if s.phase~="open" or not s.stopSeen or s.gateFault then
    disarmBreak(s,"BREAK: изменился СТОП; повторная проверка");return
  end
  rs=h.rs();s.rsLevel=rs
  local now=current(s,t)
  if rs~=0 or now-high>EDGE_FRESH+1e-6 or now-s.breakWaitSince>=BREAK_WAIT or now-s.breakArmedAt>=ARM_TTL then
    s.breakStatus="BREAK: окно пропущено при прямой проверке; жду следующий";s.breakReject=s.breakStatus;return
  end
  -- Set the non-repeatable state BEFORE invoking the tunnel. A throw or
  -- ambiguous response is a manual-recovery condition, never a retry.
  s.breakArmedAt=nil;s.breakStatus=nil;s.breakReject=nil
  s.phase="breaking";s.note="намерение BREAK_CONTROLLER; не повторять автоматически";s.idle=nil
  s.dead=now+10;s.cmd="BREAK_CONTROLLER";s.ack=false
  h.robot(s.cmd)
  mark("BREAK_SENT: "..s.cmd)
end
local function sendCmd(s,h,t,mark,cmd,p)
  assert(cmd=="PLACE_CONTROLLER" and p=="placing","BREAK требует отдельного быстрого пути")
  local function now() return current(s,t) end
  local function valid()
    if not h.gateOK(false) then return false end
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
    if typ and cmd==s.cmd and (#msg==#typ+#cmd+1 or msg:sub(#typ+#cmd+2,#typ+#cmd+2)=="|") then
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
  -- The hatch is the source of truth. At retirement, finish the active
  -- recipe even if the price rises above the old 16k budget, but maintain
  -- at most one expensive dose plus any remaining cheap doses.
  local legal=math.max(0,BUDGET-used)
  local function finishing()
    return s.retire and s.stopSeen and h.gateOK(false) and h.allowed()==false and h.work()>0
  end
  local knownIdle=s.retire and s.stopSeen and s.work==0 and h.gateOK(false)
    and h.allowed()==false and h.work()==0 and h.progress()==0
  local function cheapIdle()
    return s.breakWaitSince and current(s,t)-s.breakWaitSince<BREAK_WAIT and not s.gateFault
      and dose<=16384 and legal>=dose
  end
  if knownIdle then
    -- Only bounded cheap maintenance during the armed reset. No expensive
    -- refill or spending beyond the soft budget while idle.
    target=cheapIdle() and math.min(target,legal) or 0
  elseif target>legal then
    if finishing() then
      s.override=true
      target=math.min(target,legal+math.max(dose,16384))
      s.warn="Довожу текущий рецепт; расход может превысить 16 вёдер/с!"
    else
      target=legal
      s.warn="Жду подтверждения СТОП и активного рецепта перед дорогой дозой."
    end
  end
  s.target=target
  if cap<dose and target>0 then
    s.warn="ОПАСНО: доза больше одного люка; возможна потеря рецепта"
    target=0
  end
  target=math.min(target,cap)
  if cap<s.target then s.note="Малый люк: запас менее четырёх доз" end
  local lack=target-level
  if lack>0 then
    local stock=h.supply();s.stock=stock
    if stock<lack then s.note="Мало пространства-времени: в источнике "..stock.." мБ" end
    local rate=h.rate and h.rate()
    if rate and rate<dose then s.warn="ОПАСНО: транспозер медленнее расхода ("..rate.." < "..dose..")" end
    local ask=math.min(stock,lack,2^31-1,rate and math.max(1,math.floor(1.5*rate)) or lack)
    if ask>0 then
      if s.phase~="open" then return end
      -- Snapshot-to-transfer race is bounded to one costly dose. If the
      -- recipe just finished, stop adding liquid and reclaim leftovers.
      if s.retire and s.stopSeen and h.work()==0 and h.gateOK(false)
        and h.allowed()==false and h.progress()==0 and not (knownIdle and cheapIdle()) then return end
      if target>legal and not finishing() then
        ask=math.min(ask,math.max(0,legal-level))
      end
      if ask==0 then return end
      local moved,e=h.fluid(ask)
      s.put=s.put+moved;s.lastMove=moved.."/"..ask.." мБ"
      if moved<ask then s.note="Неполная заливка "..moved.."/"..ask.." мБ: "..tostring(e or "повтор по уровню") end
      -- Never credit requested quantity. Re-read next pass: the BHC could drain mid-call.
    end
  end
end
local function inhibit(s,h,t,why)
  -- Request STOP first, even if the storage medium or an unrelated sensor failed.
  s.retire=s.retire or why;s.blockAt=s.blockAt or t
  local ok,err=pcall(h.gate,false)
  if not ok then s.problem="Не удалось подать СТОП: "..tostring(err);s.stopSeen=false end
  return ok
end
local function resetFlags(s)
  s.gateTested=false;s.retire=nil;s.elapsed=nil;s.gateFault=nil;s.awaitReplacement=nil;s.blockAt=nil;s.stopSeen=nil;s.warn=nil;s.problem=nil
  s.override=nil;s.errAt=nil;s.permitAt=nil;s.left=nil;s.runSeen=nil;s.stopIdle=nil
  s.breakIntent=nil;s.breakWaitSince=nil;s.breakArmedAt=nil;s.breakHigh=nil;s.breakStatus=nil;s.breakReject=nil
end
local function safeClosed(s,h,t)
  return not s.seedAt and t-s.lastRise>=6 and h.work()==0 and h.progress()==0 and h.bus()==0 and h.level()==0 and h.rs()==0
end
local function step(s,h,t,mark)
  local p=s.phase
  if p=="locked" then h.gate(false);return end
  if p=="placing" then
    local id=h.newMC();if id then h.setMC(id) end -- stop replacement even before its ACK
  end
  if p=="breaking" or p=="broken" or p=="placing" or p=="settle" or p=="reclaim" then
    h.gate(false)
  end
  if p=="gate_test_run" or p=="gate_test_stop" then
    if not safeClosed(s,h,t) or s.phase~=p then h.gate(false);lock(s,"Во время теста управления изменилась машина");return end
    local run=p=="gate_test_run"
    if not run then h.gate(false) end
    local match=h.gateOK(run) and h.allowed()==run
    if not match and t-s.testAt>4 then
      h.gate(false);lock(s,"BHC не подтвердил "..(run and "ПУСК" or "СТОП").."; проверь адаптер; убери крышку/рычаг");return
    end
    if not match or t-s.testAt<0.25 then return end
    if run then
      h.gate(false);s.testAt=t;phase(s,"gate_test_stop","Тест СТОП на пустой закрытой машине",mark)
    else
      s.gateTested=true;phase(s,"ready","Адаптер проверен: СТОП → ПУСК → СТОП",mark)
    end
    return
  end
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
    if t-s.placed<0.50 then return end
    if not h.gateOK(false) or h.allowed()~=false then
      if t-s.placed>=4 then lock(s,"Новый контроллер не подтверждает СТОП. Проверь адаптер и отсутствие крышки!");return end
      return
    end
    if t-s.placed<8 then return end
    if s.quarantine then
      lock(s,"Weebo вернул контроллер, но после BREAK на Utility было 15. Проверь WAILA и линию.");return
    end
    if h.rs()~=0 or t-s.lastRise<6 or h.bus()~=0 or h.work()~=0 or h.progress()~=0 then
      lock(s,"После PLACE шина, сигнал или машина не в исходном состоянии");return
    end
    phase(s,"reclaim","Проверена новая машина; возврат собственного остатка",mark)
    return
  elseif p=="reclaim" then
    assert(h.gateOK(false) and h.allowed()==false and h.work()==0 and h.progress()==0,"после PLACE потерян прямой СТОП")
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
    resetFlags(s)
    phase(s,"ready","Новая машина; жду заказ, затем тест адаптера",mark);return
  elseif p=="seed_wait" then
    if not h.gateOK(true) or (t-s.seedAt>4 and h.allowed()~=true) then
      h.gate(false);lock(s,"Нет подтверждения ПУСК после семени. Не повторяю");return
    end
    if t-s.seedAt>12 then lock(s,"Семя было отправлено, но нет импульса. Не повторяю");return end
    return
  end
  -- Refresh sensors even with ready queue all the time. During a known-open cycle
  -- a failed ME buffer stops robot actions, not the independent fluid support.
  local ok,a,b=pcall(h.buffers)
  if ok then s.aa,s.bb=a,b;s.bufErr=nil else s.aa,s.bb,s.bufErr=nil,nil,tostring(a) end
  local wok,w=pcall(h.work);s.work=wok and w or nil
  if p=="ready" then
    if not h.gateOK(false) or h.allowed()~=false then h.gate(false);lock(s,"Нет подтверждённого СТОП в ожидании");return end
    if not ok or not wok then lock(s,s.bufErr or tostring(w));return end
    if t-s.lastRise<6 or h.rs()>0 then lock(s,"Сигнал открытой дыры; выдача запрещена");return end
    if not (a or b) or w~=0 then return end
    if h.bus()>0 then lock(s,"Семя уже в шине; не дублирую");return end
    assert(h.level()==0 and h.supply()>=LOOK,"проверь пустой люк и запас пространства-времени")
    local slot=h.stock()
    if not slot then s.note="Нужен обычный Black Hole Seed (32418)";return end
    if not s.gateTested then
      if not safeClosed(s,h,t) or s.phase~="ready" then return end
      phase(s,"gate_test_run","Тест ПУСК на пустой закрытой машине",mark)
      if not safeClosed(s,h,t) or s.phase~="gate_test_run" then h.gate(false);lock(s,"Состояние изменилось перед тестом");return end
      s.testAt=t;h.gate(true);return
    end
    local a2,b2=h.buffers()
    if not (a2 or b2) or not h.gateOK(false) or h.allowed()~=false or h.work()~=0 or h.progress()~=0 or h.bus()~=0 then return end
    if s.phase~="ready" or h.rs()>0 or t-s.lastRise<6 then lock(s,"Состояние изменилось перед выдачей");return end
    phase(s,"seed_wait","SEED_INTENT: одна попытка выдачи; до сверки не повторять",mark)
    s.seedAt=t
    if h.rs()~=0 or s.phase~="seed_wait" then lock(s,"Дыра открылась до выдачи; проверь шину");return end
    local freshSlot=h.stock()
    if not freshSlot or freshSlot~=slot then lock(s,"Изменился исходный слот семени");return end
    if s.phase~="seed_wait" or h.rs()~=0 then lock(s,"Обнаружен сигнал перед переносом; проверь шину");return end
    local moved=h.moveSeed(slot);assert(moved==1,"transferItem вернул "..tostring(moved).."; проверь шину")
    mark("SEED_SENT 1")
    if s.phase~="seed_wait" or h.rs()~=0 or not h.gateOK(false) or h.allowed()~=false then
      h.gate(false);lock(s,"Семя передано, состояние изменилось до ПУСК. Не повторяю");return
    end
    h.gate(true);s.permitAt=t;s.note="Одно семя передано, подан ПУСК; ожидаю импульс Utility";return
  end
  assert(p=="open","неизвестная фаза "..tostring(p))
  local age=math.max(s.pulses,t-s.seedAt+1)
  local gap=t-s.lastRise
  if not s.holding and age>=AGE then s.holding=true;s.note="Удержание по фактическому уровню люка" end
  local rok,progress=pcall(h.progress)
  local aok,allowed=pcall(h.allowed)
  local eok,echo=pcall(h.gateOK,not s.retire)
  if wok and rok and progress<=w then
    s.left=math.ceil((w-progress)/20)
  else s.left=nil end
  assert(type(s.first)=="number","неизвестен момент открытия дыры")
  local elapsed=math.max(0,(s.clock and s.clock() or t)-s.first)
  s.elapsed=elapsed
  local reason
  if not wok or not rok or s.left==nil then reason="нет достоверного прогресса"
  elseif not ok then reason="нет данных МЭ"
  elseif not aok or not eok or not echo then reason="нет достоверной обратной связи адаптера"
  elseif not s.retire and not allowed and t-(s.permitAt or t)>=2 then reason="разрешение работы изменилось извне"
  elseif gap>3 then reason="нет свежих импульсов Utility" end
  if not s.retire and (not aok or not eok or not echo or (not allowed and t-(s.permitAt or t)>=2)) then
    s.gateFault=true
  end
  if elapsed>=CYCLE then reason=reason or "прошло 7 игровых минут" end
  if s.holding then
    -- Secondary protection if the drain count advances faster than our
    -- observed elapsed game time (e.g. delayed first pulse).
    local level=h.level();local dose,why,count=quota(s.put-level);assert(dose,why)
    if count>=ENDCOUNT then reason=reason or "420 фактических списаний" end
  else
    assert(h.level()==0,"в выделенном люке посторонняя жидкость: нарушен учёт")
  end
  if not reason and not s.retire and ok and wok and w==0 and not a and not b and gap<=2 then
    s.idle=s.idle or t
    if s.holding and t-s.idle>=5 then reason="очередь пуста" end
  else s.idle=nil end
  if reason or s.retire then
    local sent=inhibit(s,h,t,reason)
    local f,v=pcall(h.allowed)
    if s.stopSeen and (not sent or not f or v~=false) then s.gateFault=true end
    local eo,ek=pcall(h.gateOK,false)
    s.stopSeen=sent and f and v==false and eo and ek
    if not s.stopSeen and t-s.blockAt>3 then s.problem="BHC НЕ подтвердил СТОП. Weebo заблокирован!"
    elseif s.gateFault then s.problem="Сбой прямого управления: поддерживаю текущий рецепт при наличии ресурсов; Weebo запрещён. Проверь вручную!"
    elseif not ok then s.problem="Нет связи с МЭ: СТОП активен, Weebo ждёт восстановления."
    elseif s.stopSeen then s.problem=nil end
  end
  local idle=s.retire and s.stopSeen and wok and rok and w==0 and progress==0
  if idle then
    s.breakWaitSince=s.breakWaitSince or current(s,t)
    if current(s,t)-s.breakWaitSince>=BREAK_WAIT and breakCheck(s,h) then
      local why="BREAK: 12 с подтверждённого простоя без сброса. Последнее: "..tostring(s.breakReject or s.breakStatus or s.problem or "нет пригодного спада/данных")
      mark("BREAK_TIMEOUT: "..why)
      lock(s,why);return
    end
  elseif wok and rok and (w>0 or progress>0) then
    s.breakWaitSince=nil
  end
  if s.holding then mass(s,h,t) end
  if s.phase~="open" then return end
  if gap>12 then h.gate(false);lock(s,"12 с без импульсов. СТОП; осмотри дыру, не перезапускай вслепую");return end
  if not s.retire then return end
  -- No dependency on remaining ME ingredients: the queue can be positive.
  if s.gateFault or not ok or not idle or gap>2 then
    s.stopIdle=nil
    if s.gateFault then s.breakStatus="BREAK: сбой подтверждения СТОП"
    elseif not ok then s.breakStatus="BREAK: нет достоверных данных МЭ"
    elseif not idle then s.breakStatus="BREAK: жду СТОП/нулевой прогресс"
    else s.breakStatus="BREAK: нет свежих импульсов" end
    return
  end
  s.stopIdle=s.stopIdle or current(s,t)
  if current(s,t)-s.stopIdle<0.40 then s.breakStatus="BREAK: подтверждаю непрерывный простой";return end
  armBreak(s,h,t,mark)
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
local function gateSetup(c)
  local cfg=validateCycle(readCfg())
  local h=buildHW(c,cfg);cfg.mc=assert(h.newMC(),"нужен один читаемый BHC")
  h.checkControl()
  print("Проверка без изменений: установленный адаптер BHC доступен.")
  print("Новый Redstone I/O и отдельная настройка не нужны; вход Utility остаётся прежним.")
  print("Через 7 игровых минут после первого импульса запрещаю новые рецепты.")
  print("Текущий рецепт довожу даже дороже 16 вёдер/с; аварийный предел "..MAXDOSE.." мБ/с.")
  print("При пустой очереди возможен более ранний сброс.")
  print("Крышку управления и рычаги с BHC убери. При зависании OC команда ПУСК может остаться.")
  print("Старт: lua /home/bh_guard_cycle_recover.lua")
end
local names={gate_test_run="ТЕСТ ПУСК",gate_test_stop="ТЕСТ СТОП",locked="БЛОКИРОВКА",ready="ГОТОВ",seed_wait="СЕМЯ ПЕРЕДАНО?",open="ДЫРА ОТКРЫТА",
 breaking="ОЖИДАНИЕ BREAK",broken="КОНТРОЛЛЕР СНЯТ",placing="ОЖИДАНИЕ PLACE",
 settle="ПРОВЕРКА ПОСЛЕ PLACE",reclaim="ВОЗВРАТ ОСТАТКА"}
local function monitor(term,un,s,t)
  local w,h=term.getViewport()
  assert(int(w,1,10000) and int(h,1,10000),"нужен активный экран OpenOS")
  local lines={"ЧЁРНАЯ ДЫРА | BH Guard Recover | "..(names[s.phase] or "?"),
    "Управление BHC: "..(s.retire and ("СТОП / "..(s.stopSeen and "подтверждён" or "жду").." / "..s.retire) or
      ((s.phase=="open" or s.phase=="seed_wait") and "ПУСК" or "исходный СТОП / тест при заказе")),
    "isWorkAllowed: "..(s.hwAllowed==nil and "?" or (s.hwAllowed and "true (ПУСК)" or "false (СТОП)")),
    (s.phase=="open" and s.first and
      string.format("Цикл: %d с | До СТОП: %d с / 420",math.floor(math.max(0,t-s.first)),math.ceil(math.max(0,CYCLE-(t-s.first)))) or
      "Цикл: 7 игровых минут после открытия"),
    (s.retire and (s.stopSeen and "Новые рецепты запрещены; завершаю текущий" or "Запрашиваю СТОП для новых рецептов") or "Обычная работа до 7 минут")..
      " | Осталось рецепту: "..(s.left and (s.left.." с") or "?"),
    s.warn or ("Довожу текущий рецепт даже выше 16 вёдер/с | Аварийный предел: "..MAXDOSE.." мБ/с"),
    s.problem or s.breakStatus or ("Списаний до дорогой дозы: "..math.max(0,ENDCOUNT-(s.drains or 0))),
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
  if argv[1]=="setup" then return gateSetup(c) end
  assert(not argv[1] or argv[1]=="run","Аргументы: setup, probe или run")
  local cfg=validateCycle(readCfg());local h=buildHW(c,cfg)
  local computer=require("computer");local event=require("event");local term=require("term");local un=require("unicode")
  local s=fresh();s.clock=computer.uptime;s.born=computer.uptime()
  s.block=function()
    if s.awaitReplacement then local id=h.newMC();if id then h.setMC(id) end end
    h.gate(false)
  end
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
  local bound=false
  local ok,err=xpcall(function()
    local id=h.newMC();assert(id,"нужен ровно один читаемый BHC; автоматика не запущена")
    h.setMC(id);bound=true
    h.gate(false);h.checkControl()
    s.bootMark=lastMark()
    event.listen("redstone_changed",onRs);event.listen("modem_message",onMsg)
    term.clear()
    local nextStep=0
    while true do
      local t=computer.uptime()
      -- Wake at the exact 8400-tick deadline, independently of the sensor
      -- polling interval; ask the server to STOP before expensive reads.
      if s.phase=="open" and not s.retire and s.first and t>=s.first+CYCLE then
        inhibit(s,h,t,"прошло 7 игровых минут")
        nextStep=t
      end
      if s.breakArmedAt then
        local good,why=pcall(pollBreak,s,h,t,writeMark)
        if not good then lock(s,"BREAK: "..tostring(why).."; не повторяю") end
        if not s.breakArmedAt then nextStep=computer.uptime();s.lastPaint=-math.huge end
      elseif t>=nextStep then
        local good,why=pcall(function()
          if s.phase=="locked" then s.block() end
          local ao,av=pcall(h.allowed);s.hwAllowed=nil;if ao then s.hwAllowed=av end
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
      if not s.breakArmedAt and t-s.lastPaint>=0.65 then monitor(term,un,s,t);s.lastPaint=t end
      local wakeAt=nextStep
      if s.phase=="open" and not s.retire and s.first then wakeAt=math.min(wakeAt,s.first+CYCLE) end
      local delay=s.breakArmedAt and EDGE_POLL or math.max(0,math.min(0.20,wakeAt-computer.uptime()))
      local ev,_,ch=event.pull(delay)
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
  -- No new seed or robot command after this point. Let the server execute the
  -- final queued STOP. A void return or previous false is NOT acknowledgement.
  local stopped,stopErr=pcall(function()
    if not bound then return false end
    if s.phase=="placing" or s.awaitReplacement then local id=h.newMC();if id then h.setMC(id) end end
    h.gate(false)
    local deadline=computer.uptime()+4
    local since
    while computer.uptime()<=deadline do
      if s.phase=="placing" or s.awaitReplacement then local id=h.newMC();if id then h.setMC(id) end end
      h.gate(false)
      local good,allowed=pcall(h.allowed)
      local t=computer.uptime()
      if h.gateOK(false) and good and allowed==false then
        since=since or t;if t-since>=0.40 then return true end
      else since=nil end
      if h.gone() and s.phase~="placing" and not s.awaitReplacement then return false end
      event.pull(0.10)
    end
    return false
  end)
  event.ignore("redstone_changed",onRs);event.ignore("modem_message",onMsg)
  package.loaded[singleton]=nil;term.clear()
  if stopped and stopErr==true then
    print("BHC подтвердил СТОП. Заливка выключена; перед новым запуском проверь WAILA.")
  else
    print("ВНИМАНИЕ: прямой СТОП не подтверждён. Проверь машину/Weebo вручную!")
  end
  if not ok then error(err,0) end
end
if argv[1]=="--unit" then return {fresh=fresh,step=step,confirm=confirm,rise=rise,reply=reply,lock=lock,
  quota=quota,demand=demand,buildHW=buildHW,ui=monitor,validateCycle=validateCycle,
  armBreak=armBreak,pollBreak=pollBreak} end
main()
