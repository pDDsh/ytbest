'use strict';
'require view';
'require ui';
'require ytbest.common as yc';

/* Блок и откат: итог применения (до/после), diff текущего и нового блока, проверка блока целиком,
 * применение, откат, резервные копии */

var REASON = { apply: _('перед применением'), undo: _('перед откатом'), migrate: _('перенос из /root/ytbest') };

function cmpPill(b, a) {
	if (!b || !a) return yc.pill('ytb-unk', '—');
	var d = a.pct - b.pct;
	if (d >= 20) return yc.pill('ytb-ok', _('лучше'));
	if (d <= -25) return yc.pill('ytb-bad', _('хуже'));
	if (d <= -10 || d >= 10) return yc.pill('ytb-weak', _('в пределах шума'));
	return yc.pill('ytb-ok', _('так же'));
}

return view.extend({
	ytbFetch: function() {
		return Promise.all([
			yc.callStatus().catch(function() { return {}; }),
			yc.callCurrent().catch(function() { return {}; }),
			yc.read('last_block.txt'), yc.read('last_blocktest.txt'), yc.read('apply.pre'), yc.read('apply.post'), yc.read('check.last'),
			yc.callBackups().catch(function() { return []; }),
			yc.read(yc.T + 'run.log'), yc.read('partial_block.txt')
		]).then(function(r) { return { st: r[0] || {}, cur: r[1] || {}, newb: r[2], bt: r[3], pre: r[4], post: r[5], last: r[6], backups: r[7] || [], log: r[8], partial: r[9] }; });
	},

	load: function() { return this.ytbFetch(); },

	ytbDraw: function(d) {
		var st = d.st, self = this, out = [], busy = yc.busy(st);

		/* 1. итог применения */
		if (st.apply_when) {
			var pre = yc.parseCheck(d.pre), post = yc.parseCheck(d.post), last = yc.parseCheck(d.last);
			var lastNewer = st.last_check_epoch > st.apply_epoch + 120 && d.last != d.post;
			var after = lastNewer ? last : post;
			var rows = after.hosts.map(function(a) {
				var b = yc.baseFor(pre, a.host);
				return E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td ytb-mono' }, yc.shortHost(a.host)),
					E('td', { 'class': 'td' }, b ? b.ok + '/' + b.n : '—'), E('td', { 'class': 'td' }, a.ok + '/' + a.n), E('td', { 'class': 'td' }, cmpPill(b, a)) ]);
			});
			var sum = '';
			if (pre.hosts.length && after.hosts.length) {
				var ds = after.site - pre.site, dn = after.nodes - pre.nodes;
				sum = (ds <= -25 || dn <= -25) ? _('стало хуже') : (dn >= 15 || ds >= 15) ? _('стало лучше') : _('так же (в пределах шума)');
			}
			out.push(E('section', { 'class': 'ytb-panel' }, [
				E('div', { 'class': 'ytb-banner', style: 'padding:0;margin:0' }, [
					E('div', {}, [
						E('div', { 'class': 'ytb-title' }, _('Блок ytbest применён %s').format(st.apply_when) + (sum ? ' — ' + sum : '')),
						E('div', { 'class': 'ytb-muted' }, pre.hosts.length ? _('Замер до: %s, после: %s%s.').format(pre.when, after.when, lastNewer ? _(' (перемерено)') : '') : _('Замера до/после нет (применяли с -n или Zapret2 не работал).'))
					]),
					E('div', { 'class': 'ytb-btns' }, [
						E('button', { 'class': 'btn', disabled: busy || !st.zapret_running ? '' : null, click: ui.createHandlerFn(this, function() { return yc.act(yc.callCheck(20, 0), self); }) }, _('Перемерить · ~40 с')),
						E('button', { 'class': 'btn cbi-button-negative', disabled: st.running ? '' : null, click: ui.createHandlerFn(this, function() {
							var warn = st.apply_conflict ? _('ВНИМАНИЕ: после применения конфиг Zapret2 ещё меняли (например, в Zapret Manager) — эти изменения пропадут. ') : '';
							return yc.confirm(_('Откатить'), warn + _('Вернуть конфиг Zapret2, как был до применения (%s)? Текущий тоже сохранится копией.').format(st.apply_when), _('Откатить'), 'cbi-button-negative', function() {
								yc.act(yc.callUndo('', st.apply_conflict ? 1 : 0), self);
							});
						}) }, _('Откатить к прежнему блоку'))
					])
				]),
				rows.length ? E('details', { 'data-ytb-disclosure': 'measurements' }, [
					E('summary', {}, _('Замеры до и после')),
					E('div', { 'class': 'ytb-scroll' }, E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [ _('Хост'), _('До'), _('После'), _('Итог') ].map(function(t) { return E('th', { 'class': 'th' }, t); }))
					].concat(rows)))
				]) : ''
			]));
		}

		/* 2. блок в Zapret2: было / новый */
		var df = yc.diff(d.cur.block || '', d.newb);
		var applied = df.same && !!d.newb;
		out.push(E('section', { 'class': 'ytb-panel' }, [
			E('div', { 'class': 'ytb-banner', style: 'padding:0;margin:0 0 8px' }, [
				E('h3', { style: 'margin:0' }, _('Блок в Zapret2')),
				E('div', { 'class': 'ytb-btns' }, [
					E('button', { 'class': 'btn', disabled: busy || !d.newb ? '' : null, click: ui.createHandlerFn(this, function() { return yc.act(yc.callBlocktest('last'), self); }) }, _('Проверить новый блок целиком · ~4 мин')),
					E('button', { 'class': 'btn', disabled: busy ? '' : null, click: ui.createHandlerFn(this, function() { return yc.act(yc.callBlocktest('current'), self); }) }, _('Проверить только текущий')),
					E('button', { 'class': 'btn cbi-button-action', disabled: busy || !d.newb || applied || !st.apply_allowed ? '' : null, click: ui.createHandlerFn(this, function() {
						return yc.confirm(_('Применить блок'), _('Будет сделана копия конфига Zapret2, вставлена секция «ytbest» с новым блоком, прежние YouTube-секции выключены (не удалены), Zapret2 перезапущен. Замер до и после; если станет заметно хуже — автооткат.'), _('Применить'), 'cbi-button-action', function() {
							yc.act(yc.callApply('last'), self);
						});
					}) }, applied ? _('Уже используется') : _('Использовать эти настройки'))
				])
			]),
			!d.newb ? '' : !st.apply_allowed ? E('p', { 'class': 'ytb-muted' }, _('Использовать вариант можно после свежего сравнения с текущими настройками. Если конфиг или вариант изменились, проверку нужно повторить.')) : '',
			E('details', { 'data-ytb-disclosure': 'diff' }, [
				E('summary', {}, _('Сравнить настройки')),
				E('div', { 'class': 'ytb-grid ytb-pair' }, [
				E('div', {}, [ E('strong', {}, _('Сейчас (секция %s)').format(d.cur.section || '—')), d.cur.block ? df.left : E('p', { 'class': 'ytb-muted' }, _('нет')) ]),
				E('div', {}, [ E('strong', {}, _('Новый (последний подбор)')), d.newb ? df.right : E('p', { 'class': 'ytb-muted' }, _('Нового блока нет — сначала «Подбор».')) ])
				])
			]),
			d.partial ? E('div', { 'class': 'ytb-btns', style: 'margin-top:8px' }, [
				E('span', { 'class': 'ytb-muted' }, _('Есть блок из оборванного подбора (целиком не проверялся).')),
				E('button', { 'class': 'btn', disabled: busy ? '' : null, click: ui.createHandlerFn(this, function() {
					return yc.confirm(_('Применить частичный блок'), _('Блок собран из проверенного до обрыва и целиком не проверялся. Применить всё равно?'), _('Применить'), 'cbi-button-action', function() { yc.act(yc.callApply('partial'), self); });
				}) }, _('Применить частичный блок'))
			]) : ''
		]));

		/* 3. проверка блока целиком */
		if (d.bt) {
			var accepted = /blockcheck2 ПРИНЯЛ/.test(d.bt);
			var v = { better: [ 'ytb-ok', _('новый лучше текущего') ], worse: [ 'ytb-bad', _('текущий лучше нового') ], same: [ 'ytb-weak', _('разница в пределах шума') ],
				nodata: [ 'ytb-unk', _('нет данных по новому') ], current: [ 'ytb-unk', _('проверялся только текущий') ] }[st.blocktest_verdict];
			out.push(E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Проверка блока целиком (%s)').format(yc.dmhm(st.blocktest_epoch))),
				E('div', { 'class': 'ytb-btns', style: 'margin:6px 0;font-size:15px' }, (d.bt.match(/^(новый блок|текущий)[^:]*: \d+\/\d+ \(\d+ %\)/mg) || []).map(function(l) {
					var m = l.match(/^(новый блок|текущий)[^:]*: (\d+)\/(\d+) \((\d+) %\)/), p = +m[4];
					return yc.pill(p >= 80 ? 'ytb-ok' : p >= 50 ? 'ytb-weak' : 'ytb-bad', _('%s: %s из %s соединений (%s %%)').format(m[1] == 'текущий' ? _('текущий блок') : _('новый блок'), m[2], m[3], m[4]));
				})),
				E('p', {}, [ _('blockcheck2 принял блок одной строкой: '), accepted ? yc.pill('ytb-ok', _('да')) : yc.pill('ytb-bad', _('нет')), ' ', v ? yc.pill(v[0], v[1]) : '' ]),
				E('details', {}, [ E('summary', {}, _('Подробно')), E('div', { 'class': 'ytb-pre' }, d.bt) ])
			]));
		}

		/* 4. резервные копии */
		out.push(E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Резервные копии конфига Zapret2')),
			d.backups.length ? E('div', { 'class': 'ytb-scroll' }, E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [ _('Когда'), _('Причина'), _('Файл'), '' ].map(function(t) { return E('th', { 'class': 'th' }, t); }))
			].concat(d.backups.map(function(b) {
				return E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, b.date), E('td', { 'class': 'td' }, REASON[b.reason] || b.reason), E('td', { 'class': 'td ytb-mono' }, b.name),
					E('td', { 'class': 'td' }, E('button', { 'class': 'btn', disabled: st.running ? '' : null, click: ui.createHandlerFn(self, function() {
						return yc.confirm(_('Откатить к копии'), _('Вернуть конфиг Zapret2 из копии от %s? Текущий тоже сохранится копией (её можно вернуть обратно).').format(b.date), _('Откатить сюда'), 'cbi-button-negative', function() {
							yc.act(yc.callUndo(b.name, 1), self);
						});
					}) }, _('Откатить сюда')))
				]);
			})))) : E('p', { 'class': 'ytb-muted' }, _('Копий пока нет — они появляются при применении блока.')),
			E('p', { 'class': 'ytb-muted' }, _('Хранятся 10 последних. Откат тоже делает копию — его можно отменить.'))
		]));

		return E('div', { 'class': 'ytb-shell' }, [
			yc.mobileNav('details'), E('h2', {}, _('Вариант и откат')), yc.banners(st, self), yc.progress(st, d.log, self)
		].concat(out, [yc.lastJob(st, d.log)]));
	},

	render: function(data) {
		yc.css();
		return yc.mount(this, data);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
