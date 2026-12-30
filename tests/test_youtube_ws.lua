-- Согласование и восстановление окна в профиле Googlevideo.
local root = arg[0]:match("^(.*)/tests/") or "."
VERDICT_MODIFY = 2
TH_FIN, TH_SYN, TH_RST, TH_ACK = 1, 2, 4, 16
TCP_KIND_SCALE, TCP_KIND_MD5, TCP_KIND_AO = 3, 19, 29
bitand = (bit or bit32 or {}).band or assert(load("return function(x,y) return x & y end"))()
local ready = {}
function stat(p) return ready[p] end
function instance_cutoff(c) c.done=true end
function find_tcp_option(t,k)
    for i,o in ipairs(t or {}) do if o.kind==k then return i end end
end
function u32add(a,b) return (a+b)%4294967296 end
function seq_gt(a,b) return a~=b and (a-b)%4294967296 < 2147483648 end
function wssize(_,d)
    assert(d.arg.wsize=="1")
    d.scale=d.arg.scale or "unchanged"
    return VERDICT_MODIFY
end
dofile(root.."/files/lua/z2k-youtube-ws.lua")
local function flow(v6)
    local dis={payload="hello",tcp={th_seq=555,th_ack=9001,th_flags=TH_ACK,th_win=64000,th_dport=443,options={{kind=TCP_KIND_SCALE,data="\7"}}}}
    if v6 then dis.ip6={ip6_dst=string.rep("\0",15).."\1",ip6_nxt=6}
    else dis.ip={ip_dst="\192\0\2\1"} end
    return {},{dis=dis,outgoing=true,ifin="lan",ifout="wan",l7payload="tls_client_hello",
        arg={wsize="1",scale="1"},track={hostname="r.googlevideo.com",
        pos={server={tcp={seq0=123}}},lua_state={}}}
end
for _,v6 in ipairs({false,true}) do
    local c,d=flow(v6)
    -- При позднем SNI WS не пытается менять уже согласованный сдвиг.
    assert(z2k_ws_compensate(c,d)==nil)
    assert(z2k_ws_window(c,d)==VERDICT_MODIFY and d.scale=="unchanged")
    assert(d.dis.payload=="hello" and d.arg.scale=="1")
    for _,ok in ipairs({false,true}) do
        ready["/var/run/z2k-ws."..(v6 and "6" or "4")] = ok and {} or nil
        c,d=flow(v6)
        d.dis.payload,d.dis.tcp.th_flags,d.l7payload="",TH_SYN,"empty"
        assert(z2k_ws_compensate({},d)==nil)
        assert(z2k_ws_window({},d)==VERDICT_MODIFY)
        assert(d.scale==(ok and "1" or "unchanged"))
        d.dis.payload,d.dis.tcp.th_flags,d.l7payload="hello",TH_ACK,"tls_client_hello"
        ready={}
        z2k_ws_compensate({},d)
        assert(z2k_ws_window({},d)==VERDICT_MODIFY and d.scale==(ok and "1" or "unchanged"))
    end
end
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
        assert(z2k_ws_window(c,d)==VERDICT_MODIFY)
        d.dis.payload,d.l7payload="","empty"
        tcp.th_ack=u32add(tcp.th_ack,1)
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

-- Не открывать окно при повторе ClientHello, старом или дублированном ACK.
for _,v6 in ipairs({false,true}) do
    for _,kind in ipairs({"normal","cold","no-queue","refused","lost","scale-one"}) do
        local ctx,d=flow(v6)
        local t=d.dis.tcp
        local full=kind=="normal"
        local first=4294967295
        ready["/var/run/z2k-ws."..(v6 and "6" or "4")] = kind~="no-queue" and {} or nil
        if kind~="cold" then
            d.dis.payload,t.th_flags="",TH_SYN
            if kind=="scale-one" then t.options[1].data=string.char(1) end
            z2k_ws_compensate(ctx,d)
            z2k_ws_window(ctx,d)
            d.outgoing=false
            t.th_flags,t.th_ack,t.th_seq=TH_SYN+TH_ACK,556,first-1
            t.options=kind=="refused" and {} or {{kind=TCP_KIND_SCALE,data=string.char(4)}}
            if kind~="lost" then z2k_ws_compensate(ctx,d) end
        end
        d.outgoing=true
        d.dis.payload,t.th_flags,t.options,t.th_ack="first",TH_ACK,{},first
        z2k_ws_compensate(ctx,d)
        z2k_ws_window(ctx,d)
        local function ack(n,win,bytes,expected)
            t.th_ack,t.th_win,d.dis.payload=n,win,bytes
            local verdict=z2k_ws_compensate(ctx,d)
            assert(t.th_win==expected,kind.." ack="..n.." expected="..expected.." got="..t.th_win)
            assert(verdict==(expected~=win and VERDICT_MODIFY or nil))
        end
        ack(first,500,"first",1)
        ack(first,500,"rest",1)
        ack(first,500,"",1)
        ack(first-1,500,"",1)
        ack(first,0,"",0)
        ack(first,1,"",1)
        ack(first,65535,"",1)
        ack(0,500,"",full and 32000 or 500)
        ack(first,500,"",full and 32000 or 500)
        ack(19,5000,"",full and 65535 or 5000)
        ack(20,0,"",0)
    end
end
print("[PASS] WS holds retransmits until the response ACK, including wrap at 2^32")

-- У клиента в момент отправки запроса мог закончиться приёмный буфер.
-- Сохраняем ноль, но узкое окно не должно вернуться после ответа.
do
    local c,d=flow()
    local t=d.dis.tcp
    d.track.lua_state.ws_window={confirmed=true,factor=64}
    t.th_win=0
    assert(not z2k_ws_window(c,d) and t.th_win==0)
    assert(c.done,"first zero-window request must finish wssize")
    d.dis.payload,t.th_win="",500
    assert(z2k_ws_compensate({},d)==VERDICT_MODIFY and t.th_win==1)
    t.th_win,t.th_ack=500,t.th_ack+1
    assert(z2k_ws_compensate({},d)==VERDICT_MODIFY and t.th_win==32000)
    assert(not z2k_ws_window({},d) and t.th_win==32000)
end
-- На общем IP при переходе к профилю другого сайта заканчиваем
-- ожидание, при этом компенсация уже согласованного масштаба остаётся.
do
    local c,d=flow()
    local t=d.dis.tcp
    d.track.lua_state.ws_window={confirmed=true,factor=64}
    assert(z2k_ws_window(c,d)==VERDICT_MODIFY)
    t.th_win=500
    assert(z2k_restore_wscale({},d)==VERDICT_MODIFY and t.th_win==32000)
    t.th_win=500
    assert(z2k_ws_compensate({},d)==VERDICT_MODIFY and t.th_win==32000)
    assert(not z2k_ws_window({},d))
end
print("[PASS] zero-window request and a shared IP profile change cannot restart WS")
