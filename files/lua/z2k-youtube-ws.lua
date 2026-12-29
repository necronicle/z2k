-- GooglevideoWS. На SYN движок уже может знать имя по кэшу SNI.
-- Позднее первое имя даёт клиенту одну попытку заново согласовать окно.
-- luacheck: read globals b_ipcache_hostname stat instance_cutoff execution_plan_cancel
-- luacheck: read globals dis_reverse rawsend_opts_base wssize u32add TCP_KIND_SCALE TCP_KIND_MD5 TCP_KIND_AO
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

local function shift(tcp)
	local i = find_tcp_option(tcp.options, TCP_KIND_SCALE)
	local data = i and tcp.options[i].data
	if type(data) == "string" and #data == 1 and data:byte() <= 14 then
		return data:byte()
	end
end

local function compensate(d, window)
	local tcp = d.dis.tcp
	if not window.confirmed or not eligible(d) or tcp.th_win == 0 or tcp.th_win == 65535
		or bitand(tcp.th_flags, TH_ACK + TH_RST + TH_SYN) ~= TH_ACK then return end
	tcp.th_win = math.min(tcp.th_win * window.factor, 65535)
	return VERDICT_MODIFY
end

-- Смотрим исходные параметры SYN до вызова wssize. Пересчёт имеет смысл,
-- только если сервер тоже прислал Window Scale в ответ на этот SYN.
function z2k_ws_compensate(ctx, d)
	local st, dis = d.track and d.track.lua_state, d.dis
	local tcp = dis.tcp
	if not st or not tcp or dis.frag or dis.frag_off then return end
	local window, phase = st.ws_window, bitand(tcp.th_flags, flags)
	if d.outgoing and phase == TH_SYN then
		if window and window.seq == tcp.th_seq then return end
		st.ws_window = nil
		if not eligible(d) or #(dis.payload or "") > 0 or (dis.ip6 and dis.ip6.ip6_nxt ~= 6) then return end
		local scale = shift(tcp)
		if not scale or scale <= 1 then return end
		local family = dis.ip6 and "6" or "4"
		if stat("/var/run/z2k-ws."..family) then
			st.ws_window = {seq=tcp.th_seq, factor=2^(scale-1)}
		end
		return
	end
	if not window then return end
	if not d.outgoing then
		if phase == TH_SYN + TH_ACK and tcp.th_ack == u32add(window.seq, 1)
			and not find_tcp_option(tcp.options, TCP_KIND_MD5)
			and not find_tcp_option(tcp.options, TCP_KIND_AO) then
			window.confirmed = shift(tcp) ~= nil
			if window.confirmed then instance_cutoff(ctx, false) else instance_cutoff(ctx) end
		end
		return
	end
	if not window.started then
		if #(dis.payload or "") > 0 and eligible(d) then window.started = true end
		return
	end
	return compensate(d, window)
end

-- Штатный wssize снимается на первом пакете с данными. Если роутер
-- не сможет увидеть последующие ACK, исходный масштаб оставляем клиенту.
function z2k_ws_window(ctx, d)
	if not eligible(d) then return end
	if d.track.lua_state.ws_window then return wssize(ctx, d) end
	local scale = d.arg.scale
	d.arg.scale = nil
	local verdict = wssize(ctx, d)
	d.arg.scale = scale
	return verdict
end

-- У другого сайта на том же IP может смениться профиль после ClientHello.
-- Договорённость о масштабе остаётся до конца соединения.
function z2k_restore_wscale(ctx, d)
	if not d.outgoing then instance_cutoff(ctx, false); return end
	local st = d.track and d.track.lua_state
	if not st or not st.ws_window or not st.ws_window.confirmed then
		instance_cutoff(ctx)
		return
	end
	return compensate(d, st.ws_window)
end
