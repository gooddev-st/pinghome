# pinghome

Мониторинг света и интернета в домах с VPS. Раз в минуту проверяет роутеры домов, при смене
состояния пишет в лог и в Telegram и обновляет страницы статусов.

## Способы проверки дома

| Параметр в файле дома | Как проверяется |
|---|---|
| `URL=` (и запасной `URL2=`) | HTTP: дом доступен, если пришёл любой ответ |
| `HOST=` + `PORT=` | TCP-подключение |
| `HOST=` | ICMP ping |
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
| `pinghome.env.example` | `/etc/pinghome.env` (права 600): общие настройки, Telegram, TP-Link |
| `pinghome.d/example.env.example` | `/etc/pinghome.d/<id>.env`: по файлу на дом |
| `pinghome.views.d/example.env.example` | `/etc/pinghome.views.d/<имя>.env`: по файлу на набор страниц |
| `www/assets/` | `/var/www/html/assets/`: оформление и код страниц, общие для всех наборов |
| `www/now/index.html` | `/var/www/html/now/index.html`: перенаправление со старого адреса `/now/` |

## Страницы

Для каждого набора pinghome раз в минуту пишет в `$STATUS_ROOT/<TOKEN>/`:

- `index.html` — коротко: плитка на дом, обновляется без перезагрузки; можно добавить на главный экран телефона;
- `history/index.html` — карточки домов и история по дням;
- `status.json`, `manifest.json`.

Набор с пустым `TOKEN` лежит в корне сайта и виден всем. Остальные доступны только по ссылке
с токеном и не индексируются.

### Добавить набор

```bash
openssl rand -hex 16    # токен
cp pinghome.views.d/example.env.example /etc/pinghome.views.d/<имя>.env   # заполнить TOKEN, HOUSES, TITLE
```

Через минуту страницы появятся по адресу `https://<сайт>/<TOKEN>/`. Удалить набор: удалить его файл
и каталог `$STATUS_ROOT/<TOKEN>`.

### Обновить оформление

```bash
scp www/assets/* root@<vps>:/var/www/html/assets/
```

Новые версии подхватятся всеми наборами в течение минуты.
