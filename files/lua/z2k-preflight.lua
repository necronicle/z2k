-- z2k-preflight.lua — проверка DPI отдельным соединением перед настоящим.
--
-- Класс блока (замеры 06–07.11.2026): часть зарубежных адресов googlevideo
-- режется ПО ОТВЕТУ СЕРВЕРА. Соединение
-- устанавливается, ClientHello уходит целиком, а ServerHello не приходит
-- никогда. Плечи здесь бессильны: расщеплять и подделывать нечего, DPI смотрит
-- не на запрос клиента. Но если по той же четвёрке адрес-порт одно соединение
-- уже прошло проверку, следующее DPI пропускает.
--
-- Поэтому проверку проходит движок, своим соединением, и отдаёт клиенту чистое:
--
-- Клиент  --SYN-->  [движок] --SYN(окно 1:1)-->  сервер
--                   [движок] <--SYN,ACK--        сервер    клиент его не видит
--                   [движок] --ACK, ClientHello-->         сервер
--                   [движок] <--первые байты ответа--      сервер
--                   [движок] --RST-->                     сервер
--                   [таймер через 60 мс] --исходный SYN--> сервер
-- Клиент  <--SYN,ACK-------- [движок] <--SYN,ACK-- сервер  дальше без вмешательства
--
-- Окно 1:1: первый сегмент ответа — 2 байта. Ждём 1 кусок ответа,
-- затем RST и передача клиенту с отложенными повторами SYN до SYN,ACK.
-- Клиент пробного соединения не видит: SYN,ACK приходит примерно на полсекунды позже.
--
-- ТОЛЬКО TCP: пробное соединение ставит движок, а повторный исходный SYN
-- выходит с меткой движка. На IPv4 он получает NAT отдельным правилом
-- (S99zapret2, z2k_udp_masquerade_fix_start). IPv6 — только с аргументом v6:
-- его ставит init там, где IPv6 идёт без NAT (у Keenetic адреса устройств
-- маршрутизируются как есть), и повторный SYN уходит с настоящим адресом
-- устройства без всяких правил. Блок по ответу сервера есть и на IPv6 (замер
-- 09.11.2026: 2a00:1450:4005:2::7 — TCP есть, TLS нет). Для QUIC приём
-- неприменим вовсе — ни окна, ни RST с повторным SYN там нет.
--
-- Стоит в профиле googlevideo ПЕРЕД ротатором. На SYN профиль выбирается по
-- имени из --ipcache-hostname, поэтому самое первое соединение с новым адресом
-- сюда на SYN не попадает и идёт обычным плечом. Пока идёт проба, инстансы
-- дальше по профилю отменяются (execution_plan_cancel): плечам нечего делать с
-- пакетами пробы. После передачи клиенту соединение идёт через плечи как
-- обычно — там, где шаг не помог, они остаются запасным путём.
--
-- Состояние лежит в общей таблице, а не в track.lua_state: повторный SYN
-- сбрасывает запись conntrack движка вместе с lua_state.
--
-- arg: pieces - сколько кусков ответа сервера дождаться (по умолчанию 1)
-- arg: open - после скольких кусков расширить окно, чтобы ответ пришёл быстрее
-- arg: openwin - окно после расширения (по умолчанию 65535)
-- arg: wsize, scale - окно пробного соединения (по умолчанию 1 и 1)
-- arg: pos - разрез пробного ClientHello (по умолчанию 1,midsld; none — целиком)
-- arg: blob - пробный ClientHello (по умолчанию fake_default_tls)
-- arg: sni - имя в пробном ClientHello
-- arg: keepts - оставить опции клиента и вести timestamp
-- arg: timeout - срок пробы в секундах (по умолчанию 3)
-- arg: gvonly - в общем профиле запускать пробу только для googlevideo.com
-- arg: v6 - работать и на IPv6 (только там, где IPv6 без NAT)

z2k_pf_flows = z2k_pf_flows or {}
local flows = z2k_pf_flows

-- Замер на WAN роутера 13.11.2026: SYN после RST через 60 мс с повторами
-- устраняет ожидание повтора от устройства. Поздней передаче оставляем время на шесть попыток и ответ.
local RESYN_DELAY_MS = 60
local RESYN_MAX_SENDS = 6
local HANDOVER_MS = 450

local function cancel_syn_timer(st)
	if st.timer and type(timer_del) == "function" then timer_del(st.timer) end
	st.timer = nil
end

local function ip_text(raw)
	if #raw == 16 then
		local g = {}
		for i = 1, 16, 2 do g[#g + 1] = string.format("%x", string.byte(raw, i) * 256 + string.byte(raw, i + 1)) end
		return table.concat(g, ":")
	end
	return string.format("%d.%d.%d.%d", string.byte(raw, 1, 4))
end

local function src_dst(dis)
	if dis.ip then return dis.ip.ip_src, dis.ip.ip_dst end
	return dis.ip6.ip6_src, dis.ip6.ip6_dst
end

local function log(st, text)
	DLOG("z2k_preflight: "..st.ip..":"..st.port.." "..st.stage.." "..text)
end

local function cancel_timers(st)
	cancel_syn_timer(st)
	if st.deadline and type(timer_del) == "function" then timer_del(st.deadline) end
	st.deadline = nil
end

local function now_seconds()
	return type(clock_getfloattime) == "function" and clock_getfloattime() or os.time()
end

local last_sweep
local function sweep(now)
	local second = math.floor(now)
	if last_sweep == second then return end
	last_sweep = second
	for k, st in pairs(flows) do
		if now - st.t > 60 then
			cancel_timers(st)
			flows[k] = nil
		end
	end
end

local function flow_key(dis, outgoing)
	local tcp = dis.tcp
	local src, dst = src_dst(dis)
	if outgoing then
		return src..dst..tcp.th_sport..":"..tcp.th_dport
	end
	return dst..src..tcp.th_dport..":"..tcp.th_sport
end

-- Пробный SYN: своё окно и только MSS с масштабом, без timestamp.
-- Иначе каждому нашему пакету пришлось бы вести timestamp сервера.
local function make_probe_syn(dis, arg)
	local wsize = tonumber(arg.wsize) or 1
	local scale = tonumber(arg.scale) or 1
	if arg.keepts then
		-- Все опции как у клиента: меняются только окно и масштаб.
		local i = find_tcp_option(dis.tcp.options, TCP_KIND_SCALE)
		if i then dis.tcp.options[i].data = bu8(scale) end
		dis.tcp.th_win = wsize
		return
	end
	local options = {}
	for _, opt in ipairs(dis.tcp.options) do
		if opt.kind == TCP_KIND_MSS then
			options[#options + 1] = opt
		elseif opt.kind == TCP_KIND_SCALE then
			options[#options + 1] = {kind = TCP_KIND_SCALE, data = bu8(scale)}
		end
	end
	dis.tcp.options = options
	dis.tcp.th_win = wsize
end

-- 10.11.2026, 58976 (PAWS): повтор SYN меняет базу TS, но orig нужен
-- неизменным для передачи клиенту. ECR позволяет выбрать подтверждённый SYN.
local function remember_syn_ts(st, dis, arg)
	if not arg.keepts then return end
	local i = find_tcp_option(dis.tcp.options, TCP_KIND_TS)
	if i then
		st.syn_ts = u32(string.sub(dis.tcp.options[i].data, 1, 4))
		st.syn_timestamps = st.syn_timestamps or {}
		st.syn_timestamps[st.syn_ts] = true
	end
end

local function make_packet(st, flags, seq, ack, payload)
	local dis = deepcopy(st.orig)
	dis.tcp.th_flags = flags
	dis.tcp.th_seq = seq
	dis.tcp.th_ack = ack
	dis.tcp.th_win = st.wsize
	-- Разный IP ID у пакетов обязателен: с одинаковым плохой адрес молчит
	-- (стенд 06.11). У IPv6 такого поля нет.
	if dis.ip then
		st.ip_id = bitand(st.ip_id + 1, 0xFFFF)
		dis.ip.ip_id = st.ip_id
	end
	dis.tcp.options = {}
	if st.ts_val then
		dis.tcp.options = {
			{kind = TCP_KIND_NOOP}, {kind = TCP_KIND_NOOP},
			{kind = TCP_KIND_TS, data = bu32(st.ts_val)..bu32(st.ts_ecr)},
		}
		st.ts_val = u32add(st.ts_val, 1)
	end
	dis.payload = payload or ""
	return dis
end

local function send(st, dis)
	local ok = rawsend_dissect(dis, {ifout = st.ifout, fwmark = st.fwmark})
	if not ok then log(st, "rawsend failed") end
	return ok
end

local function finish(st)
	cancel_timers(st)
	st.stage = "done"
	-- Для позднего SYN достаточно номера и времени. Не держим копии пакетов.
	st.orig, st.hello, st.hello_parts, st.syn_timestamps = nil, nil, nil, nil
end

local function expire(st)
	log(st, "timeout, giving up")
	if st.stage == "probe_data" then send(st, make_packet(st, TH_RST, st.cli_next, 0)) end
	finish(st)
end

local function expired(st, now)
	return now >= (st.handover_until or (st.t + st.timeout))
end

local begin_handover

-- При установленной пробе SYN клиента уже подавлен. После RST вернём
-- его сами, даже если данные от сервера так и не пришли. При задержке
-- обработки сверх окна передачи не оживляем устаревшее соединение.
local function timeout_probe(st, now, reset)
	if st.stage == "probe_data" and type(timer_set) == "function"
		and now < st.t + st.timeout + HANDOVER_MS / 1000 then
		if not reset then send(st, make_packet(st, TH_RST, st.cli_next, 0)) end
		begin_handover(st, now)
	else
		expire(st)
	end
end

local function deadline_elapsed(name, st)
	if flows[st.key] ~= st or st.deadline ~= name then return end
	st.deadline = nil
	timeout_probe(st, now_seconds())
end

local function arm_deadline(st)
	if type(timer_set) ~= "function" then return end
	st.deadline = "z2k_pf_end_" .. st.id
	timer_set(st.deadline, deadline_elapsed, math.max(10, math.floor(st.timeout * 1000)), true, st)
end

local function send_probe_hello(st)
	local data = st.hello
	local base = u32add(st.isn, 1)
	local parts = st.hello_parts
	if not parts then
		local pos = st.pos == "none" and {} or resolve_multi_pos(data, "tls_client_hello", st.pos)
		delete_pos_1(pos)
		pos[#pos + 1] = #data + 1
		parts = {}
		local from = 1
		for _, p in ipairs(pos) do
			parts[#parts + 1] = {from = from, to = p - 1}
			from = p
		end
		st.hello_parts = parts
	end
	-- 10.11.2026, 58983 (SACK 133:678): хвост получен, начало не
	-- подтверждено. Без разбора SACK повторяем от cumulative ACK, сохраняя
	-- исходные границы и обратный порядок частей, включая при частичном ACK.
	local confirmed = u32add(st.cli_acked, -base)
	for i = #parts, 1, -1 do
		local part = parts[i]
		local first = math.max(part.from, confirmed + 1)
		if first <= part.to then
			send(st, make_packet(st, TH_PUSH + TH_ACK, u32add(base, first - 1), st.srv_next,
				string.sub(data, first, part.to)))
		end
	end
	st.cli_next = u32add(base, #data)
	log(st, "sent hello "..#data.." bytes in "..#parts.." parts")
end

local function retry_probe(st, syn_ack)
	-- 10.11.2026: общий бюджет для дублей ACK, SYN-ACK и SYN клиента, иначе каждый
	-- ответ сервера мог бы запустить новый поток повторов. Timeout не продлеваем.
	if st.retries >= 2 then return end
	st.retries = st.retries + 1
	st.dup_acks = 0
	send(st, make_packet(st, TH_ACK, syn_ack and u32add(st.isn, 1) or st.cli_next, st.srv_next))
	send_probe_hello(st)
end

local function schedule_syn(st)
	cancel_syn_timer(st)
	if type(timer_set) ~= "function" then
		-- Совместимость со старым движком: прежняя немедленная передача.
		st.syn_sent = send(st, st.orig) or st.syn_sent
		return
	end
	if (st.syn_sends or 0) >= RESYN_MAX_SENDS then return end
	st.timer = "z2k_pf_syn_" .. st.id
	-- Один периодический таймер: callback не пересоздаёт его во время срабатывания.
	timer_set(st.timer, "z2k_preflight_syn_timer", RESYN_DELAY_MS, false, st)
end

-- Один раз при переходе в resyn. Повторные ACK не продлевают срок.
-- Отдельное имя не даёт запоздавшему таймеру пробы отменить передачу.
begin_handover = function(st, now)
	st.stage = "resyn"
	if type(timer_set) == "function" and now + HANDOVER_MS / 1000 > st.t + st.timeout then
		cancel_timers(st)
		st.handover_until = now + HANDOVER_MS / 1000
		st.deadline = "z2k_pf_handover_" .. st.id
		timer_set(st.deadline, deadline_elapsed, HANDOVER_MS, true, st)
	end
	schedule_syn(st)
end

function z2k_preflight_syn_timer(name, st)
	if not st or st.timer ~= name or flows[st.key] ~= st or st.stage ~= "resyn" then return end
	if expired(st, now_seconds()) then expire(st); return end
	st.syn_sent = send(st, st.orig) or st.syn_sent
	st.syn_sends = (st.syn_sends or 0) + 1
	if st.syn_sends >= RESYN_MAX_SENDS then cancel_syn_timer(st) end
end

local function teardown(st, now)
	send(st, make_packet(st, TH_RST, st.cli_next, 0))
	begin_handover(st, now)
	log(st, "reset after "..st.pieces.." pieces, "..st.bytes.." bytes, original SYN scheduled")
end

local function step(key, desync)
	local dis = desync.dis
	local tcp = dis.tcp
	local now = now_seconds()
	local st = flows[key]
	local syn = bitand(tcp.th_flags, TH_SYN) ~= 0
	local ack = bitand(tcp.th_flags, TH_ACK) ~= 0
	local rst = bitand(tcp.th_flags, TH_RST) ~= 0
	local fin = bitand(tcp.th_flags, TH_FIN) ~= 0

	if st and st.stage ~= "done" then
		if desync.outgoing and (rst or fin) then
			-- Клиент отказался от подключения. Не передаём его заново.
			finish(st)
			return VERDICT_PASS
		end
		-- Старые сборки без timer_set и пакет на границе таймаута.
		if expired(st, now) then
			if not desync.outgoing and st.stage == "probe_data" then
				timeout_probe(st, now, rst)
				return VERDICT_DROP
			end
			local awaiting_reply = st.stage == "resyn" and st.syn_sent
			expire(st)
			if not desync.outgoing and not awaiting_reply then return VERDICT_DROP end
		end
	end

	if desync.outgoing then
		if syn and not ack then
			-- 61167: запоздалый SYN с тем же ISN после handover — всё ещё
			-- соединение клиента. Не начинаем пробу и не применяем её timeout.
			if st and st.stage == "done" and st.isn == tcp.th_seq then return VERDICT_PASS end
			if not st or st.isn ~= tcp.th_seq then
				if st then cancel_timers(st) end
				sweep(now)
				local hello = blob(desync, desync.arg.blob or "fake_default_tls")
				if desync.arg.sni then
					hello = tls_mod(hello, "rnd,sni="..desync.arg.sni)
				else
					hello = tls_mod(hello, "rnd")
				end
				st = {
					key = key, stage = "probe_syn", t = now, isn = tcp.th_seq, orig = deepcopy(dis),
					ip = ip_text(select(2, src_dst(dis))), port = tcp.th_sport,
					ifout = desync.ifout, fwmark = desync.fwmark, hello = hello,
					wsize = tonumber(desync.arg.wsize) or 1,
					pieces_need = tonumber(desync.arg.pieces) or 1,
					pos = desync.arg.pos or "1,midsld",
					timeout = tonumber(desync.arg.timeout) or 3,
					open = tonumber(desync.arg.open),
					openwin = tonumber(desync.arg.openwin) or 65535,
					pieces = 0, bytes = 0, ip_id = dis.ip and dis.ip.ip_id or 0, resets = 0,
				}
				st.id = key:gsub(".", function(b) return string.format("%02x", b:byte()) end)
				flows[key] = st
				arm_deadline(st)
				remember_syn_ts(st, dis, desync.arg)
				make_probe_syn(dis, desync.arg)
				log(st, "probe SYN")
				return VERDICT_MODIFY
			end
			-- Пока идёт передача, повтор SYN клиента ничем не отличается от нашего.
			if st.stage == "resyn" then
				cancel_syn_timer(st)
				st.syn_sent = true
				return VERDICT_PASS
			end
			-- Пробный SYN потерян: повтор клиента становится новым пробным SYN.
			if st.stage == "probe_syn" then
				remember_syn_ts(st, dis, desync.arg)
				make_probe_syn(dis, desync.arg)
				log(st, "probe SYN retransmit")
				return VERDICT_MODIFY
			end
			-- SYN macOS служит таймером потери ClientHello. После полного ACK
			-- ждём ответ сервера в малом окне, не расходуя бюджет повторов.
			if st.stage == "probe_data" and st.cli_acked ~= st.cli_next then
				retry_probe(st, false)
			end
			log(st, "client SYN retransmit dropped")
			return VERDICT_DROP
		end
		if st and st.stage ~= "done" then
			log(st, "client packet before handover dropped")
			return VERDICT_DROP
		end
		return
	end

	if not st then return end
	if st.stage == "done" then
		if syn and ack and tcp.th_seq == st.srv_isn and tcp.th_ack == u32add(st.isn, 1) then
			return VERDICT_DROP
		end
		return
	end

	if st.stage == "resyn" then
		if syn and ack and tcp.th_ack == u32add(st.isn, 1) then
			-- ACK один и тот же у обеих попыток. Дубликат ответа пробы
			-- не подтверждает передачу, даже если таймер уже сработал.
			if not st.syn_sent or tcp.th_seq == st.srv_isn or rst or fin then return VERDICT_DROP end
			finish(st)
			log(st, "handover to client")
			return VERDICT_PASS
		end
		-- Сразу после позднего RST в пути ещё могут быть данные пробы.
		-- До первого SYN они не означают неудачу передачи и не должны
		-- запускать новый RST и сдвигать таймер ещё на 60 мс.
		if st.handover_until and not st.syn_sent then return VERDICT_DROP end
		-- Сервер ещё помнит пробное соединение и отвечает ACK на новый SYN.
		if not syn and ack and not rst and st.resets < 5 then
			st.resets = st.resets + 1
			send(st, make_packet(st, TH_RST, tcp.th_ack, 0))
			schedule_syn(st)
			log(st, "stale ack, reset "..st.resets)
		end
		return VERDICT_DROP
	end

	if rst or fin then
		log(st, rst and "server RST during probe" or "server FIN during probe")
		if fin and not rst and st.stage == "probe_data" then
			teardown(st, now)
			return VERDICT_DROP
		end
		begin_handover(st, now)
		return VERDICT_DROP
	end

	if st.stage == "probe_syn" then
		if syn and ack and tcp.th_ack == u32add(st.isn, 1) then
			st.srv_isn = tcp.th_seq
			st.srv_next = u32add(tcp.th_seq, 1)
			st.cli_acked = u32add(st.isn, 1)
			st.retries, st.dup_acks = 0, 0
			if desync.arg.keepts then
				local s = find_tcp_option(tcp.options, TCP_KIND_TS)
				if st.syn_ts and s then
					local echo = u32(string.sub(tcp.options[s].data, 5, 8))
					st.ts_val = u32add(st.syn_timestamps[echo] and echo or st.syn_ts, 1)
					st.ts_ecr = u32(string.sub(tcp.options[s].data, 1, 4))
				end
			end
			send(st, make_packet(st, TH_ACK, u32add(st.isn, 1), st.srv_next))
			send_probe_hello(st)
			st.stage = "probe_data"
		end
		return VERDICT_DROP
	end

	if st.stage == "probe_data" then
		local len = #dis.payload
		if st.ts_val then
			local s = find_tcp_option(tcp.options, TCP_KIND_TS)
			if s then
				local value = u32(string.sub(tcp.options[s].data, 1, 4))
				if seq_ge(value, st.ts_ecr) then st.ts_ecr = value end
			end
		end
		if syn then
			if ack and tcp.th_seq == st.srv_isn and tcp.th_ack == u32add(st.isn, 1) then
				retry_probe(st, true)
			end
			return VERDICT_DROP
		end
		if ack and seq_ge(tcp.th_ack, st.cli_acked) and seq_ge(st.cli_next, tcp.th_ack) then
			if tcp.th_ack ~= st.cli_acked then
				st.cli_acked, st.dup_acks = tcp.th_ack, 0
			elseif len == 0 and st.cli_acked ~= st.cli_next then
				st.dup_acks = st.dup_acks + 1
				if st.dup_acks == 3 then retry_probe(st, false) end
			end
		end
		if len > 0 then
			local edge = u32add(tcp.th_seq, len)
			-- 10.11.2026: повторы считались частями, а ACK мог подтвердить
			-- неполученное. srv_next — первый байт за непрерывным диапазоном;
			-- дыру восстанавливает сервер, на повторы и пакеты за ней — прежний ACK.
			if not seq_ge(st.srv_next, tcp.th_seq) or not seq_ge(edge, st.srv_next) or edge == st.srv_next then
				send(st, make_packet(st, TH_ACK, st.cli_next, st.srv_next))
				return VERDICT_DROP
			end
			len = u32add(edge, -st.srv_next)
			st.srv_next = edge
			st.pieces = st.pieces + 1
			st.bytes = st.bytes + len
			log(st, "server piece "..len.." bytes")
			if st.pieces >= st.pieces_need then
				teardown(st, now)
			else
				if st.open and st.pieces >= st.open then st.wsize = st.openwin end
				send(st, make_packet(st, TH_ACK, st.cli_next, st.srv_next))
			end
		end
		return VERDICT_DROP
	end
end

-- DNS-observed provider destinations answer directly. Hostname caching can
-- select this profile on SYN even though the provider is absent from IPFile.
-- gvsub публикует снимок через rename. Проверяем его на каждом новом
-- соединении, включая замену файла того же размера в ту же секунду.
-- luacheck: read globals stat
local snapshot
local function provider_destination(dis, path)
	local ip = dis.ip6 or dis.ip
	local dst = ip and (ip.ip6_dst or ip.ip_dst)
	if not dst then return false end
	path = path or "/tmp/z2k-gvsub.json.neutral"
	local info
	if type(stat) == "function" then
		info = stat(path)
		if not info then snapshot = nil; return false end
	end
	local key = dst:gsub(".", function(b) return string.format("%02x", b:byte()) end)
	if info and snapshot and snapshot.path == path and snapshot.inode == info.inode
		and snapshot.dev == info.dev and snapshot.size == info.size and snapshot.mtime == info.mtime then
		return snapshot.providers[key] == true
	end
	snapshot = nil
	local f = io.open(path, "r")
	if not f then return false end
	local providers = {}
	for line in f:lines() do
		local addr = line:match("^provider (%x+)$")
		if addr then providers[addr] = true end
	end
	f:close()
	if info then
		info.path, info.providers = path, providers
		snapshot = info
	end
	return providers[key] == true
end

function z2k_preflight(ctx, desync)
	local dis = desync.dis
	-- Не TCP, или IPv6 там, где init не разрешил (IPv6 за NAT): повторный SYN
	-- ушёл бы без NAT, поэтому не вмешиваемся вовсе.
	if not dis.tcp or not (dis.ip or (dis.ip6 and desync.arg.v6)) then
		instance_cutoff_shim(ctx, desync)
		return
	end
	-- Packets received on the input queue have no output route yet.
	if desync.outgoing and not desync.ifout then
		instance_cutoff_shim(ctx, desync)
		return
	end
	local key = flow_key(dis, desync.outgoing)
	local st = flows[key]
	local syn_only = bitand(dis.tcp.th_flags, TH_SYN) ~= 0 and bitand(dis.tcp.th_flags, TH_ACK) == 0
	local new_syn = syn_only and desync.outgoing and (not st or st.isn ~= dis.tcp.th_seq)
	if new_syn and desync.arg.gvonly then
		-- В общем профиле есть и страницы YouTube. Имя из кэша
		-- проверяем только при старте, на ответе пробы его может не быть.
		local host = desync.track and desync.track.hostname
		host = type(host) == "string" and host:lower():gsub("%.$", "") or ""
		if dis.tcp.th_dport ~= 443 or (host ~= "googlevideo.com" and not host:match("%.googlevideo%.com$")) then
			if st then cancel_timers(st); flows[key] = nil end
			instance_cutoff_shim(ctx, desync)
			return
		end
	end
	if new_syn and provider_destination(dis, desync.arg.provider_state) then
		if st then
			cancel_timers(st)
			flows[key] = nil
		end
		instance_cutoff_shim(ctx, desync)
		return
	end
	-- Профиль получил управление не с начала: имя стало известно только сейчас,
	-- SYN прошёл мимо нас, и начинать пробу посреди соединения нечем.
	if not st and not (syn_only and desync.outgoing) then
		instance_cutoff_shim(ctx, desync)
		return
	end
	local verdict = step(key, desync)
	st = flows[key]
	-- Пока идёт проба, плечи не трогают её пакеты. После передачи настоящее соединение
	-- идёт через плечи как обычно: там, где шаг не помог, они остаются запасным путём.
	if st and st.stage ~= "done" then execution_plan_cancel(ctx) end
	return verdict
end
