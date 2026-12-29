-- У № 1 меняется каждый новый ClientHello, внутри одной попытки все
-- повторы передаются движку одним вызовом с неизменным телом.
local root = arg[0]:match("^(.*)/tests/") or "."
dofile(root.."/files/lua/z2k-modern-core.lua")
local changed, sent = 0, 0
function direction_cutoff_opposite() end
function direction_check(d) return d.outgoing end
function replay_first(d) return not d.replayed end
function blob(_, name)
    assert(name=="fake_default_tls")
    return "base"
end
function tls_mod_shim(_,data,mods,original)
    assert(data=="base" and mods=="rnd,dupsid,sni=www.google.com" and original=="hello")
    changed=changed+1
    return "modified"..changed
end
function rawsend_payload_segmented(d, bytes)
    sent=sent+1
    assert(d.arg.repeats=="7" and d.arg.tcp_ts=="-600000" and d.arg.ip_id=="zero")
    assert(bytes=="modified"..sent)
end
local d={arg={blob="fake_default_tls",tls_mod="rnd,dupsid,sni=www.google.com",
    repeats="7",tcp_ts="-600000",ip_id="zero"},dis={tcp={}},reasm_data="hello",
    l7payload="tls_client_hello",outgoing=true}
for i=1,2 do
    assert(z2k_tls_repeat({},d)==nil)
    assert(changed==i and sent==i)
end
d.replayed=true
z2k_tls_repeat({},d)
d.replayed=false
d.outgoing=false
z2k_tls_repeat({},d)
d.outgoing=true
d.l7payload="unknown"
z2k_tls_repeat({},d)
assert(changed==2 and sent==2)
print("[PASS] YouTube TLS, один ClientHello на все семь повторов")
