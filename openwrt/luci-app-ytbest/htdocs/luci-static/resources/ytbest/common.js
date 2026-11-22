'use strict';
'require baseclass';
'require rpc';
'require fs';
'require ui';
'require dom';
'require poll';

/*
 * Общая часть страниц ytbest: вызовы rpcd (luci.ytbest), чтение файлов данных (file.read, узкий ACL),
 * плашки (Zapret2 выключен / подбор оборвался / занят сосед), «следующий шаг», прогресс и журнал,
 * таблицы проверок, опрос status раз в 3 с (пауза, когда вкладка скрыта).
 */

var D = '/etc/ytbest/', T = '/tmp/ytbest/';

var callStatus = rpc.declare({ object: 'luci.ytbest', method: 'status' });
var callBackups = rpc.declare({ object: 'luci.ytbest', method: 'backups', expect: { backups: [] } });
var callCurrent = rpc.declare({ object: 'luci.ytbest', method: 'current' });
var callPartial = rpc.declare({ object: 'luci.ytbest', method: 'report_partial', expect: { text: '' } });
var callCheck = rpc.declare({ object: 'luci.ytbest', method: 'check_start', params: [ 'attempts', 'save' ] });
var callFix = rpc.declare({ object: 'luci.ytbest', method: 'fix_start', params: [ 'sniff', 'iphone' ] });
var callIphone = rpc.declare({ object: 'luci.ytbest', method: 'iphone_prepare' });
var callBlocktest = rpc.declare({ object: 'luci.ytbest', method: 'blocktest_start', params: [ 'which' ] });
var callApply = rpc.declare({ object: 'luci.ytbest', method: 'apply_start', params: [ 'which' ] });
var callUndo = rpc.declare({ object: 'luci.ytbest', method: 'undo_start', params: [ 'backup', 'force' ] });
var callNodes = rpc.declare({ object: 'luci.ytbest', method: 'nodes_start' });
var callStop = rpc.declare({ object: 'luci.ytbest', method: 'stop' });
var callRecover = rpc.declare({ object: 'luci.ytbest', method: 'recover', params: [ 'start' ] });
var callSettings = rpc.declare({ object: 'luci.ytbest', method: 'settings_applied' });
var callCleanup = rpc.declare({ object: 'luci.ytbest', method: 'cleanup_old' });
var callFirst = rpc.declare({ object: 'luci.ytbest', method: 'first_start' });
var callHelperClean = rpc.declare({ object: 'luci.ytbest', method: 'helper_clean' });

var CSS = [
	'.ytb-banner{border-radius:6px;padding:12px 16px;margin:0 0 14px;display:flex;flex-wrap:wrap;gap:10px;align-items:center;justify-content:space-between}',
	'.ytb-banner>div:first-child{flex:1 1 320px;min-width:0}',
	'.ytb-red{background:#fdecea;border:1px solid #e0a39c;color:#7a1c12}',
	'.ytb-yellow{background:#fff7e0;border:1px solid #e6cf85;color:#5c4500}',
	'.ytb-grey{background:#f0f1f3;border:1px solid #cfd3d8;color:#333}',
	'.ytb-blue{background:#eef5fd;border:1px solid #b9d2ef;color:#123}',
	'.ytb-green{background:#edf8ef;border:1px solid #a9d8b1;color:#123}',
	'.ytb-banner .th{background:transparent!important;color:inherit!important;font-weight:600;border-bottom:1px solid rgba(0,0,0,.15)}',
	'.ytb-kicker{font-size:11px;letter-spacing:.06em;text-transform:uppercase;opacity:.75}',
	'.ytb-title{font-weight:600;font-size:1.1em;margin:2px 0}',
	'.ytb-muted{opacity:.7;font-size:.92em}',
	'.ytb-grid{display:grid;grid-template-columns:minmax(0,2fr) minmax(0,1fr);gap:14px}',
	'@media (max-width:900px){.ytb-grid{grid-template-columns:minmax(0,1fr)}}',
	'.ytb-scroll{overflow-x:auto;max-width:100%}',
	'.ytb-pill{display:inline-block;border-radius:10px;padding:0 8px;font-size:.88em;font-weight:600;white-space:nowrap}',
	'.ytb-ok{background:#dff3e3;color:#17652b}.ytb-bad{background:#fbe0dd;color:#9b1c10}',
	'.ytb-weak{background:#fff1c2;color:#6b5000}.ytb-unk{background:#eceef1;color:#555}',
	'.ytb-pre{white-space:pre-wrap;overflow-wrap:anywhere;font-family:monospace;font-size:12px;line-height:1.6;background:color-mix(in srgb,currentColor 5%,transparent);border:1px solid color-mix(in srgb,currentColor 16%,transparent);border-radius:7px;padding:12px;max-height:360px;overflow:auto;color:inherit}',
	'.ytb-diff-add{background:#dff3e3;color:#17652b}.ytb-diff-del{background:#fbe0dd;color:#9b1c10}',
	'.ytb-bars{display:flex;gap:10px;align-items:flex-end;height:100px}',
	'.ytb-bars>div{flex:0 0 48px;text-align:center;font-size:11px}',
	'.ytb-bars>div>span{display:block;border-radius:3px;margin-bottom:3px}',
	'.ytb-heat td{text-align:center;font-family:monospace;font-size:12px;padding:6px 10px!important}',
	'.ytb-heat td.ytb-strat{text-align:left;min-width:16rem;overflow-wrap:anywhere}',
	'.ytb-heat .ytb-score{display:inline-block;min-width:3.7ch;padding:1px 5px;font-variant-numeric:tabular-nums;border-radius:4px;border-inline-start:3px solid var(--ytb-score-accent,#687485);background:color-mix(in srgb,var(--ytb-score-accent,#687485) 14%,transparent);color:inherit}',
	'.ytb-score-good{--ytb-score-accent:#359669}.ytb-score-fair{--ytb-score-accent:#ba8735}.ytb-score-poor{--ytb-score-accent:#c95b63}',
	'.ytb-progress{height:10px;background:#e6e9ee;border-radius:5px;overflow:hidden;margin:8px 0}',
	'.ytb-progress>div{height:100%;background:#2a6fd6}',
	'.ytb-btns{display:flex;flex-wrap:wrap;gap:8px;align-items:center}',
	'.ytb-mnav{display:none;margin-bottom:10px;width:100%}',
	'@media (max-width:600px){.ytb-mnav{display:block}}',
	'.ytb-mono{font-family:monospace}',
	'.ytb-shell{--ytb-line:#dbe3ef;--ytb-surface:#fff;--ytb-bg:#f1f5fa;--ytb-ink:#172338;--ytb-muted-ink:#506078;--ytb-soft:#e9efff;--ytb-accent:#2451d4;--ytb-on-accent:#fff;--ytb-hero:#233c95;--ytb-notice:#fff1da;--ytb-notice-ink:#81500b;color:var(--ytb-ink);box-sizing:border-box;width:min(100%,74rem);margin:0 0 24px;min-width:0;font-size:14px;line-height:1.5;overflow-wrap:anywhere}',
	'[data-ytb-theme=dark] .ytb-shell{color-scheme:dark;--ytb-line:#364356;--ytb-surface:#191f29;--ytb-bg:#11161f;--ytb-ink:#f3f6fd;--ytb-muted-ink:#b7c3d5;--ytb-soft:#29394f;--ytb-accent:#a5bdff;--ytb-on-accent:#102148;--ytb-hero:#233459;--ytb-notice:#48391f;--ytb-notice-ink:#ffdb9c}',
	'.ytb-home{width:min(100%,60rem);background:var(--ytb-bg);padding:20px;border-radius:18px}',
	'.ytb-home .ytb-statuscard{padding:0;overflow:hidden;border-radius:18px;box-shadow:0 8px 24px #0001}',
	'.ytb-home-hero{padding:22px 24px;background:var(--ytb-hero);color:#fff}',
	'.ytb-home-hero h3{color:#fff!important;font-size:clamp(21px,3vw,31px);letter-spacing:-.025em}',
	'.ytb-shell .ytb-home-hero p{margin:4px 0 0;color:#e6edff}',
	'.ytb-home-body{padding:16px 24px}',
	'.ytb-home-rows{margin:0 0 14px}',
	'.ytb-home-row{display:flex;align-items:center;justify-content:space-between;gap:8px;border-bottom:1px solid var(--ytb-line);padding:8px 0;min-height:42px}',
	'.ytb-home-row dt{font-weight:650}.ytb-home-row dd{margin:0;text-align:right}',
	'.ytb-home-actions{display:flex;flex-wrap:wrap;align-items:center;gap:8px;margin-bottom:10px}',
	'.ytb-home .btn.ytb-primary{background:var(--ytb-accent)!important;color:var(--ytb-on-accent)!important;border:1px solid var(--ytb-accent);border-radius:10px}',
	'.ytb-shell .ytb-quiet,.ytb-shell .ytb-theme-toggle{background:var(--ytb-soft)!important;color:var(--ytb-ink)!important;border:1px solid var(--ytb-line);border-radius:10px}',
	'.ytb-home-extra>.ytb-quiet{margin:4px 8px 4px 0}',
	'.ytb-home-body .ytb-status-time,.ytb-secondary-actions a{color:var(--ytb-muted-ink)}',
	'.ytb-notice{background:var(--ytb-notice);color:var(--ytb-notice-ink);border-radius:9px;padding:8px 12px}',
	'.ytb-home-progress{display:block;width:100%;height:12px;margin:6px 0 12px;accent-color:var(--ytb-accent)}',
	'[data-ytb-theme=dark] .ytb-shell .ytb-ok{background:#20423b;color:#a3e9cf}[data-ytb-theme=dark] .ytb-shell .ytb-unk{background:#29394f;color:#d0dcf0}',
	'[data-ytb-theme=dark] .ytb-shell .ytb-weak{background:#48391f;color:#ffdb9c}[data-ytb-theme=dark] .ytb-shell .ytb-bad{background:#4a252a;color:#ffc4c4}',
	'.ytb-shell h2,.ytb-shell h3,.ytb-shell h4{color:inherit;line-height:1.25}',
	'.ytb-shell h3{font-size:1.2rem;margin:0 0 6px}',
	'.ytb-shell p{margin:0 0 10px}',
	'.ytb-shell .ytb-muted{opacity:1;color:var(--ytb-muted-ink)}',
	'.ytb-shell .ytb-red,.ytb-shell .ytb-yellow,.ytb-shell .ytb-blue,.ytb-shell .ytb-grey,.ytb-shell .ytb-green{background:var(--ytb-surface);border-color:var(--ytb-line);color:inherit}',
	'.ytb-shell .table .th,.ytb-shell .table .td{color:inherit;border-color:var(--ytb-line)}',
	'.ytb-shell .table .th,.ytb-shell .table .table-titles{background:var(--ytb-surface);color:inherit}',
	'.ytb-shell summary{cursor:pointer;padding:8px 0;font-weight:650}',
	'.ytb-shell .btn:focus-visible,.ytb-shell select:focus-visible,.ytb-shell summary:focus-visible,.ytb-shell a:focus-visible{outline:2px solid currentColor;outline-offset:3px}',
	'.ytb-panel,.ytb-shell .ytb-action-card,.ytb-shell .ytb-details{box-sizing:border-box;min-width:0;border:1px solid var(--ytb-line);background:var(--ytb-surface);border-radius:12px;padding:18px 20px;color:inherit;margin:0 0 14px}',
	'.ytb-ready{border-inline-start:4px solid #399366}.ytb-ready .ytb-go{background:#1b643f!important;color:#fff!important;border-color:#1b643f!important}',
	'.ytb-home-head{display:flex;align-items:center;justify-content:space-between;gap:8px;margin:0 0 12px}',
	'.ytb-home-head h2{margin:0;font-size:clamp(22px,4vw,32px);letter-spacing:-.03em}',
	'@media(max-width:600px){.ytb-shell.ytb-home{padding:8px}.ytb-home-head{align-items:center!important;flex-wrap:nowrap!important;gap:6px}.ytb-home-head h2{font-size:clamp(17px,5vw,21px)}.ytb-home .ytb-theme-toggle{min-height:44px;padding:4px 7px;font-size:12px;flex:none}.ytb-home-hero{padding:12px 14px}.ytb-home-hero h3{font-size:21px}.ytb-home-body{padding:10px 14px}.ytb-home-actions{display:grid;grid-template-columns:minmax(0,1fr)}.ytb-home-actions .btn{width:100%;white-space:normal}.ytb-home-extra>.ytb-quiet{width:100%;margin:4px 0}}',
	'.ytb-status-heading{display:flex;gap:10px;align-items:center;margin-bottom:8px}',
	'.ytb-status-heading h3{font-size:clamp(19px,3vw,25px);margin:0}',
	'.ytb-next,.ytb-statuscard>.ytb-action-card{border-top:1px solid var(--ytb-line);margin-top:16px;padding-top:14px}',
	'.ytb-statuscard>.ytb-action-card{border-width:1px 0 0;border-radius:0;padding:14px 0 0;margin-bottom:0;background:transparent}',
	'.ytb-next .ytb-kicker{margin-bottom:5px}',
	'.ytb-status-icon{display:grid;place-items:center;flex:0 0 32px;height:32px;border-radius:8px;font-size:19px;font-weight:700;line-height:1}',
	'.ytb-status-score{display:flex;flex-wrap:wrap;gap:12px 28px;margin:14px 0 10px;padding-top:12px;border-top:1px solid var(--ytb-line)}',
	'.ytb-status-score>div{display:flex;align-items:baseline;gap:8px}',
	'.ytb-status-score dt{font-size:.9em;font-weight:400}',
	'.ytb-status-score dd{font-size:1.25em;font-weight:700;margin:0;font-variant-numeric:tabular-nums}',
	'.ytb-shell .ytb-status-time{margin:0;font-size:.85em}',
	'.ytb-manual-action{margin-top:10px}',
	'.ytb-measurements{border-top:1px solid var(--ytb-line);margin-top:14px}',
	'.ytb-measurements .ytb-status-score{margin:0 0 10px;padding-top:0;border:0}',
	'.ytb-guide ol{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px 24px;margin:12px 0;padding-inline-start:1.4em;list-style:decimal}',
	'.ytb-guide li::marker{font-weight:700}',
	'.ytb-guide li p,.ytb-shell .ytb-guide-note{margin:0}',
	'.ytb-shell .ytb-guide-note{padding-top:10px;border-top:1px solid var(--ytb-line)}',
	'.ytb-action-card .ytb-kicker{margin-bottom:5px}',
	'.ytb-primary{font-weight:700;padding:8px 14px}',
	'.ytb-device-list{margin-top:9px}',
	'.ytb-device-row{display:grid;grid-template-columns:minmax(0,1fr) minmax(7.5rem,auto);align-items:center;gap:10px;padding:7px 0;border-top:1px solid var(--ytb-line)}',
	'.ytb-device-row label{font-weight:600}',
	'.ytb-device-row select{box-sizing:border-box;width:100%;min-width:0;min-height:38px;margin:0}',
	'.ytb-secondary-actions{display:flex;flex-wrap:wrap;gap:10px 16px;align-items:center;margin:16px 0}',
	'.ytb-pair{grid-template-columns:minmax(0,1fr) minmax(0,1fr)}',
	'.ytb-compare-pair{margin:14px 0}',
	'.ytb-compare-strategy{padding:12px 14px;border:1px solid var(--ytb-line);border-radius:8px}',
	'.ytb-compare-strategy>strong{display:block;margin-bottom:4px;font-size:1.05em}',
	'.ytb-compare-strategy p:last-child{margin:0}',
	'.ytb-details>summary{font-size:1.05em}',
	'.ytb-details-body{padding-top:10px}',
	'@media(max-width:760px){.ytb-pair,.ytb-guide ol{grid-template-columns:minmax(0,1fr)}.ytb-device-row select,.ytb-home .btn{min-height:44px}.ytb-panel,.ytb-shell .ytb-action-card,.ytb-shell .ytb-details{padding:14px}.ytb-home-head{align-items:flex-start;flex-wrap:wrap}}'
].join('\n');

var THEME_KEY = 'ytbest.luci.theme';

function injectCSS() {
	if (document.getElementById('ytb-css')) return;
	var saved;
	try { saved = localStorage.getItem(THEME_KEY); } catch (e) {}
	var color = getComputedStyle(document.body).color.match(/^rgba?\((\d+),\s*(\d+),\s*(\d+)/);
	var dark = color ? (+color[1] * 0.2126 + +color[2] * 0.7152 + +color[3] * 0.0722 > 160) :
		window.matchMedia('(prefers-color-scheme: dark)').matches;
	document.documentElement.dataset.ytbTheme = ['light', 'dark'].indexOf(saved) >= 0 ? saved : dark ? 'dark' : 'light';
	document.head.appendChild(E('style', { id: 'ytb-css' }, CSS));
}

function themeButton() {
	var root = document.documentElement;
	var label = function() { return root.dataset.ytbTheme === 'dark' ? _('Светлая тема') : _('Тёмная тема'); };
	return E('button', { type: 'button', 'class': 'btn ytb-theme-toggle', click: function(ev) {
		var theme = root.dataset.ytbTheme === 'dark' ? 'light' : 'dark';
		root.dataset.ytbTheme = theme;
		try { localStorage.setItem(THEME_KEY, theme); } catch (e) {}
		ev.currentTarget.textContent = label();
	} }, label());
}

function read(name) {
	var p = name.charAt(0) == '/' ? name : D + name;
	return L.resolveDefault(fs.read(p), '').then(function(s) { return s || ''; });
}

function lines(s) {
	return (s || '').split('\n').filter(function(l) { return l.length && l.charAt(0) != '#'; });
}

function pad2(n) { return (n < 10 ? '0' : '') + n; }
function hm(epoch) {
	if (!epoch) return '';
	var d = new Date(epoch * 1000);
	return pad2(d.getHours()) + ':' + pad2(d.getMinutes());
}
function dmhm(epoch) {
	if (!epoch) return '—';
	var d = new Date(epoch * 1000);
	return pad2(d.getDate()) + '.' + pad2(d.getMonth() + 1) + ' ' + hm(epoch);
}

/* check.last / check.base / apply.pre: строка 1 — «дата время site=N nodes=N [v=… fmt=2]», дальше хост<TAB>%<TAB>ok<TAB>n[<TAB>обрывов] */
function parseCheck(s) {
	var r = { when: '', site: -1, nodes: -1, verdict: '', hosts: [], map: {} };
	var ls = (s || '').split('\n');
	if (!ls[0]) return r;
	var h = ls[0].split(' ');
	r.when = (h[0] || '') + ' ' + (h[1] || '');
	h.forEach(function(kv) {
		var m = kv.match(/^(site|nodes|v)=(.*)$/);
		if (m) r[m[1] == 'v' ? 'verdict' : m[1]] = (m[1] == 'v') ? m[2] : +m[2];
	});
	ls.slice(1).forEach(function(l) {
		var f = l.split('\t');
		if (f.length < 4 || !f[0]) return;
		var e = { host: f[0], pct: +f[1], ok: +f[2], n: +f[3], cut: +(f[4] || 0) };
		r.hosts.push(e); r.map[e.host] = e;
	});
	return r;
}

function snOf(h) { return h.replace(/^rr?\d+---/, ''); }
function isGv(h) { return /googlevideo\.com$/.test(h); }
function shortHost(h) { return h.replace(/\.googlevideo\.com$/, ''); }

function baseFor(base, host) {
	if (base.map[host]) return base.map[host];
	if (isGv(host)) for (var i = 0; i < base.hosts.length; i++)
		if (isGv(base.hosts[i].host) && snOf(base.hosts[i].host) == snOf(host)) return base.hosts[i];
	return null;
}

var VERDICT = {
	ok: [ 'ytb-ok', _('стратегия жива') ], weak: [ 'ytb-weak', _('слабее эталона') ], bad: [ 'ytb-bad', _('похоже на новую блокировку') ],
	cut: [ 'ytb-bad', _('обрыв потока') ], site: [ 'ytb-bad', _('сайт не открывается') ], changed: [ 'ytb-weak', _('узлы сменились') ],
	incomplete: [ 'ytb-weak', _('замер неполный') ], nodata: [ 'ytb-unk', _('нет данных') ]
};
function pill(cls, text) { return E('span', { 'class': 'ytb-pill ' + cls }, text); }
function verdictPill(v) { var x = VERDICT[v]; return x ? pill(x[0], x[1]) : pill('ytb-unk', v || _('нет итога')); }

/* вердикт строки таблицы проверки — те же пороги, что в ytbest (cmp_hosts) */
function rowVerdict(e, b, weak) {
	if (!isGv(e.host) && e.cut > 0 && e.cut * 100 >= e.n * 30) return pill('ytb-bad', _('обрыв'));
	if (!b) return pill('ytb-unk', _('нет эталона'));
	var d = b.pct - e.pct;
	if (d >= 50 || (b.pct >= 30 && e.pct * 4 <= b.pct)) return pill('ytb-bad', _('плохо'));
	if (d >= (weak || 30) || (b.pct >= 15 && e.pct == 0)) return pill('ytb-weak', _('хуже'));
	return pill('ytb-ok', _('ок'));
}

function checkTable(cur, base, weak) {
	if (!cur.hosts.length) return E('p', { 'class': 'ytb-muted' }, _('Проверок ещё не было.'));
	var rows = cur.hosts.map(function(e) {
		var b = baseFor(base, e.host);
		var stream = isGv(e.host) ? pill('ytb-unk', _('? не проверен'))
			: (e.cut > 0 ? pill('ytb-bad', _('обрыв %d из %d').format(e.cut, e.n)) : _('полный'));
		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td ytb-mono' }, shortHost(e.host)),
			E('td', { 'class': 'td' }, e.ok + '/' + e.n),
			E('td', { 'class': 'td' }, b ? b.pct + ' %' : '—'),
			E('td', { 'class': 'td' }, stream),
			E('td', { 'class': 'td' }, rowVerdict(e, b, weak))
		]);
	});
	return E('div', { 'class': 'ytb-scroll' }, E('table', { 'class': 'table' }, [
		E('tr', { 'class': 'tr table-titles' }, [ _('Хост'), _('Успех'), _('Эталон'), _('Поток'), _('Вердикт') ].map(function(t) { return E('th', { 'class': 'th' }, t); }))
	].concat(rows)));
}

/* --------------------------------------------------------------- действия */
function notify(res, okText) {
	var ok = res && (res.ok === true || res.ok === 1 || res.ok === '1');
	ui.addNotification(null, E('p', {}, (res && res.msg) ? res.msg : (okText || '')), ok ? 'info' : 'warning');
	return ok;
}
function fail(err) { ui.addNotification(null, E('p', {}, _('Ошибка вызова: %s').format(err && err.message ? err.message : err)), 'danger'); }

var Common = baseclass.extend({
	D: D, T: T,
	read: read, lines: lines, parseCheck: parseCheck, checkTable: checkTable, verdictPill: verdictPill, pill: pill,
	hm: hm, dmhm: dmhm, shortHost: shortHost, isGv: isGv, snOf: snOf, baseFor: baseFor,
	callStatus: callStatus, callBackups: callBackups, callCurrent: callCurrent, callPartial: callPartial,
	callIphone: callIphone, callCheck: callCheck, callFix: callFix, callBlocktest: callBlocktest, callApply: callApply, callUndo: callUndo,
	callNodes: callNodes, callStop: callStop, callRecover: callRecover, callSettings: callSettings, callCleanup: callCleanup, callFirst: callFirst, callHelperClean: callHelperClean,
	notify: notify, fail: fail,

	css: injectCSS, themeButton: themeButton,

	busy: function(st) { return !!(st && (st.running || st.busy_other || st.first_running)); },

	/* первый запуск: подтверждение и старт */
	startFirst: function(view) {
		var self = this;
		return self.confirm(_('Первый запуск'), _('Настройка займёт около 40 минут. Сначала роутер проверит доступ к YouTube, затем попросит включить видео на компьютере или телефоне, чтобы найти видеосерверы. Во время большей части работы YouTube и Discord дома будут недоступны. Остановить можно в любой момент.'), _('Начать настройку'), 'cbi-button-action', function() { self.act(callFirst(), view); });
	},

	/* запуск действия: rpc -> уведомление -> обновить страницу */
	act: function(p, view, quietStart) {
		return p.then(function(res) {
			if (!quietStart || !res || [true, 1, '1'].indexOf(res.ok) < 0) notify(res);
			if (view && view.ytbRefresh) return view.ytbRefresh();
		}).catch(fail);
	},

	confirm: function(title, text, label, cls, fn) {
		ui.showModal(title, [
			E('p', {}, text),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', click: ui.hideModal }, _('Отмена')), ' ',
				E('button', { 'class': 'btn ' + (cls || 'cbi-button-action'), click: function() { ui.hideModal(); fn(); } }, label)
			])
		]);
	},

	/* плашки над содержимым на всех вкладках */
	banners: function(st, view) {
		var self = this, out = [];
		if (!st || st.state === undefined) return E('div', {}, E('div', { 'class': 'ytb-banner ytb-red' }, _('ytbest не отвечает (status). Проверьте установку: ytbest selftest')));
		if (st.zapret_stopped_by_ytbest) {
			var until = st.until ? _(' до ~%s').format(hm(st.until)) : '';
			out.push(E('div', { 'class': 'ytb-banner ytb-red' }, [
				E('div', {}, [
					E('div', { 'class': 'ytb-title' }, _('Zapret2 выключен ytbest\'ом%s. YouTube в доме сейчас не работает.').format(until)),
					E('div', {}, _('Не включайте Zapret2 вручную в Zapret Manager — это испортит подбор.'))
				]),
				E('button', { 'class': 'btn cbi-button-negative', click: ui.createHandlerFn(view, function() {
					return self.act(callStop(), view);
				}) }, _('Остановить и вернуть Zapret2'))
			]));
		}
		if (st.partial) {
			var btns = [ E('button', { 'class': 'btn', click: ui.createHandlerFn(view, function() {
				return callPartial().then(function(t) { ui.showModal(_('Частичный отчёт'), [ E('div', { 'class': 'ytb-pre' }, t),
					E('div', { 'class': 'right' }, E('button', { 'class': 'btn', click: ui.hideModal }, _('Закрыть'))) ]); }).catch(fail);
			}) }, _('Показать частичный отчёт')) ];
			if (!st.zapret_running) btns.push(E('button', { 'class': 'btn cbi-button-negative', click: ui.createHandlerFn(view, function() {
				return self.act(callRecover(1), view);
			}) }, _('Вернуть Zapret2')));
			out.push(E('div', { 'class': 'ytb-banner ytb-yellow' }, [
				E('div', {}, [
					E('div', { 'class': 'ytb-title' }, _('Подбор %s оборвался.').format(st.partial_when || '')),
					E('div', {}, (st.zapret_running ? _('Zapret2 уже запущен.') : _('Zapret2 НЕ запущен.')) + ' ' +
						_('Проверенное сохранено (логов: %d).').format(st.partial_logs || 0))
				]),
				E('div', { 'class': 'ytb-btns' }, btns)
			]));
		}
		if (st.running && (st.phase == 'sniff' || st.kind == 'nodes')) {
			var left = Math.max(0, (st.started || st.now) + (st.sniff_sec || 120) - st.now);
			out.push(E('div', { 'class': 'ytb-banner ytb-yellow' }, [
				E('div', {}, [
					E('div', { 'class': 'ytb-kicker' }, _('Поиск узлов видео')),
					E('div', { 'class': 'ytb-title' }, left > 0 ? _('Включите видео YouTube на ПК или айфоне прямо сейчас — осталось %d:%02d').format(Math.floor(left / 60), left % 60)
						: _('Время вышло — видео можно выключить. Дальше всё идёт само.')),
					E('div', {}, _('Разные ролики, можно 4K и шортсы. Даже если видео не грузится — попытки соединений тоже видно.'))
				])
			]));
		}
		if (st.first_running) {
			var ask = st.first_step == 2 && /ВКЛЮЧИТЕ/.test(st.first_msg || '');
			out.push(E('div', { 'class': 'ytb-banner ' + (ask ? 'ytb-yellow' : 'ytb-blue') }, [
				E('div', {}, [ E('div', { 'class': 'ytb-kicker' }, _('Первый запуск')), E('div', { 'class': 'ytb-title' }, st.first_msg || '') ]),
				E('button', { 'class': 'btn cbi-button-negative', click: ui.createHandlerFn(view, function() { return self.act(callStop(), view); }) }, _('Остановить'))
			]));
		} else if (st.first_step == 9 && st.first_result != 'ok' && st.now - st.first_epoch < 86400) {
			out.push(E('div', { 'class': 'ytb-banner ytb-yellow' }, [
				E('div', {}, [ E('div', { 'class': 'ytb-kicker' }, _('Первый запуск')), E('div', { 'class': 'ytb-title' }, st.first_msg || '') ]),
				E('button', { 'class': 'btn', disabled: self.busy(st) ? '' : null, click: ui.createHandlerFn(view, function() { return self.startFirst(view); }) }, _('Запустить заново'))
			]));
		}
		if (st.busy_other) {
			var who = { bcw: 'bcw (blockcheckw)', tspu: 'TSPU test', blockcheck: 'blockcheck2' }[st.busy_other] || st.busy_other;
			out.push(E('div', { 'class': 'ytb-banner ytb-grey' }, _('Сейчас работает %s — запуск проверок и подбора недоступен.').format(who)));
		}
		if (!st.zapret_running && !st.zapret_stopped_by_ytbest && !st.partial && !st.running)
			out.push(E('div', { 'class': 'ytb-banner ytb-grey' }, [
				E('div', {}, _('Zapret2 сейчас не работает (выключен не ytbest\'ом). Проверка невозможна.')),
				E('button', { 'class': 'btn', click: ui.createHandlerFn(view, function() { return self.act(callRecover(1), view); }) }, _('Запустить Zapret2'))
			]));
		return E('div', {}, out);
	},

	/* навигация по вкладкам на узком экране (вкладки LuCI там тесные) */
	mobileNav: function(cur) {
		var tabs = [ [ 'overview', _('Главная') ], [ 'details', _('Подробности') ], [ 'settings', _('Настройки') ] ];
		return E('select', { 'class': 'cbi-input-select ytb-mnav', 'aria-label': _('Разделы ytbest'), change: function(ev) { location.href = L.url('admin/services/ytbest', ev.target.value); } },
			tabs.map(function(t) { return E('option', { value: t[0], selected: t[0] == cur ? '' : null }, t[1]); }));
	},

	/* Единственный следующий шаг. Пригодность варианта определяет сервер. */
	nextStep: function(st, currentCheck) {
		if (!st || st.running || st.first_running || st.state === undefined) return null;
		var checked = st.last_check_epoch || 0, applied = st.apply_epoch || 0;
		var block = st.block_epoch || 0, report = st.report_epoch || 0, compared = st.blocktest_epoch || 0;
		var verdict = currentCheck !== false && checked >= applied ? st.last_check_verdict : '';
		var pending = block > applied && block >= checked && block >= report;
		var check = { kind: 'check', title: _('Проверка текущей стратегии'), text: _('Около минуты. Роутер ничего не меняет.'), label: _('Проверить текущую стратегию') };

		if (st.iphone_candidate) {
			if (st.apply_allowed)
				return { kind: 'apply', title: _('Вариант для iPhone можно применить'), text: _('Замер роутера прошёл без ухудшения. После применения проверьте видео на iPhone.'), label: _('Применить стратегию для iPhone') };
			if (compared >= block && [ 'same', 'worse' ].indexOf(st.blocktest_verdict) >= 0)
				return { kind: 'blocktest', title: _('Вариант для iPhone пока не готов к применению'), text: _('Текущая стратегия осталась в работе. Можно повторить сравнение.'), label: _('Повторить сравнение') };
			return { kind: 'blocktest', title: _('Вариант для iPhone готов к сравнению'), text: _('Роутер сравнит варианты примерно за 4 минуты. В это время YouTube и Discord могут быть недоступны.'), label: _('Сравнить стратегии') };
		}
		if (pending) {
			if (st.apply_allowed && st.blocktest_verdict === 'better' && compared >= block)
				return { kind: 'apply', title: _('Новая стратегия показала результат лучше'), text: _('После применения отдельно проверьте видео на своих устройствах.'), label: _('Применить новую стратегию') };
			if (compared >= block && [ 'same', 'worse' ].indexOf(st.blocktest_verdict) >= 0)
				return { kind: 'check', title: _('Новый вариант не дал улучшения'), text: _('Текущая стратегия осталась в работе.'), label: _('Проверить текущую стратегию') };
			if (compared >= block && st.blocktest_verdict === 'better')
				return { kind: 'blocktest', title: _('Нужно подтвердить результат заново'), text: _('Подтверждение больше не действует. Повторите сравнение перед применением.'), label: _('Повторить сравнение') };
			return { kind: 'blocktest', title: _('Новая стратегия найдена'), text: _('Сравнение займёт около 4 минут. В это время YouTube и Discord могут быть недоступны.'), label: _('Сравнить с текущей стратегией') };
		}
		if (report && report >= checked && report > applied && st.kind === 'fix' && st.state === 'done')
			return { kind: 'check', title: _('Поиск не предложил новую стратегию'), text: _('Текущая стратегия осталась в работе.'), label: _('Проверить текущую стратегию') };
		if ([ 'bad', 'cut', 'site' ].indexOf(verdict) >= 0)
			return { kind: 'fix', title: _('Проверка выявила проблему'), text: _('Подбор займёт около 20–25 минут. На время остановки Zapret2 YouTube и Discord могут стать недоступны.'), label: _('Подобрать новую стратегию') };
		if (verdict === 'changed')
			return { kind: 'check', title: _('Видеосерверы изменились'), text: _('Данных для сравнения недостаточно: обновите список видеосерверов ниже и повторите проверку.'), label: _('Проверить текущую стратегию') };
		if (verdict === 'weak' || verdict === 'incomplete' || verdict === 'nodata')
			return { kind: 'check', title: _('Проверьте ещё раз'), text: verdict === 'weak' ? _('Небольшое ухудшение может быть случайным. Повторите замер примерно через 10 минут.') : _('Данных пока недостаточно для решения о замене стратегии.'), label: _('Проверить текущую стратегию') };
		if (verdict === 'ok')
			return { kind: 'check', title: st.has_base ? _('Поиск новой стратегии не нужен') : _('Проверка прошла'), text: st.has_base ? _('Если видео работает, оставьте текущую стратегию. Если тормозит на устройстве, запустите подбор кнопкой ниже.') : _('Роутер получил ответ. Сравнивать с прошлым пока не с чем.'), label: _('Проверить текущую стратегию') };
		return check;
	},

	runStep: function(step, view) {
		var self = this;
		switch (step.kind) {
		case 'first': return self.startFirst(view);
		case 'check_save': return self.act(callCheck(20, 1), view, true);
		case 'check': return self.act(callCheck(20, 0), view, true);
		case 'nodes': return self.confirm(_('Найти видеосерверы'), _('Сразу после запуска включите видео на компьютере или телефоне в сети роутера. Когда сбор завершится, повторите проверку.'), _('Начать сбор'), 'cbi-button-action', function() { self.act(callNodes(), view); });
		case 'fix': return self.confirm(_('Подобрать новую стратегию'), _('Подбор займёт около 20–25 минут. YouTube и Discord могут стать недоступны. Сразу после запуска включите видео на компьютере или телефоне в сети роутера, чтобы он нашёл видеосерверы.'), _('Начать подбор'), 'cbi-button-action', function() { self.act(callFix(1, 0), view, true); });
		case 'blocktest': return self.confirm(_('Сравнить стратегии'), _('Роутер сравнит новую и текущую стратегии за 4 минуты. На это время YouTube и Discord могут стать недоступны.'), _('Начать сравнение'), 'cbi-button-action', function() { self.act(callBlocktest('last'), view, true); });
		case 'apply': return self.confirm(_('Применить новую стратегию'), _('Роутер включит новую секцию с датой и временем. Прежняя стратегия останется в списке выключенной. Если после проверки станет заметно хуже, роутер вернёт прежние настройки.'), _('Применить стратегию'), 'cbi-button-action', function() { self.act(callApply('last'), view, true); });
		}
	},

	nextStepBanner: function(st, view) {
		var self = this, step = this.nextStep(st);
		if (!step) return E('div');
		var hidden = false;
		try { hidden = localStorage.getItem('ytbest.hideStep') == step.kind; } catch (e) {}
		var body = E('div', { style: hidden ? 'display:none' : '' }, [
			E('div', { 'class': 'ytb-title' }, step.title), E('div', { 'class': 'ytb-muted' }, step.text) ]);
		var btn = E('button', { 'class': 'btn cbi-button-action', disabled: (self.busy(st) && step.kind != 'goto_block') ? '' : null,
			click: ui.createHandlerFn(view, function() { return self.runStep(step, view); }) }, step.label);
		var tog = E('button', { 'class': 'btn', title: _('Свернуть / развернуть'), click: function() {
			hidden = !hidden; body.style.display = hidden ? 'none' : '';
			try { if (hidden) localStorage.setItem('ytbest.hideStep', step.kind); else localStorage.removeItem('ytbest.hideStep'); } catch (e) {}
		} }, '⌃');
		return E('div', { 'class': 'ytb-banner ytb-blue' }, [
			E('div', {}, [ E('div', { 'class': 'ytb-kicker' }, _('Следующий шаг')), body ]),
			E('div', { 'class': 'ytb-btns' }, [ btn, tog ])
		]);
	},

	checkTiming: function(st) {
		if (!(st.est_sec > 0 && st.started > 0 && st.now > 0))
			return _('Проверка запущена. Время окончания уточняется.');
		var elapsed = Math.max(0, st.now - st.started);
		if (elapsed >= st.est_sec)
			return _('Прошло %d с · проверка ещё идёт.').format(elapsed);
		return _('Около %d с всего · прошло %d с · осталось примерно %d с.').format(st.est_sec, elapsed, st.est_sec - elapsed);
	},

	/* прогресс задачи + сворачиваемый журнал (run.log перечитывается целиком, показываем хвост) */
	progress: function(st, log, view) {
		var self = this;
		if (!st || !(st.running || st.state == 'running' || st.state == 'starting' || st.state == 'analyzing')) return E('div');
		var kindText = { fix: _('Подбор'), start: _('Подбор'), blocktest: _('Сравниваем стратегии'), check: _('Проверка'), apply: _('Применяем новую стратегию'), undo: _('Откат'), nodes: _('Поиск узлов') }[st.kind] || _('Задача');
		var pct = st.total > 0 ? st.percent : null;
		var info = st.total > 0 ? _('%d %% (%d из ~%d проверок), сейчас: %s %s').format(st.percent, st.cnt, st.total, st.phase_text, self.shortHost(st.node || ''))
			: _('сейчас: %s').format(st.phase_text || st.kind);
		var tail = (log || '').split('\n').slice(-40).join('\n');
		var open = !!(view && view.ytbLogOpen);
		var det = E('details', { open: open ? '' : null, toggle: function(ev) { if (view) view.ytbLogOpen = ev.target.open; } }, [
			E('summary', {}, _('Журнал (последние 40 строк)')), E('div', { 'class': 'ytb-pre' }, tail) ]);
		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, kindText + (st.state == 'analyzing' ? _(' — подсчёт результатов') : '')),
			E('div', {}, info),
			pct !== null ? E('div', { 'class': 'ytb-progress' }, E('div', { style: 'width:' + pct + '%' })) : E('div', { 'class': 'ytb-progress' }, E('div', { style: 'width:5%' })),
			E('div', { 'class': 'ytb-muted' }, st.kind === 'check' ? self.checkTiming(st) :
				_('Прошло %d мин из ~%d%s.').format(st.elapsed_min, st.est_min, st.until ? _(', закончится ~%s').format(hm(st.until)) : '')),
			E('div', { 'class': 'ytb-btns', style: 'margin:8px 0' }, [
				!st.zapret_stopped_by_ytbest && [ 'fix', 'start', 'blocktest', 'nodes' ].indexOf(st.kind) >= 0 ? E('button', { 'class': 'btn cbi-button-negative', click: ui.createHandlerFn(view, function() {
					return self.act(callStop(), view);
				}) }, _('Остановить и вернуть Zapret2')) : st.zapret_stopped_by_ytbest ? '' :
					E('span', { 'class': 'ytb-muted' }, _('Дождитесь окончания задачи.'))
			]),
			det
		]);
	},

	/* итог фоновой задачи (check/apply/undo/nodes): хвост run.log */
	applyOutcome: function(st, log, view) {
		if (st.iphone_candidate || st.apply_conflict || st.kind !== 'apply' || st.running || ['done', 'failed', 'stopped'].indexOf(st.state) < 0) return '';
		var lines = (log || '').split('\n').filter(function(line) { return line.trim().length; });
		var failed = st.state !== 'done' || st.rc !== 0;
		var same = lines.some(function(line) { return line.indexOf('Эта стратегия уже используется') >= 0; });
		var title = failed ? _('Применение не завершилось') : same ? _('Эта стратегия уже используется') : _('Стратегия включена');
		var self = this;
		return E('section', { 'class': 'ytb-panel', role: 'status' }, [
			E('h3', {}, title),
			E('p', {}, failed ? _('Откройте отчёт, чтобы узнать причину и что произошло с настройками.') :
				same ? _('Настройки остались прежними.') : st.apply_section ?
					_('%s. Проверьте видео на iPhone.').format(st.apply_section) : _('Проверьте видео на iPhone.')),
			!failed && !same && st.apply_previous ? E('p', {}, _('Прежние стратегии сохранены и выключены: %s.').format(st.apply_previous)) : '',
			failed && lines.length ? E('details', { 'data-ytb-disclosure': 'apply-outcome', open: '' }, [
				E('summary', {}, _('Отчёт о применении')),
				E('div', { 'class': 'ytb-pre' }, lines.slice(-12).join('\n'))
			]) : '',
			view && st.apply_epoch && !failed && !same && !self.busy(st) ? E('button', {
				'class': 'btn', click: ui.createHandlerFn(view, function() {
					return self.confirm(_('Вернуть прежние настройки'), _('Будет восстановлена копия настроек до последнего применения. Текущая конфигурация тоже сохранится.'), _('Вернуть'), 'cbi-button-negative', function() {
						self.act(callUndo('', st.apply_conflict ? 1 : 0), view, true);
					});
				})
			}, _('Вернуть прежние настройки')) : ''
		]);
	},

	lastJob: function(st, log) {
		if (!st || st.running || [ 'done', 'failed' ].indexOf(st.state) < 0 || [ 'check', 'apply', 'undo', 'nodes', 'fix', 'blocktest' ].indexOf(st.kind) < 0) return E('div');
		var name = { check: _('проверка'), apply: _('вставка блока'), undo: _('откат'), nodes: _('поиск узлов'), fix: _('подбор'), blocktest: _('проверка блока') }[st.kind];
		var tail = (log || '').split('\n').filter(function(l) { return l.trim().length; }).slice(-12).join('\n');
		return E('details', { 'class': 'cbi-section', 'data-ytb-disclosure': 'last-job' }, [
			E('summary', {}, (st.state == 'failed' ? _('Не запустилось: %s') : _('Последняя задача: %s')).format(name) + (st.rc > 0 ? _(' (код %d)').format(st.rc) : '')),
			E('div', { 'class': 'ytb-pre' }, tail)
		]);
	},

	header: function(st) {
		var bits = [ 'ytbest ' + (st.version || '?') ];
		bits.push(st.watchdog ? _('сторож включён') : _('сторож выключен'));
		bits.push(st.schedule ? _('плановая проверка: вкл.') : _('плановая проверка: выкл.'));
		if (st.free_kb >= 0) bits.push(_('флеш свободно %d МБ').format(Math.round(st.free_kb / 1024)));
		return E('p', { 'class': 'ytb-muted' }, bits.join(' · '));
	},

	/*
	 * Подключение страницы: view.ytbFetch() -> Promise<data>, view.ytbDraw(data) -> Node.
	 * Опрос status раз в 3 с; если что-то поменялось или идёт задача — перечитать и перерисовать.
	 */
	mount: function(view, data) {
		var self = this, box = E('div', {}, view.ytbDraw(data));
		var sig = function(st) { var c = Object.assign({}, st || {}); delete c.now; delete c.elapsed_min; delete c.free_kb; delete c.mem_avail_kb; return JSON.stringify(c); };
		var last = sig(data.st);
		view.ytbRefresh = function() {
			return view.ytbFetch().then(function(d) {
				/* раскрытые «Подробно/Полный отчёт» и прокрутка в них переживают перерисовку */
				var open = {}, scr = [];
				var disclosureKey = function(x, i) { return x.getAttribute('data-ytb-disclosure') || ':' + i; };
				box.querySelectorAll('details').forEach(function(x, i) { open[disclosureKey(x, i)] = x.open; });
				box.querySelectorAll('.ytb-pre').forEach(function(x, i) { scr[i] = x.scrollTop; });
				last = sig(d.st); dom.content(box, view.ytbDraw(d));
				box.querySelectorAll('details').forEach(function(x, i) {
					var key = disclosureKey(x, i);
					if (Object.prototype.hasOwnProperty.call(open, key)) x.open = open[key];
				});
				box.querySelectorAll('.ytb-pre').forEach(function(x, i) { if (scr[i]) x.scrollTop = scr[i]; });
			});
		};
		poll.add(function() {
			if (document.visibilityState === 'hidden' || view.ytbPause) return Promise.resolve();
			/* человек выделяет текст на странице — не перерисовывать, иначе выделение пропадёт */
			var sel = window.getSelection && window.getSelection();
			if (sel && !sel.isCollapsed && sel.anchorNode && box.contains(sel.anchorNode)) return Promise.resolve();
			return callStatus().then(function(st) {
				if (st && (st.running || sig(st) != last)) return view.ytbRefresh();
			}).catch(function() {});
		}, 3);
		return box;
	},

	/* простое построчное сравнение двух блоков */
	diff: function(oldText, newText) {
		var a = lines(oldText), b = lines(newText);
		var strip = function(l) { return l.replace(/:strategy=\d+$/, ''); };
		var bs = {}, as = {};
		b.forEach(function(l) { bs[strip(l)] = 1; }); a.forEach(function(l) { as[strip(l)] = 1; });
		var mk = function(arr, other, sign, cls) {
			return E('div', { 'class': 'ytb-pre', style: 'max-height:none' }, arr.map(function(l) {
				var ch = !other[strip(l)];
				return E('div', { 'class': ch ? cls : '' }, (ch ? sign + ' ' : '  ') + l.replace(/^--lua-desync=/, ''));
			}));
		};
		return { left: mk(a, bs, '-', 'ytb-diff-del'), right: mk(b, as, '+', 'ytb-diff-add'), same: a.join('\n') == b.join('\n') };
	}
});

return Common;
