#!/bin/sh
# Общий контроллер вызывает init через sh, а rc.common требует shebang.
case "$1" in
    status) exec /etc/init.d/z2k-warp running warp ;;
    start|stop|restart) exec /etc/init.d/z2k-warp "$1" ;;
    *) exit 2 ;;
esac
