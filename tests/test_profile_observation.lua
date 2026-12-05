local H=dofile('tests/lib/detector_harness.lua')
-- C address formatter; host_ip and standard_hostkey remain the real engine Lua.
-- luacheck: globals ntop VERDICT_DROP instance_cutoff
-- luacheck: read globals payload_match_filter drop
ntop=function(addr) return addr end
local fork=os.getenv('Z2K_FORK_DIR') or '../zapret2-z2k-fork'
dofile(fork..'/lua/zapret-antidpi.lua')
dofile('files/lua/z2k-modern-core.lua')
VERDICT_DROP=1
instance_cutoff=function() end
local function profiles(path)
    local result={}
    for line in io.lines(path) do
        local range_in,range_out,payload='x','a','all'
        local instances,key={}
        for tok in line:gmatch('%S+') do
            if tok:match('^%-%-in%-range=') then range_in=tok:match('=(.*)')
            elseif tok:match('^%-%-out%-range=') then range_out=tok:match('=(.*)')
            elseif tok:match('^%-%-payload=') then payload=tok:match('=(.*)')
            elseif tok:match('^%-%-lua%-desync=') then
                local value=tok:match('=(.*)'); local fn=value:match('^[^:]+'); local arg={}
                for part in value:gmatch(':([^:]+)') do
                    local k,v=part:match('^([^=]+)=(.*)$')
                    arg[k or part]=v or true
                end
                local instance={func=fn,arg=arg,range_in=range_in,range_out=range_out,payload=payload}
                instances[#instances+1]=instance
                if fn=='circular' then key=arg.key end
            end
        end
        if key then result[key]=instances end
    end
    return result
end
local all=profiles(assert(os.getenv('Z2K_PROFILE_FIXTURE')))
local no_reset=profiles(assert(os.getenv('Z2K_PROFILE_NO_RESET')))
local timeout_off=profiles(assert(os.getenv('Z2K_PROFILE_TIMEOUT_OFF')))
local function circular_instance(pool)
    for _,ins in ipairs(assert(all[pool],pool)) do if ins.func=='circular' then return ins end end
    error('missing circular: '..pool)
end
H.test('every shipped TCP pool uses retrans=2, quorum 3, and the reset opt-out',function()
    for _,key in ipairs({'rkn_tcp','yt_tcp','gv_tcp','http_rkn'}) do
        local c=circular_instance(key)
        H.eq('2',c.arg.retrans); H.eq('3',c.arg.fails); H.eq(true,c.arg.reset)
        H.eq('-s5556',c.range_in); H.eq('all',c.payload)
        for _,ins in ipairs(no_reset[key]) do if ins.func=='circular' then H.eq(nil,ins.arg.reset) end end
    end
    H.eq('60',circular_instance('rkn_tcp').arg.time)
    H.eq('300',circular_instance('yt_tcp').arg.time)
    H.eq('300',circular_instance('gv_tcp').arg.time)
end)
H.test('QUIC drops only outgoing Initials, never replies or later packets',function()
    local checked=0
    for _,ins in ipairs(all.quic) do
        if ins.func=='drop' then
            checked=checked+1
            for _,out in ipairs({true,false}) do
                for _,kind in ipairs({'quic_initial','unknown'}) do
                    local d=H.udp(nil,out,'data',kind); d.arg=ins.arg; d.func_instance='drop_'..ins.arg.strategy
                    -- Фильтр --payload инстанса движок применяет до вызова функции
                    -- (plan_instance_execute_preapplied), поэтому и здесь он первый.
                    local v=payload_match_filter(kind,ins.payload) and drop(nil,d) or nil
                    H.eq(out and kind=='quic_initial' and VERDICT_DROP or nil,v)
                end
            end
        end
    end
    assert(checked>0,'missing replacement drop fixture')
end)
H.test('Discord observer sees replies and unknown data while fakes stay within outbound d4',function()
    local c=circular_instance('discord_udp')
    H.eq('a',c.range_in); H.eq('a',c.range_out); H.eq('all',c.payload)
    local d=H.udp(nil,true,'discovery','discord_ip_discovery'); d.arg=c.arg
    local h=H.step(d); h.failure_counter=2
    local reply=H.udp(d.track,false,'reply','unknown',1,2); reply.arg=c.arg
    H.step(reply); H.eq(nil,h.failure_counter)
    for _,ins in ipairs(all.discord_udp) do
        if ins.func~='circular' then
            H.eq('x',ins.range_in); H.eq('-d4',ins.range_out)
            local discovery_only = ins.arg.strategy=='3' and ins.arg.blob=='stun'
            H.eq(discovery_only and 'discord_ip_discovery' or 'discord_ip_discovery,stun',ins.payload)
        end
    end
end)
H.test('automatic service keys isolate names and families except the video CDN',function()
    for _,key in ipairs({'rkn_tcp','yt_tcp','gv_tcp','quic','http_rkn'}) do
        local arg=circular_instance(key).arg
        for _,host in ipairs({'www.youtube.com','api.discord.com','fonts.googleapis.com',
                'api.example.co.uk','rr1.googlevideo.com','googlevideo.com.example.org'}) do
            local root=(key=='gv_tcp' or key=='quic') and host=='rr1.googlevideo.com' and 'googlevideo.com' or host
            local d=H.tcp(H.track(host),true,1,'x'); d.arg=arg
            local hostkey=arg.hostkey and _G[arg.hostkey] or standard_hostkey
            H.eq(root..'|4',hostkey(d))
            H.eq(host,d.track.hostname)
            d.dis.ip=nil; d.dis.ip6={}; H.eq(root..'|6',hostkey(d))
        end
    end
end)
H.test('cross-host progress cannot erase earlier failures',function()
    for _,pair in ipairs({{'shop.alpha.co.uk','shop.beta.co.uk'},{'youtube.com','www.youtube.com'}}) do
        local arg=circular_instance('yt_tcp').arg
        local function step(host,out,seq,payload,kind,flags,track)
            local d=H.tcp(track or H.track(host),out,seq,payload,kind)
            d.arg=arg; d.dis.tcp.th_flags=flags or d.dis.tcp.th_flags
            return H.step(d)
        end
        local function fail() return step(pair[1],false,1,'','empty',TH_RST+TH_ACK) end
        fail(); local h=fail(); H.eq(2,h.failure_counter)
        local t=H.track(pair[2]); step(pair[2],false,1,H.hello,'tls_server_hello',nil,t)
        step(pair[2],false,4200,'content','unknown',nil,t)
        H.eq(2,h.failure_counter); fail(); H.eq(2,h.nstrategy)
    end
end)
H.test('a success on another domain cannot reset this domain failures',function()
    local arg=circular_instance('yt_tcp').arg
    local d=H.tcp(H.track('youtubei.googleapis.com'),true,1,H.client,'tls_client_hello'); d.arg=arg
    local h=H.step(d); h.failure_counter=2
    local other=H.tcp(H.track('www.youtube.com'),false,1,H.hello,'tls_server_hello'); other.arg=arg; H.step(other)
    other=H.tcp(other.track,false,4200,'new content'); other.arg=arg; H.step(other)
    H.eq(2,h.failure_counter)
end)
H.test('previously unprotected TCP fakes carry an invalid checksum',function()
    -- Номера после перенумерации 23.10.2026 (yt/gv 18 -> 26), вставки трёх плеч
    -- yt/gv на 2–4 25.10.2026 (yt/gv 26 -> 29) и перестановки по качеству
    -- 26.10.2026 (yt 29 -> 24, gv 29 -> 19). rkn здесь нет: с 30.10.2026 его пул —
    -- референсные наборы один в один, своих добавок фулинга в нём не бывает.
    -- Номера живут в пуле и переезжают с каждой перестановкой по качеству:
    -- 30.10.2026 пулы переставлены замером на линии владельца, yt 24 -> 38,
    -- gv 19 -> 23. rkn здесь нет: его плечи референсного набора своих добавок
    -- фулинга не несут.
    for key,num in pairs({yt_tcp='38',gv_tcp='23'}) do
        local checked=false
        for _,ins in ipairs(all[key]) do
            if ins.func=='fake' and ins.arg.strategy==num then
                H.eq(true,ins.arg.badsum); checked=true
            end
        end
        assert(checked,'missing fake '..key)
    end
end)
-- Слоты 6 и 11 до вставки трёх плеч на 2–4 (25.10.2026) стали 9 и 14, после
-- перестановки по качеству (26.10.2026) — 31 и 32.
-- 30.10.2026: в gv дописаны шесть плеч гугловой строки референсного набора, и
-- пул переставлен по замеру. Нумерация сплошная, а близнецы, различающиеся
-- только seqovl, переехали с 31 и 32 на 36 и 37.
H.test('GV slot 32 is distinct while the contiguous numbering is retained',function()
    local ids,slot6,slot11,mx={},nil,nil,0
    for _,ins in ipairs(all.gv_tcp) do
        if ins.arg.strategy then
            local n=tonumber(ins.arg.strategy); ids[n]=true
            if n>mx then mx=n end
        end
        if ins.func=='multisplit' and ins.arg.strategy=='36' then slot6=ins.arg end
        if ins.func=='multisplit' and ins.arg.strategy=='37' then slot11=ins.arg end
    end
    H.eq(39,mx)
    for i=1,mx do H.eq(true,ids[i]) end
    H.eq(nil,ids[mx+1])
    H.eq('1',slot6.seqovl); H.eq(nil,slot11.seqovl)
    H.eq(slot6.pos,slot11.pos)
end)
-- Exercise persistence with the hostkey arguments emitted by the real generator.
-- Testing the key helper and persistence separately misses a rejected helper.
dofile('files/lua/z2k-state-persist.lua')
local P=z2k_state_persist
local state_path=assert(os.getenv('Z2K_STATE_DIR_OVERRIDE'))..'/state.tsv'
local function fresh_state()
    os.remove(state_path)
    P._reset()
end
local function disk_strategy(key,host)
    local f=io.open(state_path)
    if not f then return nil end
    local result
    for line in f:lines() do
        local k,h,n=line:match('^([^\t]+)\t([^\t]+)\t(%d+)')
        if k==key and h==host then result=tonumber(n) end
    end
    f:close()
    return result
end
local function profile_initial(key,host)
    local d
    if key=='quic' then d=H.qstart(H.track(host))
    elseif key=='http_rkn' then d=H.tcp(H.track(host),true,1,'GET / HTTP/1.1\r\n\r\n','http_req')
    else d=H.tcp(H.track(host),true,1,H.client,'tls_client_hello') end
    d.arg=circular_instance(key).arg
    return d
end
H.test('GV nameless SYN and ServerHello create neither live nor persisted IP records',function()
    fresh_state()
    for _,kind in ipairs({'missing','empty','ip'}) do
        for _,family in ipairs({4,6}) do
            local d=profile_initial('gv_tcp','unused.example')
            d.target=family==6 and {ip6='2001:db8::1'} or {ip='192.0.2.1'}
            d.track.hostname=kind=='ip' and '192.0.2.1' or (kind=='empty' and '' or nil)
            d.track.hostname_is_ip=kind=='ip'
            if family==6 then d.dis.ip=nil; d.dis.ip6={} end
            d.dis.payload=''; d.dis.tcp.th_flags=TH_SYN; d.l7payload='unknown'
            H.eq(nil,H.step(d))
            d.outgoing=false; d.l7payload='tls_server_hello'; d.dis.payload=H.hello
            H.eq(nil,H.step(d))
            H.eq(nil,autostate.gv_tcp)
            P.flush()
            H.eq(nil,P._state().gv_tcp)
            local f=io.open(state_path)
            if f then local text=f:read('*a'); f:close(); assert(not text:find('gv_tcp',1,true)) end
            -- The same connection becomes eligible as soon as SNI is learned.
            d.track.hostname='c.youtube.com'; d.track.hostname_is_ip=false
            d.outgoing=true; d.l7payload='tls_client_hello'; d.dis.payload=H.client
            H.eq(1,H.step(d).nstrategy)
            P.flush()
            H.eq(1,disk_strategy('gv_tcp','c.youtube.com|'..family))
            fresh_state(); autostate={}
        end
    end
end)
H.test('GV service buckets rotate and persist independently in both families',function()
    fresh_state()
    for _,host in ipairs({'rr1.googlevideo.com','c.youtube.com'}) do
        for _,family in ipairs({4,6}) do
            local d=profile_initial('gv_tcp',host)
            if family==6 then d.dis.ip=nil; d.dis.ip6={} end
            local h=H.step(d)
            local root=host=='c.youtube.com' and 'c.youtube.com' or 'googlevideo.com'
            H.eq(root..'|'..family,z2k_service_hostkey(d))
            -- Real circular, three failed connections, native quorum => arm 2.
            for _=1,3 do
                circular_report_failure(h,{host_record=h,generation=h.generation,nstrategy=h.nstrategy},d.arg)
            end
            H.eq(2,H.step(d).nstrategy)
            P.flush()
            H.eq(2,disk_strategy('gv_tcp',root..'|'..family))
        end
    end
end)
H.test('other nameless service pools retain native IP fallback',function()
    fresh_state()
    for _,key in ipairs({'rkn_tcp','yt_tcp','http_rkn','quic'}) do
        local d=profile_initial(key,'unused.example'); d.track.hostname=nil
        d.target={ip='192.0.2.1'}
        local expected=standard_hostkey(d)
        assert(expected)
        H.eq(expected,z2k_service_hostkey(d))
        H.eq(1,H.step(d).nstrategy)
        P.flush(); H.eq(1,disk_strategy(key,expected))
    end
end)
H.test('generated RKN profile wires the TLS timeout and its opt-out',function()
    local arg=circular_instance('rkn_tcp').arg
    H.eq('1',arg.discord_tls_timeout)
    H.eq('10',arg.discord_tls_in_limit); H.eq('20',arg.discord_tls_out_limit)
    for _,ins in ipairs(timeout_off.rkn_tcp) do
        if ins.func=='circular' then H.eq(nil,ins.arg.discord_tls_timeout) end
    end
    for _,key in ipairs({'yt_tcp','gv_tcp','http_rkn','quic','discord_udp'}) do
        H.eq(nil,circular_instance(key).arg.discord_tls_timeout)
    end
end)
local function discord_waiting()
    local d=profile_initial('rkn_tcp','updates.discord.com')
    local hello=string.char(22,3,3,0,100,1,0,0,96,3,3)..string.rep('x',94)
    d.dis.payload=hello
    d.dis.tcp.th_seq=1000; d.dis.tcp.th_ack=9000; d.dis.tcp.th_dport=443
    d.track.pos.direct.pcounter=3
    local h,c=H.step(d)
    local ack=H.tcp(d.track,false,1,'','unknown'); ack.arg=d.arg
    ack.dis.tcp.th_ack=1000+#hello; ack.dis.tcp.th_seq=9000; ack.dis.tcp.th_sport=443
    ack.track.pos.direct.pcounter=2
    H.step(ack)
    return h,c
end
H.test('generated TLS timeout persists rotation and honors a disk freeze before expiry',function()
    fresh_state()
    local h,c
    for i=1,3 do h=discord_waiting(); H.advance(11) end
    H.eq(2,h.nstrategy); H.eq(3,#H.sent)
    H.eq(2,disk_strategy('rkn_tcp','updates.discord.com|4'))
    h,c=discord_waiting()
    local f=assert(io.open(state_path,'w'))
    f:write('rkn_tcp\tupdates.discord.com|4\t2\t1033\tfrozen\n'); f:close()
    H.advance(11)
    H.eq(2,h.final); H.eq(nil,c.failure); H.eq(3,#H.sent)
end)
H.test('generated host keys persist the selected strategy for every domain pool',function()
    fresh_state()
    for _,key in ipairs({'rkn_tcp','yt_tcp','gv_tcp','http_rkn','quic'}) do
        local host=key=='gv_tcp' or key=='quic'
        host=host and 'rr1.googlevideo.com' or 'api.example.co.uk'
        local d=profile_initial(key,host)
        local h=H.step(d)
        h.nstrategy=2
        H.step(profile_initial(key,host))
        P.flush()
        H.eq(2,disk_strategy(key,z2k_service_hostkey(d)))
    end
end)
H.test('generated host keys restore a frozen selection before executing a strategy',function()
    fresh_state()
    local f=assert(io.open(state_path,'w'))
    f:write('yt_tcp\tco.uk|4\t2\t1000\tfrozen\n')
    f:close()
    local h=H.step(profile_initial('yt_tcp','api.example.co.uk'))
    H.eq(2,H.executed)
    H.eq(2,h.nstrategy)
    H.eq(2,h.final)
    -- The IPv4 pin must not seed the separate IPv6 record.
    local d=profile_initial('yt_tcp','api.example.co.uk')
    d.dis.ip=nil; d.dis.ip6={}
    h=H.step(d)
    H.eq(1,h.nstrategy)
    H.eq(nil,h.final)
end)
H.test('a frozen domain pins its subdomains but not another pool',function()
    fresh_state()
    local f=assert(io.open(state_path,'w'))
    f:write('yt_tcp\tyoutube.com|4\t2\t1000\tfrozen\talt.example\n')
    f:write('gv_tcp\tgooglevideo.com|4\t3\t1000\tfrozen\n')
    f:close()
    for _,host in ipairs({'www.youtube.com','img.youtube.com','youtube.com'}) do
        local h=H.step(profile_initial('yt_tcp',host))
        H.eq(2,H.executed); H.eq(2,h.final)
    end
    H.eq(2,disk_strategy('yt_tcp','youtube.com|4'))
    H.eq(3,disk_strategy('gv_tcp','googlevideo.com|4'))
    local h=H.step(profile_initial('quic','www.youtube.com'))
    H.eq(nil,h.final)
end)
H.test('generated QUIC profile persists a timer rotation without another packet',function()
    fresh_state()
    local h
    for i=1,3 do h=H.step(profile_initial('quic','rr2.googlevideo.com')) end
    H.advance(6)
    H.eq(2,h.nstrategy)
    H.eq(2,disk_strategy('quic','googlevideo.com|4'))
end)
H.test('profile final survives repeated failures, a panel freeze and unfreeze',function()
    local function step()
        local d=profile_initial('yt_tcp','final.example')
        d.outgoing=false; d.dis.payload=''; d.dis.tcp.th_flags=TH_RST+TH_ACK
        d.plan={{arg={strategy='1'}},{arg={strategy='2',final=true}},{arg={strategy='3'}}}
        circular(nil,d)
        return automate_host_record(d)
    end
    fresh_state()
    for i=1,6 do step() end
    H.eq(2,step().nstrategy)
    local function set(mode)
        local f=assert(io.open(state_path,'w'))
        f:write('yt_tcp\tfinal.example|4\t1\t1000\t'..mode..'\n'); f:close()
        H.advance(4)
    end
    set('frozen')
    for i=1,4 do H.eq(1,step().nstrategy) end
    set('auto')
    for i=1,8 do step() end
    H.eq(2,step().nstrategy)
end)
H.test('restart restores exact automatic choices and exact freezes outrank a parent pin',function()
    fresh_state()
    local f=assert(io.open(state_path,'w'))
    f:write('yt_tcp\texample.org|4\t3\t1000\tauto\n')
    f:write('yt_tcp\tyoutube.com|4\t2\t1000\tfrozen\n')
    f:write('yt_tcp\tm.youtube.com|4\t3\t1000\tfrozen\n')
    f:close()
    local first=H.step(profile_initial('yt_tcp','new.example.org')); H.eq(1,first.nstrategy)
    H.eq(2,H.step(profile_initial('yt_tcp','www.youtube.com')).final)
    H.eq(3,H.step(profile_initial('yt_tcp','m.youtube.com')).final)
    local h=H.step(profile_initial('yt_tcp','example.org')); H.eq(3,h.nstrategy)
    for _=1,3 do
        local d=profile_initial('yt_tcp','new.example.org')
        d.outgoing=false; d.dis.payload=''; d.dis.tcp.th_flags=TH_RST+TH_ACK
        H.step(d)
    end
    P.flush(); autostate={}; P._reset()
    H.eq(2,H.step(profile_initial('yt_tcp','new.example.org')).nstrategy)
    H.eq(3,H.step(profile_initial('yt_tcp','example.org')).nstrategy)
end)
H.test('freezing a parent invalidates outstanding exact QUIC timeouts',function()
    fresh_state()
    local h
    for _=1,3 do h=H.step(profile_initial('quic','sub.example.net')) end
    local f=assert(io.open(state_path,'w'))
    f:write('quic\texample.net|4\t3\t1000\tfrozen\n'); f:close()
    H.advance(6)
    H.eq(nil,h.failure_counter); H.eq(1,h.nstrategy)
    H.eq(3,H.step(profile_initial('quic','sub.example.net')).final)
end)
H.test('disk freeze on the first packet coexists with a different profile final',function()
    fresh_state()
    local function write(mode)
        local f=assert(io.open(state_path,'w'))
        f:write('yt_tcp\tcold.example|4\t1\t1000\t'..mode..'\n'); f:close()
    end
    local function step()
        local d=profile_initial('yt_tcp','cold.example')
        local arg={}; for k,v in pairs(d.arg) do arg[k]=v end
        d.arg=arg; d.arg.fails='1'
        d.outgoing=false; d.dis.payload=''; d.dis.tcp.th_flags=TH_RST+TH_ACK
        d.plan={{arg={strategy='1'}},{arg={strategy='2',final=true}},{arg={strategy='3'}}}
        circular(nil,d); return automate_host_record(d)
    end
    write('frozen')
    local h=step(); H.eq(1,h.nstrategy); H.eq(1,h.final)
    write('auto'); H.advance(4); h=step(); H.eq(2,h.nstrategy); H.eq(2,h.final)
    H.eq(2,step().nstrategy)
end)
H.finish()
