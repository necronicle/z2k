-- Run from the checkout under comparison. The shell profile test supplies the
-- same generated arguments used on a router. All packets and clocks are local.
local mode, config, stock_source = ...
assert(mode == 'original' or mode == 'release' or mode == 'candidate')
assert(os.getenv('Z2K_STATE_DIR_OVERRIDE') and os.getenv('Z2K_AUTOCIRCULAR_FALLBACK_OVERRIDE'))
local H = dofile('tests/lib/detector_harness.lua')
if mode == 'original' then
    dofile(assert(stock_source))
else
    dofile('files/lua/z2k-modern-core.lua')
    dofile('files/lua/z2k-state-persist.lua')
end
local pools = {}
local f = assert(io.open(config))
for fields in f:read('*a'):gmatch('%-%-lua%-desync=circular:([^%s]+)') do
    local opts = {}
    for field in fields:gmatch('[^:]+') do
        local key, value = field:match('^([^=]+)=(.*)$')
        opts[key or field] = value or true
    end
    pools[opts.key] = mode == 'original' and {key=opts.key} or opts
end
f:close()
local function packet(d, pool, final)
    d.arg = assert(pools[pool or 'yt_tcp'])
    d.plan = {{arg={strategy='1'}},{arg={strategy='2',final=final}},{arg={strategy='3'}}}
    circular(nil,d)
    return automate_host_record(d)
end
local function hello(host)
    local t = H.track(host)
    packet(H.tcp(t,true,1,H.client,'tls_client_hello'))
    return t
end
local function rst(t, final)
    local d = H.tcp(t,false,1,'','empty')
    d.dis.tcp.th_flags = TH_ACK + TH_RST
    return packet(d,nil,final)
end
local function scenario(name, expected, fn)
    H.reset()
    local index = ({original=1,release=2,candidate=3})[mode]
    local value = fn()
    print(name, value)
    H.eq(expected[index],value)
end
scenario('LG: ten attempts at recorded reconnect intervals', {1,1,1}, function()
    local rotations, prev = 0, 1
    for _,gap in ipairs({0,151,135,129,69,235,188,108,72,116}) do
        H.advance(gap)
        local t = hello('www.youtube.com')
        local h
        for _=1,8 do h=packet(H.tcp(t,true,1,H.client,'tls_client_hello',true)) end
        if h.nstrategy~=prev then rotations=rotations+1; prev=h.nstrategy end
    end
    print('  rotations',rotations)
    H.eq(mode=='original' and 0 or 3,rotations)
    return prev
end)
scenario('recognized early retransmissions after ServerHello',{2,1,2},function()
    local h
    for _=1,3 do
        local t=hello('after.example')
        packet(H.tcp(t,false,1,H.hello,'tls_server_hello'))
        packet(H.tcp(t,true,106,'next message','unknown'))
        for _=1,3 do h=packet(H.tcp(t,true,106,'next message','unknown',true)) end
    end
    return h.nstrategy
end)
scenario('three early RSTs interleaved with a successful sibling',{2,1,1},function()
    local host='video.example'
    rst(hello(host)); rst(hello(host))
    local good=hello('www.video.example')
    packet(H.tcp(good,false,1,H.hello,'tls_server_hello'))
    packet(H.tcp(good,false,4200,'response','unknown'))
    return rst(hello(host)).nstrategy
end)
scenario('three sibling failures rotate the shared domain',{1,2,2},function()
    for _,host in ipairs({'www.youtube.com','m.youtube.com','accounts.youtube.com'}) do
        rst(hello(host))
    end
    return packet(H.tcp(H.track('youtube.com'),true,1,H.client,'tls_client_hello')).nstrategy
end)
scenario('six ACKed ClientHellos with no TLS reply',{1,1,1},function()
    local h
    for _=1,6 do
        local t=H.track('silent.example')
        local d=H.tcp(t,true,1,H.client,'tls_client_hello')
        d.dis.tcp.th_seq=1000; d.dis.tcp.th_ack=2000; packet(d)
        d=H.tcp(t,false,1,'','empty')
        d.dis.tcp.th_seq=2000; d.dis.tcp.th_ack=1000+#H.client
        h=packet(d); H.advance(60)
    end
    H.eq(0,h.failure_counter or 0)
    return h.nstrategy
end)
scenario('QUIC Initial silence while TCP to same host succeeds',{1,2,2},function()
    local h
    for _=1,3 do
        h=packet(H.qstart(H.track('mixed.example')),'quic')
        local t=hello('mixed.example')
        packet(H.tcp(t,false,1,H.hello,'tls_server_hello'))
        local tcp=packet(H.tcp(t,false,4200,'content','unknown'))
        H.eq(1,tcp.nstrategy)
        H.advance(6)
    end
    return h.nstrategy
end)
scenario('nine parallel failed connections started on slot 1',{1,2,2},function()
    local ts={}
    for i=1,9 do ts[i]=hello('parallel.example') end
    local h
    for i=9,1,-1 do h=rst(ts[i]) end
    return h.nstrategy
end)
scenario('profile final on slot 2 after six RSTs',{2,3,2},function()
    local h
    for _=1,6 do h=rst(H.track('final.example'),true) end
    return h.nstrategy
end)
