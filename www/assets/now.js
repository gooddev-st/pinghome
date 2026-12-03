// Короткая страница pinghome: плитки домов, обновление из status.json без перезагрузки.
(function () {
  var POLL = 15000;        // как часто спрашивать сервер
  var STALE = 180000;      // данные старше этого считаются устаревшими
  var LABELS = { UP: 'ЕСТЬ', DOWN: 'НЕТ' };
  var grid = document.getElementById('grid');
  var last = '', data = null, serverSkew = 0, failed = false;
  var baseTitle = document.body.dataset.title || document.title;
  var tz = document.body.dataset.tz || 'Europe/Moscow';
  var dayFmt = new Intl.DateTimeFormat('ru-RU', { timeZone: tz, day: '2-digit', month: '2-digit' });
  var timeFmt = new Intl.DateTimeFormat('ru-RU', { timeZone: tz, hour: '2-digit', minute: '2-digit' });

  function esc(s) {
    return String(s).replace(/[&<>"]/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c];
    });
  }

  function ago(ms) {
    var m = Math.round(ms / 60000);
    if (m < 1) return 'только что';
    if (m < 60) return m + ' мин назад';
    return Math.floor(m / 60) + ' ч ' + (m % 60) + ' мин назад';
  }

  function dur(ms) {
    var m = Math.max(0, Math.floor(ms / 60000)), d = Math.floor(m / 1440), h = Math.floor(m % 1440 / 60);
    m = m % 60;
    if (d) return d + ' д ' + h + ' ч';
    if (h) return h + ' ч ' + m + ' мин';
    return m + ' мин';
  }

  function since(h, now) {
    if (h.status === 'INVALID') return 'Ошибка в настройках';
    if (h.status !== 'UP' && h.status !== 'DOWN') return 'Нет данных';
    var t = h.since * 1000;
    var at = (dayFmt.format(t) === dayFmt.format(now) ? '' : dayFmt.format(t) + ' ') + timeFmt.format(t);
    return 'с ' + at + ' · ' + dur(now - t);
  }

  function icon(color) {
    var svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><circle cx="8" cy="8" r="7" fill="' + color + '"/></svg>';
    document.getElementById('icon').href = 'data:image/svg+xml,' + encodeURIComponent(svg);
  }

  function render() {
    var now = Date.now() + serverSkew;
    grid.innerHTML = data.houses.map(function (h) {
      var cls = h.status === 'UP' ? 'up' : h.status === 'DOWN' ? 'down' : 'unknown';
      return '<a class="tile ' + cls + '" href="history/#' + encodeURIComponent(h.id) + '"><div class="name">' + esc(h.name) + '</div>' +
        '<div class="state">' + (LABELS[h.status] || '?') + '</div>' +
        '<div class="since">' + since(h, now) + '</div></a>';
    }).join('');
  }

  // Заголовок, значок вкладки и пометка об устаревших данных; вызывается и без новых данных.
  function refreshMeta() {
    if (!data) return;
    render();
    var age = Date.now() + serverSkew - data.updated * 1000;
    var stale = failed || age > STALE;
    var up = 0, down = 0;
    data.houses.forEach(function (h) { if (h.status === 'UP') up++; else if (h.status === 'DOWN') down++; });
    document.body.classList.toggle('stale', stale);
    document.getElementById('warn').textContent = failed
      ? 'Нет связи с сервером, показаны последние известные данные (' + ago(age) + ')'
      : 'Данные устарели: последнее обновление ' + ago(age) + '. Возможно, проверка на сервере не работает';
    document.getElementById('updated').textContent = 'Обновлено ' + ago(age);
    document.title = (stale ? '⚠️ ' : '') + '✅' + up + (down ? ' ❌' + down : '') + ' · ' + baseTitle;
    icon(stale ? '#9ca3af' : down ? '#dc2626' : '#16a34a');
  }

  function poll() {
    fetch('status.json', { cache: 'no-cache' }).then(function (r) {
      if (!r.ok) throw new Error(r.status);
      var date = Date.parse(r.headers.get('Date'));
      if (date) serverSkew = date - Date.now();
      return r.text();
    }).then(function (text) {
      failed = false;
      if (text !== last) {
        last = text;
        data = JSON.parse(text);
      }
    }).catch(function () {
      failed = true;
    }).then(function () {
      if (!data) document.getElementById('updated').textContent = failed ? 'Нет связи с сервером' : 'Загрузка…';
      refreshMeta();
      setTimeout(poll, POLL);
    });
  }

  poll();
})();
