-- Отдельный профиль GooglevideoWS. Модель движка для проверки условий
-- первого повтора и выбора масштаба. Вызовы в сеть здесь подменены.
local root = arg[0]:match("^(.*)/tests/") or "."
VERDICT_MODIFY, VERDICT_DROP = 2, 1
TH_FIN, TH_SYN, TH_RST, TH_ACK = 1, 2, 4, 16
TCP_KIND_SCALE, TCP_KIND_MD5, TCP_KIND_AO = 3, 19, 29
bitand = (bit or bit32 or {}).band or assert(load("return function(x,y) return x & y end"))()
b_ipcache_hostname = true
local ready, sends, tick, reject = {}, {}, 1234, false
os.time = function() return tick end
function stat(p) return ready[p] end
function instance_cutoff(c) c.done=true end
function execution_plan_cancel(c) c.cancel=true end
function deepcopy(t)
    if type(t) ~= "table" then return t end
    local dst={}
    for k,v in pairs(t) do dst[k]=deepcopy(v) end
    return dst
end
function find_tcp_option(t,k)
    for i,o in ipairs(t or {}) do if o.kind==k then return i end end
end
function dis_reverse(d) d.reverse=true end
function rawsend_opts_base(d) return {ifout=d.ifout} end
function rawsend_dissect(d,opt)
    sends[#sends+1] = {dis=d,opt=opt}
    return not reject
end
function u32add(a,b) return (a+b)%4294967296 end
function wssize(_,d)
    assert(d.arg.wsize=="1")
    d.scale=d.arg.scale or "unchanged"
    return VERDICT_MODIFY
end
dofile(root.."/files/lua/z2k-youtube-ws.lua")
local function flow(v6)
    local dis={payload="hello",tcp={th_seq=555,th_flags=TH_ACK,th_win=64000,th_dport=443,options={{kind=TCP_KIND_SCALE,data="\7"}}}}
    if v6 then dis.ip6={ip6_dst=string.rep("\0",15).."\1",ip6_nxt=6}
    else dis.ip={ip_dst="\192\0\2\1"} end
    return {},{dis=dis,outgoing=true,ifin="lan",ifout="wan",l7payload="tls_client_hello",
        arg={wsize="1",scale="1"},track={hostname="r.googlevideo.com",
        pos={server={tcp={seq0=123}}},lua_state={}}}
end
for _,v6 in ipairs({false,true}) do
    local c,d=flow(v6)
    sends={}
    assert(z2k_ws_retry(c,d)==VERDICT_DROP and c.cancel and #sends==2)
    local a,b=sends[1],sends[2]
    assert(a.dis.reverse and a.dis.tcp.th_flags==TH_RST and a.opt.ifout=="lan")
    assert(not b.dis.reverse and b.dis.tcp.th_flags==TH_RST+TH_ACK and b.opt.ifout=="wan")
    assert(a.dis.payload=="" and #b.dis.tcp.options==0 and d.dis.payload=="hello")
    assert(z2k_ws_retry(c,d)==VERDICT_DROP and #sends==2)
    tick=tick+2
    assert(z2k_ws_retry(c,d)==nil and #sends==2)
    for _,ok in ipairs({false,true}) do
        ready["/var/run/z2k-ws."..(v6 and "6" or "4")] = ok and {} or nil
        c,d=flow(v6)
        d.dis.payload,d.dis.tcp.th_flags,d.l7payload="",TH_SYN,"empty"
        assert(z2k_ws_retry(c,d)==nil)
        assert(z2k_ws_compensate({},d)==nil)
        assert(z2k_ws_window({},d)==VERDICT_MODIFY)
        assert(d.scale==(ok and "1" or "unchanged"))
        d.dis.payload,d.dis.tcp.th_flags,d.l7payload="hello",TH_ACK,"tls_client_hello"
        assert(z2k_ws_retry(c,d)==nil and #sends==2)
        ready={}
        z2k_ws_compensate({},d)
        assert(z2k_ws_window({},d)==VERDICT_MODIFY and d.scale==(ok and "1" or "unchanged"))
    end
end
for _,skip in ipairs({
    function(d) d.track.hostname=nil end,
    function(d) d.track.pos.server=nil end,
    function(d) d.outgoing=false end,
    function(d) d.dis.frag=true end,
    function(d) d.dis.tcp.th_flags=TH_RST+TH_ACK end,
    function(d) d.dis.tcp.th_dport=8443 end,
    function(d) d.dis.tcp.options={{kind=TCP_KIND_MD5}} end,
    function(d) d.dis.tcp.options={{kind=TCP_KIND_AO}} end,
    function(d) d.l7payload="unknown" end,
    function(d) d.dis.payload="" end,
}) do
    sends={}
    local c,d=flow()
    skip(d)
    assert(z2k_ws_retry(c,d)==nil and not c.cancel and #sends==0)
end
b_ipcache_hostname=false
assert(z2k_ws_retry(flow())==nil and #sends==0)
b_ipcache_hostname=true
reject=true
local ctx,d=flow()
assert(z2k_ws_retry(ctx,d)==nil and #sends==1 and not ctx.cancel)
assert(z2k_ws_retry(ctx,d)==nil and #sends==1)
reject=false
tick=tick+11
for i=1,8 do assert(z2k_ws_retry(flow())==VERDICT_DROP) end
assert(z2k_ws_retry(flow())==nil)
tick=tick+10
assert(z2k_ws_retry(flow())==VERDICT_DROP)
print("[PASS] first ClientHello, repeated SYN, limits, IPv4/IPv6 and window continuity")

-- Первая запись кэша может устареть на общем IP. При смене профиля
-- компенсируем только уже согласованный масштаб, не начиная новый WS.
local c,other=flow()
other.track.pos.direct={tcp={scale=7}}
local tcp=other.dis.tcp
tcp.th_win=500
assert(z2k_restore_wscale(c,other)==nil and tcp.th_win==500)
other.track.lua_state.ws_window={confirmed=true,factor=64}
assert(z2k_restore_wscale({},other)==VERDICT_MODIFY and tcp.th_win==32000)
tcp.th_win=65535
z2k_restore_wscale({},other)
assert(tcp.th_win==65535)
tcp.th_win=0
z2k_restore_wscale({},other)
assert(tcp.th_win==0)
tcp.th_win=500
other.outgoing=false
assert(z2k_restore_wscale({},other)==nil and tcp.th_win==500)
other.outgoing=true
other.track.lua_state.ws_window.confirmed=false
assert(z2k_restore_wscale({},other)==nil and tcp.th_win==500)
print("[PASS] changed SNI on shared addresses")

-- Сквозной обмен SYN, SYN-ACK, первый запрос, ACK с окном 500.
-- На SYN сохраняется исходный сдвиг, ACK учитывает ответ сервера.
for _,v6 in ipairs({false,true}) do
    for _,case in ipairs({"ok","refused","lost","bad-ack","offload","signed","malformed"}) do
        local c,d=flow(v6)
        local tcp=d.dis.tcp
        local path="/var/run/z2k-ws."..(v6 and "6" or "4")
        ready[path]=case~="offload" and {} or nil
        d.dis.payload,d.l7payload,tcp.th_seq,tcp.th_flags="","empty",4294967295,TH_SYN
        assert(not z2k_ws_compensate(c,d))
        ready[path]=nil
        assert(not z2k_ws_compensate(c,d))
        z2k_ws_window(c,d)
        assert(d.scale==(case=="offload" and "unchanged" or "1"))
        d.outgoing=false
        tcp.th_flags,tcp.th_ack=TH_SYN+TH_ACK,case=="bad-ack" and 1 or 0
        tcp.options={{kind=TCP_KIND_SCALE,data="\6"}}
        if case=="refused" then tcp.options={} end
        if case=="signed" then tcp.options[2]={kind=TCP_KIND_AO} end
        if case=="malformed" then tcp.options[1].data="\15" end
        if case~="lost" then assert(not z2k_ws_compensate(c,d)) end
        d.outgoing=true
        tcp.options,tcp.th_flags,tcp.th_win={},TH_ACK,500
        assert(not z2k_ws_compensate(c,d) and tcp.th_win==500)
        d.dis.payload,d.l7payload="hello","tls_client_hello"
        assert(not z2k_ws_compensate(c,d) and tcp.th_win==500)
        d.dis.payload,d.l7payload="","empty"
        for _,win in ipairs({0,1,500,5000,65535}) do
            tcp.th_win=win
            local verdict=z2k_ws_compensate(c,d)
            local expected=case=="ok" and math.min(65535,win*64) or win
            assert(tcp.th_win==expected,case)
            assert(verdict==(expected~=win and VERDICT_MODIFY or nil),case)
        end
    end
end
print("[PASS] WS учитывает согласование масштаба, повтор SYN, IPv4 и IPv6")
