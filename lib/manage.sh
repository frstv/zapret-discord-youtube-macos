#!/bin/bash
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
. "$ROOT/lib/core.sh"
[ "$EUID" = 0 ] || { echo 'Запустите через sudo'; exit 1; }
stop_job() {
    local old_pid=
    if launchctl print "system/$LABEL" >/dev/null 2>&1; then
        old_pid=$(launchctl print "system/$LABEL" | /usr/bin/awk '/^[[:space:]]*pid = / {print $3; exit}')
        launchctl bootout "system/$LABEL"
        for _ in {1..50}; do
            if [ -z "$old_pid" ] || ! kill -0 "$old_pid" 2>/dev/null; then break; fi
            sleep 0.1
        done
        if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
            echo 'Служба ещё останавливается; повторите позже'; return 1
        fi
    fi
    /sbin/pfctl -a "$ANCHOR" -F all >/dev/null 2>&1 || true
}
case "${1:-}" in
    start|install)
        action=$1
        source_dir=${2:?}; strategy=${3:?}; filter=${4:?}; high=${5:?}
        validate_settings "$strategy" "$filter" "$high"
        [ -d "$source_dir" ] && [ -x "$source_dir/bin/tpws" ]
        (cd "$source_dir" && /usr/bin/shasum -a 256 -c bin/SHA256SUMS)
        build_args "$source_dir" "$strategy" "$filter" "$high"
        "$source_dir/bin/tpws" --dry-run "${TPWS_ARGS[@]}"
        [ ! -L "$INSTALL" ] || { echo 'Каталог установки — символьная ссылка'; exit 1; }
        if [ -d "$INSTALL" ] && [ -n "$(find "$INSTALL" -type l -print -quit)" ]; then
            echo 'В каталоге установки найдена символьная ссылка'; exit 1
        fi
        stop_job
        mkdir -p "$INSTALL/bin" "$INSTALL/lib" "$INSTALL/lists"
        chmod 755 "$INSTALL" "$INSTALL/bin" "$INSTALL/lib" "$INSTALL/lists"
        install -m 755 "$source_dir/bin/tpws" "$INSTALL/bin/tpws"
        for f in core.sh daemon.sh; do install -m 644 "$source_dir/lib/$f" "$INSTALL/lib/$f"; done
        for f in list-general.txt list-google.txt list-exclude.txt list-general-user.txt list-exclude-user.txt ipset-all.txt ipset-exclude.txt; do
            install -m 644 "$source_dir/lists/$f" "$INSTALL/lists/$f"
        done
        chown -R root:wheel "$INSTALL"
        chmod -R go-w "$INSTALL"
        render_plist "$strategy" "$filter" "$high" > "$INSTALL/runtime.plist"
        chmod 644 "$INSTALL/runtime.plist"
        /usr/bin/plutil -lint "$INSTALL/runtime.plist"
        if [ "$action" = install ] || [ -f "$PLIST" ]; then
            [ ! -L "$PLIST" ] || { echo 'plist — символьная ссылка'; exit 1; }
            install -m 644 "$INSTALL/runtime.plist" "$PLIST"
            chown root:wheel "$PLIST"
        fi
        touch /var/log/zapretmac.log
        chmod 644 /var/log/zapretmac.log
        launchctl enable "system/$LABEL"
        launchctl bootstrap system "$INSTALL/runtime.plist"
        sleep 2
        if ! launchctl print "system/$LABEL" | /usr/bin/grep -q 'state = running'; then
            echo 'Служба не запустилась. Последние сообщения:'
            tail -30 /var/log/zapretmac.log
            exit 1
        fi
        echo 'Служба запущена.'
        ;;
    stop) stop_job; echo 'Остановлено. Автозапуск, если включён, сохранён.';;
    remove)
        stop_job
        rm -f "$PLIST"
        [ ! -L "$INSTALL" ] || exit 1
        rm -rf "$INSTALL"
        echo 'Служба и автозапуск удалены. Исходная папка и журнал сохранены.'
        ;;
    status)
        if [ -f "$PLIST" ]; then echo 'Автозапуск: включён'; else echo 'Автозапуск: выключен'; fi
        launchctl print "system/$LABEL" 2>/dev/null | /usr/bin/grep -E 'state =|pid =|last exit code' || true
        echo 'Правила перенаправления:'
        /sbin/pfctl -a "$ANCHOR" -sn 2>/dev/null || true
        echo 'Последние сообщения:'
        [ ! -f /var/log/zapretmac.log ] || tail -15 /var/log/zapretmac.log
        ;;
    *) echo 'Команды: start, install, stop, remove, status'; exit 2;;
esac
