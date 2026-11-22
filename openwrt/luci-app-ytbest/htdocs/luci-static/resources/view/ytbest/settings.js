'use strict';
'require view';
'require form';
'require ui';
'require ytbest.common as yc';

/* Настройки: /etc/config/ytbest (uci) + узлы googlevideo (nodes.txt, классы из последнего подбора) */

return view.extend({
	load: function() {
		return Promise.all([
			yc.callStatus().catch(function() { return {}; }),
			yc.read('nodes.txt'), yc.read('nodes.class'), yc.read(yc.T + 'run.log')
		]);
	},

	render: function(r) {
		var st = r[0] || {}, self = this;
		yc.css();

		/* после «Сохранить и применить» — переписать строки cron по новым настройкам */
		if (!this.ytbHooked) {
			this.ytbHooked = true;
			document.addEventListener('uci-applied', function() { yc.callSettings().catch(function() {}); });
		}

		var m = new form.Map('ytbest', _('YouTube (ytbest) — настройки'),
			_('Настройки читаются при каждом запуске ytbest. Конфиг Zapret2 отсюда не меняется — только «Применить» и «Откатить» на вкладке «Блок и откат».'));
		var s = m.section(form.NamedSection, 'main', 'ytbest', _('Основное'));
		var o;
		o = s.option(form.Value, 'hostlist', _('Hostlist YouTube в Zapret2'), _('По нему находится YouTube-секция стратегии.'));
		o.datatype = 'and(minlength(1),maxlength(64))'; o.placeholder = 'list_hosts_youtube'; o.rmempty = false;
		o = s.option(form.Value, 'zapret_section', _('Секция-шаблон'), _('По умолчанию берётся первая включённая стратегия с этим hostlist. Её параметры копируются в новую секцию с датой и временем.'));
		o.datatype = 'uciname'; o.optional = true;
		o = s.option(form.ListValue, 'check_attempts', _('Попыток на адрес при проверке'));
		[ '10', '20', '30', '40' ].forEach(function(v) { o.value(v); }); o.default = '20';
		o = s.option(form.ListValue, 'apply_attempts', _('Попыток при замере до/после применения'));
		[ '8', '12', '16', '20' ].forEach(function(v) { o.value(v); }); o.default = '12';
		o = s.option(form.Value, 'weak_threshold', _('Порог «хуже эталона», пунктов %'), _('Насколько должна упасть доля успехов узла, чтобы проверка сказала «хуже». 10–90.'));
		o.datatype = 'range(10,90)'; o.default = '30';
		o = s.option(form.Value, 'img_url', _('Картинка для проверки обрыва потока'), _('Пусто — встроенная (i.ytimg.com, ~200 КБ). Только https.'));
		o.optional = true; o.validate = function(id, v) { return (!v || /^https:\/\/[A-Za-z0-9._~:\/?=&%+-]+$/.test(v)) ? true : _('Нужна ссылка https:// без пробелов и кавычек'); };
		o = s.option(form.Value, 'sniff_ifaces', _('Интерфейсы для поиска узлов'), _('Через пробел, например «br-lan tailscale0». Отсутствующие пропускаются.'));
		o.validate = function(id, v) { return /^[A-Za-z0-9_.\- ]+$/.test(v || '') ? true : _('Только имена интерфейсов через пробел'); };
		o = s.option(form.Value, 'sniff_seconds', _('Сколько слушать при поиске узлов, с'));
		o.datatype = 'range(30,900)'; o.default = '120';
		o = s.option(form.Flag, 'wide_pool', _('Широкий набор кандидатов'), _('Если основные кандидаты слабые (< 50 %), проверять ещё и приёмы для других провайдеров (TTL, badsum, hostfakesplit…). Подбор дольше. «Первый запуск» берёт его всегда.'));
		o.default = '0'; o.rmempty = false;
		o = s.option(form.Flag, 'watchdog', _('Сторож'), _('Раз в 5 минут (cron): если подбор оборвался аварийно и Zapret2 остался выключен — запустить его.'));
		o.default = '1'; o.rmempty = false;

		var sc = m.section(form.NamedSection, 'check', 'schedule', _('Плановая проверка'),
			_('Проверка при работающем Zapret2 по расписанию: результат — на «Обзоре» (история, цвет). Ничего не меняет и не подбирает сама.'));
		o = sc.option(form.Flag, 'enabled', _('Включить')); o.default = '0'; o.rmempty = false;
		o = sc.option(form.Value, 'cron', _('Когда (cron)'), _('5 полей: минута час день месяц день_недели. По умолчанию «15 4 * * *» — каждый день в 4:15.'));
		o.default = '15 4 * * *';
		o.validate = function(id, v) { return /^[0-9*\/,\-]+( [0-9*\/,\-]+){4}$/.test((v || '').trim()) ? true : _('Нужно 5 полей cron'); };

		/* узлы */
		var cls = {};
		yc.lines(r[2]).forEach(function(l) { var f = l.split('\t'); cls[f[0]] = f; });
		var head = (r[1] || '').split('\n').filter(function(l) { return /^#/.test(l); })[0] || '';
		var nodes = yc.lines(r[1]);
		var clsText = function(c) { return c ? ({ hard: yc.pill('ytb-weak', _('трудный %s/%s').format(c[2], c[3])), soft: yc.pill('ytb-ok', _('мягкий')), open: yc.pill('ytb-ok', _('открыт без обхода')), nodata: yc.pill('ytb-unk', _('нет данных')) }[c[1]] || c[1]) : yc.pill('ytb-unk', _('не проверялся')); };
		var nodeBox = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Узлы googlevideo')),
			E('p', { 'class': 'ytb-muted' }, head ? head.replace(/^#\s*/, '') : _('Список узлов пуст или задан вручную.')),
			nodes.length ? E('div', { 'class': 'ytb-scroll' }, E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [ E('th', { 'class': 'th' }, _('Узел')), E('th', { 'class': 'th' }, _('Класс в последнем подборе')) ])
			].concat(nodes.map(function(n) { return E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td ytb-mono' }, n), E('td', { 'class': 'td' }, clsText(cls[n])) ]); })))) : '',
			E('div', { 'class': 'ytb-btns' }, [
				E('button', { 'class': 'btn cbi-button-action', disabled: yc.busy(st) ? '' : null, click: ui.createHandlerFn(this, function() {
					return yc.callNodes().then(function(res) { yc.notify(res); }).catch(yc.fail);
				}) }, _('Обновить список узлов · ~2 мин')),
				E('span', { 'class': 'ytb-muted' }, _('Во время поиска смотрите YouTube на ПК и айфоне (разные видео, 4K, шортсы). Результат — после перезагрузки страницы.'))
			])
		]);

		var maint = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Обслуживание')),
			E('p', { 'class': 'ytb-muted' }, _('ytbest %s · %s · аварийных восстановлений Zapret2 смотрите в /etc/ytbest/recover.log.').format(st.version || '?', st.pkg ? _('установлен пакетом') : _('ручная установка'))),
			E('p', {}, [ _('Помощник (отпечаток Chrome и поиск узлов): '), {
				disk: _('пакет ytbest-helper на флеше'),
				ram: _('в оперативной памяти (скачан с GitHub, после перезагрузки скачается снова)'),
				none: _('не скачан — скачается в память при первой проверке или подборе')
			}[st.helper] || '?', st.mem_avail_kb ? _(' · свободно памяти %d МБ').format(Math.floor(st.mem_avail_kb / 1024)) : '' ]),
			E('div', { 'class': 'ytb-btns' }, [
				st.helper == 'ram' ? E('button', { 'class': 'btn', disabled: yc.busy(st) ? '' : null, click: ui.createHandlerFn(this, function() {
					return yc.callHelperClean().then(function(res) { yc.notify(res); }).catch(yc.fail);
				}) }, _('Освободить память (удалить помощника из /tmp)')) : '',
				E('button', { 'class': 'btn', click: ui.createHandlerFn(this, function() {
					return yc.confirm(_('Удалить старые файлы 1.3'), _('Удалить скрипт и бинарники ручной установки из /root/ytbest (~8 МБ флеша)? Данные 1.3 уже перенесены в /etc/ytbest; сами данные в /root/ytbest останутся.'), _('Удалить'), 'cbi-button-negative', function() {
						yc.callCleanup().then(function(res) { yc.notify(res); }).catch(yc.fail);
					});
				}) }, _('Удалить старые файлы из /root/ytbest'))
			])
		]);

		return m.render().then(function(node) {
			return E('div', { 'class': 'ytb-shell' }, [ yc.mobileNav('settings'), yc.header(st), yc.banners(st, self), node, nodeBox, maint ]);
		});
	}
});
