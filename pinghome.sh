#!/usr/bin/env bash
# Проверка доступности домашних роутеров с VPS. Запускается по таймеру (cron/systemd).
# Общие настройки — в $PINGHOME_CONFIG, по одному файлу на дом — в $PINGHOME_DIR/<id>.env.
# Дома проверяются параллельно; в лог и Telegram пишется только смена состояния.
# Запуск с аргументами (pinghome.sh zagorulko ...) проверяет только указанные дома.
set -uo pipefail

PINGHOME_CONFIG="${PINGHOME_CONFIG:-/etc/pinghome.env}"
PINGHOME_DIR="${PINGHOME_DIR:-/etc/pinghome.d}"
STATE_DIR="${STATE_DIR:-/var/lib/pinghome}"
LOG_FILE="${LOG_FILE:-/var/log/pinghome.log}"
TRACE_LOG="${TRACE_LOG:-/var/log/pinghome-trace.log}"

check_once() {
    if [[ -n "$URL" ]]; then
        local code
        code=$(curl -sk -o /dev/null -m "$TIMEOUT" -w '%{http_code}' "$URL" 2>/dev/null)
        if [[ -n "$code" && "$code" != "000" ]]; then
            return 0
        fi
        if [[ -n "${URL2:-}" ]]; then
            code=$(curl -sk -o /dev/null -m "$TIMEOUT" -w '%{http_code}' "$URL2" 2>/dev/null)
            [[ -n "$code" && "$code" != "000" ]]
        else
            return 1
        fi
    elif [[ -n "$PORT" ]]; then
        timeout "$TIMEOUT" bash -c "exec 3<>/dev/tcp/$HOST/$PORT" 2>/dev/null
    elif [[ -n "$HOST" ]]; then
        ping -c 1 -W "$TIMEOUT" "$HOST" >/dev/null 2>&1
    else
        return 1
    fi
}

# Запасная проверка: адрес, у которого закрыт ICMP, но порт отвечает отказом (RST) — значит, дом жив.
check_refused() {
    [[ -n "$REFUSED_HOST" ]] || return 1
    local out rc
    out=$(timeout "$TIMEOUT" bash -c "exec 3<>/dev/tcp/$REFUSED_HOST/${REFUSED_PORT:-80}" 2>&1)
    rc=$?
    ((rc == 0)) || { ((rc != 124)) && [[ "$out" == *refused* ]]; }
}

# Статус роутера в облаке TP-Link (неофициальный API). Код 2 — облако недоступно, статус неизвестен.
check_tplink() {
    CHECK_ERR=$(TPLINK_USER="$TPLINK_USER" TPLINK_PASSWORD="$TPLINK_PASSWORD" TPLINK_URL="$TPLINK_URL" STATE_DIR="$STATE_DIR" \
        flock -w 60 -E 2 "$STATE_DIR/tplink.lock" "$TPLINK_HELPER" "$TPLINK_DEVICE_ID" 2>&1 >/dev/null)
}

check() {
    if [[ -n "$TPLINK_DEVICE_ID" ]]; then
        check_tplink
        return
    fi
    local i
    for ((i = 1; i <= TRIES; i++)); do
        check_once && return 0
        check_refused && return 0
        ((i < TRIES)) && sleep 1
    done
    return 1
}

log() {
    echo "$(date '+%F %T') $1" >>"$LOG_FILE"
}

# Путь от VPS до дома (mtr) в отдельный лог — чтобы разбирать сбои проверки; на саму проверку не влияет.
trace_path() {
    command -v mtr >/dev/null || return 0
    local u host port out
    local -a targets=()
    [[ -n "$HOST" ]] && targets+=("$HOST ${PORT:-}")
    for u in "$URL" "${URL2:-}"; do
        [[ -n "$u" ]] || continue
        port=80; [[ "$u" == https://* ]] && port=443
        u=${u#*://}; host=${u%%/*}
        [[ "$host" == *:* ]] && port=${host##*:} host=${host%:*}
        targets+=("$host $port")
    done
    [[ -n "$REFUSED_HOST" ]] && targets+=("$REFUSED_HOST ${REFUSED_PORT:-80}")
    out="===== $(date '+%F %T') $NAME: неудачных проверок подряд $fails"$'\n'
    for u in "${targets[@]}"; do
        read -r host port <<<"$u"
        out+="--- $host${port:+ (TCP $port)}"$'\n'
        out+=$(timeout 60 mtr -n -r -w -c 5 -i 0.5 --gracetime 2 ${port:+-T -P "$port"} "$host" 2>&1)$'\n'
    done
    { flock 9; printf '%s\n' "$out" >&9; } 9>>"$TRACE_LOG"
}

notify() {
    log "$1"
    if [[ -n "$TG_TOKEN" && -n "$TG_CHAT_ID" ]]; then
        curl -fsS -m 10 "https://api.telegram.org/bot${TG_TOKEN}/sendMessage" \
            --data-urlencode "chat_id=${TG_CHAT_ID}" \
            --data-urlencode "text=$1" >/dev/null 2>&1 || true
    fi
    if [[ -n "$VK_TOKEN" && -n "$VK_PEER_ID" ]]; then
        local peer
        for peer in ${VK_PEER_ID//,/ }; do
            curl -fsS -m 10 "https://api.vk.com/method/messages.send" \
                --data-urlencode "access_token=${VK_TOKEN}" \
                --data-urlencode "v=5.199" \
                --data-urlencode "peer_id=${peer}" \
                --data-urlencode "random_id=$(( $(date +%s%N) % 2147483647 ))" \
                --data-urlencode "message=$1" >/dev/null 2>&1 || true
        done
    fi
}

# Проверяет один дом; вызывается в отдельном подпроцессе, чтобы настройки домов не смешивались.
check_house() {
    local id="$1" env_file="$PINGHOME_DIR/$1.env"
    HOST=""; PORT=""; URL=""; URL2=""; NAME=""; REFUSED_HOST=""; REFUSED_PORT=""
    TPLINK_DEVICE_ID=""; TPLINK_USER=""; TPLINK_PASSWORD=""; TPLINK_URL=""
    TPLINK_HELPER="${TPLINK_HELPER:-/usr/local/bin/pinghome-tplink.py}"; CHECK_ERR=""
    TIMEOUT=3; TRIES=3; FAIL_THRESHOLD=2; TG_TOKEN=""; TG_CHAT_ID=""; VK_TOKEN=""; VK_PEER_ID=""
    [[ -r "$PINGHOME_CONFIG" ]] && source "$PINGHOME_CONFIG"
    source "$env_file"
    NAME="${NAME:-$id}"

    local state_file="$STATE_DIR/$id.state" status="UNKNOWN" fails=0 since now
    since=$(date +%s)
    [[ -r "$state_file" ]] && read -r status fails since _ <"$state_file"
    now=$(date +%s)

    local invalid=""
    if [[ -n "$TPLINK_DEVICE_ID" ]]; then
        [[ -z "$TPLINK_USER" || -z "$TPLINK_PASSWORD" ]] && invalid="для TPLINK_DEVICE_ID нужны TPLINK_USER и TPLINK_PASSWORD"
    elif [[ -z "$URL" && -z "$HOST" && -z "$REFUSED_HOST" ]]; then
        invalid="не задан ни URL, ни HOST, ни REFUSED_HOST, ни TPLINK_DEVICE_ID"
    fi
    if [[ -n "$invalid" ]]; then
        [[ "$status" != "INVALID" ]] && log "⚠️ $env_file: $invalid"
        echo "INVALID 0 $now $NAME" >"$state_file"
        return 2
    fi
    [[ "$status" == "INVALID" ]] && status="UNKNOWN"

    local rc=0 err_file="$STATE_DIR/$id.err"
    check || rc=$?
    if ((rc == 2)); then
        # Статус неизвестен (сбой внешнего сервиса): состояние не меняем, в лог пишем только первый сбой подряд.
        [[ -e "$err_file" ]] || log "⚠️ $NAME: ${CHECK_ERR:-ошибка проверки}"
        touch "$err_file"
        echo "$status $fails $since $NAME" >"$state_file"
        [[ "$status" != "DOWN" ]]
        return
    fi
    rm -f "$err_file"

    if ((rc == 0)); then
        if [[ "$status" != "UP" ]]; then
            notify "✅ $NAME - ЕСТЬ свет/интернет"
            since=$now
        fi
        status="UP"; fails=0
    else
        fails=$((fails + 1))
        if [[ "$status" != "DOWN" && "$fails" -ge "$FAIL_THRESHOLD" ]]; then
            notify "❌ $NAME - НЕТ света/интернета"
            status="DOWN"; since=$now
        fi
    fi

    echo "$status $fails $since $NAME" >"$state_file"
    [[ -z "$TPLINK_DEVICE_ID" ]] && ((rc != 0 && fails <= FAIL_THRESHOLD)) && trace_path
    [[ "$status" != "DOWN" ]]
}

html_escape() {
    sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'
}

json_escape() {
    sed 's/\\/\\\\/g; s/"/\\"/g'
}

fmt_time() {
    TZ="$STATUS_TZ" date -d "@$1" '+%d.%m %H:%M'
}

fmt_dur() {
    local d=$(($1 / 86400)) h=$(($1 % 86400 / 3600)) m=$(($1 % 3600 / 60))
    if ((d > 0)); then
        echo "$d д $h ч"
    elif ((h > 0)); then
        echo "$h ч $m мин"
    else
        echo "$m мин"
    fi
}

# Пишет сообщение в лог, только если оно изменилось с прошлого раза; пустое сообщение сбрасывает ключ.
log_once() {
    local f="$STATE_DIR/$1.msg"
    if [[ -z "$2" ]]; then
        rm -f "$f"
        return
    fi
    [[ "$(cat "$f" 2>/dev/null)" == "$2" ]] && return
    log "$2"
    printf '%s' "$2" >"$f"
}

write_file() {
    cat >"$1.tmp" && mv "$1.tmp" "$1"
}

# Дома (порядок — STATUS_ORDER, остальные по алфавиту) и события лога; собираются один раз для всех наборов.
ALL_IDS=(); EV_HOUSE=(); EV_TS=(); EV_TIME=(); EV_KIND=(); EV_MSG=()
declare -A H_STATUS=() H_SINCE=() H_NAME=() H_HTML=()

collect_status() {
    local f id status fails since name i msg seen=" " lines=() epochs=() times=()
    local -A id_by_html=()
    for id in $STATUS_ORDER; do
        [[ -e "$PINGHOME_DIR/$id.env" && "$seen" != *" $id "* ]] && ALL_IDS+=("$id") && seen+="$id "
    done
    for f in "$PINGHOME_DIR"/*.env; do
        [[ -e "$f" ]] || continue
        id=$(basename "$f" .env)
        [[ "$seen" == *" $id "* ]] || ALL_IDS+=("$id")
    done
    for id in ${ALL_IDS[@]+"${ALL_IDS[@]}"}; do
        status="UNKNOWN"; since=$NOW; name=""
        [[ -r "$STATE_DIR/$id.state" ]] && read -r status fails since name <"$STATE_DIR/$id.state"
        H_STATUS[$id]=$status; H_SINCE[$id]=$since; H_NAME[$id]=${name:-$id}
        H_HTML[$id]=$(printf '%s' "${name:-$id}" | html_escape)
        id_by_html[${H_HTML[$id]}]=$id
    done

    # Плюс предыдущий файл после ротации (logrotate с delaycompress оставляет его несжатым), чтобы история не обнулялась.
    mapfile -t lines < <(cat "$LOG_FILE.1" "$LOG_FILE" 2>/dev/null | grep -E '✅|❌' | tail -n 500 | tac | html_escape)
    ((${#lines[@]} > 0)) || return 0
    mapfile -t epochs < <(printf '%s\n' "${lines[@]}" | cut -c1-19 | date -f - '+%s')
    mapfile -t times < <(printf '@%s\n' "${epochs[@]}" | TZ="$STATUS_TZ" date -f - '+%d.%m %H:%M')
    for i in "${!lines[@]}"; do
        msg="${lines[i]:20}"
        name="${msg#* }"; name="${name% - *}"
        id="${id_by_html[$name]:-}"
        [[ -n "$id" ]] || continue
        EV_HOUSE+=("$id"); EV_TS+=("${epochs[i]:-}"); EV_TIME+=("${times[i]:-}"); EV_MSG+=("$msg")
        if [[ "$msg" == *❌* ]]; then EV_KIND+=(down); else EV_KIND+=(up); fi
    done
}

# Набор страниц по файлу $STATUS_VIEWS_DIR/<имя>.env: TOKEN (пусто — корень сайта), HOUSES ("*" — все дома), TITLE.
# В каталоге набора: index.html (короткая страница), manifest.json, status.json, history/index.html.
render_view() {
    local view TOKEN="" HOUSES="*" TITLE="Свет и интернет"
    view=$(basename "$1" .env)
    source "$1"
    if [[ ! "$TOKEN" =~ ^[A-Za-z0-9_-]*$ ]]; then
        log_once "view-$view" "⚠️ набор $view: в TOKEN допустимы только латиница, цифры, _ и -"
        return
    fi

    local dir="$STATUS_ROOT${TOKEN:+/$TOKEN}" ids=() missing="" id i v private="" title cls label state since word
    local items="" tiles="" events="" json="" in_view
    if [[ "$HOUSES" == "*" ]]; then
        ids=(${ALL_IDS[@]+"${ALL_IDS[@]}"})
    else
        for id in $HOUSES; do
            if [[ -n "${H_STATUS[$id]+x}" ]]; then ids+=("$id"); else missing+=" $id"; fi
        done
    fi
    log_once "view-$view" "${missing:+⚠️ набор $view: нет таких домов:$missing}"
    in_view=" ${ids[*]} "

    v=$(stat -c %Y "$STATUS_ROOT"/assets/* 2>/dev/null | sort -n | tail -n 1)
    [[ -n "$TOKEN" ]] && private='<meta name="robots" content="noindex, nofollow">'
    title=$(printf '%s' "$TITLE" | html_escape)

    for id in ${ids[@]+"${ids[@]}"}; do
        case "${H_STATUS[$id]}" in
            UP) cls=up; label="Есть свет и интернет"; state="ЕСТЬ" ;;
            DOWN) cls=down; label="Нет света или интернета"; state="НЕТ" ;;
            INVALID) cls=unknown; label="Ошибка в настройках"; state="?" ;;
            *) cls=unknown; label="Нет данных"; state="?" ;;
        esac
        since=$(fmt_time "${H_SINCE[$id]}")
        [[ ${since% *} == "$(TZ="$STATUS_TZ" date -d "@$NOW" '+%d.%m')" ]] && since=${since#* }
        since="с $since · $(fmt_dur $((NOW - ${H_SINCE[$id]})))"
        word="${state,,} "
        [[ $cls == unknown ]] && since=$label word=""
        items+="<li class=\"$cls\" data-house=\"$id\" data-name=\"${H_HTML[$id]}\" title=\"$label\"><span class=\"dot\"></span>"
        items+="<span class=\"name\">${H_HTML[$id]}</span><span class=\"since\">$word$since</span></li>"$'\n'
        tiles+="<a class=\"tile $cls\" href=\"history/#$id\"><div class=\"name\">${H_HTML[$id]}</div><div class=\"state\">$state</div><div class=\"since\">$since</div></a>"$'\n'
        json+="${json:+,}{\"id\":\"$id\",\"name\":\"$(printf '%s' "${H_NAME[$id]}" | json_escape)\",\"status\":\"${H_STATUS[$id]}\",\"since\":${H_SINCE[$id]}}"
    done
    for i in "${!EV_HOUSE[@]}"; do
        [[ "$in_view" == *" ${EV_HOUSE[i]} "* ]] || continue
        events+="<li class=\"${EV_KIND[i]}\" data-house=\"${EV_HOUSE[i]}\" data-ts=\"${EV_TS[i]}\"><time>${EV_TIME[i]}</time> ${EV_MSG[i]}</li>"$'\n'
    done

    mkdir -p "$dir/history"
    write_file "$dir/status.json" <<EOF
{"updated":$NOW,"houses":[$json]}
EOF
    write_file "$dir/manifest.json" <<EOF
{"name":"$(printf '%s' "$TITLE" | json_escape)","short_name":"$(printf '%s' "$TITLE" | json_escape)","start_url":"./","scope":"./","display":"standalone","background_color":"#0f172a","theme_color":"#0f172a","icons":[{"src":"/assets/icon-192.png","sizes":"192x192","type":"image/png","purpose":"any maskable"},{"src":"/assets/icon-512.png","sizes":"512x512","type":"image/png","purpose":"any maskable"}]}
EOF
    write_file "$dir/index.html" <<EOF
<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
$private
<title>$title</title>
<link id="icon" rel="icon" href="data:,">
<link rel="manifest" href="manifest.json">
<link rel="apple-touch-icon" href="/assets/icon-180.png">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-title" content="$title">
<meta name="apple-mobile-web-app-status-bar-style" content="black">
<meta name="theme-color" content="#0f172a">
<link rel="stylesheet" href="/assets/now.css?v=$v">
</head>
<body data-title="$title" data-tz="$STATUS_TZ">
<main>
<nav class="top"><a href="history/">История ›</a><span id="updated">Обновлено $(fmt_time "$NOW")</span></nav>
<div class="warn" id="warn"></div>
<div class="grid" id="grid">
$tiles</div>
</main>
<script src="/assets/now.js?v=$v"></script>
</body>
</html>
EOF
    write_file "$dir/history/index.html" <<EOF
<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
$private
<title>$title · история</title>
<link rel="stylesheet" href="/assets/status.css?v=$v">
</head>
<body data-tz="$STATUS_TZ" data-now="$NOW">
<main>
<nav class="top"><a href="../">‹ Сейчас</a><span id="updated" title="$(fmt_time "$NOW") МСК">Обновлено $(fmt_time "$NOW")</span></nav>
<div id="one" hidden><div class="one-head"><h1 id="one-name"></h1><a href="#" id="ev-all">Все дома</a></div><div id="one-since"></div></div>
<ul class="houses" hidden>
$items</ul>
<ul id="events" hidden>
$events</ul>
<div id="days"></div>
</main>
<script src="/assets/status.js?v=$v"></script>
</body>
</html>
EOF
}

render_views() {
    local f
    collect_status
    for f in "$STATUS_VIEWS_DIR"/*.env; do
        [[ -e "$f" ]] && (render_view "$f")
    done
}

STATUS_ROOT=""; STATUS_VIEWS_DIR="${STATUS_VIEWS_DIR:-/etc/pinghome.views.d}"; STATUS_TZ="Europe/Moscow"; STATUS_ORDER=""
[[ -r "$PINGHOME_CONFIG" ]] && source "$PINGHOME_CONFIG"
mkdir -p "$STATE_DIR"

if (($# > 0)); then
    houses=("$@")
else
    houses=()
    for f in "$PINGHOME_DIR"/*.env; do
        [[ -e "$f" ]] && houses+=("$(basename "$f" .env)")
    done
fi

if ((${#houses[@]} == 0)); then
    log "⚠️ нет конфигов домов в $PINGHOME_DIR"
    exit 2
fi

pids=()
for id in "${houses[@]}"; do
    if [[ ! -r "$PINGHOME_DIR/$id.env" ]]; then
        echo "нет конфига $PINGHOME_DIR/$id.env" >&2
        rc_missing=1
        continue
    fi
    (check_house "$id") &
    pids+=($!)
done

rc=${rc_missing:-0}
for pid in ${pids[@]+"${pids[@]}"}; do
    wait "$pid" || rc=1
done
NOW=$(date +%s)
[[ -n "$STATUS_ROOT" ]] && render_views
exit "$rc"
