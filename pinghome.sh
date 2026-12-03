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
    else
        ping -c 1 -W "$TIMEOUT" "$HOST" >/dev/null 2>&1
    fi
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
        ((i < TRIES)) && sleep 1
    done
    return 1
}

log() {
    echo "$(date '+%F %T') $1" >>"$LOG_FILE"
}

notify() {
    log "$1"
    if [[ -n "$TG_TOKEN" && -n "$TG_CHAT_ID" ]]; then
        curl -fsS -m 10 "https://api.telegram.org/bot${TG_TOKEN}/sendMessage" \
            --data-urlencode "chat_id=${TG_CHAT_ID}" \
            --data-urlencode "text=$1" >/dev/null 2>&1 || true
    fi
}

# Проверяет один дом; вызывается в отдельном подпроцессе, чтобы настройки домов не смешивались.
check_house() {
    local id="$1" env_file="$PINGHOME_DIR/$1.env"
    HOST=""; PORT=""; URL=""; URL2=""; NAME=""
    TPLINK_DEVICE_ID=""; TPLINK_USER=""; TPLINK_PASSWORD=""; TPLINK_URL=""
    TPLINK_HELPER="${TPLINK_HELPER:-/usr/local/bin/pinghome-tplink.py}"; CHECK_ERR=""
    TIMEOUT=3; TRIES=3; FAIL_THRESHOLD=2; TG_TOKEN=""; TG_CHAT_ID=""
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
    elif [[ -z "$URL" && -z "$HOST" ]]; then
        invalid="не задан ни URL, ни HOST, ни TPLINK_DEVICE_ID"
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

# Пишет HTML-страницу со статусами всех домов (из файлов состояния) и событиями из лога, а рядом status.json.
# Порядок домов — STATUS_ORDER, остальные по алфавиту. Оформление и поведение — status.css и status.js рядом со страницей.
render_status() {
    local out="$1" dir="${1%/*}" now f id status fails since name cls label i msg house kind v items="" events="" json=""
    local ids=() seen=" " lines=() epochs=() times=()
    local -A id_by_name=()
    now=$(date +%s)
    v=$(stat -c %Y "$dir/status.js" "$dir/status.css" 2>/dev/null | sort -n | tail -n 1)

    for id in $STATUS_ORDER; do
        [[ -e "$PINGHOME_DIR/$id.env" && "$seen" != *" $id "* ]] && ids+=("$id") && seen+="$id "
    done
    for f in "$PINGHOME_DIR"/*.env; do
        [[ -e "$f" ]] || continue
        id=$(basename "$f" .env)
        [[ "$seen" == *" $id "* ]] || ids+=("$id")
    done

    for id in ${ids[@]+"${ids[@]}"}; do
        status="UNKNOWN"; since=$now; name=""
        [[ -r "$STATE_DIR/$id.state" ]] && read -r status fails since name <"$STATE_DIR/$id.state"
        json+="${json:+,}{\"id\":\"$id\",\"name\":\"$(printf '%s' "${name:-$id}" | json_escape)\",\"status\":\"$status\",\"since\":$since}"
        name=$(printf '%s' "${name:-$id}" | html_escape)
        id_by_name[$name]=$id
        case "$status" in
            UP) cls=up; label="Есть свет и интернет" ;;
            DOWN) cls=down; label="Нет света или интернета" ;;
            INVALID) cls=unknown; label="Ошибка в настройках" ;;
            *) cls=unknown; label="Нет данных" ;;
        esac
        items+="<li class=\"$cls\" data-house=\"$id\" data-name=\"$name\" data-since=\"$since\"><span class=\"dot\"></span><div><div class=\"name\">$name</div>"
        items+="<div class=\"label\">$label</div><div class=\"since\">с $(fmt_time "$since") · $(fmt_dur $((now - since)))</div></div></li>"$'\n'
    done

    if [[ -r "$LOG_FILE" ]]; then
        mapfile -t lines < <(grep -E '✅|❌' "$LOG_FILE" | tail -n 500 | tac | html_escape)
        if ((${#lines[@]} > 0)); then
            mapfile -t epochs < <(printf '%s\n' "${lines[@]}" | cut -c1-19 | date -f - '+%s')
            mapfile -t times < <(printf '@%s\n' "${epochs[@]}" | TZ="$STATUS_TZ" date -f - '+%d.%m %H:%M')
        fi
        for i in "${!lines[@]}"; do
            msg="${lines[i]:20}"
            name="${msg#* }"; name="${name% - *}"
            house="${id_by_name[$name]:-}"
            kind=up; [[ "$msg" == *❌* ]] && kind=down
            events+="<li class=\"$kind\" data-house=\"$house\" data-ts=\"${epochs[i]:-}\"><time>${times[i]:-}</time> $msg</li>"$'\n'
        done
    fi

    cat >"$out.tmp" <<EOF
<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Свет и интернет</title>
<link rel="stylesheet" href="status.css?v=$v">
</head>
<body data-tz="$STATUS_TZ" data-now="$now">
<main>
<h1>Свет и интернет</h1>
<div class="updated">Обновлено $(fmt_time "$now") (МСК), страница обновляется сама раз в минуту. Нажмите на дом, чтобы увидеть его историю. <a href="now/">Кратко</a></div>
<ul class="houses">
$items</ul>
<h2><span id="ev-title">Последние события</span><a href="#" id="ev-all" hidden>все дома</a></h2>
<ul class="events" id="events">
$events</ul>
<div id="days"></div>
</main>
<script src="status.js?v=$v"></script>
</body>
</html>
EOF
    mv "$out.tmp" "$out"
    printf '{"updated":%s,"houses":[%s]}\n' "$now" "$json" >"$dir/status.json.tmp"
    mv "$dir/status.json.tmp" "$dir/status.json"
}

STATUS_HTML=""; STATUS_TZ="Europe/Moscow"; STATUS_ORDER=""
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
[[ -n "$STATUS_HTML" ]] && render_status "$STATUS_HTML"
exit "$rc"
