local H = dofile((os.getenv("Z2K_FORK_DIR") or "../zapret2-z2k-fork").."/tests/harness.lua")
local dir = os.getenv("Z2K_MEDIA_DIR")
ntop = function(ip) return ip end
dissect_nld = function(h) return h:match("([^.]+%.[^.]+)$") end
dofile("files/lua/z2k-state-persist.lua")
local function packet(src, track)
    local d=H.tcp(track or H.track("i.ytimg.com"), true, 1, "request","tls_client_hello")
    d.arg.key="yt_tcp"
    d.dis.ip.ip_src=src
    d.dis.ip.ip_dst="192.0.2.4"
    d.dis.tcp.th_sport=61001
    d.dis.tcp.th_dport=443
    return d
end
local function request(n,untilTime)
    local f=assert(io.open(dir.."/request","w"))
    f:write("abc123 ",untilTime or 1010," 192.0.2.3 61001 192.0.2.4 i.ytimg.com yt_tcp ",n,"\n")
    f:close()
end
H.test("trial does not change concurrent LAN selection or persistence",function()
    request(2)
    local client=packet("192.0.2.11")
    local live=H.step(client)
    H.eq(1,H.executed)
    live.failure_counter=2
    local trial=packet("192.0.2.3")
    H.step(trial)
    H.eq(2,H.executed)
    H.eq(2,live.failure_counter)
    H.eq(1,live.nstrategy)
    local receipt=assert(io.open(dir.."/receipt","r"))
    H.eq("abc123 yt_tcp ytimg.com|4 2 3",receipt:read("*l"))
    receipt:close()
    os.remove(dir.."/request")
    H.step(packet("192.0.2.3",trial.track))
    H.eq(2,H.executed)
    H.step(packet("192.0.2.11",client.track))
    H.eq(1,H.executed)
    local s=z2k_state_persist._state()
    assert(not s.yt_tcp or not s.yt_tcp["ytimg.com|4"] or s.yt_tcp["ytimg.com|4"].strategy~=2)
end)
H.test("stale or unrelated request cannot affect a new connection",function()
    request(3,999)
    H.step(packet("192.0.2.3"))
    H.eq(1,H.executed)
    request(3)
    local d=packet("192.0.2.3")
    d.dis.ip.ip_dst="192.0.2.8"
    H.step(d)
    H.eq(1,H.executed)
end)
H.finish()
