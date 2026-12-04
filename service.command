#!/bin/bash
# Double-click in Finder to open the manager in Terminal.
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
ROOT=$(cd "$(dirname "$0")" && pwd -P)
. "$ROOT/lib/core.sh"
. "$ROOT/lib/tools.sh"

case "${1:-}" in
    --version) echo "$VERSION"; exit;;
    --check) check_files; exit $?;;
    --diagnostics) diagnostics; exit $?;;
    --test) test_strategies; exit $?;;
    --print-pf) render_pf 0; exit;;
    --help)
        echo 'service.command: интерактивное меню macOS'
        echo '  --check         проверить комплект и все 30 конфигураций'
        echo '  --diagnostics   диагностика без изменения системы'
        echo '  --test          сетевые тесты стратегий через локальный SOCKS'
        echo '  --print-pf      показать правила PF без применения'
        echo '  --version      версия'
        exit;;
    '') ;;
    *) echo 'Неизвестный параметр. Используйте --help'; exit 2;;
esac
[ "$(uname -s)" = Darwin ] || { echo 'Требуется macOS'; exit 1; }
STATE="$HOME/Library/Application Support/ZapretMac"
mkdir -p "$STATE" || exit 1
PROFILE=1 FILTER=none HIGH=0
if [ -f "$STATE/settings" ]; then
    IFS=' ' read -r p f h < "$STATE/settings"
    if validate_settings "${p:-}" "${f:-}" "${h:-}" >/dev/null 2>&1; then
        PROFILE=$p FILTER=$f HIGH=$h
    fi
fi
save_settings() { printf '%s %s %s\n' "$PROFILE" "$FILTER" "$HIGH" > "$STATE/settings"; }
pause_menu() { read -r -p 'Нажмите Enter для возврата в меню…' _ || exit 0; }
manage() { /usr/bin/sudo /bin/bash "$ROOT/lib/manage.sh" "$@"; }
if [ -f "$STATE/check-updates" ]; then check_updates || true; fi
while true; do
    cat <<EOF

  ZAPRET macOS $VERSION
  Стратегия: $PROFILE | IPSet: $FILTER | Доп. TCP-порты: $HIGH

   1. Запустить / перезапустить
   2. Установить автозапуск и запустить
   3. Остановить
   4. Удалить службу и автозапуск
   5. Статус и журнал
   6. Выбрать стратегию (1–5)
   7. IPSet Filter (none → loaded → any)
   8. Дополнительные TCP-порты 1024–65535 (0/1)
   9. Обновить списки доменов и IP
  10. Диагностика
  11. Проверить стратегии через SOCKS
  12. Проверить обновления программы
  13. Проверка обновлений при открытии меню (вкл/выкл)
  14. Открыть пользовательские списки
  15. Скачать hosts для просмотра
   0. Выход

  UDP/QUIC и голос Discord этот движок не обрабатывает.
EOF
    read -r -p 'Выберите пункт: ' choice || exit 0
    case "$choice" in
        1|2)
            if [ "$choice" = 1 ]; then action=start; else action=install; fi
            manage "$action" "$ROOT" "$PROFILE" "$FILTER" "$HIGH"
            pause_menu;;
        3) manage stop; pause_menu;;
        4) manage remove; pause_menu;;
        5) manage status; pause_menu;;
        6)
            echo '1. Split | 2. Disorder | 3. TLS record | 4. HTTP host | 5. Split + OOB'
            read -r -p 'Номер стратегии: ' p || exit 0
            if validate_settings "$p" "$FILTER" "$HIGH"; then PROFILE=$p; save_settings; fi
            echo 'Для применения используйте пункт 1.'; pause_menu;;
        7)
            case "$FILTER" in none) FILTER=loaded;; loaded) FILTER=any;; any) FILTER=none;; esac
            save_settings
            echo 'Для применения используйте пункт 1. Режим any затрагивает все публичные IP.'
            pause_menu;;
        8) HIGH=$((1-HIGH)); save_settings; echo 'Только TCP. Для применения используйте пункт 1.'; pause_menu;;
        9) update_lists; pause_menu;;
        10) diagnostics; pause_menu;;
        11) test_strategies; pause_menu;;
        12) check_updates; pause_menu;;
        13)
            if [ -f "$STATE/check-updates" ]; then
                /bin/rm "$STATE/check-updates"; echo 'Автопроверка выключена.'
            else touch "$STATE/check-updates"; echo 'Автопроверка включена.'; fi
            pause_menu;;
        14) /usr/bin/open -e "$ROOT/lists/list-general-user.txt" "$ROOT/lists/list-exclude-user.txt";;
        15) preview_hosts; pause_menu;;
        0) exit 0;;
        *) echo 'Нет такого пункта.';;
    esac
done
