-- GooglevideoWS. На SYN движок уже может знать имя по кэшу SNI.
-- Позднее первое имя даёт клиенту одну попытку заново согласовать окно.
-- luacheck: read globals b_ipcache_hostname stat instance_cutoff execution_plan_cancel
-- luacheck: read globals dis_reverse rawsend_opts_base wssize_fixer TCP_KIND_MD5 TCP_KIND_AO
local limits, size, last = {}, 0, 0
local function reserve(ip, now)
	-- Ограничиваем повтор по адресу назначения TCP/443. Сборка старых
	-- записей не чаще раза в секунду, в том числе после перевода часов.
	if last ~= now then
		for k,v in pairs(limits) do
			if now < last or now >= v.expires then
				limits[k], size = nil, size-1
			end
		end
		last = now
	end
	local item = limits[ip]
	if not item then
		if size >= 256 then return false end
		item = {left=8, expires=now+10}
		limits[ip], size = item, size+1
	end
	if item.left == 0 then return false end
	item.left = item.left-1
	return true
end

local function eligible(d)
	local dis = d.dis
	local tcp = dis.tcp
	return d.outgoing and d.track and d.track.lua_state and tcp and tcp.th_dport == 443
		and not dis.frag and not dis.frag_off
		and not find_tcp_option(tcp.options, TCP_KIND_MD5)
		and not find_tcp_option(tcp.options, TCP_KIND_AO)
end

local function close_initial(d, client)
	local pkt = deepcopy(d.dis)
	pkt.payload = ""
	local tcp = pkt.tcp
	tcp.options, tcp.th_win = {}, 0
	if client then
		dis_reverse(pkt)
		tcp.th_flags = TH_RST
		return rawsend_dissect(pkt, {ifout=d.ifin, fwmark=0})
	end
	tcp.th_flags = TH_RST + TH_ACK
	return rawsend_dissect(pkt, rawsend_opts_base(d))
end

local flags = TH_SYN + TH_ACK + TH_RST + TH_FIN
function z2k_ws_retry(ctx, d)
	if not ctx or not b_ipcache_hostname then return end
	if not d.outgoing then instance_cutoff(ctx, false); return end
	if not eligible(d) then return end
	local st, dis = d.track.lua_state, d.dis
	local phase = bitand(dis.tcp.th_flags, flags)
	if phase == TH_SYN or st.ws_done then
		st.ws_done = true
		instance_cutoff(ctx)
		return
	end
	if phase ~= TH_ACK or d.l7payload ~= "tls_client_hello" or #(dis.payload or "") == 0 then return end

	local now = os.time()
	if st.ws_until then
		-- Все сегменты одного отложенного ClientHello получают одно решение.
		if now >= st.ws_until then
			st.ws_done = true
			instance_cutoff(ctx)
			return
		end
	else
		local pos, name = d.track.pos, d.track.hostname
		local server = pos and pos.server and pos.server.tcp
		local dst = dis.ip and dis.ip.ip_dst or dis.ip6 and dis.ip6.ip6_dst
		if not server or server.seq0 == nil or not dst or type(name) ~= "string" or name == "" then return end
		if not reserve(dst, now) or not close_initial(d, true) then
			st.ws_done = true
			instance_cutoff(ctx)
			return
		end
		st.ws_until = now+2
		close_initial(d, false)
	end
	execution_plan_cancel(ctx)
	return VERDICT_DROP
end

-- Менять масштаб можно только на SYN и при готовом продолжении очереди.
-- Решение закрепляется до конца соединения, включая повторные SYN.
function z2k_ws_window(ctx, d)
	if not d.outgoing then instance_cutoff(ctx, false); return end
	if not eligible(d) then return end
	local st, dis = d.track.lua_state, d.dis
	if st.ws_scale == nil then
		local syn = bitand(dis.tcp.th_flags, flags) == TH_SYN
		local family = dis.ip6 and "6" or "4"
		st.ws_scale = syn and (not dis.ip6 or dis.ip6.ip6_nxt == 6)
			and stat("/var/run/z2k-ws."..family) ~= nil
	end
	if st.ws_scale then return wssize_fixer(ctx, d) end
	local scale = d.arg.scale
	d.arg.scale = nil
	local verdict = wssize_fixer(ctx, d)
	d.arg.scale = scale
	return verdict
end

-- При смене имени на общем IP движок выбирает новый профиль на ClientHello.
-- Отменить масштаб из SYN уже нельзя. Новый профиль продолжает пересчёт
-- без малого окна, повтора запроса и действий WS. Для остальных соединений
-- этот обработчик отцепляется при первом же вызове.
function z2k_restore_wscale(ctx, d)
	if not d.outgoing then instance_cutoff(ctx, false); return end
	local st = d.track and d.track.lua_state
	if not st or not st.ws_scale then
		instance_cutoff(ctx)
		return
	end
	local tcp = d.dis.tcp
	if not tcp or tcp.th_win == 0 then return end
	local scale = d.track.pos.direct.tcp.scale
	if not scale or scale <= 1 or scale > 14 then return end
	tcp.th_win = math.min(tcp.th_win * 2^(scale-1), 65535)
	return VERDICT_MODIFY
end
