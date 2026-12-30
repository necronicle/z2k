-- WS меняет только окно. Даже если имя стало известно лишь на
-- ClientHello, передаём этот же пакет обычной стратегии Googlevideo.
-- luacheck: read globals stat instance_cutoff wssize u32add seq_gt TCP_KIND_SCALE TCP_KIND_MD5 TCP_KIND_AO
local function eligible(d)
	local dis = d.dis
	local tcp = dis.tcp
	return d.outgoing and d.track and d.track.lua_state and tcp and tcp.th_dport == 443
		and not dis.frag and not dis.frag_off
		and not find_tcp_option(tcp.options, TCP_KIND_MD5)
		and not find_tcp_option(tcp.options, TCP_KIND_AO)
end

local flags = TH_SYN + TH_ACK + TH_RST + TH_FIN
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
		st.ws_window, st.ws_wait_ack = nil, nil
		if not eligible(d) or tcp.th_win == 0 or #(dis.payload or "") > 0 or (dis.ip6 and dis.ip6.ip6_nxt ~= 6) then return end
		local scale = shift(tcp)
		if not scale or scale <= 1 then return end
		local family = dis.ip6 and "6" or "4"
		if stat("/var/run/z2k-ws."..family) then
			st.ws_window = {seq=tcp.th_seq, factor=2^(scale-1)}
		end
		return
	end
	if not d.outgoing then
		if window and phase == TH_SYN + TH_ACK and tcp.th_ack == u32add(window.seq, 1)
			and not find_tcp_option(tcp.options, TCP_KIND_MD5)
			and not find_tcp_option(tcp.options, TCP_KIND_AO) then
			window.confirmed = shift(tcp) ~= nil
			instance_cutoff(ctx, false)
		end
		return
	end
	if phase ~= TH_ACK then return end
	if st.ws_wait_ack then
		if not eligible(d) then return end
		-- ACK в первом запросе задаёт границу ответа даже при позднем SNI.
		-- Дубли и старые ACK её не сдвигают, потерянный ACK заменит следующий.
		if not seq_gt(tcp.th_ack, st.ws_wait_ack) then
			if tcp.th_win > 1 then
				tcp.th_win = 1
				return VERDICT_MODIFY
			end
			return
		end
		st.ws_wait_ack = nil
		if not window or not window.confirmed then
			instance_cutoff(ctx)
			return
		end
		window.open = true
	end
	if window and window.open then return compensate(d, window) end
end

-- Штатный wssize заканчивает работу на первом пакете с данными.
-- Дальше окно ведёт z2k_ws_compensate, он же видит ACK без данных.
function z2k_ws_window(ctx, d)
	if not eligible(d) then return end
	local st, tcp = d.track.lua_state, d.dis.tcp
	if st.ws_wait_ack or (st.ws_window and st.ws_window.open) then return end
	if bitand(tcp.th_flags, TH_FIN + TH_RST) ~= 0 then return end
	if #(d.dis.payload or "") > 0 and bitand(tcp.th_flags, flags) == TH_ACK then
		st.ws_wait_ack = tcp.th_ack
		-- Ноль оставляем без изменения, но это уже первый запрос.
		if tcp.th_win == 0 then instance_cutoff(ctx); return end
	end
	if tcp.th_win == 0 then return end
	if st.ws_window then return wssize(ctx, d) end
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
	if st then st.ws_wait_ack = nil end
	if not st or not st.ws_window or not st.ws_window.confirmed then
		instance_cutoff(ctx)
		return
	end
	st.ws_window.open = true
	return compensate(d, st.ws_window)
end
