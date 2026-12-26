#!/bin/sh
# Ручной снимок обработки пакетов. Версия, пароли, профили туннелей
# и системные файлы в восстановлении не участвуют.
set -e
Z=/opt/zapret2
L=$Z/lib/openwrt
S=/etc/init.d/z2k
saved=$Z/state/snapshot
umask 077
work=$(mktemp -d "$Z/state/.snapshot.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' INT TERM HUP
paths='config lists/whitelist.txt lists/extra-domains.txt lists/custom-strategies
ipset/zapret-hosts-user-exclude.txt extra_strats/cache/autocircular/state.tsv'

save() {
    local path
    for path in $paths; do
        [ -e "$Z/$path" ] || continue
        mkdir -p "$(dirname "$work/$path")"
        cp -a "$Z/$path" "$work/$path"
    done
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
}
resume() {
    [ "$running" = 1 ] || return 0
    "$S" start || return 1
    local i=0
    until "$S" running engine && ow_queue_ready; do
        [ "$i" -lt 10 ] || return 1
        i=$((i+1))
        sleep 1
    done
}
undo() {
    local rc=$?
    trap - EXIT INT TERM HUP
    if [ "$running" = 1 ]; then "$S" stop || :; fi
    if replace "$work" && resume; then
        rm -rf "$work"
        echo "Снимок не применён. Возвращены прежние настройки." >&2
    else
        echo "Не удалось восстановить настройки автоматически. Копия сохранена в $work." >&2
    fi
    exit "$rc"
}

case "$1" in
    snapshot)
        save
        if [ -d "$saved" ]; then mv "$saved" "$work.old"; fi
        if ! mv "$work" "$saved"; then
            if [ -d "$work.old" ]; then mv "$work.old" "$saved"; fi
            exit 1
        fi
        rm -rf "$work.old"
        echo "Снимок настроек сохранён."
        ;;
    rollback)
        [ -s "$saved/config" ] || { echo "Сначала выполните z2k snapshot." >&2; exit 1; }
        cmp -s "$saved/tag" "$Z/.z2k-installed-tag" || { echo "Снимок относится к другому выпуску." >&2; exit 1; }
        printf 'Восстановить настройки обработки и списки из снимка? [y/N] '
        read -r answer
        case "$answer" in y|Y|да) ;; *) exit 0 ;; esac
        . "$L/env.sh"
        running=0
        if "$S" running engine; then running=1; fi
        save
        # Выбор пользователя в Telegram, WARP и обновлениях не меняется.
        keep='^(TG_PROXY_USER_DISABLED|GAME_WARP_ENABLED|Z2K_(RELAY_[A-Z_]+|WARP_[A-Z_]+|VPS_GH_IP|OPKG_VPS|GITHUB_RAW|AUTO_UPDATE_ENABLED|AU_HOUR|MEDIA_NIGHTLY))='
        grep -Ev "$keep" "$saved/config" > "$work/restored"
        grep -E "$keep" "$work/config" >> "$work/restored" || [ "$?" = 1 ]
        trap undo EXIT
        if [ "$running" = 1 ]; then "$S" stop; fi
        replace "$saved"
        sh "$L/daemon.sh" validate >/dev/null
        sh "$L/network.sh" check
        resume
        trap 'rm -rf "$work"' EXIT
        echo "Настройки из снимка восстановлены."
        ;;
    *) exit 2 ;;
esac
