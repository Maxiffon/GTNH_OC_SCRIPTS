-- OpenComputers arcade entry-point integration tests. Run using stock Lua 5.2:
--   lua5.2 Arcade/tests/arcade_stub.lua Arcade/arcade.lua
-- Only the public program is loaded; all I/O, screens and time are simulated.
local program = arg[1] or "Arcade/arcade.lua"
local P,Q = "11111111-1111-1111-1111-111111111111","22222222-2222-2222-2222-222222222222"
local K,L = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
local A,B = "Alice","Bob"
local record="/home/arcade/snake.record"
local keys={up=200,down=208,left=203,right=205,w=17,s=31,a=30,d=32,enter=28,numPadEnter=156,
  space=57,tab=15,p=25,q=16,escape=1,back=14,backspace=14}
local function same(a,b,msg)
  assert(a==b,(msg or "unexpected value").." (got "..tostring(a)..", expected "..tostring(b)..")")
end
local function chars(s)
  local t={}
  for c in s:gmatch("[^\128-\191][\128-\191]*") do t[#t+1]=c end
  return t
end
local un={len=function(s)return #chars(s) end,sub=function(s,i,j)
  local a=chars(s); local n=#a;i=i or 1;j=j or n
  return table.concat(a,"",math.max(1,i<0 and i+n+1 or i),math.min(n,j<0 and j+n+1 or j))
end}
un.wlen=un.len; un.wtrunc=function(s,n) return un.sub(s,1,n) end
local function copy(t)
  if type(t)~="table" then return t end
  local r={};for k,v in pairs(t) do r[k]=copy(v) end; return r
end
local function mk(opt)
  opt=opt or {};local h={time=1,trace={},err="",draws=0,files={[record]=opt.record or "11\n"},binds={}}
  local screens,initial={},{}
  local function create(addr,key,i)
    local pal={};for j=0,15 do pal[j]=0x637201+i*0x10000+j end
    local depth= (i==1 and opt.firstDepth or i==2 and opt.secondDepth) or (i==1 and 4 or 8)
    local s={address=addr,type="screen",keys={key},w=90+i,h=31+i,vw=80+i,vh=28+i,
      d=depth,pal=pal,fg=depth==1 and 0xffffff or i+1,fgp=depth~=1,bg=0x203045+i,bgp=false,
      precise=(opt.precise and true) or false, physical= opt.preview and {1,1} or {5,3},
      rows={},styles={},draw=0,setup=0}
    s.getAspectRatio=function() return table.unpack(s.physical) end
    s.getKeyboards=function()return s.keys end
    s.isPrecise=function()return s.precise end
    s.setPrecise=function(v)local p=s.precise; s.precise=v;return p end
    s.isTouchModeInverted=function() return false end
    s.isOn=function()return true end
    screens[addr]=s;initial[addr]=copy(s)
    return s
  end
  local p=create(P,K,1);if opt.two then create(Q,L,2) end
  if opt.overlap then screens[Q].keys={K} end
  if opt.smallSecond then screens[Q].physical={1,1} end
  local third="33333333-3333-3333-3333-333333333333"
  if opt.third then create(third,"cccccccc-cccc-cccc-cccc-cccccccccccc",3) end
  local bound=P;local function current() return assert(screens[bound],"no bound screen") end
  local gpu={address="gggg",type="gpu"}
  gpu.getScreen=function()return bound end
  h.active=opt.active or 0
  gpu.getActiveBuffer=function()return h.active end
  gpu.setActiveBuffer=function(v)local old=h.active;h.active=v;return old end
  gpu.bind=function(a,reset)
    same(reset,false,"gpu.bind must preserve surface")
    h.binds[#h.binds+1]=a
    if not screens[a] or h.failBind==a then return nil,"screen unavailable" end
    bound=a;return true
  end
  gpu.maxResolution=function()return 160,50 end
  gpu.maxDepth=function()return 8 end
  gpu.getResolution=function()local s=current();return s.w,s.h end
  gpu.getViewport=function()local s=current();return s.vw,s.vh end
  gpu.setResolution=function(w,hh)
    local s=current(); local ch=s.w~=w or s.h~=hh
    s.w,s.h,s.vw,s.vh=w,hh,w,hh
    if ch then s.rows={};s.styles={} end
    return ch
  end
  gpu.setViewport=function(w,hh)local s=current();assert(w<=s.w and hh<=s.h);s.vw,s.vh=w,hh;return true end
  gpu.getDepth=function()return current().d end
  gpu.setDepth=function(d)
    local s=current();local old=s.d
    if old~=d then s.d=d;for j=0,15 do s.pal[j]=0x10000*d+j end end
    return old~=d
  end
  gpu.getPaletteColor=function(i)local s=current();assert(s.d~=1,"palette not available");assert(i>=0 and i<16);return s.pal[i] end
  gpu.setPaletteColor=function(i,v)local s=current();assert(s.d~=1,"palette not available");assert(i>=0 and i<16);local old=s.pal[i];s.pal[i]=v;s.setup=s.setup+1;return old end
  gpu.getForeground=function()local s=current();return s.fg,s.fgp end
  gpu.getBackground=function()local s=current();return s.bg,s.bgp end
  local function setInk(which,v,isPal)
    local s=current();assert(type(v)=="number")
    assert(not isPal or (v==math.floor(v) and v>=0 and v<16 and s.d~=1),"invalid palette index")
    local old,was=s[which],s[which.."p"]; s[which],s[which.."p"]=v,isPal==true
    return was and s.pal[old] or old,was and old or nil
  end
  gpu.setForeground=function(v,i)return setInk("fg",v,i) end
  gpu.setBackground=function(v,i)return setInk("bg",v,i) end
  local function bounds(x,y,w,hh)
    local s=current()
    same(h.active,0,"drawing to offscreen OpenOS buffer")
    assert(x%1==0 and y%1==0 and w>=1 and hh>=1 and x>=1 and y>=1 and x+w-1<=s.vw and y+hh-1<=s.vh,
      ("draw outside %dx%d: (%s,%s) %sx%s [%s]"):format(s.vw,s.vh,x,y,w,hh,bound))
    h.draws=h.draws+1;s.draw=s.draw+1
    s.style=tostring(s.fgp and s.pal[s.fg] or s.fg)..":"..tostring(s.bgp and s.pal[s.bg] or s.bg)
    return s
  end
  local function put(s,x,y,c)
    local row=s.rows[y] or {};s.rows[y]=row;row[x]=c
    local style=s.styles[y] or {};s.styles[y]=style;style[x]=s.style
  end
  gpu.set=function(x,y,t)
    local a=chars(t); if #a==0 then return true end
    local s=bounds(x,y,#a,1);if h.observeSet then h.observeSet(bound,x,y,t) end;for i,c in ipairs(a) do put(s,x+i-1,y,c) end
    return true
  end
  gpu.fill=function(x,y,w,hh,c)
    local s=bounds(x,y,w,hh)
    for yy=y,y+hh-1 do for xx=x,x+w-1 do put(s,xx,yy,c) end end
    return true
  end
  local component={gpu=gpu}
  component.proxy=function(a)if screens[a] then return screens[a] end; if a==K or a==L then return {address=a,type="keyboard"} end;return nil,"not found" end
  component.list=function(filter)
    local map={}; for a,s in pairs(screens) do
      if filter==nil or filter=="screen" then map[a]="screen" end
      if filter==nil or filter=="keyboard" then for _,k in ipairs(s.keys) do map[k]="keyboard" end end
    end
    if filter==nil or filter=="gpu" then map.gggg="gpu" end
    local k;return setmetatable(map,{__call=function(t) k=next(t,k);if k then return k,t[k] end end})
  end
  component.type=function(a) if screens[a] then return "screen" end;return (a==K or a==L) and "keyboard" or nil end
  component.invoke=function(a,m,...) return assert(component.proxy(a)[m])(...) end
  local blink=true;local cx,cy=2,3
  local mods={component=component,computer={uptime=function()return h.time end},
    filesystem={path=function()return "/home/arcade/" end,exists=function(n)return h.files[n]~=nil end,
      makeDirectory=function()return true end,remove=function(n)h.files[n]=nil;return true end,
      rename=function(n,m)h.files[m]=h.files[n];h.files[n]=nil;return true end},
    unicode=un,keyboard={keys=keys},event={pull=function(timeout) return coroutine.yield(timeout) end},
    term={getCursorBlink=function()return blink end,setCursorBlink=function(v)blink=v end,
      getCursor=function()return cx,cy end,setCursor=function(x,y)cx,cy=x,y end,
      write=function()end,clear=function()end}}
  local iostub={stderr={write=function(self,s)h.err=h.err..s end},open=function(path,mode)
    if mode~="w" and not h.files[path] then return nil end
    if mode=="w" then h.files[path]="" end
    local f={};f.read=function(_,_)return h.files[path] end
    f.write=function(self,...)h.files[path]=h.files[path]..table.concat({...});return self end
    f.close=function()return true end;f.flush=f.close;return f
  end}
  local env=setmetatable({require=function(n)return assert(mods[n],"unmocked module: "..n)end,io=iostub},
    {__index=_G})
  if opt.firstFruit then
    local first=opt.firstFruit
    env.math=setmetatable({random=function(n)if first then local v=first;first=nil;return v end;return 1 end}, {__index=math})
  end
  local chunk=assert(loadfile(program,"t",env))
  h.co=coroutine.create(chunk)
  local function pump(...)
    local ok,timeout=coroutine.resume(h.co,...)
    assert(ok,timeout)
    if not h.allowErr then same(h.err,"","arcade stderr") end
    h.timeout=timeout
  end
  h.rows=function(addr,x,y,w,hh)
    local s=assert(screens[addr]);local out={}
    for yy=y,y+hh-1 do
      local row=s.rows[yy] or {};local cells={}
      for xx=x,x+w-1 do cells[#cells+1]=row[xx] or " " end
      out[#out+1]=table.concat(cells)
    end;return table.concat(out,"\n")
  end
  h.styles=function(addr,x,y,w,hh)
    local s=screens[addr];local out={}
    for yy=y,y+hh-1 do for xx=x,x+w-1 do out[#out+1]=(s.styles[yy] or {})[xx] or "-" end end
    return table.concat(out,"|")
  end
  h.all=function(addr)return h.rows(addr,1,1,160,46)end
  h.sees=function(addr,needle) return h.all(addr):find(needle,1,true)~=nil end
  h.expect=function(addr,needle)assert(h.sees(addr,needle),"missing on "..addr..": "..needle.."\n"..h.all(addr))end
  h.ev=function(...)h.time=h.time+0.001;pump(...) end
  h.touch=function(addr,x,y,who,button) h.ev("touch",addr,x,y,button or 0,who) end
  h.key=function(k,who,addr)h.ev("key_down",addr or K,0,keys[k],who or A);h.ev("key_up",addr or K,0,keys[k],who or A)end
  h.tick=function(delta) h.time=h.time+(delta or h.timeout or 0.1);pump() end
  h.start=function(...)pump(...);return h end
  h.stop=function()
    if coroutine.status(h.co)~="dead" then h.ev("interrupted") end
    same(coroutine.status(h.co),"dead","shutdown")
    same(bound,P,"restore launch binding");same(blink,true,"restore blink");same(h.active,opt.active or 0,"restore active buffer")
    for addr,s in pairs(screens) do
      local o=initial[addr]
      for _,f in ipairs({"w","h","vw","vh","d","fg","fgp","bg","bgp","precise"}) do same(s[f],o[f],addr.." restore "..f)end
      if s.d~=1 then for j=0,15 do same(s.pal[j],o.pal[j],"restore palette slot "..j.." on "..addr)end end
    end
  end
  h.remove=function(addr)screens[addr]=nil;h.ev("component_removed",addr,"screen")end
  h.s=screens
  return h
end

local cases={}
local function test(name,f)cases[#cases+1]={name,f}end
local function run()
  local passed,failed=0,0
  for _,c in ipairs(cases) do
    local ok,err=xpcall(c[2],debug.traceback)
    if ok then passed=passed+1;print("PASS "..c[1]) else failed=failed+1;print("FAIL "..c[1].."\n"..err) end
  end
  print(("%d passed; %d failed (%s)"):format(passed,failed,_VERSION))
  if failed>0 then os.exit(1)end
end

test("one-screen: mouse/keyboard library, isolated keyboard, 24x16 Snake, record and 45s pause expiry",function()
  local h=mk();h.start()
  h.expect(P,"ЗМЕЙКА");h.expect(P,"МОРСКОЙ")
  local menu=h.all(P)
  h.touch(P,110,23,A);h.expect(P,"МОРСКОЙ");assert(not h.sees(P,"ПАРТИЯ ИДЁТ"))
  h.key("left");h.key("enter");h.expect(P,"ПАРТИЯ ИДЁТ");h.expect(P,A)
  -- Original board covers rows 8..39 and columns 7..102, 4x2 characters per cell.
  local width=96;local strip=h.rows(P,7,10,width,1);assert(strip:find("████",1,true));same(un.len(strip),width)
  local idle=h.all(P);h.key("p","Other");same(h.all(P),idle,"nonowner was able to pause Snake")
  h.key("p",A,L);same(h.all(P),idle,"secondary keyboard controlled Snake")
  h.key("p");h.expect(P,"ПАРТИЯ НА ПАУЗЕ");h.tick(44);h.expect(P,"ПАРТИЯ НА ПАУЗЕ")
  h.tick(1.05);h.expect(P,"МОРСКОЙ")
  h.touch(P,30,20,A);h.expect(P,"ПАРТИЯ ИДЁТ")
  h.key("q");h.expect(P,"МОРСКОЙ");h.stop()
  same(h.files[record],"11\n","unchanged Snake record")
end)
test("Snake: WASD, wall collision, compact Cyrillic Т stem, keyboard replay",function()
  local h=mk();h.start();h.key("enter");h.key("w")
  for i=1,12 do h.tick(0.7);if h.sees(P,"Столкновение") then break end end
  h.expect(P,"Столкновение со стеной")
  local found=false
  for y=1,43 do for x=1,157 do
    if h.rows(P,x,y,4,4)=="▀█▀▀\n █  \n █  \n ▀  " then found=true;break end
  end;if found then break end end
  assert(found,"compact Т glyph missing its stem in the rendered result dialog")
  h.key("enter");h.expect(P,"ПАРТИЯ ИДЁТ");h.key("q");h.stop()
end)
test("preview: single-block monitor remains usable; original 1-bit primary restored",function()
 local h=mk({preview=true,firstDepth=1});h.start("--preview");h.expect(P,"МОРСКОЙ");h.stop()
end)
test("two monitors: preserve separate custom palettes/depth/viewport, no idle repaint",function()
  local h=mk({two=true});h.start()
  for _,addr in ipairs({P,Q}) do local s=h.s[addr];same(s.w,160);same(s.h,46);same(s.d,8);same(s.setup,16,"palette installed once") end
  local initial=h.draws
  for i=1,3 do h.tick(1)end
  same(h.draws,initial,"idle library kept repainting")
  h.touch(P,30,20,A);h.expect(P,"ПАРТИЯ ИДЁТ");assert(not h.sees(Q,A),"solo owner leaked to other screen")
  h.key("q");h.expect(P,"МОРСКОЙ");h.stop()
end)

local mineX,foeX,top,cw,ch=9,87,12,6,2
local buttons={join={9,38},turn={9,38},place={37,38},undo={65,38},clear={93,38},
  ready={141,38},auto={120,38},fire={9,38},again={9,38},leave={140,44}}
local function press(h,side,k,name) local b=assert(buttons[k]);h.touch(side,b[1],b[2],name or (side==P and A or B)) end
local function gridTouch(h,side,own,x,y,name)
  h.touch(side,(own and mineX or foeX)+(x-1)*cw+2,top+(y-1)*ch,name or (side==P and A or B))
end
local function grid(h,side,own) return h.rows(side,own and mineX or foeX,top,cw*10,ch*10)end
local function cell(h,side,own,x,y)
  return h.rows(side,(own and mineX or foeX)+(x-1)*cw,top+(y-1)*ch,cw,ch)
end
local fleet={{1,1,4},{6,1,3},{1,3,3},{5,3,2},{8,3,2},{1,5,2},{4,5,1},{6,5,1},{8,5,1},{10,5,1}}
local function place(h,side,x,y)gridTouch(h,side,true,x,y);press(h,side,"place")end
local function join(h)
  h.touch(P,110,23,A);h.expect(P,"ЗАНЯТЬ МЕСТО");h.expect(Q,"ЗАНЯТЬ МЕСТО")
  press(h,P,"join",A)
  press(h,Q,"join",A);assert(not h.sees(Q,"ПОВОРОТ"),"same nickname claimed both seats")
  press(h,Q,"join",B);h.expect(P,"ПОВОРОТ");h.expect(Q,"ПОВОРОТ")
end
local function placeFleet(h,side)
 for _,ship in ipairs(fleet) do place(h,side,ship[1],ship[2])end
end
local function fire(h,side,x,y)
 gridTouch(h,side,false,x,y);press(h,side,"fire")
end

test("two-seat: nickname/address/mouse button isolation, geometry, rotation, bounds, touching, undo and clear",function()
  local h=mk({two=true});h.start();join(h)
  local original=grid(h,P,true);local enemyInitial=grid(h,Q,false)
  gridTouch(h,P,true,1,1,B);press(h,P,"place",B);same(grid(h,P,true),original,"wrong owner on own surface")
  h.touch("unknown-screen",mineX+2,top+1,A);same(grid(h,P,true),original,"unmapped screen")
  h.touch(P,mineX+2,top, A,1);same(grid(h,P,true),original,"right click altered fleet")
  h.touch(P,mineX-1,top,A);press(h,P,"place");same(grid(h,P,true),original,"outside click")
  press(h,P,"ready");h.expect(P,"ПОВОРОТ") -- incomplete fleet
  gridTouch(h,P,true,10,1);press(h,P,"place");h.expect(P,"КОРАБЛИ: 0 ИЗ 10")
  -- Rotating at J1 produces a valid vertical ship (J1..J4); J5 stays water.
  press(h,P,"turn");press(h,P,"place")
  local v1=cell(h,P,true,10,1);local v4=cell(h,P,true,10,4)
  assert(v1:find("■",1,true) and v4:find("■",1,true),"vertical placement at border")
  assert(not cell(h,P,true,10,5):find("■",1,true),"vertical length must equal four")
  press(h,P,"undo");same(grid(h,P,true),original,"undo must remove only placed ship")
  -- Reset orientation and any pending selection after the undo.
  press(h,P,"turn");press(h,P,"clear");place(h,P,1,1)
  local placed=cell(h,P,true,1,1);assert(placed:find("■",1,true),"valid horizontal ship missing")
  for _,bad in ipairs({{4,1},{5,1},{5,2},{1,2}}) do
    place(h,P,bad[1],bad[2]);h.expect(P,"КОРАБЛИ: 1 ИЗ 10");assert(not cell(h,P,true,6,2):find("■",1,true),"illegal neighboring ship accepted")
  end
  -- Proof the diagonal error didn't advance: after undo the fleet is empty.
  press(h,P,"undo");press(h,P,"clear");same(grid(h,P,true),original,"clear did not empty placement")
  same(grid(h,Q,false),enemyInitial,"opponent target grid disclosed placement")
  h.stop()
end)

test("two-seat: confirmed shots, private boards, turns, sink, 20-hit victory, replay and library (all by mouse)",function()
  local h=mk({two=true});h.start();join(h)
  local hidden=grid(h,P,false);local hiddenColor=h.styles(P,foeX,top,cw*10,ch*10);placeFleet(h,Q);h.expect(Q,"КОРАБЛИ: 10 ИЗ 10");same(grid(h,P,false),hidden,"opponent deployment was revealed")
  same(h.styles(P,foeX,top,cw*10,ch*10),hiddenColor,"opponent deployment leaked via colors")
  for _,side in ipairs({P,Q}) do
    same(h.styles(side,9,8,1,1),tostring(0x69C7FF)..":"..tostring(0x0C1628),"fleet heading contrast / per-binding color cache")
  end
  placeFleet(h,P);press(h,P,"ready");assert(not h.sees(P,"ВАШ ХОД"),"started before second ready")
  press(h,Q,"ready");h.expect(P,"НАЧАТЬ БОЙ");press(h,P,"fire");h.expect(P,"ВАШ ХОД")
  local pristine=cell(h,P,false,1,1);local qPrivate=cell(h,Q,true,1,1)
  assert(qPrivate:find("■",1,true),"owner can't see fleet")
  assert(not pristine:find("■",1,true),"hidden fleet disclosed before shot")
  h.expect(P,A.."   /   "..B);h.expect(Q,B.."   /   "..A)
  local qShots=grid(h,Q,false)
  fire(h,Q,10,10);same(grid(h,Q,false),qShots,"inactive side shot")
  gridTouch(h,P,false,10,10);h.expect(P,"ОГОНЬ: К10")
  press(h,P,"fire",B);h.expect(P,"ВАШ ХОД")
  press(h,P,"fire");h.expect(Q,"ВАШ ХОД")
  local miss=cell(h,P,false,10,10);assert(miss:find("o",1,true),"miss is missing its marker")
  fire(h,Q,1,1);h.expect(Q,"ВАШ ХОД");assert(cell(h,Q,false,1,1):find("×",1,true),"hit has no marker")
  fire(h,Q,10,10);h.expect(P,"ВАШ ХОД")
  for n,s in ipairs(fleet) do
    for x=s[1],s[1]+s[3]-1 do
      if n==1 and x==2 then
        local before=grid(h,Q,true);fire(h,P,1,1);same(grid(h,Q,true),before,"repeat shot altered opponent grid");h.expect(P,"ВАШ ХОД")
      end
      fire(h,P,x,s[2]);if n<10 then h.expect(P,"ВАШ ХОД") end
    end
    if n==1 then assert(cell(h,P,false,1,1):find("#",1,true),"sunk ship lacks distinct marker") end
  end
  h.expect(P,"ПОБЕДА");h.expect(Q,"ПОРАЖЕНИЕ")
  same(h.files[record],"11\n","Battleship wrote Snake's record")
  press(h,P,"again");press(h,Q,"again");
  assert(not h.sees(P,"ПОБЕДА") and not h.sees(Q,"ПОРАЖЕНИЕ"),"result persisted into rematch")
  h.expect(P,"КОРАБЛИ: 0 ИЗ 10");h.expect(Q,"КОРАБЛИ: 0 ИЗ 10")
  for _,side in ipairs({P,Q}) do for _,own in ipairs({true,false}) do local g=grid(h,side,own);assert(not g:find("[o#]") and not g:find("×",1,true) and not g:find("■",1,true),"old markers in new match") end end
  press(h,P,"leave");h.expect(P,"МОРСКОЙ");assert(not h.sees(Q,"ПОРАЖЕНИЕ"))
  h.stop()
end)

test("Snake: first eaten cell writes the existing record format/path; save is isolated from other files",function()
  local h=mk({record="0\n",firstFruit=198});h.files["untouched"]="pen"
  h.start();h.key("enter");h.tick(0.70);h.key("q");h.stop()
  same(tonumber(h.files[record]),1,"Snake record after eating first fruit")
  same(h.files[record..".tmp"],nil,"completed save left temporary file")
  same(h.files["untouched"],"pen")
end)
test("Battleship: second screen disappears; local player can still return to Snake",function()
  local h=mk({two=true});h.start();join(h);h.remove(Q)
  if not h.sees(P,"МОРСКОЙ") or h.sees(P,"ПОВОРОТ") then press(h,P,"leave")end
  h.touch(P,30,20,A);h.expect(P,"ПАРТИЯ ИДЁТ");h.stop()
end)
test("unusable second monitor does not take down the one-player console",function()
  for _,opt in ipairs({{two=true,overlap=true},{two=true,smallSecond=true}})do
    local h=mk(opt);h.start()
    h.touch(P,110,23,A);assert(not h.sees(P,"ЗАНЯТЬ МЕСТО"),"unusable second monitor produced a join flow")
    h.touch(P,30,20,A);h.expect(P,"ПАРТИЯ ИДЁТ");h.key("q");h.stop()
  end
end)

test("precise zero-based touches, last pixel of grid; inactivity exit releases both seats",function()
  local h=mk({two=true,precise=true});h.start()
  local function at(side,x,y,name)h.touch(side,x-0.01,y-0.01,name)end
  at(P,155,36,A);h.expect(P,"ЗАНЯТЬ МЕСТО");h.expect(Q,"ЗАНЯТЬ МЕСТО")
  at(P,30,39,A);at(Q,30,39,B);h.expect(P,"ПОВОРОТ")
  local start=grid(h,P,true)
  at(P,69,32,A);same(grid(h,P,true),start,"one-past-edge precise click")
  at(P,68,31,A);assert(cell(h,P,true,10,10):find("!",1,true),"bottom-right precise sample missed К10")
  h.tick(300.1);h.expect(P,"ВЫБОР ИГРЫ");h.expect(Q,"ОЖИДАНИЕ");h.stop()
end)
test("explicit secondary resolves three walls; absent/ambiguous/same-address never selects the wrong one",function()
  for _,argv in ipairs({{},{"--secondary="..P},{"--secondary=absent"},{"--secondary="..Q}})do
    local h=mk({two=true,third=true,active=7});h.start(table.unpack(argv))
    if argv[1]=="--secondary="..Q then
      h.expect(Q,"ОЖИДАНИЕ");h.key("right");h.key("enter");h.expect(P,"ЗАНЯТЬ МЕСТО");h.expect(Q,"ЗАНЯТЬ МЕСТО")
    else
      h.touch(P,110,23,A);h.expect(P,"Морской бой недоступен");same(h.s[Q].draw,0,"ambiguous or unmatched monitor was drawn on")
    end
    h.stop()
  end
end)
test("bounded automatic fleet: standard ship lengths, no orthogonal/diagonal contact, owner-only reveal",function()
  local h=mk({two=true});h.start();join(h);local hidden=grid(h,Q,false);press(h,P,"auto")
  same(grid(h,Q,false),hidden,"autoplace disclosed fleet")
  h.expect(P,"КОРАБЛИ: 10 ИЗ 10")
  local occupied={};local count=0
  local function id(x,y)return y*100+x end
  for y=1,10 do for x=1,10 do if cell(h,P,true,x,y):find("■",1,true) then occupied[id(x,y)]=true;count=count+1 end end end
  same(count,20,"autoplaced decks")
  local lengths,seen={},{}
  local function group(x,y,parts)
    if not occupied[id(x,y)] or seen[id(x,y)] then return end
    seen[id(x,y)]=true;parts[#parts+1]={x,y}
    group(x-1,y,parts);group(x+1,y,parts);group(x,y-1,parts);group(x,y+1,parts)
  end
  for y=1,10 do for x=1,10 do
    if occupied[id(x,y)] then
      for _,dy in ipairs({-1,1}) do for _,dx in ipairs({-1,1}) do assert(not occupied[id(x+dx,y+dy)],"diagonal contact")end end
      if not seen[id(x,y)] then local parts={};group(x,y,parts);lengths[#lengths+1]=#parts end
    end
  end end
  table.sort(lengths);same(table.concat(lengths,","),"1,1,1,1,2,2,2,3,3,4","fleet composition");h.stop()
end)
test("failed secondary bind: no private writes are made on primary and solo remains playable",function()
  local h=mk({two=true});h.start();join(h)
  local original=h.s[Q].draw
  h.failBind=Q
  local leaked=false
  h.observeSet=function(addr,x,y,t)
    if addr==P and (t:find("КАПИТАН 02",1,true) or t:find("  +  │",1,true)) then leaked=true end
  end
  gridTouch(h,Q,true,1,1,B);assert(not leaked,"seat 2 private preview drawn on seat 1 after failed bind")
  h.expect(P,"ВЫБОР ИГРЫ");same(h.s[Q].draw,original,"unexpected secondary writes after failed bind")
  h.touch(P,30,20,A);h.expect(P,"ПАРТИЯ ИДЁТ")
  -- Transient error: the physical display is reachable again when OpenOS exits.
  h.failBind=nil;h.stop()
end)

run()
