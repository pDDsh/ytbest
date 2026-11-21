'use strict';
'require view';
'require ui';
'require ytbest.common as yc';

/* Обзор: состояние, «следующий шаг», последняя проверка, 5 последних проверок, текущий блок */

return view.extend({
	ytbFetch: function() {
		return Promise.all([
			yc.callStatus().catch(function() { return {}; }),
			yc.read('check.last'), yc.read('check.base'), yc.read('check.hist'),
			yc.callCurrent().catch(function() { return {}; }),
			yc.read(yc.T + 'run.log')
		]).then(function(r) { return { st: r[0] || {}, last: r[1], base: r[2], hist: r[3], cur: r[4] || {}, log: r[5] }; });
	},

	load: function() { return this.ytbFetch(); },

	ytbDraw: function(d) {
		var st = d.st, self = this;
		var cur = yc.parseCheck(d.last), base = yc.parseCheck(d.base);
		var att = E('select', { 'class': 'cbi-input-select', style: 'width:auto' }, [ 10, 20, 40 ].map(function(n) {
			return E('option', { value: n, selected: n == 20 ? '' : null }, _('%d попыток').format(n)); }));
		var save = E('input', { type: 'checkbox' });
		var checkBox = E('div', { 'class': 'cbi-section' }, [
			E('div', { 'class': 'ytb-banner', style: 'padding:0;margin:0 0 8px' }, [
				E('div', {}, [
					E('h3', { style: 'margin:0' }, _('Последняя проверка')),
					E('div', { 'class': 'ytb-muted' }, cur.when.trim() ? _('%s · сайт %s %%, узлы %s %%').format(cur.when, cur.site < 0 ? '—' : cur.site, cur.nodes < 0 ? '—' : cur.nodes) : _('ещё не было')),
					cur.verdict ? E('div', { style: 'margin-top:4px' }, yc.verdictPill(cur.verdict)) : ''
				]),
				E('div', { 'class': 'ytb-btns' }, [
					att, E('label', {}, [ save, ' ', _('сохранить как эталон') ]),
					E('button', { 'class': 'btn cbi-button-action', disabled: yc.busy(st) || !st.zapret_running ? '' : null,
						click: ui.createHandlerFn(this, function() { return yc.act(yc.callCheck(+att.value, save.checked ? 1 : 0), self); }) },
						_('Проверить · ~%d с').format(Math.round(+att.value * 1.6 + 8)))
				])
			]),
			yc.checkTable(cur, base),
			E('p', { 'class': 'ytb-muted' }, _('«? не проверен» — для узлов googlevideo нет подписанной ссылки на видео, проверяется только рукопожатие; это не ошибка.')),
			base.when.trim() ? E('p', { 'class': 'ytb-muted' }, _('Эталон: %s (сайт %s %%, узлы %s %%).').format(base.when, base.site, base.nodes)) : E('p', { 'class': 'ytb-muted' }, _('Эталона пока нет.'))
		]);

		/* мини-история: 5 последних проверок, столбец = средний % по узлам, цвет — итог */
		var hist = yc.lines(d.hist).slice(-5).map(function(l) { return l.split('\t'); });
		var color = function(v) { return { ok: '#2e9150', weak: '#d6a726', changed: '#d6a726', incomplete: '#d6a726' }[v] || (v ? '#b4281d' : '#9aa3ad'); };
		var histBox = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('5 последних проверок')),
			hist.length ? E('div', { 'class': 'ytb-bars' }, hist.map(function(f) {
				var n = +f[3], s = +f[2], v = Math.max(n >= 0 ? n : s, 5);
				return E('div', { title: _('%s: сайт %s %%, узлы %s %% — %s').format(f[1], s, n, f[4]) }, [
					E('span', { style: 'height:' + Math.round(v * 0.7) + 'px;background:' + color(f[4]) }), (f[1] || '').substr(0, 5), E('br'), (f[1] || '').substr(11, 5) ]);
			})) : E('p', { 'class': 'ytb-muted' }, _('Истории ещё нет.')),
			E('p', { 'class': 'ytb-muted' }, _('Высота — узлы видео %, цвет — итог проверки.'))
		]);

		var blk = (d.cur.block || '').split('\n').filter(function(l) { return l; });
		var nstrat = blk.filter(function(l) { return /^--lua-desync=/.test(l) && !/circular/.test(l); }).length;
		var curBox = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Текущий блок')),
			d.cur.section ? E('div', {}, [ _('%d стратегий circular · секция ').format(nstrat), E('span', { 'class': 'ytb-mono' }, d.cur.section) ])
				: E('div', {}, _('Включённой YouTube-секции в Zapret2 не найдено.')),
			st.apply_when ? E('div', { 'class': 'ytb-muted' }, _('Применён ytbest %s · копий: %d').format(st.apply_when, st.backups)) : E('div', { 'class': 'ytb-muted' }, _('Копий конфига: %d').format(st.backups || 0)),
			E('a', { href: L.url('admin/services/ytbest/block') }, _('Открыть «Блок и откат»'))
		]);

		var zstate = st.zapret_running ? yc.pill('ytb-ok', _('Zapret2 работает')) : yc.pill('ytb-bad', _('Zapret2 не работает'));
		var jstate = st.running ? yc.pill('ytb-weak', _('ytbest: идёт %s').format(st.lock_what || st.kind)) : yc.pill('ytb-unk', _('ytbest: свободен'));

		return E('div', {}, [
			yc.mobileNav('overview'),
			yc.header(st),
			yc.banners(st, self),
			E('div', { 'class': 'ytb-btns', style: 'margin-bottom:10px' }, [ zstate, jstate ]),
			yc.progress(st, d.log, self),
			yc.nextStepBanner(st, self),
			yc.lastJob(st, d.log),
			E('div', { 'class': 'ytb-grid' }, [ checkBox, E('div', {}, [ histBox, curBox ]) ])
		]);
	},

	render: function(data) {
		yc.css();
		return E('div', {}, [ E('h2', {}, _('YouTube (ytbest)')), yc.mount(this, data) ]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
