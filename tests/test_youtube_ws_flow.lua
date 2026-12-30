-- Реальный план из генератора. Движок выбирает номер, отправку
-- отдельных сегментов заменяет счётчик из harness.lua.
local H = dofile("tests/lib/detector_harness.lua")
local fork = os.getenv("Z2K_FORK_DIR") or "../zapret2-z2k-fork"
dofile(fork.."/lua/zapret-antidpi.lua")
dofile("files/lua/z2k-modern-core.lua")
dofile("files/lua/z2k-youtube-ws.lua")
dofile("files/lua/z2k-state-persist.lua")
VERDICT_MODIFY, TCP_KIND_SCALE, TCP_KIND_MD5, TCP_KIND_AO = 2, 3, 19, 29
ntop = function(ip) return ip end
dissect_nld = function(h) return h:match("([^.]+%.[^.]+)$") end
instance_cutoff = function() end
local dir = assert(os.getenv("Z2K_MEDIA_DIR"))
local plan = {}
for line in io.lines(arg[1]) do
    if line:find("--name=GooglevideoWS ", 1, true) then
        for name,args in line:gmatch("%-%-lua%-desync=([%w_]+)([^ ]*)") do
            local t = {}
            for key,val in args:gmatch(":([%w_]+)=?([^:]*)") do t[key]=val end
            plan[#plan+1]={name=name, arg=t}
        end
    end
end
H.eq("z2k_ws_compensate",plan[1].name)
H.eq("z2k_ws_window",plan[2].name)
H.eq("circular",plan[3].name)
H.eq("gv_tcp",plan[3].arg.key)
local host = "rr1.googlevideo.com"
local function hello(v6, sport)
    local d = H.tcp(H.track(host),true,1,H.client,"tls_client_hello")
    if v6 then d.dis.ip=nil; d.dis.ip6={ip6_src="2001:db8::3",ip6_dst="2001:db8::4"}
    else d.dis.ip.ip_src="192.0.2.3"; d.dis.ip.ip_dst="192.0.2.4" end
    local tcp=d.dis.tcp
    tcp.th_win,tcp.options,tcp.th_dport,tcp.th_sport,tcp.th_ack=64000,{},443,sport or 50000,9001
    for i=1,2 do
        d.arg=plan[i].arg
        _G[plan[i].name]({},d)
    end
    H.eq(1,tcp.th_win)
    d.arg,d.plan=plan[3].arg,{}
    for i=4,#plan do d.plan[#d.plan+1]=plan[i] end
    H.executed=nil
    circular(nil,d)
    return automate_host_record(d)
end
H.test("WS, pin, independent rotation and one isolated media trial",function()
    local f=assert(io.open(dir.."/state.tsv","w"))
    f:write("gv_tcp\tgooglevideo.com|4\t17\t999\tfrozen\n")
    f:close()
    local pin=hello(false)
    H.eq(17,H.executed)
    H.eq(false,circular_rotate(pin))
    local rotating=hello(true)
    H.eq(1,H.executed)
    H.eq(true,circular_rotate(rotating))
    hello(true)
    H.eq(2,H.executed)
    f=assert(io.open(dir.."/request","w"))
    f:write("abc123 1010 192.0.2.3 61001 192.0.2.4 ",host," gv_tcp 25\n")
    f:close()
    hello(false,61001)
    H.eq(25,H.executed)
    local receipt=assert(io.open(dir.."/receipt","r"))
    H.eq("abc123 gv_tcp googlevideo.com|4 25 39",receipt:read("*l"))
    receipt:close()
    hello(false)
    H.eq(17,H.executed)
    H.eq(17,pin.nstrategy)
end)
-- Проходим настоящую wssize движка. Только контекст C и поступление
-- сегментов заменены стендом. На первом запросе wssize отключает себя.
H.test("engine wssize and WS across ClientHello retries and the first response ACK",function()
    u8,bu8=string.byte,string.char
    stat=function() return {} end
    local track=H.track(host)
    local ctx={{},{}}
    instance_cutoff=function(c,out)
        if out~=false then c.out=true end
        if out~=true then c.inc=true end
    end
    local function send(out,flags,seq,ack,win,options,payload,label)
        local d=H.tcp(track,out,seq,payload or "",label or "empty")
        local tcp=d.dis.tcp
        tcp.th_dport=out and 443 or 60088
        tcp.th_flags,tcp.th_seq,tcp.th_ack,tcp.th_win,tcp.options=flags,seq,ack,win,options or {}
        for i=1,2 do
            if (out and not ctx[i].out) or (i==1 and not out and not ctx[i].inc) then
                d.func_instance,d.arg=i,plan[i].arg
                _G[plan[i].name](ctx[i],d)
            end
        end
        return tcp.th_win
    end
    local offer={{kind=TCP_KIND_SCALE,data=string.char(7)}}
    H.eq(1,send(true,TH_SYN,3000,0,65000,offer))
    H.eq(1,offer[1].data:byte())
    H.eq(64000,send(false,TH_SYN+TH_ACK,9000,3001,64000,{{kind=TCP_KIND_SCALE,data=string.char(5)}}))
    H.eq(1,send(true,TH_ACK,3001,9001,500))
    H.eq(1,send(true,TH_PUSH+TH_ACK,3001,9001,500,nil,H.client,"tls_client_hello"))
    H.eq(true,ctx[2].out)
    H.eq(1,send(true,TH_PUSH+TH_ACK,3001,9001,500,nil,H.client,"tls_client_hello"))
    H.eq(1,send(true,TH_ACK,3001+#H.client,9001,500,nil,"more","unknown"))
    H.eq(1,send(true,TH_ACK,3005+#H.client,9001,500))
    H.eq(32000,send(true,TH_ACK,3005+#H.client,9003,500))
    H.eq(65535,send(true,TH_ACK,3005+#H.client,9010,4096))
    H.eq(0,send(true,TH_ACK,3005+#H.client,9030,0))
end)
H.finish()
