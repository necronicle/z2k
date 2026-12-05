#!/bin/sh
# Проверяет установку UDP/443-исключений для UID релея: правило для каждой
# подсети Telegram должно оказаться ДО общего QUIC-дропа, чужие правила
# сохраниться, а повторный запуск ничего не дублирует.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT HUP INT TERM
export TMP

cat > "$TMP/iptables" <<'SH'
#!/bin/sh
# -C: правила ещё нет; -I: вставка «проходит».
case " $* " in
    *" -C "*) exit 1 ;;
    *) exit 0 ;;
esac
SH
cat > "$TMP/restore" <<'SH'
#!/bin/sh
[ "$1" = --test ] || exit 1
cat > /dev/null
SH
chmod +x "$TMP/iptables" "$TMP/restore"

python3 - <<'PY'
import os
from pathlib import Path
root = Path(os.environ['TMP'])
lines = [
    '-A OUTPUT -p tcp --dport 443 -j ACCEPT',
    '-A OUTPUT -p udp -m udp --dport 443 -j DROP',
    '-A OUTPUT -d 1.2.3.4 -j ACCEPT',
]
(root / 'rules').write_text('*filter\n' + '\n'.join(lines) + '\nCOMMIT\n')
PY

run() {
    CIDRS_FILE="$ROOT/vps/config/z2k/telegram-udp-cidrs.txt" \
    RULES_FILE="$TMP/rules" IPTABLES="$TMP/iptables" IPTABLES_RESTORE="$TMP/restore" \
        sh "$ROOT/vps/bin/telegram-udp-firewall.sh" --apply >/dev/null
}

run
cp "$TMP/rules" "$TMP/after1"
run

python3 - <<'PY'
import os, sys
from pathlib import Path
root = Path(os.environ['TMP'])
first = (root / 'after1').read_text().splitlines()
second = (root / 'rules').read_text().splitlines()

if first != second:
    sys.exit('FAIL: повторный --apply изменил файл (не идемпотентно)')

inn = [l for l in first if '--comment z2k-telegram-udp -j ACCEPT' in l]
if len(inn) < 5:
    sys.exit(f'FAIL: исключений UDP/443 мало ({len(inn)}) — CIDR-файл не разобран')
if not all('--uid-owner' in l and '--dport 443' in l for l in inn):
    sys.exit('FAIL: исключение без uid-owner/порта')

drop = [i for i, l in enumerate(first) if l == '-A OUTPUT -p udp -m udp --dport 443 -j DROP']
if not drop:
    sys.exit('FAIL: общий QUIC-дроп пропал — правило ставится вместо него, а не перед ним')
last_in = max(i for i, l in enumerate(first) if l in inn)
if last_in > drop[0]:
    sys.exit('FAIL: исключение оказалось ПОСЛЕ дропа — не сработает')

for keep in ('-A OUTPUT -p tcp --dport 443 -j ACCEPT', '-A OUTPUT -d 1.2.3.4 -j ACCEPT'):
    if keep not in first:
        sys.exit(f'FAIL: чужое правило потеряно: {keep}')

print('PASS: исключения UDP/443 для UID релея перед дропом, чужие правила целы, --apply идемпотентен')
PY
