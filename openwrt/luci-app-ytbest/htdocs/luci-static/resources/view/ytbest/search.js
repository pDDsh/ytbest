'use strict';
'require view';
'require ui';
'require ytbest.common as yc';

function protocolSummary(report) {
	var m = (report || '').match(/^# ytbest-protocols tcp=([01]) quic=([01]) q_state=([a-z-]+) q_ok=(\d+) q_total=(\d+)$/m);
	return m ? { tcp: m[1] === '1', quic: m[2] === '1', state: m[3], ok: +m[4], total: +m[5] } : null;
}

function searchDecision(st, comparison, protocols) {
	if (yc.busy(st) || st.running) return null;
	if (st.kind === 'fix' && ['failed', 'stopped'].indexOf(st.state) >= 0)
		return { title: _('Подбор не завершился'), text: _('Посмотрите журнал последней задачи. Текущая стратегия не заменена.') };
	if (!st.report_epoch) return null;
	var candidate = st.block_epoch >= st.report_epoch && st.block_epoch > (st.apply_epoch || 0);
	if (!candidate)
		return st.apply_epoch >= st.report_epoch ? null : { title: _('Подбор завершён. Новая стратегия не найдена'), text: _('Текущие настройки остаются в работе.') };
	var compared = st.blocktest_epoch >= st.block_epoch;
	if (compared && st.apply_allowed && st.iphone_candidate)
		return { title: _('Подбор завершён. Стратегия для iPhone готова'), text: _('Замер TCP/TLS пройден. После применения откройте видео на iPhone в Wi-Fi роутера.'), kind: 'apply',
			label: _('Применить стратегию для iPhone'), green: true };
	if (compared && st.apply_allowed && st.blocktest_verdict === 'better') {
		var newer = (comparison || '').match(/^новый блок\s*:\s*(\d+)\/(\d+) \((\d+) %\)/m);
		var current = (comparison || '').match(/^текущий \([^)]*\):\s*(\d+)\/(\d+) \((\d+) %\)/m);
		var counts = newer && current ? _('TCP: новый вариант %s из %s, текущий %s из %s.').format(newer[1], newer[2], current[1], current[2]) : _('Улучшение подтверждено только для TCP.');
		return { title: _('Подбор завершён. Новая стратегия лучше по замеру TCP'), text: counts, kind: 'apply',
			label: _('Применить новую стратегию'), green: !!(newer && +newer[3] >= 50 && !(protocols && protocols.quic)) };
	}
	if (compared && ['worse', 'same'].indexOf(st.blocktest_verdict) >= 0)
		return { title: _('Подбор завершён. Заметного улучшения нет'), text: _('Оставьте текущую стратегию.') };
	return { title: _('Подбор завершён. Сравните стратегии'), text: _('Для применения нужен свежий замер новой и текущей стратегий.'), kind: 'blocktest',
		label: _('Сравнить стратегии') };
}

/* Подбор: запуск fix, живой прогресс с журналом, отчёт (кандидаты × узлы, лестница, «блок одной строкой») */

function heat(counts, cand) {
	var rows = yc.lines(counts).map(function(l) { return l.split('\t'); }).filter(function(f) { return f.length >= 6 && +f[3] > 0; });
	if (!rows.length) return null;
	var prim = rows.some(function(f) { return f[0] == 'browser'; }) ? 'browser' : 'curl';
	var cs = yc.lines(cand), nodes = [], ok = {}, tot = {}, sumOk = {}, sumTot = {};
	rows.forEach(function(f) {
		if (f[0] != prim || f[2] != '13') return;
		var n = f[1], i = +f[3], k = i + '|' + n;
		if (nodes.indexOf(n) < 0) nodes.push(n);
		ok[k] = (ok[k] || 0) + +f[4]; tot[k] = (tot[k] || 0) + +f[5];
		sumOk[i] = (sumOk[i] || 0) + +f[4]; sumTot[i] = (sumTot[i] || 0) + +f[5];
	});
	var idx = Object.keys(sumTot).map(Number).sort(function(a, b) {
		var ra = sumTot[a] ? sumOk[a] / sumTot[a] : 0, rb = sumTot[b] ? sumOk[b] / sumTot[b] : 0;
		return rb - ra || sumTot[b] - sumTot[a];
	});
	var cell = function(o, t) {
		if (!t) return E('td', { 'class': 'td' }, '—');
		var ratio = o / t;
		var level = ratio >= 0.8 ? 'good' : ratio >= 0.5 ? 'fair' : 'poor';
		return E('td', { 'class': 'td' }, E('span', { 'class': 'ytb-score ytb-score-' + level }, o + '/' + t));
	};
	return E('div', { 'class': 'ytb-scroll' }, E('table', { 'class': 'table ytb-heat' }, [
		E('tr', { 'class': 'tr table-titles' }, [ E('th', { 'class': 'th' }, '№'), E('th', { 'class': 'th' }, _('всего')) ]
			.concat(nodes.map(function(n) { return E('th', { 'class': 'th ytb-mono', title: n }, yc.shortHost(n).replace(/^rr?\d+---/, '')); }))
			.concat([ E('th', { 'class': 'th' }, _('стратегия')) ]))
	].concat(idx.map(function(i) {
		return E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td' }, String(i)), cell(sumOk[i], sumTot[i]) ]
			.concat(nodes.map(function(n) { return cell(ok[i + '|' + n] || 0, tot[i + '|' + n] || 0); }))
			.concat([ E('td', { 'class': 'td ytb-strat ytb-mono' }, (cs[i - 1] || '?').replace(/--payload=tls_client_hello /, '').replace(/--lua-desync=/g, '')) ]));
	}))));
}

return view.extend({
	ytbFetch: function() {
		return Promise.all([
			yc.callStatus().catch(function() { return {}; }),
			yc.read(yc.T + 'run.log'), yc.read('last_report.txt'), yc.read('counts.tsv'), yc.read('last_cand.txt'), yc.read('last_block.txt'), yc.read('last_blocktest.txt')
		]).then(function(r) { return { st: r[0] || {}, log: r[1], report: r[2], counts: r[3], cand: r[4], block: r[5], comparison: r[6] }; });
	},

	load: function() { return this.ytbFetch(); },

	ytbDraw: function(d) {
		var st = d.st, self = this;
		var protocols = protocolSummary(d.report);
		var finish = yc.applyOutcome(st, d.log, self);
		var decision = !finish && searchDecision(st, d.comparison, protocols);
		var next = decision ? E('section', { 'class': 'ytb-panel' + (decision.green ? ' ytb-ready' : '') }, [
			E('h3', {}, (decision.green ? '✓ ' : '') + decision.title),
			E('p', {}, decision.text),
			decision.kind ? E('button', { 'class': 'btn cbi-button-action' + (decision.green ? ' ytb-go' : ''),
				click: ui.createHandlerFn(this, function() { return yc.runStep(decision, self); })
			}, decision.label) : ''
		]) : '';
		var sniff = E('input', { type: 'checkbox', checked: self.ytbSniff !== false ? '' : null,
			change: function(ev) { self.ytbSniff = ev.target.checked; } });
		var iphone = E('input', { type: 'checkbox', checked: self.ytbIphone ? '' : null, 'aria-describedby': 'ytb-search-iphone-hint',
			change: function(ev) { self.ytbIphone = ev.target.checked; } });
		var start = E('section', { 'class': 'ytb-panel' }, [
			E('h3', {}, _('Найти новые настройки')),
			E('p', {}, _('Поиск занимает 20–25 минут. На это время Zapret2 отключится. YouTube и Discord могут стать недоступны.')),
			E('p', {}, E('label', {}, [ iphone, ' ', _('Учесть iPhone при подборе') ])),
			E('p', { id: 'ytb-search-iphone-hint', 'class': 'ytb-muted' },
				_('ytbest добавит поправку для iPhone к найденной стратегии перед сравнением. После применения проверьте видео на iPhone.')),
			E('div', { 'class': 'ytb-btns' }, [
				E('label', {}, [ sniff, ' ', _('сначала найти узлы (2 мин; в это время включите видео на ПК или айфоне)') ]),
				E('button', { 'class': decision || finish ? 'btn' : 'btn cbi-button-action', disabled: yc.busy(st) ? '' : null, click: ui.createHandlerFn(this, function() {
					return yc.confirm(iphone.checked ? _('Подобрать стратегию для iPhone') : _('Подобрать стратегию'), _('Zapret2 будет выключен ~20–25 мин. Продолжить?'), _('Подобрать'), 'cbi-button-action', function() {
						yc.act(yc.callFix(sniff.checked ? 1 : 0, iphone.checked ? 1 : 0), self, true);
					});
				}) }, _('Подобрать · ~25 мин'))
			]),
			E('details', { 'data-ytb-disclosure': 'first' }, [
				E('summary', {}, _('Первичная настройка')),
				E('p', {}, _('Для нового роутера или когда YouTube совсем не открывается. ytbest найдёт и применит настройки автоматически.')),
				E('button', { 'class': 'btn', disabled: yc.busy(st) ? '' : null, click: ui.createHandlerFn(this, function() { return yc.startFirst(self); }) }, _('Первый запуск · ~40 мин'))
			])
		]);

		var rep = [];
		if (d.report && !st.running && !st.first_running) {
			var acc = /blockcheck2 ПРИНЯЛ/.test(d.report) ? yc.pill('ytb-ok', _('да')) : /НЕ запустил тест блока|НЕ распознал/.test(d.report) ? yc.pill('ytb-bad', _('нет')) : yc.pill('ytb-unk', _('не проверялось'));
			var verdict = /^Разница в пределах шума/m.test(d.report) ? _('В этом замере новая стратегия не показала заметного улучшения.') :
				/^Текущий блок НЕ хуже/m.test(d.report) ? _('По этому замеру лучше оставить текущую стратегию.') :
				/^Новый блок лучше/m.test(d.report) ? _('В отчёте новый вариант показал лучший результат. На экране сравнения видно, действует ли этот результат сейчас.') : '';
			var ladder = yc.lines(d.block).filter(function(l) { return /:strategy=\d+$/.test(l); });
			if (protocols && !st.running) {
				var seen = protocols.tcp && protocols.quic ? _('TCP и QUIC') : protocols.tcp ? _('TCP/TLS') : protocols.quic ? _('QUIC') : _('Данных нет');
				var qText = {
					'measured': _('HTTP/3 без обхода, IPv4: %s из %s попыток.').format(protocols.ok, protocols.total),
					'no-client': _('HTTP/3 не проверен: на роутере нет curl с поддержкой HTTP/3.'),
					'no-result': _('HTTP/3 запускался, но blockcheck2 не вернул сопоставимый результат.'),
					'old-helper': _('Для распознавания QUIC обновите ytbest-helper.'),
					'not-seen': _('HTTP/3 не проверен: видео по QUIC не замечено во время сбора.'),
					'unknown': _('HTTP/3 не проверен: нет данных о трафике.')
				}[protocols.state];
				rep.push(E('section', { 'class': 'ytb-panel' }, [
					E('h3', {}, _('TCP и QUIC')),
					E('p', {}, _('На устройствах замечено: %s.').format(seen)),
					E('p', {}, _('Подбор стратегии и сравнение выполняются по TCP/TLS. Результат HTTP/3 показан отдельно.')),
					E('p', {}, qText || _('HTTP/3 не измерен.'))
				]));
			}
			rep.push(E('section', { 'class': 'ytb-panel' }, [
				E('h3', {}, _('Отчёт последнего подбора')),
				E('div', { 'class': 'ytb-muted' }, st.report_epoch ? _('от %s').format(yc.dmhm(st.report_epoch)) : ''),
				E('p', {}, [ _('blockcheck2 принял блок одной строкой: '), acc ]),
				st.kind === 'fix' && !st.running && st.iphone_candidate ? E('p', {}, _('Поправка для iPhone включена в найденную стратегию.')) : '',
				verdict && !finish && !st.running ? E('p', {}, E('strong', {}, verdict)) : '',
				E('div', { 'class': 'ytb-btns' }, [
					E('a', { 'class': 'btn', href: L.url('admin/services/ytbest/details/block') }, _('Открыть сравнение стратегий'))
				]),
				E('details', { 'data-ytb-disclosure': 'scores' }, [
					E('summary', {}, _('Кандидаты и результаты по видеосерверам')),
					E('p', {}, _('В ячейках указано число успешных соединений и попыток.')),
					heat(d.counts, d.cand) || E('p', {}, _('Нет результатов по видеосерверам.'))
				]),
				E('details', { 'data-ytb-disclosure': 'ladder' }, [
					E('summary', {}, _('Порядок стратегий')),
					ladder.length ? E('ol', {}, ladder.map(function(l) { return E('li', { 'class': 'ytb-mono' }, l.replace(/^--lua-desync=/, '').replace(/:strategy=\d+$/, '')); }))
						: E('p', {}, _('Вариант ещё не собран.'))
				]),
				E('details', { 'data-ytb-disclosure': 'report' }, [ E('summary', {}, _('Полный отчёт')), E('div', { 'class': 'ytb-pre' }, d.report) ])
			]));
		}

		return E('div', { 'class': 'ytb-shell' }, [
			yc.mobileNav('details'),
			E('h2', {}, _('Поиск настроек')),
			yc.banners(st, self),
			yc.progress(st, d.log, self),
			finish, next,
			st.running ? '' : start
		].concat(rep, [st.kind === 'apply' ? '' : yc.lastJob(st, d.log)]));
	},

	render: function(data) {
		yc.css();
		return yc.mount(this, data);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
