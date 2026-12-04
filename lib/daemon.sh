#!/bin/bash
# launchd supervisor: remove redirection on exit, including a failed tpws.
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
. "$ROOT/lib/core.sh"
[ "$EUID" = 0 ] || { echo 'Требуются права администратора'; exit 1; }
validate_settings "${1:-}" "${2:-}" "${3:-}"
CHILD= TOKEN= RULES=
cleanup() {
    trap - EXIT INT TERM
    /sbin/pfctl -a "$ANCHOR" -F all >/dev/null 2>&1 || true
    if [ -n "$CHILD" ]; then
        kill "$CHILD" 2>/dev/null || true
        wait "$CHILD" 2>/dev/null || true
    fi
    if [ -n "$TOKEN" ]; then /sbin/pfctl -X "$TOKEN" >/dev/null 2>&1 || true; fi
    [ -z "$RULES" ] || rm -f "$RULES"
}
trap cleanup EXIT
trap 'exit 0' INT TERM
# Use existing Apple wildcard hooks; never reload the root PF ruleset.
/sbin/pfctl -sn 2>/dev/null | /usr/bin/grep -Fq 'rdr-anchor "com.apple/*"' || {
    echo 'В активном PF отсутствует rdr-anchor com.apple/*. Проверьте конфигурацию PF.'; exit 1;
}
/sbin/pfctl -sr 2>/dev/null | /usr/bin/grep -Fq 'anchor "com.apple/*"' || {
    echo 'В активном PF отсутствует anchor com.apple/*. Проверьте конфигурацию PF.'; exit 1;
}
if /usr/sbin/lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "Порт $PORT занят"; exit 1
fi
build_args "$ROOT" "$1" "$2" "$3"
"$ROOT/bin/tpws" --dry-run "${TPWS_ARGS[@]}"
"$ROOT/bin/tpws" "${TPWS_ARGS[@]}" --user=root --bind-addr=127.0.0.1 \
    --bind-iface6=lo0 --bind-linklocal=force &
CHILD=$!
ready=0
for _ in {1..30}; do
    kill -0 "$CHILD" 2>/dev/null || { echo 'tpws завершился при запуске'; exit 1; }
    if /usr/sbin/lsof -a -p "$CHILD" -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
        ready=1; break
    fi
    sleep 0.1
done
[ "$ready" = 1 ] || { echo 'Не удалось открыть порт tpws'; exit 1; }
RULES=$(mktemp /var/run/zapretmac.XXXXXX)
render_pf "$3" > "$RULES"
/sbin/pfctl -n -a "$ANCHOR" -f "$RULES"
/sbin/pfctl -a "$ANCHOR" -f "$RULES"
enabled=$(/sbin/pfctl -E 2>&1) || { echo "$enabled"; exit 1; }
TOKEN=$(printf '%s\n' "$enabled" | /usr/bin/awk '/Token/ {print $NF}')
[ -n "$TOKEN" ] || { echo 'PF не вернул токен включения'; exit 1; }
echo "$(date): запущен, стратегия=$1, ipset=$2, high-tcp=$3, pid=$CHILD"
wait "$CHILD"
