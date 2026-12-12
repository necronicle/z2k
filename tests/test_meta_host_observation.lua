-- Exercise the circular wrapper without loading nfqws2 or queueing packets.
local output = assert(os.getenv("Z2K_META_HOSTS_FILE"))
local pending, dns_poll = nil, nil
function timer_set(name, callback, milliseconds, oneshot)
  if name == "z2k_meta_dns" then
    assert(milliseconds > 0 and not oneshot)
    dns_poll = callback
    return
  end
  assert(name and milliseconds > 0 and oneshot and not pending)
  pending = callback
end

function getpid() return 1 end

function circular() return 7 end
dofile("files/lua/z2k-state-persist.lua")

local function observe(host, payload, outgoing, hostname_is_ip)
  assert(circular(nil, {
    outgoing = outgoing ~= false,
    l7payload = payload or "tls_client_hello",
    track = { hostname = host, hostname_is_ip = hostname_is_ip },
  }) == 7, "observer changed the circular verdict")
end

local function read_output()
  local f = io.open(output, "r")
  if not f then return nil end
  local content = f:read("*a")
  f:close()
  return content
end

local function publish()
  local callback = assert(pending, "new Meta names did not schedule publication")
  pending = nil
  callback()
end

for _, hostname in ipairs({
  "i.instagram.com",
  "scontent.cdninstagram.com",
  "video-a.badfbcdn.net",
  "video-a.fbcdn.net.example",
  "uuid-netseer-ipaddr-assoc.xz.fbcdn.net",
  "video-netseer-ipaddr-assoc.xz.fbcdn.net",
  "random.cdninstagram.com",
  "video-a..fbcdn.net",
  "video-a.fbcdn.net.",
  "video-.fbcdn.net",
  "video-a.-edge.fbcdn.net",
  "video_a.fbcdn.net",
  "video-a.fbcdn.net\nvideo-injected.fbcdn.net",
  "video-" .. string.rep("x", 58) .. ".fbcdn.net",
  "video-" .. string.rep("x", 57) .. "." .. string.rep("a", 63) .. "."
    .. string.rep("b", 63) .. "." .. string.rep("c", 52) .. ".fbcdn.net",
}) do
  observe(hostname)
end
observe("video-direction.fbcdn.net", "tls_client_hello", false)
observe("video-marked-as-ip.fbcdn.net", "tls_client_hello", true, true)
observe("video-irrelevant-payload.fbcdn.net", "tls_server_hello")
assert(not pending and not read_output(), "unrelated or malformed input scheduled publication")

observe("SCONTENT-ONE.CDNINSTAGRAM.COM")
observe("video-two.edge.fbcdn.net", "quic_initial")
observe("scontent-three.whatsapp.net")
observe("SContent-one.CdnInstagram.Com")
assert(not read_output(), "the batch wrote before the flush timer")
publish()
assert(read_output() == "scontent-three.whatsapp.net\nvideo-two.edge.fbcdn.net\nscontent-one.cdninstagram.com\n")

observe("video-two.edge.fbcdn.net", "quic_initial")
assert(not pending, "retained retransmission caused another write")

local long_name = "video-" .. string.rep("x", 57) .. "." .. string.rep("a", 63) .. "."
  .. string.rep("b", 63) .. "." .. string.rep("c", 51) .. ".fbcdn.net"
assert(#long_name == 253)
observe("graph-fallback.instagram.com")
observe("test-gateway.instagram.com")
observe("i-fallback.instagram.com")
observe("img.video-a.fbcdn.net")
observe("api-edge.whatsapp.com", "quic_initial")
observe(long_name)
for i = 1, 9 do observe("service-" .. i .. ".instagram.com") end
publish()
local expected = {"test-gateway.instagram.com", "i-fallback.instagram.com", "graph-fallback.instagram.com"}
for i = 9, 1, -1 do expected[#expected + 1] = "service-" .. i .. ".instagram.com" end
expected[#expected + 1] = long_name
expected[#expected + 1] = "api-edge.whatsapp.com"
assert(read_output() == table.concat(expected, "\n") .. "\n", "app slots and eleven recent names")

local dns_dir = assert(os.getenv("Z2K_META_DNS_EVENTS_DIR"))
local function event_session(value)
  local f = assert(io.open(dns_dir .. "/session", "w"))
  assert(f:write(value, "\n"))
  f:close()
end
local function event_file(slot, content)
  local f = assert(io.open(dns_dir .. "/events." .. slot, "w"))
  assert(f:write(content))
  f:close()
end

event_session("1-2-3")
-- The same name is already in the shared window thanks to SNI.
event_file(1, "1-2-3 2 service-5.instagram.com\n")
event_file(0, "1-2-3 1 service-4.instagram.com\n")
assert(dns_poll)
dns_poll()
assert(not pending, "DNS repeats moved names already retained by TLS")
-- After eviction by either source, the next observation inserts the name.
for i = 1, 11 do observe("new-" .. i .. ".instagram.com") end
publish()
event_file(0, "1-2-3 3 service-4.instagram.com\n1-2-3 4 service-5.instagram.com")
dns_poll()
publish()
assert(read_output():find("graph%-fallback%.instagram%.com\nservice%-4%.instagram%.com\n"))
dns_poll()
assert(not pending, "a partial line or an already consumed event triggered publication")
event_session("1-2-4")
event_file(1, "1-2-4 1 service-5.instagram.com\n")
dns_poll()
publish()
assert(read_output():find("graph%-fallback%.instagram%.com\nservice%-5%.instagram%.com\n"))

for i=1,6 do observe("video-" .. i .. ".xx.fbcdn.net") end
publish()
local output_hosts = read_output()
assert(output_hosts:find("video-3.xx.fbcdn.net",1,true) and not output_hosts:find("video-2.xx.fbcdn.net",1,true))
print("[PASS] Meta hostname observation from circular")
