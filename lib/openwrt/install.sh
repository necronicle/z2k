#!/bin/sh
# Вызывается из z2k.sh после проверки подписи. Все файлы берём из того же тега.
ow_packages() {
    local sha
    sha=$(_z2k_manifest_sha lib/openwrt/packages.sh)
    [ -n "$sha" ] || die "Не найдена карта зависимостей OpenWrt"
    z2k_ow_get "$GITHUB_RAW/lib/openwrt/packages.sh" "$WORK_DIR/packages.sh" "$sha" || die "Не получена карта зависимостей"
    . "$WORK_DIR/packages.sh"
    (umask 022; ow_dependencies)
    ubus list service | grep -qx service || die "Нет работающего procd"
}

ow_engine() {
    local archive="$WORK_DIR/engine.tar.gz" base="$WORK_DIR/engine" bin
    local url="https://github.com/necronicle/zapret2-z2k/releases/download/v1.0.9-z2k-r0/zapret2-v1.0.9-z2k-r0-openwrt-embedded.tar.gz"
    local sha=ccfbd66db8afff5e0be713f093310d17def6ce7d8061ec44a7eab4e288050843
    z2k_ow_get "$url" "$archive" "$sha" || die "Ошибка загрузки или проверки движка"
    local root=${url##*/} dest
    root=${root%-openwrt-embedded.tar.gz}
    mkdir "$base"
    # /tmp находится в оперативной памяти. Распаковываем только нужную архитектуру.
    tar -xzf "$archive" -C "$base" "$root/common" "$root/lua" "$root/binaries/$OW_ENGINE"
    [ -x "$base/$root/binaries/$OW_ENGINE/nfqws2" ] || die "Нет движка для $OW_ARCH"
    cp -R "$base/$root/common" "$base/$root/lua" "$OW_STAGE/"
    for bin in nfqws2 ip2net mdig; do
        case "$bin" in nfqws2) dest=nfq2 ;; *) dest=$bin ;; esac
        mkdir -p "$OW_STAGE/$dest"
        cp "$base/$root/binaries/$OW_ENGINE/$bin" "$OW_STAGE/$dest/$bin"
        chmod 755 "$OW_STAGE/$dest/$bin"
    done
    for bin in "$OW_STAGE"/lua/*.lua.gz; do gunzip "$bin"; done
    rm -rf "$base" "$archive"
}

ow_place() {
    local src="$1" dst="$2" hash="$3" existing="$OW_ROOT/$2" out="$OW_STAGE/$2"
    mkdir -p "${out%/*}"
    if [ -f "$existing" ] && [ ! -L "$existing" ] &&
        [ "$(sha256sum "$existing" | cut -d' ' -f1)" = "$hash" ]; then
        # Не занимать второе место под неизменённые исполняемые файлы.
        case "$dst" in
            bin/*) ln "$existing" "$out" 2>/dev/null || cp "$existing" "$out" ;;
            *) cp "$existing" "$out" ;;
        esac
    else
        z2k_ow_get "$GITHUB_RAW/$src" "$out" "$hash" || die "Не загружен или повреждён $src"
    fi
}

ow_payload() {
    local f sha dst arch
    arch=${OW_ENGINE#linux-}
    [ "$arch" != x86_64 ] || arch=amd64
    awk -F'"' '/"files_sha256"[[:space:]]*:/ { active=1; next }
        active && /^[[:space:]]*}/ {exit}
        active && length($4)==64 && $4 ~ /^[0-9a-f]+$/ {print $2, $4}' "$Z2K_HASH_MANIFEST" > "$WORK_DIR/files"
    while read -r f sha; do
        case "$f" in
            /*|*..*|*[!A-Za-z0-9_./+-]*) die "Недопустимый путь манифеста" ;;
            lib/openwrt/*.sh|lib/utils.sh|lib/strategies.sh|lib/config_official.sh|lib/auto_update.sh|\
            strats_new2.txt|quic_strats.ini|z2k.sh|files/fake/*|webpanel/cgi/*.sh) dst="$f" ;;
            files/lists/extra_strats/*) dst=${f#files/lists/} ;;
            files/lists/*) dst=${f#files/} ;;
            files/lua/*|files/etc/*) dst=${f#files/} ;;
            files/init.d/S96z2k-rt-proxy|files/init.d/S98tg-tunnel) dst=etc/${f##*/}.source ;;
            files/z2k-ppe-deoffload.sh|files/z2k-nfqueue-selfheal.sh|files/z2k-fix-tg-watchdog.sh|files/z2k-tg-watchdog.sh|files/z2k-agh-sync.sh) continue ;;
            files/z2k-*.sh|files/z2k-*.awk) dst=${f#files/} ;;
            webpanel/lighttpd.conf) dst=webpanel/lighttpd.conf.in ;;
            webpanel/www/*) dst=${f#webpanel/} ;;
            z2k-detect/builds/z2k-detect-linux-"$OW_GOARCH") dst=bin/z2k-detect ;;
            mtproxy-client/builds/tg-mtproxy-client-linux-"$arch") dst=bin/tg-mtproxy-client ;;
            mtproxy-client/builds/z2k-rt-proxy-linux-"$arch") dst=bin/z2k-rt-proxy ;;
            z2k-warpd/builds/z2k-warpd-linux-"$arch")
                [ -x "$OW_ROOT/bin/z2k-warpd" ] || continue
                dst=bin/z2k-warpd ;;
            *) continue ;;
        esac
        ow_place "$f" "$dst" "$sha"
    done < "$WORK_DIR/files"
    for f in z2k.sh lib/openwrt/control.sh lib/openwrt/service.sh lib/openwrt/network.sh lib/openwrt/daemon.sh \
        lib/openwrt/env.sh lib/openwrt/packages.sh lib/openwrt/proxy.sh lib/openwrt/dns.sh lib/openwrt/snapshot.sh \
        lib/openwrt/warp.sh lib/openwrt/diag.sh lib/openwrt/hotplug.sh lib/openwrt/warp-init.sh \
        lib/openwrt/warp-run.sh lib/utils.sh lib/auto_update.sh lib/config_official.sh lib/strategies.sh \
        z2k-auto-update.sh z2k-scheduler.sh z2k-media-test.sh z2k-warp.sh z2k-tg-redirect.sh z2k-rt-route.sh lists/rt-domains.txt \
        bin/z2k-detect bin/tg-mtproxy-client webpanel/cgi/actions.sh webpanel/cgi/api.sh webpanel/cgi/auth.sh \
        www/index.html webpanel/lighttpd.conf.in etc/z2k-update-pub.pem; do
        [ -s "$OW_STAGE/$f" ] || die "Неполный выпуск: нет $f"
    done
    # Один реестр псевдонимов для движка и общего валидатора.
    local file name
    for file in "$OW_STAGE"/files/fake/*.bin; do
        name=${file##*/}
        name=${name%.bin}
        case "$name" in
            tls_clienthello_max_ru) name=tls_max_ru ;;
            quic_initial_www_google_com) name=quic_google ;;
            quic_initial_rutracker_org) name=quic_rutracker ;;
            quic_[0-9]) name=quic${name#quic_} ;;
        esac
        printf '%s\n' "--blob=$name:@$OW_ROOT/files/fake/${file##*/}"
    done > "$OW_STAGE/etc/nfq-blobs"
    sed -i -e 's/<html lang="ru">/<html lang="ru" data-platform="openwrt">/' \
        -e 's/KEENETIC/OPENWRT β/g' -e 's/Keenetic/OpenWrt beta/g' "$OW_STAGE/www/index.html"
    mkdir -p "$OW_STAGE/bin" "$OW_STAGE/www/cgi-bin" "$OW_STAGE/state"
    mkdir -p "$OW_STAGE/init.d"
    cp "$OW_STAGE/lib/openwrt/service.sh" "$OW_STAGE/init.d/z2k"
    cp "$OW_STAGE/lib/openwrt/panel.sh" "$OW_STAGE/init.d/z2k-panel"
    # Из общего выпуска нужны те же адреса. Скрипты Entware не исполняем.
    local etc="$OW_STAGE/etc"
    sed -n 's/^SENTINEL="\([0-9.]*\)"$/\1/p' "$etc/S96z2k-rt-proxy.source" > "$etc/rt-address"
    sed -n 's/^DOMAINS="\([a-z0-9. -]*\)"$/\1/p' "$etc/S96z2k-rt-proxy.source" | tr ' ' '\n' > "$etc/rt-domains"
    sed -n 's/^CDN_CIDRS="\([0-9./ ]*\)"$/\1/p' "$etc/S98tg-tunnel.source" | tr ' ' '\n' > "$etc/tg-cdn"
    [ -s "$etc/rt-address" ] && [ -s "$etc/rt-domains" ] && [ -s "$etc/tg-cdn" ] || die "Нет адресов локальных служб"
    rm "$etc/S96z2k-rt-proxy.source" "$etc/S98tg-tunnel.source"
    cp "$OW_STAGE/lib/openwrt/proxy-service.sh" "$OW_STAGE/init.d/z2k-telegram"
    cp "$OW_STAGE/lib/openwrt/proxy-service.sh" "$OW_STAGE/init.d/z2k-rt"
    cp "$OW_STAGE/lib/openwrt/warp-service.sh" "$OW_STAGE/init.d/z2k-warp"
    cp "$OW_STAGE/lib/openwrt/scheduler-service.sh" "$OW_STAGE/init.d/z2k-scheduler"
    chmod 755 "$OW_STAGE"/init.d/z2k*
    cp "$WORK_DIR/z2k-verify" "$OW_STAGE/bin/"
    cp "$WORK_DIR/UPDATES.json" "$WORK_DIR/UPDATES.json.sig" "$OW_STAGE/"
    cmp -s "$WORK_DIR/pub.pem" "$OW_STAGE/etc/z2k-update-pub.pem" || die "Смена ключа требует ручного подтверждения"
    ln -s ../../webpanel/cgi/api.sh "$OW_STAGE/www/cgi-bin/api"
    ln -s ../webpanel/cgi/actions.sh "$OW_STAGE/lib/media-actions.sh"
    mkdir -p "$OW_STAGE/extra_strats/cache/autocircular"
    chmod 755 "$OW_STAGE" "$OW_STAGE"/bin/* "$OW_STAGE"/*.sh "$OW_STAGE"/lib/openwrt/*.sh "$OW_STAGE"/webpanel/cgi/api.sh
    chmod -R a+rX "$OW_STAGE/www" "$OW_STAGE/files" "$OW_STAGE/lists" "$OW_STAGE/lua" "$OW_STAGE/extra_strats"
}

ow_preserve() {
    local path
    for path in config state .z2k-meta-dns-status .z2k-meta-dns-pending .z2k-meta-media-owned \
        .z2k-scheduler-state .z2k-relay-id .z2k-media-resume .z2k-media-transaction lists/extra-domains.txt lists/custom-strategies lists/warp \
        ipset lists/rt-bridge.txt lists/whitelist.txt lists/autohostlist-domains.txt lists/dns-check.txt webpanel/password extra_strats/cache webpanel/port webpanel/hosts; do
        if [ -e "$OW_ROOT/$path" ]; then
            rm -rf "${OW_STAGE:?}/$path"
            cp -a "$OW_ROOT/$path" "$OW_STAGE/$path"
        fi
    done
}

ow_rollback() {
    local rc=$?
    trap - EXIT INT HUP TERM
    if [ "$OW_SWITCHED" = 1 ] && [ -f "$OW_ROOT/.z2k-openwrt" ]; then
        sh "$OW_ROOT/lib/openwrt/control.sh" detach || true
        rm -rf "$OW_ROOT"
    fi
    if [ "$OW_DETACHED" = 1 ]; then
        if [ -d "$OW_BACKUP" ] && [ ! -e "$OW_ROOT" ]; then mv "$OW_BACKUP" "$OW_ROOT"; fi
        sh "$OW_ROOT/lib/openwrt/control.sh" attach || echo "Не удалось поднять предыдущий выпуск" >&2
    fi
    rm -rf "$OW_STAGE" "$WORK_DIR"
    exit "$rc"
}

ow_install() {
    local tag="$1" seq="$2"
    [ -d /opt ] || mkdir -m 755 /opt
    OW_STAGE=$(mktemp -d /opt/.z2k-stage.XXXXXX)
    OW_BACKUP="$OW_STAGE.prev"
    OW_SWITCHED=0
    OW_DETACHED=0
    export OW_AUTOSTART=1 OW_START_ENGINE=1
    trap ow_rollback EXIT
    ow_packages
    ow_engine
    ow_payload
    printf '%s\n' "$seq" > "$OW_STAGE/.z2k-openwrt"
    printf '%s\n' "$tag" > "$OW_STAGE/.z2k-installed-tag"
    printf '%s\n' z2k-enhanced > "$OW_STAGE/.z2k-branch"
    sh "$OW_STAGE/lib/openwrt/control.sh" preflight
    if [ -d "$OW_ROOT" ]; then
        if [ -x /etc/init.d/z2k ]; then
            /etc/init.d/z2k enabled || OW_AUTOSTART=0
            /etc/init.d/z2k running engine || OW_START_ENGINE=0
        fi
        OW_DETACHED=1
        sh "$OW_ROOT/lib/openwrt/control.sh" detach
        # Снимок после остановки писателей сохраняет последний выбор в панели.
        ow_preserve
        mv "$OW_ROOT" "$OW_BACKUP"
    fi
    OW_SWITCHED=1
    mv "$OW_STAGE" "$OW_ROOT"
    sh "$OW_ROOT/lib/openwrt/control.sh" configure
    sh "$OW_ROOT/lib/openwrt/control.sh" attach
    OW_SWITCHED=0 OW_DETACHED=0
    rm -rf "$OW_BACKUP"
    echo "Установлен Z2K $tag (OpenWrt beta)"
}
