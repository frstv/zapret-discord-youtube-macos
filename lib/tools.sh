#!/bin/bash
check_files() {
    local p f h
    (cd "$ROOT" && /usr/bin/shasum -a 256 -c bin/SHA256SUMS) || return
    for p in 1 2 3 4 5; do
        for f in none loaded any; do
            for h in 0 1; do
                build_args "$ROOT" "$p" "$f" "$h" || return
                "$ROOT/bin/tpws" --dry-run "${TPWS_ARGS[@]}" >/dev/null 2>&1 || {
                    echo "Ошибка: strategy=$p ipset=$f high-tcp=$h"; return 1;
                }
            done
        done
    done
    echo 'Контрольная сумма и 30 конфигураций: OK'
}

diagnostics() {
    echo "macOS: $(sw_vers -productVersion 2>/dev/null), архитектура: $(uname -m)"
    echo "Комплект: $ROOT"
    check_files || return
    echo 'Бинарник:'; /usr/bin/file "$ROOT/bin/tpws"
    echo 'Порт службы:'
    /usr/sbin/lsof -nP -iTCP:"$PORT" -sTCP:LISTEN 2>/dev/null || true
    echo 'Служба:'
    /bin/launchctl print "system/$LABEL" 2>/dev/null | /usr/bin/grep -E 'state =|pid =|last exit code' || echo 'Не запущена / нет доступа к статусу.'
    echo 'DNS (discord.com):'; /usr/bin/dscacheutil -q host -a name discord.com
    echo 'Прокси macOS:'; /usr/sbin/scutil --proxy
    echo 'Журнал: /var/log/zapretmac.log'
    echo 'При сбоях проверьте VPN, Internet Sharing, DNS и другую стратегию.'
}

check_updates() {
    local latest
    latest=$(/usr/bin/curl -fSsL --proto '=https' --connect-timeout 5 --max-time 15 \
        https://api.github.com/repos/frstv/zapret-discord-youtube-macos/releases/latest |
        /usr/bin/sed -nE 's/.*"tag_name": *"([^"]+)".*/\1/p' | /usr/bin/head -1) || return
    [ -n "$latest" ] || { echo 'Не удалось получить версию релиза'; return 1; }
    echo "Установлено: v$VERSION. Последний релиз: $latest"
    echo 'https://github.com/frstv/zapret-discord-youtube-macos/releases/latest'
    echo 'Программа не заменяет себя автоматически.'
}

update_lists() (
    set -e
    local tmp f remote
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/zapret-lists.XXXXXX")
    trap '/bin/rm -r "$tmp"' EXIT
    mkdir "$tmp/lists"
    cp "$ROOT/lists/"*.txt "$tmp/lists/"
    for f in list-general.txt list-google.txt list-exclude.txt ipset-exclude.txt ipset-all.txt; do
        echo "Загрузка ${f}..."
        remote="lists/$f"
        [ "$f" != ipset-all.txt ] || remote='.service/ipset-service.txt'
        /usr/bin/curl -fSsL --proto '=https' --connect-timeout 5 --max-time 45 --max-filesize 5242880 \
            "https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/main/$remote" \
            -o "$tmp/download"
        # Reject empty/HTML/shell-like data; lists are never evaluated as shell.
        [ -s "$tmp/download" ]
        LC_ALL=C /usr/bin/tr -d '\r' < "$tmp/download" > "$tmp/lists/$f"
        LC_ALL=C /usr/bin/awk '
            /^[A-Za-z0-9_.:\/^# -]*$/ {next}
            {print NR ": invalid characters"; bad=1}
            END {exit bad}
        ' "$tmp/lists/$f" || { echo "Недопустимый формат $f"; exit 1; }
    done
    build_args "$tmp" 1 loaded 0
    "$ROOT/bin/tpws" --dry-run "${TPWS_ARGS[@]}" >/dev/null
    # All downloads validate before replacing any shipped list. Keep a rollback copy.
    for f in list-general.txt list-google.txt list-exclude.txt ipset-exclude.txt ipset-all.txt; do
        cp "$ROOT/lists/$f" "$ROOT/lists/$f.previous"
        cp "$tmp/lists/$f" "$ROOT/lists/.$f.new"
        mv "$ROOT/lists/.$f.new" "$ROOT/lists/$f"
    done
    echo 'Списки обновлены. Для применения используйте пункт 1.'
)

preview_hosts() {
    local output="$STATE/hosts-upstream.txt"
    /usr/bin/curl -fSsL --proto '=https' --connect-timeout 5 --max-time 20 --max-filesize 1048576 \
        https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/main/.service/hosts \
        -o "$output" || return
    echo "Справочный файл: $output"
    echo 'Системный /etc/hosts не изменён. Переносите только необходимые записи вручную.'
    /usr/bin/open -e "$output"
}

test_strategies() (
    set -u
    local pid= tmp p host code port=19885
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/zapret-test.XXXXXX") || exit
    cleanup_test() {
        [ -z "$pid" ] || { kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; }
        /bin/rm -r "$tmp"
    }
    trap cleanup_test EXIT
    trap 'exit 130' INT TERM
    if /usr/sbin/lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
        echo "Тестовый порт $port занят"; exit 1
    fi
    echo 'Проверка HTTPS через локальный SOCKS; 000 означает сетевую ошибку.'
    echo 'HTTP-код подтверждает ответ сайта, но не воспроизведение видео или голос.'
    echo 'Если служба уже работает, её фильтрация тоже влияет на результаты.'
    printf '%-14s %-20s %s\n' 'Стратегия' 'Хост' 'HTTP'
    for p in direct 1 2 3 4 5; do
        if [ "$p" != direct ]; then
            build_args "$ROOT" "$p" none 0 || exit
            "$ROOT/bin/tpws" "${TPWS_ARGS[@]}" --socks --bind-addr=127.0.0.1 --port="$port" >"$tmp/tpws.log" 2>&1 &
            pid=$!
            sleep 0.5
            if ! kill -0 "$pid" 2>/dev/null; then cat "$tmp/tpws.log"; exit 1; fi
        fi
        for host in www.youtube.com discord.com; do
            local proxy=(--proxy '')
            [ "$p" = direct ] || proxy=(--socks5-hostname "127.0.0.1:$port")
            code=$(/usr/bin/curl --noproxy '' "${proxy[@]}" --connect-timeout 4 --max-time 10 \
                -sS -o /dev/null -w '%{http_code}' "https://$host/" 2>"$tmp/curl.log")
            printf '%-14s %-20s %s\n' "$p" "$host" "${code:-000}"
        done
        if [ -n "$pid" ]; then kill "$pid"; wait "$pid" 2>/dev/null || true; pid=; fi
    done
)
