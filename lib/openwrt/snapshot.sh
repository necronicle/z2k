#!/bin/sh
# Ручной снимок обработки пакетов. Версия, пароли, профили туннелей
# и системные файлы в восстановлении не участвуют.
set -e
Z=/opt/zapret2
L=$Z/lib/openwrt
saved=$Z/state/snapshot
umask 077
. "$L/env.sh"
. "$Z/lib/utils.sh"
paths='config lists/whitelist.txt lists/extra-domains.txt
ipset/zapret-hosts-user-exclude.txt extra_strats/cache/autocircular/state.tsv'
strategies=lists/custom-strategies

cleanup() {
    local rc=$?
    trap - EXIT INT TERM HUP
    if [ -n "$work" ]; then
        # Сигнал может прийти между двумя переименованиями снимка.
        if [ -d "$work.old" ]; then
            if [ -d "$saved" ]; then
                rm -rf "$work.old" || :
            elif ! mv "$work.old" "$saved"; then
                echo "Предыдущий снимок сохранён в $work.old." >&2
            fi
        fi
        rm -rf "$work" || :
    fi
    z2k_config_lock_release || :
    exit "$rc"
}

new_work() {
    work=
    z2k_config_lock_acquire "$Z/config" || return 1
    trap cleanup EXIT
    trap 'exit 1' INT TERM HUP
    work=$(mktemp -d "$Z/state/.snapshot.XXXXXX")
}

copy_strategies() {
    local from="$1" to="$2" file target
    [ -d "$from" ] || return 0
    mkdir -p "${to%/*}" || return 1
    [ -d "$to" ] || mkdir -m 755 "$to" || return 1
    # Пулы лежат непосредственно в *.txt. Старые снимки и прерванные
    # записи могут содержать .strategy.*/original рядом с ними.
    for file in "$from"/*.txt; do
        [ -f "$file" ] || continue
        target=$to/${file##*/}
        [ ! -d "$target" ] && cp -a "$file" "$target" || return 1
    done
}

save() {
    local path
    for path in $paths; do
        [ -e "$Z/$path" ] || continue
        mkdir -p "$(dirname "$work/$path")"
        cp -a "$Z/$path" "$work/$path"
    done
    copy_strategies "$Z/$strategies" "$work/$strategies"
    cp "$Z/.z2k-installed-tag" "$work/tag"
}
replace() {
    local path
    for path in $paths; do
        if [ "$1" = "$saved" ] && [ "$path" = config ]; then
            mv -f "$work/restored" "$Z/config" || return 1
        elif [ -e "$1/$path" ]; then
            if [ -d "$Z/$path" ]; then rm -rf "${Z:?}/$path"; fi
            cp -a "$1/$path" "$Z/$path" || return 1
        else
            rm -rf "${Z:?}/$path" || return 1
        fi
    done
    # Убираем опубликованные пулы, в том числе пулы, отсутствующие в снимке.
    # Каталоги с резервными копиями прерванных записей здесь не нужны.
    for path in "$Z/$strategies"/*.txt; do
        if [ -f "$path" ] || [ -L "$path" ]; then rm -f "$path" || return 1; fi
    done
    copy_strategies "$1/$strategies" "$Z/$strategies"
}
resume() {
    [ "$running" = 1 ] || return 0
    ow_service_apply start || return 1
    local i=0
    until "$INIT_SCRIPT" running engine && ow_queue_ready; do
        [ "$i" -lt 10 ] || return 1
        i=$((i+1))
        sleep 1
    done
}
undo() {
    local rc=$?
    trap - EXIT INT TERM HUP
    if [ "$running" = 1 ]; then ow_service_run stop || :; fi
    if replace "$work" && resume; then
        rm -rf "$work" || :
        echo "Снимок не применён. Возвращены прежние настройки." >&2
    else
        echo "Не удалось восстановить настройки автоматически. Копия сохранена в $work." >&2
    fi
    z2k_config_lock_release || :
    exit "$rc"
}

check_saved() {
    [ -s "$saved/config" ] || { echo "Сначала выполните z2k snapshot." >&2; return 1; }
    cmp -s "$saved/tag" "$Z/.z2k-installed-tag" || { echo "Снимок относится к другому выпуску." >&2; return 1; }
}

restore_snapshot() (
    new_work
    check_saved
    running=0
    if "$INIT_SCRIPT" running engine; then
        running=1
        # При переходе со старого init флаг мог остаться нулём после boot.
        # Исправляем до резервной копии, чтобы и undo вернул актуальное намерение.
        if ! grep -qx ENABLED=1 "$Z/config"; then set_flag ENABLED 1 "$Z/config"; fi
    fi
    save
    # Оставляем текущее намерение запуска и выбор пользователя для других служб.
    keep='^(ENABLED|TG_PROXY_USER_DISABLED|GAME_WARP_ENABLED|Z2K_(RELAY_[A-Z_]+|WARP_[A-Z_]+|VPS_GH_IP|OPKG_VPS|GITHUB_RAW|AUTO_UPDATE_ENABLED|AU_HOUR|MEDIA_NIGHTLY))='
    grep -Ev "$keep" "$saved/config" > "$work/restored"
    grep -E "$keep" "$work/config" >> "$work/restored" || [ "$?" = 1 ]
    trap undo EXIT
    if [ "$running" = 1 ]; then ow_service_run stop; fi
    replace "$saved"
    sh "$L/daemon.sh" validate >/dev/null
    sh "$L/network.sh" check
    resume
    trap cleanup EXIT
    echo "Настройки из снимка восстановлены."
)

case "$1" in
    snapshot)
        new_work
        save
        if [ -d "$saved" ]; then mv "$saved" "$work.old"; fi
        mv "$work" "$saved"
        echo "Снимок настроек сохранён."
        ;;
    rollback)
        check_saved
        printf 'Восстановить настройки обработки и списки из снимка? [y/N] '
        read -r answer
        case "$answer" in y|Y|да) ;; *) exit 0 ;; esac
        ow_with_service_lock restore_snapshot
        ;;
    *) exit 2 ;;
esac
