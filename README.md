# pinghome

Мониторинг света и интернета в домах с VPS. Раз в минуту проверяет роутеры домов, при смене
состояния пишет в лог, в Telegram и ВКонтакте и обновляет страницы статусов.

## Серверы

| Сервер | Сайт | Уведомления |
|---|---|---|
| `root@185.244.43.162` (основной) | https://pinghome.good-dev.tech/ | ВКонтакте (сообщество HA-Home); Telegram с сервера недоступен и выключен |
| `root@a.good-dev.tech` (hip.hosting, там же игра game.good-dev.tech) | https://a.good-dev.tech/ | Telegram (бот GoodDevHomeBot); VK выключен |

Оба проверяют дома и строят страницы независимо, у каждого свой лог. Мессенджеры разведены по серверам,
чтобы сообщения не дублировались: сервер 185.244.43.162 пишет во ВКонтакте, сервер на hip.hosting в Telegram.
Отправка выключается пустым `TG_TOKEN` / `VK_TOKEN` в `/etc/pinghome.env` (строку достаточно закомментировать).

## Установка на новый VPS

1. Часовой пояс сервера — UTC (`timedatectl set-timezone Etc/UTC`): время в `pinghome.log` пишется
   по часам сервера и так же читается при построении истории, со сменой пояса история сдвинется.
2. Пакеты: `apt install caddy python3-requests python3-cryptography mtr-tiny jq curl`.
3. Разложить файлы по таблице ниже, `systemctl daemon-reload`.
4. Со старого сервера перенести `/etc/pinghome.env`, `/etc/pinghome.d/`, `/etc/pinghome.views.d/`,
   `/var/lib/pinghome/` и `/var/log/pinghome*.log` (история).
5. Caddy: в `/etc/caddy/Caddyfile` блок `<домен> { root * /var/www/html; file_server }`, A-запись домена —
   на новый сервер, сертификат Caddy получит сам. Для `/assets/*` с `?v=` отдавать
   `Cache-Control: public, max-age=31536000, immutable`, для остальных файлов `/assets/*` — `max-age=86400`.
6. Остановить таймер на старом сервере, ещё раз перенести `/var/lib/pinghome/` и логи,
   включить на новом: `systemctl enable --now pinghome.timer`.

Если второй сервер остаётся работать, оставить на нём другой мессенджер и удалить в его `/var/lib/pinghome/`
файлы `tplink-uuid` и `tplink-token`: с одной сессией TP-Link серверы выбивают друг друга.

## Способы проверки дома

| Параметр в файле дома | Как проверяется |
|---|---|
| `URL=` (и запасной `URL2=`) | HTTP: дом доступен, если пришёл любой ответ |
| `HOST=` + `PORT=` | TCP-подключение |
| `HOST=` | ICMP ping |
| `REFUSED_HOST=` + `REFUSED_PORT=` | дополнительно к любому способу выше: дом жив, если порт принял подключение или ответил отказом (RST); таймаут — нет. Для адресов с закрытым ICMP и портами |
| `TPLINK_DEVICE_ID=` | статус роутера в облаке TP-Link (для домов за CGNAT, неофициальный API) |

`deviceId` роутера показывает `tplink-cloud/probe.py`.

Если проверка дома с VPS (`URL`, `HOST`) не прошла, в `/var/log/pinghome-trace.log` пишется путь до дома
(`mtr`): при каждой неудачной проверке, пока их не больше `FAIL_THRESHOLD` подряд. Помогает отличить
отключение в доме от сбоя по дороге.

## Файлы

| В репозитории | На VPS |
|---|---|
| `pinghome.sh` | `/usr/local/bin/pinghome.sh` |
| `pinghome-tplink.py` | `/usr/local/bin/pinghome-tplink.py` |
| `pinghome.service`, `pinghome.timer` | `/etc/systemd/system/` |
| `pinghome.logrotate` | `/etc/logrotate.d/pinghome` |
| `pinghome.env.example` | `/etc/pinghome.env` (права 600): общие настройки, Telegram, ВКонтакте, TP-Link |
| `pinghome.d/example.env.example` | `/etc/pinghome.d/<id>.env`: по файлу на дом |
| `pinghome.views.d/example.env.example` | `/etc/pinghome.views.d/<имя>.env`: по файлу на набор страниц |
| `www/assets/` | `/var/www/html/assets/`: оформление и код страниц, общие для всех наборов |
| `www/now/index.html` | `/var/www/html/now/index.html`: перенаправление со старого адреса `/now/` |

## Страницы

Для каждого набора pinghome раз в минуту пишет в `$STATUS_ROOT/<TOKEN>/`:

- `index.html`: краткая страница. Плитка на дом («ЕСТЬ»/«НЕТ», с какого времени и сколько длится),
  обновляется без перезагрузки, можно добавить на главный экран телефона. Нажатие на плитку открывает
  историю этого дома;
- `history/index.html`: история. Все дома — события по порядку, сгруппированные по дням («нет» с
  длительностью отключения, «есть»); нажатие на имя дома открывает его историю (`history/#<id>`):
  дни всегда развёрнуты, у каждого полоска суток и список отключений;
- `status.json` (данные для краткой страницы), `manifest.json` (иконка на главном экране).

Наверху обеих страниц ссылка на другую и время обновления; устаревшие данные (старше 3 минут)
подсвечиваются. История строится из `pinghome.log` и `pinghome.log.1`: в общем виде за 14 дней
с отключениями, для одного дома за последние 500 событий.

Набор с пустым `TOKEN` лежит в корне сайта и виден всем. Остальные доступны только по ссылке
с токеном и не индексируются.

### Добавить набор

```bash
openssl rand -hex 16    # токен
cp pinghome.views.d/example.env.example /etc/pinghome.views.d/<имя>.env   # заполнить TOKEN, HOUSES, TITLE
```

Через минуту страницы появятся по адресу `https://pinghome.good-dev.tech/<TOKEN>/`. Удалить набор: удалить его файл
и каталог `$STATUS_ROOT/<TOKEN>`.

### Обновить оформление

```bash
scp www/assets/* root@185.244.43.162:/var/www/html/assets/
```

Новые версии подхватятся всеми наборами в течение минуты: ссылки на CSS и JS содержат `?v=<время изменения
самого нового файла в assets>`, поэтому браузеры, кеширующие оформление на год, получат новую версию.
Копировать без сохранения дат (не `scp -p` / `rsync -t`), иначе версия может не смениться.
