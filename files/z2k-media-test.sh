#!/bin/sh
# Shared scheduler / panel job. No daemon restart, one trial at a time.
set -f
zd=${ZAPRET2_DIR:-/opt/zapret2}
dir=${Z2K_MEDIA_ROOT:-/tmp/z2k-media}
detect=${Z2K_MEDIA_DETECT:-/opt/sbin/z2k-detect}
preview=$zd/z2k-ytimg-refresh.sh
tagfile=$zd/.z2k-installed-tag
[ -d "$dir" ] && [ ! -L "$dir" ] && [ -f "$dir/receipt" ] || {
    echo "Подбор недоступен. Проверьте, что z2k запущен." >&2
    exit 1
}
[ "$(ls -ldn "$dir" | awk '{print $3 ":" $1}')" = "0:drwxr-xr-x" ] || [ -n "${Z2K_MEDIA_ROOT:-}" ] || exit 1
mode=${1:-}
say() { if [ "$mode" = manual ]; then printf '%s\n' "$*"; fi; }
case "$mode" in
    stop) cat "$tagfile" > "$dir/stop.new" && mv "$dir/stop.new" "$dir/stop"; exit $? ;;
    auto|manual) ;;
    *) exit 2 ;;
esac
command -v flock >/dev/null 2>&1 || exit 1
exec 8>>"$dir/lock"
flock -n 8 || { say "Другая проверка уже идёт."; exit 1; }
# The panel may be uninstalled. Use the same release-owned state helpers
# for headless installs and panel installs.
actions=$zd/lib/media-actions.sh
[ -s "$actions" ] || actions=$zd/webpanel/cgi/actions.sh
[ -x "$detect" ] && [ -s "$actions" ] && [ -r "$zd/config" ] || exit 1
ZAPRET2_DIR=$zd
. "$actions"
[ "$mode" != auto ] || [ "$(read_flag Z2K_MEDIA_NIGHTLY "$CONFIG_FILE" 1)" != 0 ] || exit 0
single=''
if [ "$mode" = manual ] && [ -n "${2:-}" ]; then
    single=$(printf '%s' "${2%.}" | tr 'A-Z' 'a-z')
    media_domain_valid "$single" || { say "Введите домен без протокола и пути."; exit 1; }
fi
tag=$(cat "$tagfile") || exit 1
case "$tag" in [pr]-[0-9]*) ;; *) exit 1 ;; esac
resume=$zd/.z2k-media-resume
journal=$zd/.z2k-media-transaction
[ ! -s "$zd/.update.lock" ] || { say "Идёт обновление. Повторите позже."; exit 1; }
grep -q '^ENABLED=0$' "$CONFIG_FILE" && { say "z2k выключен."; exit 0; }
night_end=06
if grep -Eq '^Z2K_AU_HOUR=[^0-9]*05([^0-9]|$)' "$CONFIG_FILE"; then night_end=05; fi
within_window() {
    [ "$mode" = auto ] || return 0
    case "$(date +%H%M)" in
        04[0-5][0-9]) [ "$night_end" != 05 ] || [ "$(date +%M)" -lt 54 ] ;;
        05[0-5][0-9]) [ "$night_end" = 06 ] && [ "$(date +%M)" -lt 54 ] ;;
        *) return 1 ;;
    esac
}
within_window || exit 0
profile_hash() {
    [ -r "$CONFIG_FILE" ] || return 1
    if [ "$mode" = manual ]; then
        sed '/^Z2K_MEDIA_NIGHTLY=/d' "$CONFIG_FILE" | sha256sum
    else
        sha256sum "$CONFIG_FILE"
    fi
}
umask 077
rm -f "$dir/stop" "$dir/progress" "$dir/plan" "$dir/edits"
echo "$$" > "$dir/pid"
trap 'rm -f "$dir/pid" "$dir/progress" "$dir/request"' EXIT
trap 'exit 1' HUP INT TERM
# Keep the per-job guard while queued, including for custom domains.
exec 7>>"$zd/.z2k-measure.lock"
queue_ok() {
    [ ! -e "$dir/stop" ] && [ ! -s "$zd/.update.lock" ] &&
    [ "$(cat "$tagfile")" = "$tag" ] && within_window &&
    { [ "$mode" = manual ] || [ "$(read_flag Z2K_MEDIA_NIGHTLY "$CONFIG_FILE" 1)" != 0 ]; }
}
if ! flock -n 7; then
    say "В очереди · ждём завершения проверки 16 КБ"
    echo waiting-tcp16 > "$dir/progress"
    while :; do
        queue_ok || exit 0
        sleep 1
        flock -n 7 && break
    done
    queue_ok || exit 0
    rm -f "$dir/progress"
fi
[ -f "$dir/receipt" ] || exit 1
grep -q '^ENABLED=0$' "$CONFIG_FILE" && exit 0
generation=$(profile_hash) || exit 1
pools_read > "$dir/pools"
[ -s "$dir/pools" ] || exit 1
started=$(date +%s)
echo "$tag $started" > "$dir/result"
media_report() { printf '%s\n' "$*" >> "$dir/result"; }
same_generation() {
    [ ! -e "$dir/stop" ] && [ ! -s "$zd/.update.lock" ] &&
    [ "$(cat "$tagfile")" = "$tag" ] && [ "$(profile_hash)" = "$generation" ]
}
media_row() { state_read | awk -F '\t' -v k="$pool" -v h="$key" '$1==k && $2==h'; }
if [ -n "$single" ]; then
    base=$(printf '%s\n' "$single" | awk -F '[.]' '{print $(NF-1) "." $NF}')
    say "Проверяем $single. Общая стратегия для $base и его поддоменов."
else
    say "Полный подбор для YouTube и Instagram. Интернетом можно пользоваться."
fi
say "Проверяем по одной группе. Замок перейдёт только к лучшей стратегии. Остановка — Ctrl+C."
if [ "$mode" = manual ]; then export Z2K_MEDIA_CONSOLE=1; fi
# A checkpoint is a comparison baseline only. Never restore a strategy from it.
checkpoint() {
    [ -z "$single" ] || return 0
    [ -f "$resume" ] || : > "$resume"
    { awk -v t="$target" '$1!=t && $1 !~ /^[pr]-/' "$resume" &&
        echo "$target $selected $result"; } > "$resume.new" &&
        mv "$resume.new" "$resume"
}
control_ok() {
    elapsed=$("$detect" media -target "$kind" -family "$family" -quic="$q" -summary -latency -timeout 30s 2>/dev/null) || return 2
    case "$elapsed" in skip-ipv6) return 3 ;; failed) return 1 ;; ''|*[!0-9]*) return 2 ;; esac
    [ "$baseline" = 0 ] || [ "$elapsed" -le "$((baseline * 2 + 500))" ]
}

# Keep a reference time and the last failed local day.
# Fields: pool, host|family, strategy, timestamp, reference ms, YYYYDDD, streak, result.
health=$zd/state/media-night.tsv
if [ "$mode" = auto ]; then
    night=$(date +%Y%j)
    : > "$dir/health"
    if [ -s "$health" ]; then cp "$health" "$dir/health" || exit 1; fi
fi
check_pin() {
    local ts baseline elapsed outcome streak day reason prior
    ts=$(printf '%s\n' "$before" | awk '{print $4+0}')
    prior=$(awk -v p="$pool" -v k="$key" -v n="$old" -v t="$ts" '
        $1==p && $2==k && $3==n && $4==t && $5~/^[0-9]+$/ {print $5,$6,$7;exit}' "$dir/health")
    set -- $prior
    baseline=${1:-0}
    day=${2:-0}
    streak=${3:-0}
    if [ "$baseline" = 0 ]; then
        baseline=$(awk -v t="$target" -v n="$old" '$1==t && $2==n && ($3=="confirmed" || $3=="improved") && $10~/^[0-9]+$/ {print $10;exit}' "$resume" 2>/dev/null)
        baseline=${baseline:-0}
    fi
    echo "$target 0 $count check" > "$dir/progress"
    outcome=0
    control_ok || outcome=$?
    if [ "$outcome" = 1 ] && same_generation; then
        outcome=0
        control_ok || outcome=$?
    fi
    same_generation && [ "$(media_row)" = "$before" ] || { media_report "$target changed"; return 1; }
    case "$outcome" in
        0) [ "$baseline" != 0 ] || baseline=$elapsed
           day=0; streak=0; reason=ok; media_report "$target pinned-ok $old" ;;
        1) streak=$(awk -v prev="$day" -v today="$night" -v count="$streak" 'BEGIN {
               year=int(prev/1000)
               leap=(year%4==0 && (year%100!=0 || year%400==0))
               nextday=prev%1000==365+leap ? (year+1)*1000+1 : prev+1
               if(today==prev) print count
               else print (today==nextday && count>=1 ? 2 : 1)
           }')
           day=$night; reason=$elapsed
           if [ "$streak" = 2 ]; then compare=1; media_report "$target pinned-alert $old"
           else media_report "$target pinned-retry $old"; fi ;;
        3) media_report "$target skip-ipv6"; return 0 ;;
        *) media_report "$target pinned-unknown $old"; return 1 ;;
    esac
    { awk -v p="$pool" -v k="$key" '$1!=p || $2!=k' "$dir/health" &&
      echo "$pool $key $old $ts $baseline $day $streak $reason"; } > "$dir/health.new" &&
        mv "$dir/health.new" "$dir/health"
}

# Recover only our own incomplete change. A later manual edit wins.
recover_media() {
    local pool key old selected original addr after saved prior prior_ts
    [ -s "$journal" ] || return 0
    read -r pool key old selected original addr prior prior_ts < "$journal" || return 1
    case "$prior" in '') prior=auto ;; auto|frozen) ;; *) return 1 ;; esac
    case "$key" in *'|4'|*'|6') ;; *) return 1 ;; esac
    case "$pool:${key%|?}" in
        yt_tcp:youtube.com|yt_tcp:ytimg.com|gv_tcp:googlevideo.com|rkn_tcp:instagram.com|rkn_tcp:cdninstagram.com|rkn_tcp:fbcdn.net|quic:youtube.com|quic:ytimg.com|quic:googlevideo.com|quic:instagram.com|quic:cdninstagram.com|quic:fbcdn.net) ;;
        yt_tcp:*|gv_tcp:*|rkn_tcp:*|quic:*)
            media_domain_valid "${key%|?}" || return 1
            [ "$original" = domain ] || return 1 ;;
        *) return 1 ;;
    esac
    after=$(media_row)
    saved=$(sed -n '2p' "$journal")
    if [ "$pool" = yt_tcp ] && [ "$original" != domain ] && [ "$original" != manual ] && [ "$key" = 'ytimg.com|4' ] && [ "$original" != "$addr" ]; then
        sh "$preview" restore "$addr" "$original" || [ "$?" = 2 ] || return 1
    fi
    if [ -n "$saved" ] && [ "$after" = "$saved" ]; then
        if [ "$old" -gt 0 ]; then
            Z2K_EXPECT_ROW="$after" Z2K_MEDIA_TS="$prior_ts" state_set "$pool" "$key" "$old" "$prior" || return 1
        else
            Z2K_EXPECT_ROW="$after" state_delete "$pool" "$key" || return 1
        fi
    fi
    rm -f "$journal"
}
recover_media || exit 1
# Keep a stable baseline across all groups. Never recreate an operator's
# removed lock from the snapshot or overwrite a manual edit.
_state_lock "$STATE_FILE" || exit 1
state_read > "$dir/state-before" || { _state_unlock "$STATE_FILE"; exit 1; }
_state_unlock "$STATE_FILE"
edited() {
    [ -s "$dir/edits" ] && awk -v p="$pool" -v k="$key" '
        ($1=="*" || $1==p) && ($2=="*" || $2==k) {found=1}
        END {exit !found}' "$dir/edits"
}
load_current() {
    local current initial
    current=$(media_row)
    initial=$(awk -F '\t' -v p="$pool" -v k="$key" '$1==p && $2==k {print $3,$5}' "$dir/state-before")
    if edited; then return 1; fi
    case "$initial" in
        *" frozen") [ "$initial" = "$(printf '%s\n' "$current" | awk '{print $3,$5}')" ] || return 1 ;;
    esac
    if [ "$current" != "$before" ]; then
        # Only an auto row can be rebased. Deletion, pin and SNI edits win.
        [ "$locked" = false ] && [ "$prior" != frozen ] && [ "$pin" = frozen ] &&
            [ "$(printf '%s\n' "$current" | awk '{print $5}')" = auto ] &&
            [ "$(printf '%s\n' "$current" | cut -s -f6)" = "$(printf '%s\n' "$before" | cut -s -f6)" ] || return 1
        before=$current
        old=$(printf '%s\n' "$before" | awk '{print $3+0}')
        prior=auto
    fi
}
check_applied() {
    local attempt=1 limit=1 reason
    [ "$q" != true ] || limit=3
    while same_generation && ! edited && [ "$(media_row)" = "$after" ]; do
        if "$detect" media -target "$kind" -family "$family" -quic="$q" -summary -timeout 30s 2>"$dir/control-error"; then
            same_generation && ! edited && [ "$(media_row)" = "$after" ]
            return $?
        fi
        reason=$(awk '$1=="control" && $2=="failed" {print $3}' "$dir/control-error")
        echo "$target $attempt ${reason:-unavailable}" >> "$dir/control-log"
        [ "$attempt" -lt "$limit" ] || return 1
        attempt=$((attempt+1))
        say "$target · повтор контрольной загрузки $attempt из $limit"
        sleep 2
    done
    return 1
}
: > "$dir/control-log"
trap 'recover_media || media_report "recovery restore-skipped"; exit 1' HUP INT TERM
run_target() {
    if [ "$planning" = 1 ]; then
        [ -s "$zd/lists/custom-strategies/$2.txt" ] || echo "$1$suffix $2"
        return 0
    fi
    local target="$1" pool="$2" key="$3" ips="$4" first="$5" before old count result selected addr after
    local previous elapsed kind="$1" q=false
    [ "$pool" != quic ] || q=true
    target=$kind$suffix
    same_generation || return 1
    within_window || { media_report "$target deferred"; return 1; }
    if [ -r /proc/meminfo ] && [ -r /proc/loadavg ] && [ -r /proc/stat ]; then
        awk '/^MemAvailable:/ {if ($2 < 24576) exit 1}
             /^cpu[0-9]+ / {cores++}
             FILENAME=="/proc/loadavg" && cores && $1 > 2*cores {exit 1}' /proc/meminfo /proc/stat /proc/loadavg ||
            { media_report "$target paused"; say "Проверка $target отложена из-за нагрузки."; return 1; }
    fi
    [ ! -s "$zd/lists/custom-strategies/$pool.txt" ] || { media_report "$target custom"; return 0; }
    count=$(awk -v k="$pool" '$1==k {print $2}' "$dir/pools")
    [ -n "$count" ] || { media_report "$target disabled"; return 0; }
    before=$(media_row)
    old=$(printf '%s\n' "$before" | awk '{print $3+0}')
    local prior pin=auto compare=0 locked=false
    prior=$(printf '%s\n' "$before" | awk '{print $5}')
    case "${key%|?}" in
        youtube.com|ytimg.com|googlevideo.com|instagram.com|cdninstagram.com|fbcdn.net) pin=frozen ;;
    esac
    load_current || { media_report "$target changed"; return 1; }
    case "$prior" in
        frozen)
            pin=frozen
            locked=true
            if [ "$mode" = auto ]; then
                check_pin || return 1
                [ "$compare" = 1 ] || return 0
            fi
            say "$target · сравниваем с закреплённой стратегией №$old." ;;
        auto|'') ;;
        *) media_report "$target changed"; return 1 ;;
    esac
    local baseline label
    case "$kind" in
        domain:*) label=$single ;;
        site) label=YouTube ;; preview) label=Превью ;; video) label=Googlevideo ;;
        instagram) label=Instagram ;; *) label=$kind ;;
    esac
    if [ "$q" = true ]; then label="$label · HTTP/3"; else label="$label · TCP"; fi
    say "$label · IPv${family#ip} · стратегий в группе $count"
    echo "$target 0 $count check" > "$dir/progress"
    previous=$(awk -v t="$target" '$1==t && ($3=="confirmed" || $3=="improved") {print $2,$10; exit}' "$resume" 2>/dev/null)
    if [ "$mode" = auto ] && [ "$locked" = false ] && [ -n "$previous" ]; then
        set -- $previous
        baseline=${2:-0}
        case "$baseline" in *[!0-9]*) baseline=0 ;; esac
        if [ "$old" = "$1" ] && [ "$baseline" -gt 0 ]; then
            if control_ok || { same_generation && control_ok; }; then
                [ "$kind" != site ] || youtube=$old
                media_report "$target healthy $old"
                return 0
            fi
            same_generation || return 1
        fi
    fi
    within_window || { media_report "$target deferred"; return 1; }
    result=$("$detect" media -target "$kind" -family "$family" -quic="$q" -dir "$dir" -ips "$ips" -count "$count" -first "$first" -current "$old" -locked="$locked" -summary -timeout 4m) ||
        { media_report "$target unavailable"; say "Ресурс недоступен. Проверка отложена."; return 1; }
    set -- $result
    same_generation && load_current || { media_report "$target changed"; return 1; }
    case "$locked:$1" in
        *:skip-ipv6) media_report "$target skip-ipv6"; return 0 ;;
        true:retained)
            if [ "$kind" = site ]; then youtube=$old; fi
            media_report "$target retained $old"
            say "Стратегия №$old осталась закреплённой."
            return 0 ;;
        true:improved)
            [ "$3" -gt 0 ] && [ "$3" -le "$count" ] &&
                { [ "$3" != "$old" ] || { [ "$target" = preview ] && [ "$4" != "${original#manual:}" ] && [ "$4" != - ]; }; } ||
                { media_report "$target changed"; return 1; } ;;
        false:confirmed) ;;
        *) media_report "$target $result previous $old"; say "Нет подтверждённого результата. Выбор сохранён."; return 1 ;;
    esac
    if [ "$old" = 0 ]; then media_report "$target $result previous -"
    else media_report "$target $result previous $old"; fi
    echo "$target $3 $count apply" > "$dir/progress"
    say "Проверяем победителя №$3 на обычном соединении."
    [ "$2" = "$key" ] || { media_report "$target key-conflict"; return 1; }
    selected=$3
    addr=$4
    if [ "$kind" = site ]; then youtube=$selected; fi
    same_generation && [ "$(media_row)" = "$before" ] || { media_report "$target changed"; return 1; }
    if [ -n "$single" ] && [ "$(media_domain_pool "$single")" != "$domain_pool" ]; then
        media_report "$target changed"; return 1
    fi
    # Only apply results from the standard two-label profiles.
    if [ "${Z2K_MEDIA_APPLY:-1}" != 1 ]; then media_report "$target measured"; return 0; fi
    [ ! -e "$journal" ] || return 1
    local ts sni
    ts=$(_state_prev_ts "$pool" "$key" "$selected")
    [ -n "$ts" ] || ts=$(date +%s) || return 1
    sni=$(printf '%s\n' "$before" | cut -s -f6)
    # Persist the expected row before updating either state file.
    {
        printf '%s %s %s %s %s %s %s %s\n' "$pool" "$key" "$old" "$selected" "${original:--}" "$addr" "${prior:-auto}" "$(printf '%s\n' "$before" | cut -s -f4)" &&
        printf '%s\t%s\t%s\t%s\t%s' "$pool" "$key" "$selected" "$ts" "$pin" &&
        { [ -z "$sni" ] || printf '\t%s' "$sni"; } && printf '\n'
    } > "$journal.new" && mv "$journal.new" "$journal" || return 1
    Z2K_EXPECT_ROW="$before" Z2K_MEDIA_TS="$ts" state_set "$pool" "$key" "$selected" "$pin" || { rm -f "$journal"; media_report "$target changed"; return 1; }
    after=$(media_row)
    [ "$after" = "$(sed -n '2p' "$journal")" ] || { recover_media; media_report "$target changed"; return 1; }
    sleep 3
    if same_generation && [ "$(media_row)" = "$after" ]; then
        if [ "$target" != preview ] || sh "$preview" apply "$original" "$addr"; then
            if check_applied; then
                rm -f "$journal"
                checkpoint || return 1
                media_report "$target applied $selected $pin"
                if [ "$pin" = frozen ]; then
                    say "Закреплена стратегия №$selected."
                else
                    say "Применена стратегия №$selected."
                fi
                return 0
            fi
        fi
    fi
    recover_media || media_report "$target restore-skipped"
    media_report "$target check-failed"
    say "Контроль не пройден. Проверьте результат отката."
    return 1
}
incomplete=0
original=-
run_family() {
    local family=ip$1 suffix=$2 protocol=$3 youtube=0 ips='' yt=yt_tcp gv=gv_tcp meta=rkn_tcp
    if [ "$protocol" = quic ]; then
        grep -q '^Z2K_QUIC_OFF=1$' "$CONFIG_FILE" && return 0
        grep -q '^quic[[:space:]]' "$dir/pools" || return 0
        yt=quic gv=quic meta=quic
    fi
    if ! grep -q '^Z2K_CATEGORY_YOUTUBE=0$' "$CONFIG_FILE" &&
        { [ "$yt" != quic ] || ! grep -q '^Z2K_YT_QUIC_OFF=1$' "$CONFIG_FILE"; }; then
        if [ "$planning" = 0 ] && [ -z "$suffix" ]; then
            sh "$preview" candidates > "$dir/candidates" || : > "$dir/candidates"
            original=$(head -n 1 "$dir/candidates")
            ips=$(awk 'NR>1 {printf "%s%s",sep,$1;sep=","}' "$dir/candidates")
        fi
        run_target site "$yt" "youtube.com|$1" '' 0 || incomplete=1
        if [ "$planning" = 1 ] || [ -n "$ips$suffix" ]; then
            run_target preview "$yt" "ytimg.com|$1" "$ips" "$youtube" || incomplete=1
        else media_report "preview manual-or-unavailable"; incomplete=1; fi
        run_target video "$gv" "googlevideo.com|$1" '' 0 || incomplete=1
    fi
    if ! grep -q '^Z2K_CATEGORY_RKN=0$' "$CONFIG_FILE"; then
        run_target instagram "$meta" "instagram.com|$1" '' 0 || incomplete=1
        [ "$planning" = 1 ] || media_report "api$suffix limited"
        for cdn in cdninstagram.com fbcdn.net; do
            run_target "$cdn" "$meta" "$cdn|$1" '' 0 || incomplete=1
        done
    fi
}
run_single() {
    local family=ip$1 suffix=$2
    run_target "domain:$domain_pool:$single" "$domain_pool" "$base|$1" '' 0 || incomplete=1
    if ! grep -q '^Z2K_QUIC_OFF=1$' "$CONFIG_FILE" && grep -q '^quic[[:space:]]' "$dir/pools" &&
        { [ "$domain_pool" = rkn_tcp ] || ! grep -q '^Z2K_YT_QUIC_OFF=1$' "$CONFIG_FILE"; }; then
        suffix=$2-quic
        run_target "domain:quic:$single" quic "$base|$1" '' 0 || incomplete=1
    fi
}
if [ -n "$single" ]; then
    original=domain
    domain_pool=$(media_domain_pool "$single") || exit 1
    case "$domain_pool" in
        excluded) say "Домен в исключениях."; media_report "domain:rkn_tcp:$single excluded"; media_report "end $(date +%s) 1"; exit 1 ;;
        unlisted) say "Добавьте домен в свои домены для обработки."; media_report "domain:rkn_tcp:$single unlisted"; media_report "end $(date +%s) 1"; exit 1 ;;
        rkn_tcp) category=RKN ;;
        yt_tcp|gv_tcp) category=YOUTUBE ;;
        *) exit 1 ;;
    esac
    if grep -q "^Z2K_CATEGORY_${category}=0$" "$CONFIG_FILE"; then
        say "Категория выключена."; media_report "domain:$domain_pool:$single disabled"; media_report "end $(date +%s) 1"; exit 1
    fi
fi
ipv6=0
if [ -r /proc/net/if_inet6 ] && ! grep -q '^DISABLE_IPV6=1$' "$CONFIG_FILE" &&
    ip -6 route show default 2>/dev/null | grep -q '^default '; then ipv6=1; fi
walk_targets() {
    local planning=$1
    if [ -n "$single" ]; then
        run_single 4 ''
        if [ "$ipv6" = 1 ]; then run_single 6 -v6; fi
    else
        run_family 4 '' tcp
        run_family 4 -quic quic
        if [ "$ipv6" = 1 ]; then
            run_family 6 -v6 tcp
            run_family 6 -v6-quic quic
        fi
    fi
}
# One sweep, two repeats, a series of ranges for TCP video finalists
# and one ordinary-connection check. At most four finalists per group.
walk_targets 1 | awk -v start="$started" '
    NR==FNR {pool[$1]=$2; next}
    pool[$2]>0 {
        n=pool[$2]; names[++i]=$1; offset[i]=sum+0
        rounds=($1=="video" || $1=="video-v6") ? 3 : 2
        sum+=n+rounds*(n<4?n:4)+1
    }
    END {for(j=1;j<=i;j++) print names[j],offset[j],sum,start}
' "$dir/pools" - > "$dir/plan"
walk_targets 0
same_generation || { media_report stopped; exit 1; }
if [ "$mode" = auto ] && [ -s "$dir/health" ] && ! cmp -s "$dir/health" "$health"; then
    mkdir -p "$zd/state" && cp "$dir/health" "$health.new" && mv "$health.new" "$health" || exit 1
fi
if [ "$incomplete" = 0 ]; then
    say "Проверка завершена."
else
    say "Проверка завершена частично. Подробности в разделе диагностики."
fi
state_read > "$dir/state-after" || incomplete=1
awk -F '\t' 'FILENAME==ARGV[1] {if($5=="frozen") locks[$1 FS $2]=1; next}
    $5=="frozen" {delete locks[$1 FS $2]}
    END {for(k in locks) print k}' "$dir/state-before" "$dir/state-after" > "$dir/locks-removed"
if [ -s "$dir/locks-removed" ]; then
    incomplete=1
    say "Набор замков изменился во время проверки."
fi
media_report "end $(date +%s) $incomplete"
