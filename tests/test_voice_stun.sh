#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
command -v lua >/dev/null || { echo '[SKIP] lua unavailable'; exit 0; }
lua - "${Z2K_FORK_DIR:-../zapret2-z2k-fork}/lua/zapret-lib.lua" <<'LUA'
VERDICT_DROP = 2
local f = assert(io.open('files/fake/quic_initial_hostingtrade_ru.bin','rb'))
quic_initial_hostingtrade_ru = f:read('*a')
f:close()
assert(#quic_initial_hostingtrade_ru == 1250)
local lib = io.open(arg[1])
if lib then
    lib:close()
    NFQWS2_COMPAT_VER = 6
    function bitnot(n) return -1-n end
    function bitxor() return 1 end
    getpid, gettid, clock_gettime = os.time, os.time, os.time
    function u16add(a,b) return (a+b)%65536 end
    dofile(arg[1])
    print('Using '..arg[1])
else
    function replay_first(d) return not d.replay or d.replay_piece == 1 end
    function blob(_,name) return _G[name] end
    function rawsend_payload_segmented(_,payload,_,opts)
        return rawsend_dissect({payload=payload},opts.rawsend)
    end
end
dofile('files/lua/z2k-modern-core.lua')
local calls, fail
function rawsend_dissect(dis, opts)
    calls[#calls+1]={dis.payload,opts}
    if fail == -#calls then error("send error") end
    return fail ~= #calls
end
local function run(proto, outgoing, failure, replay, ipv6)
    calls,fail={},failure
    local dis={udp={},payload='original'}
    if ipv6 then dis.ip6={} else dis.ip={ip_id=77} end
    local d={outgoing=outgoing,dis=dis,l7payload=proto,fwmark=88,ifout='wan',
             replay=replay,replay_piece=2,arg={blob='quic_initial_hostingtrade_ru',repeats='6'}}
    local v=z2k_voice_fake({},d)
    assert(dis.payload=='original')
    return v
end
for _,p in ipairs({'stun','discord_ip_discovery'}) do
    for _,v6 in ipairs({false,true}) do
        assert(run(p,true,nil,false,v6)==VERDICT_DROP and #calls==2)
        assert(calls[1][1]==quic_initial_hostingtrade_ru and calls[1][2].repeats==6)
        assert(calls[2][1]=='original' and calls[2][2].repeats==1)
        for _,c in ipairs(calls) do assert(c[2].fwmark==88 and c[2].ifout=='wan') end
    end
    for _,n in ipairs({1,2,-1,-2}) do assert(run(p,true,n)==nil and #calls==math.abs(n)) end
    assert(run(p,false)==nil and #calls==0)
    assert(run(p,true,nil,true)==nil and #calls==0)
end
for _,p in ipairs({'unknown','quic_initial','wireguard_data','dtls_client_hello'}) do
    assert(run(p,true)==nil and #calls==0)
end
print('[PASS] voice fake burst, original, send failure and payload guards')
LUA
