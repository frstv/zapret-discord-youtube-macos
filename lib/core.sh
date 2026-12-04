#!/bin/bash
# Shared configuration and rule generation. Compatible with system Bash 3.2.
VERSION=0.1.0
LABEL=io.github.zapretmac
INSTALL='/Library/Application Support/ZapretMac'
PLIST="/Library/LaunchDaemons/$LABEL.plist"
ANCHOR=com.apple/zapretmac
PORT=19884

validate_settings() {
    case "$1" in 1|2|3|4|5) ;; *) echo 'Неизвестная стратегия' >&2; return 1;; esac
    case "$2" in none|loaded|any) ;; *) echo 'Неизвестный IPSet Filter' >&2; return 1;; esac
    case "$3" in 0|1) ;; *) return 1;; esac
}

strategy_args() {
    case "$1" in
        1) STRATEGY_ARGS=(--split-pos=1 --hostcase);;
        2) STRATEGY_ARGS=(--split-pos=1 --disorder --hostcase);;
        3) STRATEGY_ARGS=(--split-pos=2,sniext+1 --tlsrec=sni --hostcase);;
        4) STRATEGY_ARGS=(--split-pos=method+2 --hostcase --hostnospace --domcase);;
        5) STRATEGY_ARGS=(--split-pos=1,midsld --oob --hostcase);;
        *) return 1;;
    esac
}

build_args() {
    validate_settings "$2" "$3" "$4" || return
    strategy_args "$2" || return
    local dir="$1" ports=80,443
    [ "$4" = 0 ] || ports=80,443,1024-65535
    TPWS_ARGS=(--debug=0 --port="$PORT" --maxconn=512 --maxfiles=4096
        --filter-tcp="$ports"
        --hostlist="$dir/lists/list-general.txt"
        --hostlist="$dir/lists/list-google.txt"
        --hostlist="$dir/lists/list-general-user.txt"
        --hostlist-exclude="$dir/lists/list-exclude.txt"
        --hostlist-exclude="$dir/lists/list-exclude-user.txt"
        --ipset-exclude="$dir/lists/ipset-exclude.txt"
        "${STRATEGY_ARGS[@]}")
    if [ "$3" != none ]; then
        TPWS_ARGS+=(--new --filter-tcp="$ports"
            --hostlist-exclude="$dir/lists/list-exclude.txt"
            --hostlist-exclude="$dir/lists/list-exclude-user.txt"
            --ipset-exclude="$dir/lists/ipset-exclude.txt")
        [ "$3" != loaded ] || TPWS_ARGS+=(--ipset="$dir/lists/ipset-all.txt")
        TPWS_ARGS+=("${STRATEGY_ARGS[@]}")
    fi
    TPWS_ARGS+=(--new)
}

render_pf() {
    local ports='{80,443}'
    [ "$1" = 0 ] || ports='{80,443,1024:65535}'
    cat <<EOF
# Private networks, multicast, link-local and the proxy itself stay direct.
table <local4> const { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, 240.0.0.0/4 }
table <local6> const { ::/128, ::1/128, fc00::/7, fe80::/10, ff00::/8 }
rdr pass on lo0 inet proto tcp from !127.0.0.0/8 to !<local4> port $ports -> 127.0.0.1 port $PORT
rdr pass on lo0 inet6 proto tcp from !::1 to !<local6> port $ports -> fe80::1 port $PORT
pass out route-to (lo0 127.0.0.1) inet proto tcp from !127.0.0.0/8 to !<local4> port $ports user { >root }
pass out route-to (lo0 fe80::1) inet6 proto tcp from !::1 to !<local6> port $ports user { >root }
EOF
}

render_plist() {
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array><string>/bin/bash</string><string>$INSTALL/lib/daemon.sh</string><string>$1</string><string>$2</string><string>$3</string></array>
<key>RunAtLoad</key><true/>
<key>StandardOutPath</key><string>/var/log/zapretmac.log</string>
<key>StandardErrorPath</key><string>/var/log/zapretmac.log</string>
<key>ExitTimeOut</key><integer>10</integer>
</dict></plist>
EOF
}
