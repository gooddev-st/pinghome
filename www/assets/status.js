// Страница истории pinghome: все дома — события по дням, один дом (#<id>) — отключения с полосками суток.
(function () {
  var body = document.body;
  var tz = body.dataset.tz || 'Europe/Moscow';
  var now = (+body.dataset.now || Date.now() / 1000) * 1000;
  var DAYS_ALL = 14;
  var STORE = 'pinghome-open-days';

  var cards = [].slice.call(document.querySelectorAll('.houses li'));
  var list = document.getElementById('events');
  var daysBox = document.getElementById('days');
  var downNow = {};
  cards.forEach(function (c) { if (c.classList.contains('down')) downNow[c.dataset.house] = true; });

  var events = [].slice.call(list.querySelectorAll('li')).map(function (li) {
    return {
      house: li.dataset.house,
      ts: +li.dataset.ts * 1000,
      down: li.classList.contains('down')
    };
  }).filter(function (e) { return e.ts > 0; });

  var names = {};
  cards.forEach(function (c) { names[c.dataset.house] = c.dataset.name; });

  // Отключение — от ❌ до следующего ✅ того же дома. Без ✅ — продолжается, если дом сейчас DOWN, иначе конец неизвестен.
  // ✅ без ❌ — начало мониторинга дома (или ❌ ушёл за пределы истории), не показываем.
  var outages = [], open = {};
  for (var i = events.length - 1; i >= 0; i--) {
    var e = events[i];
    if (!e.house) continue;
    if (e.down) {
      open[e.house] = e.outage = { house: e.house, start: e.ts, end: null };
      outages.push(open[e.house]);
    } else if (open[e.house]) {
      open[e.house].end = e.ts;
      delete open[e.house];
    }
  }
  Object.keys(open).forEach(function (h) { if (downNow[h]) open[h].ongoing = true; });
  outages.forEach(function (o) { if (o.ongoing) o.end = now; });

  var keyFmt = new Intl.DateTimeFormat('en-CA', { timeZone: tz, year: 'numeric', month: '2-digit', day: '2-digit' });
  var dateFmt = new Intl.DateTimeFormat('ru-RU', { timeZone: tz, day: 'numeric', month: 'short' });
  var wdayFmt = new Intl.DateTimeFormat('ru-RU', { timeZone: tz, weekday: 'short' });
  var timeFmt = new Intl.DateTimeFormat('ru-RU', { timeZone: tz, hour: 'numeric', minute: '2-digit' });
  var today = keyFmt.format(now);
  var yesterday = keyFmt.format(now - 86400000);

  function esc(s) {
    return String(s).replace(/[&<>"]/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c];
    });
  }

  function dur(ms) {
    var m = Math.max(0, Math.round(ms / 60000)), d = Math.floor(m / 1440), h = Math.floor(m % 1440 / 60);
    m = m % 60;
    if (d) return d + ' д ' + h + ' ч';
    if (h) return h + ' ч ' + m + ' мин';
    return m + ' мин';
  }

  function shortDate(ts) {
    return dateFmt.format(ts).replace('.', '');
  }

  function dayTitle(key, ts) {
    var label = shortDate(ts);
    if (key === today) return 'Сегодня, ' + label;
    if (key === yesterday) return 'Вчера, ' + label;
    var w = wdayFmt.format(ts);
    return w.charAt(0).toUpperCase() + w.slice(1) + ', ' + label;
  }

  function loadOpen() {
    try { return JSON.parse(sessionStorage.getItem(STORE)) || {}; } catch (err) { return {}; }
  }

  function saveOpen(state) {
    try { sessionStorage.setItem(STORE, JSON.stringify(state)); } catch (err) { /* без сохранения */ }
  }

  var partsFmt = new Intl.DateTimeFormat('en-US', {
    timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit'
  });

  // Начало суток (00:00 в tz), в которые попадает момент ts.
  function dayStart(ts) {
    var p = {};
    partsFmt.formatToParts(ts).forEach(function (x) { p[x.type] = +x.value; });
    var offset = Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - Math.floor(ts / 1000) * 1000;
    return Date.UTC(p.year, p.month - 1, p.day) - offset;
  }

  function nextDay(ds) {
    return dayStart(ds + 36 * 3600000);
  }

  // Время отключения относительно суток [ds, de); дата — только у границы в чужих сутках.
  // html — с серой датой, иначе простой текст (для подсказки на полоске).
  function span(o, ds, de, html) {
    var da = o.start < ds ? shortDate(o.start) : '';
    var db = o.end !== null && !o.ongoing && o.end >= de ? shortDate(o.end) : '';
    var a = timeFmt.format(o.start), b = o.ongoing ? '' : o.end === null ? '?' : timeFmt.format(o.end);
    if (!html) return (da ? da + ' ' : '') + a + '–' + b + (db ? ' ' + db : '');
    return (da ? '<span class="dt">' + da + '</span> ' : '') + a + '–' + b + (db ? ' <span class="dt">' + db + '</span>' : '');
  }

  function stat(text, bad) {
    return '<span class="stat' + (bad ? ' bad' : '') + '">' + text + '</span>';
  }

  // История одного дома: дни всегда развёрнуты, у каждого полоска суток и отключения.
  function renderHouse(house) {
    var days = [], byKey = {};
    function day(ts) {
      var key = keyFmt.format(ts);
      if (!byKey[key]) {
        var ds = dayStart(ts);
        byKey[key] = { key: key, start: ds, end: nextDay(ds), items: [] };
        days.push(byKey[key]);
      }
      return byKey[key];
    }

    day(now);
    outages.forEach(function (o) {
      if (o.house !== house) return;
      var last = o.end === null ? o.start : o.end;
      for (var t = dayStart(o.start); t <= last; t = nextDay(t)) {
        if (t === last && o.end !== null && t !== o.start) break;
        day(t + 3600000).items.push(o);
      }
    });
    days.sort(function (a, b) { return b.start - a.start; });

    daysBox.innerHTML = '';
    days.forEach(function (d) {
      var end = Math.min(d.end, now), downs = 0, off = 0, len = d.end - d.start;
      var strip = '<div class="strip">';
      d.items.sort(function (a, b) { return b.start - a.start; });
      var rows = d.items.map(function (o) {
        if (o.start >= d.start) downs++;
        var from = Math.max(o.start, d.start), to = Math.min(o.end === null ? from : o.end, end);
        if (to > from) {
          off += to - from;
          strip += '<i style="left:' + ((from - d.start) / len * 100).toFixed(2) + '%;width:' + ((to - from) / len * 100).toFixed(2) +
            '%" title="' + span(o, d.start, d.end) + (o.end === null ? '' : ' · ' + (o.ongoing ? 'продолжается' : dur(o.end - o.start))) + '"></i>';
        }
        var right = o.ongoing ? '<span class="dur now">продолжается</span>'
          : o.end === null ? '<span class="dur">?</span>' : '<span class="dur">' + dur(o.end - o.start) + '</span>';
        return '<li><span class="when">' + span(o, d.start, d.end, true) + '</span>' + right + '</li>';
      }).join('');
      if (d.end > now) strip += '<b style="left:' + ((now - d.start) / len * 100).toFixed(2) + '%"></b>';
      strip += '</div><div class="ticks"><span>0</span><span>6</span><span>12</span><span>18</span><span>24</span></div>';

      var whole = off > 0 && off >= end - d.start - 60000;
      var text = whole ? 'без света весь день' + (end === now ? ' (пока)' : '')
        : off ? (downs ? downs + ' откл. · ' : 'без света ') + dur(off)
        : 'без отключений';
      var box = document.createElement('div');
      box.className = 'day flat';
      box.innerHTML = '<div class="head"><span class="title">' + dayTitle(d.key, d.start + 3600000) + '</span>' +
        stat(text, off > 0) + '</div>' + strip + (rows ? '<ul>' + rows + '</ul>' : '');
      daysBox.appendChild(box);
    });
  }

  // Все дома: события по порядку, сгруппированные по дням.
  function renderFeed() {
    var days = [], byKey = {};
    function day(ts) {
      var key = keyFmt.format(ts);
      if (!byKey[key]) {
        var ds = dayStart(ts);
        byKey[key] = { key: key, start: ds, end: nextDay(ds), items: [] };
        days.push(byKey[key]);
      }
      return byKey[key];
    }

    day(now);
    events.forEach(function (e) {
      if (!e.house || (!byKey[keyFmt.format(e.ts)] && days.length >= DAYS_ALL)) return;
      day(e.ts).items.push(e);
    });

    daysBox.innerHTML = '';
    var state = loadOpen();
    days.forEach(function (d, idx) {
      var downs = 0;
      var rows = d.items.map(function (e) {
        var what = e.down ? 'нет' : 'есть', o = e.outage;
        if (e.down) {
          downs++;
          if (o && o.ongoing) what += ' · продолжается';
          else if (o && o.end !== null) what += ' · ' + dur(o.end - o.start);
        }
        return '<li class="' + (e.down ? 'down' : 'up') + '"><span class="t">' + timeFmt.format(e.ts) + '</span><span class="dot"></span>' +
          '<a class="who" href="#' + encodeURIComponent(e.house) + '">' + esc(names[e.house] || e.house) + '</a>' +
          '<span class="what">' + what + '</span></li>';
      }).join('');
      var carried = !downs && outages.some(function (o) { return o.start < d.start && (o.end === null ? false : o.end > d.start); });
      var text = downs ? downs + ' откл.' : carried ? (d.end > now ? 'идёт отключение' : 'длилось отключение') : 'без отключений';

      var det = document.createElement('details');
      det.className = 'day';
      var id = '*:' + d.key;
      det.open = id in state ? state[id] : idx === 0;
      det.innerHTML = '<summary><span class="title">' + dayTitle(d.key, d.start + 3600000) + '</span>' + stat(text, downs || carried) +
        '</summary><ul class="feed">' + (rows || '<li class="empty">Событий нет</li>') + '</ul>';
      det.addEventListener('toggle', function () {
        var s = loadOpen();
        s[id] = det.open;
        saveOpen(s);
      });
      daysBox.appendChild(det);
    });
  }

  var one = document.getElementById('one');
  var oneSince = document.getElementById('one-since');

  function apply() {
    var house = decodeURIComponent(location.hash.slice(1)), sel = null;
    cards.forEach(function (c) { if (c.dataset.house === house) sel = c; });
    one.hidden = !sel;
    if (sel) {
      document.getElementById('one-name').textContent = sel.dataset.name;
      oneSince.textContent = sel.querySelector('.since').textContent;
      oneSince.className = sel.classList.contains('down') ? 'down' : '';
      renderHouse(house);
    } else {
      renderFeed();
    }
    window.scrollTo(0, 0);
  }

  // «Обновлено N мин назад», как на краткой странице; старые данные подсвечиваются.
  var updated = document.getElementById('updated');
  function refreshUpdated() {
    var m = Math.max(0, Math.round((Date.now() - now) / 60000));
    updated.textContent = 'Обновлено ' + (m < 1 ? 'только что' : m < 60 ? m + ' мин назад'
      : Math.floor(m / 60) + ' ч ' + (m % 60) + ' мин назад');
    body.classList.toggle('stale', m >= 3);
  }

  window.addEventListener('hashchange', apply);
  apply();
  refreshUpdated();
  setInterval(refreshUpdated, 15000);
  setTimeout(function () { location.reload(); }, 60000);
})();
