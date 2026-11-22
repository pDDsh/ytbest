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

function comparison(st, current, candidate, same, report) {
	if (!candidate) return { title: _('Новой стратегии пока нет'), text: _('Запустите подбор, чтобы получить вариант для сравнения.'), search: true };
	if (same) return { title: _('Найденная стратегия уже используется'), text: _('Оба списка настроек совпадают.') };
	if (!current) return { title: _('Текущая стратегия не найдена'), text: _('Роутер не смог прочитать действующие настройки для сравнения.') };
	var measured = st.blocktest_epoch && st.blocktest_epoch >= (st.block_epoch || 0) &&
		(st.iphone_candidate || st.blocktest_epoch > (st.apply_epoch || 0));
	if (!measured || st.blocktest_verdict === 'current')
		return { title: _('Пока неизвестно, какая стратегия лучше'), text: _('Запустите сравнение двух стратегий. Замер только текущей стратегии для этого не подходит.'), action: 'blocktest' };

	var scores = {};
	(report || '').split('\n').forEach(function(line) {
		var m = line.match(/^(новый блок\s*|текущий \(.*\)):\s*(\d+)\/(\d+)\s*\((\d+) %\)/);
		if (m && +m[3] > 0) scores[m[1].indexOf('текущий') === 0 ? 'current' : 'candidate'] = m.slice(2);
	});
	if (st.iphone_candidate && st.apply_allowed)
		return { title: _('Вариант для iPhone можно применить'), text: _('Замер роутера прошёл без ухудшения. После применения проверьте видео на iPhone.'), scores: scores, action: 'apply' };
	if (st.apply_allowed && st.blocktest_verdict === 'better')
		return { title: _('Новая стратегия лучше по замеру'), text: _('Её можно применить. Затем проверьте видео на своих устройствах.'), scores: scores, action: 'apply' };
	if (st.blocktest_verdict === 'better')
		return { title: _('Сравнение нужно повторить'), text: _('Прежний результат больше не разрешает применение новой стратегии.'), action: 'blocktest', repeat: true };
	if (st.blocktest_accepted && scores.current && scores.candidate) {
		if (st.blocktest_verdict === 'worse')
			return { title: _('В последнем замере текущая стратегия лучше'), text: _('Оставьте текущую стратегию.'), scores: scores, action: 'blocktest', repeat: true, secondary: true };
		if (st.blocktest_verdict === 'same')
			return { title: _('В последнем замере заметной разницы нет'), text: _('У новой стратегии нет подтверждённого преимущества.'), scores: scores, action: 'blocktest', repeat: true, secondary: true };
	}
	return { title: _('Сравнение не дало ответа'), text: _('Сопоставимых результатов для двух стратегий нет.'), action: 'blocktest' };
}

return view.extend({
	ytbFetch: function() {
		return Promise.all([
			yc.callStatus().catch(function() { return {}; }),
			yc.callCurrent().catch(function() { return {}; }),
			yc.read('last_block.txt'), yc.read('last_blocktest.txt'), yc.read('apply.pre'), yc.read('apply.post'),
			yc.callBackups().catch(function() { return []; }),
			yc.read(yc.T + 'run.log'), yc.read('partial_block.txt')
		]).then(function(r) { return { st: r[0] || {}, cur: r[1] || {}, newb: r[2], bt: r[3], pre: r[4], post: r[5], backups: r[6] || [], log: r[7], partial: r[8] }; });
	},

	load: function() { return this.ytbFetch(); },

	ytbDraw: function(d) {
		var st = d.st, self = this, out = [], busy = yc.busy(st);
		var current = d.cur.block || '', candidate = !st.iphone_candidate && st.report_epoch > st.block_epoch ? '' : d.newb || '';
		var df = yc.diff(current, candidate);
		var result = comparison(st, current, candidate, df.same, d.bt);
		function strategy(label, hint, score) {
			return E('div', { 'class': 'ytb-compare-strategy' }, [
				E('strong', {}, label), E('p', { 'class': 'ytb-muted' }, hint),
				score ? E('p', {}, [ E('strong', {}, '%s%%'.format(score[2])), ' ', _('%s из %s соединений').format(score[0], score[1]) ]) : ''
			]);
		}
		var finish = yc.applyOutcome(st, d.log, self);
		if (!(st.kind === 'apply' && (st.running || (finish && !st.iphone_candidate)))) out.push(E('section', { 'class': 'ytb-panel' }, [
			E('h3', {}, result.title), E('p', {}, result.text),
			E('div', { 'class': 'ytb-grid ytb-pair ytb-compare-pair' }, [
				strategy(_('Текущая стратегия'), current ? (d.cur.section || _('Сейчас используется на роутере')) : _('Не найдена'), result.scores && result.scores.current),
				strategy(_('Новая стратегия'), candidate ? df.same ? _('Уже используется') : (st.iphone_candidate ? _('Вариант для iPhone · ещё не применяется') : _('Из последнего подбора · ещё не применяется')) : _('Варианта пока нет'), result.scores && result.scores.candidate)
			]),
			result.scores ? E('p', { 'class': 'ytb-muted' }, _('Замер двух стратегий: %s').format(yc.dmhm(st.blocktest_epoch))) : '',
			result.action ? E('button', { 'class': result.secondary ? 'btn' : 'btn cbi-button-action', disabled: busy ? '' : null,
				click: ui.createHandlerFn(this, function() { return yc.runStep({ kind: result.action }, self); })
			}, result.action === 'apply' ? (st.iphone_candidate ? _('Применить стратегию для iPhone') : _('Применить новую стратегию')) : result.repeat ? _('Повторить сравнение · ~4 мин') : _('Сравнить стратегии · ~4 мин')) : '',
			result.search ? E('a', { 'class': 'btn cbi-button-action', href: L.url('admin/services/ytbest/details/search') }, _('Открыть подбор')) : '',
			current || candidate ? E('details', { 'data-ytb-disclosure': 'diff' }, [
				E('summary', {}, _('Показать технические различия')),
				E('p', {}, _('Знаки «−» и «+» показывают, какие строки изменятся.')),
				E('div', { 'class': 'ytb-grid ytb-pair' }, [
					E('div', {}, [ E('strong', {}, _('Текущая стратегия')), current ? df.left : '' ]),
					E('div', {}, [ E('strong', {}, _('Новая стратегия')), candidate ? df.right : '' ])
				])
			]) : '',
			d.bt ? E('details', { 'data-ytb-disclosure': 'comparison-report' }, [
				E('summary', {}, st.blocktest_verdict === 'current' ? _('Отчёт замера текущей стратегии') : _('Подробный отчёт сравнения')),
				E('div', { 'class': 'ytb-pre' }, d.bt)
			]) : '',
			d.partial ? E('p', { 'class': 'ytb-muted' }, _('Прерванный подбор сохранил частичный результат. Он не участвует в этом сравнении.')) : ''
		]));

		/* История применения не участвует в сравнении текущего и нового вариантов. */
		if (st.apply_when) {
			var pre = yc.parseCheck(d.pre), after = yc.parseCheck(d.post);
			var rows = after.hosts.map(function(a) {
				var b = yc.baseFor(pre, a.host);
				return E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td ytb-mono' }, yc.shortHost(a.host)),
					E('td', { 'class': 'td' }, b ? b.ok + '/' + b.n : '—'), E('td', { 'class': 'td' }, a.ok + '/' + a.n), E('td', { 'class': 'td' }, cmpPill(b, a)) ]);
			});
			out.push(E('section', { 'class': 'ytb-panel' }, [
				E('div', { 'class': 'ytb-banner', style: 'padding:0;margin:0' }, [
					E('div', {}, [
						E('h3', {}, _('История применения и откат')),
						E('div', { 'class': 'ytb-muted' }, _('Последнее применение: %s').format(st.apply_when)),
						st.apply_section ? E('p', {}, _('Новая секция: %s').format(st.apply_section)) : '',
						st.apply_previous ? E('p', {}, _('Прежние секции: %s').format(st.apply_previous)) : ''
					]),
					E('div', { 'class': 'ytb-btns' }, [
						E('button', { 'class': 'btn', disabled: busy ? '' : null, click: ui.createHandlerFn(this, function() {
							var warn = st.apply_conflict ? _('ВНИМАНИЕ: после применения конфиг Zapret2 ещё меняли (например, в Zapret Manager) — эти изменения пропадут. ') : '';
							return yc.confirm(_('Откатить'), warn + _('Вернуть конфиг Zapret2, как был до применения (%s)? Текущий тоже сохранится копией.').format(st.apply_when), _('Откатить'), 'cbi-button-negative', function() {
								yc.act(yc.callUndo('', st.apply_conflict ? 1 : 0), self);
							});
				}) }, _('Вернуть прежние настройки'))
					])
				]),
				rows.length ? E('details', { 'data-ytb-disclosure': 'measurements' }, [
					E('summary', {}, _('Замеры до и после прошлого применения')),
					E('p', {}, _('До: %s. После: %s.').format(pre.when || '—', after.when || '—')),
					E('div', { 'class': 'ytb-scroll' }, E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [ _('Хост'), _('До прошлого применения'), _('После прошлого применения'), _('Изменение') ].map(function(t) { return E('th', { 'class': 'th' }, t); }))
					].concat(rows)))
				]) : ''
			]));
		}

		/* Резервные копии. */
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
			yc.mobileNav('details'), E('h2', {}, _('Сравнение стратегий')), yc.banners(st, self), yc.progress(st, d.log, self), finish
		].concat(out, [st.kind === 'apply' ? '' : yc.lastJob(st, d.log)]));
	},

	render: function(data) {
		yc.css();
		return yc.mount(this, data);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
