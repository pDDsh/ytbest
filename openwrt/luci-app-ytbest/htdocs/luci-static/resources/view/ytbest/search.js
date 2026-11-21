'use strict';
'require view';
'require ui';
'require ytbest.common as yc';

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
		if (!t) return E('td', { 'class': 'td', style: 'color:#999' }, '—');
		var r = o / t, bg = r >= 0.8 ? '#bfe5c8' : r >= 0.5 ? '#e3f1c4' : r >= 0.25 ? '#fbe7b0' : r > 0 ? '#f8cfc9' : '#f1d0d0';
		return E('td', { 'class': 'td', style: 'color:#1d2229;background:' + bg }, o + '/' + t);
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
			yc.read(yc.T + 'run.log'), yc.read('last_report.txt'), yc.read('counts.tsv'), yc.read('last_cand.txt'), yc.read('last_block.txt')
		]).then(function(r) { return { st: r[0] || {}, log: r[1], report: r[2], counts: r[3], cand: r[4], block: r[5] }; });
	},

	load: function() { return this.ytbFetch(); },

	ytbDraw: function(d) {
		var st = d.st, self = this;
		var sniff = E('input', { type: 'checkbox', checked: '' });
		var start = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Подобрать блок')),
			E('p', {}, _('Аварийный подбор: предпроверка узлов, отсев кандидатов, перепроверка лидеров и проверка блока целиком (новый против текущего). ~20–25 мин.')),
			E('p', { 'class': 'ytb-muted' }, _('Всё это время Zapret2 ВЫКЛЮЧЕН: YouTube и Discord в доме не работают. Роутер не перезагружать; браузер можно закрыть.')),
			E('div', { 'class': 'ytb-btns' }, [
				E('label', {}, [ sniff, ' ', _('сначала найти узлы (2 мин; в это время включите видео на ПК или айфоне)') ]),
				E('button', { 'class': 'btn cbi-button-action', disabled: yc.busy(st) ? '' : null, click: ui.createHandlerFn(this, function() {
					return yc.confirm(_('Подобрать блок'), _('Zapret2 будет выключен ~20–25 мин. Продолжить?'), _('Подобрать'), 'cbi-button-action', function() {
						yc.act(yc.callFix(sniff.checked ? 1 : 0), self);
					});
				}) }, _('Подобрать · ~25 мин'))
			]),
			E('p', { 'class': 'ytb-muted', style: 'margin-top:1em' }, _('YouTube не открывается совсем или ytbest на этом роутере впервые? «Первый запуск» сделает всё сам: блок для сайта, затем узлы видео, вставка и эталон. ~40 мин, плюс широкий набор кандидатов для другого провайдера.')),
			E('div', { 'class': 'ytb-btns' }, E('button', { 'class': 'btn', disabled: yc.busy(st) ? '' : null, click: ui.createHandlerFn(this, function() { return yc.startFirst(self); }) }, _('Первый запуск · ~40 мин')))
		]);

		var rep = [];
		if (d.report) {
			var acc = /blockcheck2 ПРИНЯЛ/.test(d.report) ? yc.pill('ytb-ok', _('да')) : /НЕ запустил тест блока|НЕ распознал/.test(d.report) ? yc.pill('ytb-bad', _('нет')) : yc.pill('ytb-unk', _('не проверялось'));
			var verdict = (d.report.match(/^(Новый блок лучше.*|Текущий блок НЕ хуже.*|Разница в пределах шума.*)$/m) || [])[1];
			var ladder = yc.lines(d.block).filter(function(l) { return /:strategy=\d+$/.test(l); });
			rep.push(E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Отчёт последнего подбора')),
				E('div', { 'class': 'ytb-muted' }, st.report_epoch ? _('от %s').format(yc.dmhm(st.report_epoch)) : ''),
				E('p', {}, [ _('blockcheck2 принял блок одной строкой: '), acc ]),
				verdict ? E('p', {}, E('strong', {}, verdict)) : '',
				E('h4', {}, _('Кандидаты × трудные узлы (TLS 1.3, отпечаток браузера, успешных/попыток)')),
				heat(d.counts, d.cand) || E('p', { 'class': 'ytb-muted' }, _('Таблицы нет (подбор 1.3 или трудных узлов не было) — см. полный отчёт ниже.')),
				E('h4', {}, _('Лестница (ступени circular по порядку)')),
				ladder.length ? E('ol', {}, ladder.map(function(l) { return E('li', { 'class': 'ytb-mono' }, l.replace(/^--lua-desync=/, '').replace(/:strategy=\d+$/, '')); }))
					: E('p', { 'class': 'ytb-muted' }, _('Блок не собран.')),
				E('div', { 'class': 'ytb-btns' }, [
					E('a', { 'class': 'btn', href: L.url('admin/services/ytbest/block') }, _('К блоку: проверить и применить'))
				]),
				E('details', {}, [ E('summary', {}, _('Полный отчёт')), E('div', { 'class': 'ytb-pre' }, d.report) ])
			]));
		}

		return E('div', {}, [
			yc.mobileNav('search'),
			yc.header(st),
			yc.banners(st, self),
			yc.progress(st, d.log, self),
			yc.lastJob(st, d.log),
			st.running ? '' : start
		].concat(rep));
	},

	render: function(data) {
		yc.css();
		return E('div', {}, [ E('h2', {}, _('YouTube (ytbest) — подбор')), yc.mount(this, data) ]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
