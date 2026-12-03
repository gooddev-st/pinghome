// Страница статусов pinghome: фильтр истории по дому (#<id>) и группировка событий по дням.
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
      down: li.classList.contains('down'),
      msg: li.innerHTML.replace(/^<time>[^<]*<\/time>\s*/, '')
    };
  }).filter(function (e) { return e.ts > 0; });

  // Отключение — от ❌ до следующего ✅ того же дома; без ✅ — продолжается, если дом сейчас DOWN.
  var open = {};
  for (var i = events.length - 1; i >= 0; i--) {
    var e = events[i];
    if (!e.house) continue;
    if (e.down) {
      open[e.house] = e;
    } else if (open[e.house]) {
      open[e.house].end = e.ts;
      delete open[e.house];
    }
  }
  Object.keys(open).forEach(function (h) { if (downNow[h]) open[h].ongoing = true; });

  var keyFmt = new Intl.DateTimeFormat('en-CA', { timeZone: tz, year: 'numeric', month: '2-digit', day: '2-digit' });
  var dayFmt = new Intl.DateTimeFormat('ru-RU', { timeZone: tz, day: 'numeric', month: 'long', weekday: 'short' });
  var timeFmt = new Intl.DateTimeFormat('ru-RU', { timeZone: tz, hour: '2-digit', minute: '2-digit' });
  var today = keyFmt.format(now);
  var yesterday = keyFmt.format(now - 86400000);

  function dur(ms) {
    var m = Math.max(0, Math.round(ms / 60000)), d = Math.floor(m / 1440), h = Math.floor(m % 1440 / 60);
    m = m % 60;
    if (d) return d + ' д ' + h + ' ч';
    if (h) return h + ' ч ' + m + ' мин';
    return m + ' мин';
  }

  function plural(n, one, few, many) {
    var t = n % 100, u = n % 10;
    if (t > 10 && t < 20) return many;
    if (u === 1) return one;
    if (u > 1 && u < 5) return few;
    return many;
  }

  function dayTitle(key, ts) {
    var label = dayFmt.format(ts);
    if (key === today) return 'Сегодня, ' + label;
    if (key === yesterday) return 'Вчера, ' + label;
    return label;
  }

  function loadOpen() {
    try { return JSON.parse(sessionStorage.getItem(STORE)) || {}; } catch (err) { return {}; }
  }

  function saveOpen(state) {
    try { sessionStorage.setItem(STORE, JSON.stringify(state)); } catch (err) { /* без сохранения */ }
  }

  // Отключения с известным концом (или продолжающиеся) — для подсчёта времени по суткам.
  var outages = events.filter(function (e) { return e.down && e.house && (e.end || e.ongoing); })
    .map(function (e) { return { house: e.house, start: e.ts, end: e.end || now }; });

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

  function overlap(house, from, to) {
    return outages.reduce(function (sum, o) {
      if (o.house !== house) return sum;
      return sum + Math.max(0, Math.min(o.end, to) - Math.max(o.start, from));
    }, 0);
  }

  function renderDays(house) {
    var days = [], byKey = {};
    function day(ts) {
      var key = keyFmt.format(ts);
      if (!byKey[key]) {
        byKey[key] = { key: key, start: dayStart(ts), items: [] };
        days.push(byKey[key]);
      }
      return byKey[key];
    }

    day(now);
    events.forEach(function (e) {
      if (house && e.house !== house) return;
      if (!house && !byKey[keyFmt.format(e.ts)] && days.length >= DAYS_ALL) return;
      day(e.ts).items.push(e);
    });
    if (house) {
      outages.forEach(function (o) {
        if (o.house !== house) return;
        for (var t = dayStart(o.start); t < o.end; t = dayStart(t + 36 * 3600000)) day(t + 3600000);
      });
    }
    days.sort(function (a, b) { return b.start - a.start; });

    daysBox.innerHTML = '';
    if (!days.length) {
      daysBox.innerHTML = '<div class="empty">Событий нет</div>';
      return;
    }

    var state = loadOpen(), scope = house || '*';
    days.forEach(function (d, idx) {
      var downs = 0, ongoing = false;
      var rows = d.items.map(function (e) {
        var extra = '';
        if (e.down && e.house) {
          downs++;
          if (e.end) {
            extra = '<span class="dur">' + dur(e.end - e.ts) + '</span>';
          } else if (e.ongoing) {
            ongoing = true;
            extra = '<span class="dur now">продолжается</span>';
          }
        }
        return '<li><time>' + timeFmt.format(e.ts) + '</time><span class="msg">' + e.msg + '</span>' + extra + '</li>';
      }).join('');

      var stat;
      if (house) {
        var end = Math.min(dayStart(d.start + 36 * 3600000), now);
        var off = overlap(house, d.start, end);
        var whole = off > 0 && off >= end - d.start - 60000;
        if (!rows) rows = '<li class="empty">' + (whole ? 'Весь день без света или интернета' : 'Событий нет') + '</li>';
        stat = whole ? 'без света весь день' + (end === now ? ' (пока)' : '')
          : off ? (downs ? downs + ' ' + plural(downs, 'отключение', 'отключения', 'отключений') + ' · ' : 'без света ') + dur(off)
          : 'без отключений';
      } else {
        var dayEnd = dayStart(d.start + 36 * 3600000);
        var carried = outages.some(function (o) { return o.start < dayEnd && o.end > d.start; });
        if (!rows) rows = '<li class="empty">Событий нет</li>';
        stat = downs ? downs + ' ' + plural(downs, 'отключение', 'отключения', 'отключений') + (ongoing ? ', одно продолжается' : '')
          : carried ? (dayEnd > now ? 'отключение продолжается' : 'продолжалось отключение')
          : 'без отключений';
      }

      var det = document.createElement('details');
      det.className = 'day';
      var id = scope + ':' + d.key;
      det.open = id in state ? state[id] : idx === 0;
      det.innerHTML = '<summary><span class="title">' + dayTitle(d.key, d.start + 3600000) + '</span>' +
        '<span class="stat' + (stat !== 'без отключений' ? ' bad' : '') + '">' + stat + '</span></summary><ul>' + rows + '</ul>';
      det.addEventListener('toggle', function () {
        var s = loadOpen();
        s[id] = det.open;
        saveOpen(s);
      });
      daysBox.appendChild(det);
    });
  }

  var housesBox = document.getElementById('houses');
  var one = document.getElementById('one');
  var oneSince = document.getElementById('one-since');

  function apply() {
    var house = decodeURIComponent(location.hash.slice(1)), sel = null;
    cards.forEach(function (c) { if (c.dataset.house === house) sel = c; });
    if (!sel) house = '';
    housesBox.hidden = !!house;
    one.hidden = !house;
    document.getElementById('ev-title').hidden = !!house;
    if (sel) {
      document.getElementById('one-name').textContent = sel.dataset.name;
      oneSince.textContent = sel.querySelector('.since').textContent;
      oneSince.className = sel.classList.contains('down') ? 'down' : '';
    }
    renderDays(house);
  }

  // «Обновлено N мин назад», как на краткой странице; старые данные подсвечиваются.
  var updated = document.getElementById('updated');
  function refreshUpdated() {
    var m = Math.max(0, Math.round((Date.now() - now) / 60000));
    updated.textContent = 'Обновлено ' + (m < 1 ? 'только что' : m < 60 ? m + ' мин назад'
      : Math.floor(m / 60) + ' ч ' + (m % 60) + ' мин назад');
    body.classList.toggle('stale', m >= 3);
  }

  cards.forEach(function (c) {
    c.addEventListener('click', function () {
      location.hash = c.dataset.house;
    });
  });
  list.hidden = true;
  window.addEventListener('hashchange', apply);
  apply();
  refreshUpdated();
  setInterval(refreshUpdated, 15000);
  setTimeout(function () { location.reload(); }, 60000);
})();
