'use strict';
'require view';
'require ui';
'require ytbest.common as yc';

/* Сводная страница для технических результатов; действия остаются на дочерних страницах. */
return view.extend({
	load: function() {
		return Promise.all([
			yc.callStatus().catch(function() { return {}; }),
			yc.callCurrent().catch(function() { return {}; }),
			yc.read('check.last'), yc.read('check.base'), yc.read('check.hist'),
			yc.read('last_report.txt'), yc.read('counts.tsv'), yc.read('last_cand.txt'), yc.read('last_block.txt'),
			yc.read('last_blocktest.txt'), yc.read('nodes.txt'), yc.read('nodes.class'),
			yc.read(yc.T + 'run.log'), yc.read(yc.T + 'run.log.1'), yc.read('recover.log'),
			yc.callBackups().catch(function() { return []; })
		]).then(function(r) {
			return { st:r[0]||{}, cur:r[1]||{}, last:r[2], base:r[3], hist:r[4], report:r[5], counts:r[6], cand:r[7], block:r[8], bt:r[9], nodes:r[10], classes:r[11], log:r[12], oldlog:r[13], recover:r[14], backups:r[15]||[] };
		});
	},

	render: function(d) {
		yc.css();
		var st=d.st, last=yc.parseCheck(d.last), base=yc.parseCheck(d.base), self=this;
		var verdict=last.verdict ? yc.verdictPill(last.verdict) : yc.pill('ytb-unk', _('ещё не проверялось'));
		var hist=yc.lines(d.hist).slice(-10).reverse().map(function(l) {
			var f=l.split('\t'); return E('li', {}, (f[1]||'—')+' · '+_('сайт %s%%, видеосерверы %s%%').format(f[2]||'—',f[3]||'—')+' · '+(f[4]||'—'));
		});
		var ladder=yc.lines(d.block).filter(function(l){return /:strategy=\d+$/.test(l);});
		var reportText=d.report||_('Отчёта пока нет. Запустите поиск новых настроек.');
		var reportSummary=reportText.split('\n').filter(function(l){return /ИТОГ|Новый блок|Текущий блок|Трудных адресов нет|blockcheck2/.test(l);}).slice(0,8);
		var nodeRows=yc.lines(d.nodes).map(function(n){
			var c=yc.lines(d.classes).map(function(l){return l.split('\t');}).filter(function(f){return f[0]===n;})[0];
			return E('tr',{ 'class':'tr' },[E('td',{ 'class':'td ytb-mono' },n),E('td',{ 'class':'td' },c?({hard:_('проблемный'),soft:_('обычный'),open:_('открывается без обхода'),nodata:_('нет данных')}[c[1]]||c[1]):_('не проверялся'))]);
		});
		var df=yc.diff(d.cur.block||'',d.block||'');
		var log=[d.oldlog,d.log].filter(Boolean).join('\n').split('\n').filter(Boolean).slice(-120).join('\n');
		var accord=function(title,body,open){return E('details',{ 'class':'cbi-section ytb-details',open:open?'':null},[E('summary',{},title),E('div',{ 'class':'ytb-details-body' },body)]);};
		var links=E('div',{ 'class':'ytb-btns' },[
			E('a',{ 'class':'btn cbi-button-action',href:L.url('admin/services/ytbest/details/search') },_('Открыть поиск настроек')),
			E('a',{ 'class':'btn',href:L.url('admin/services/ytbest/details/block') },_('Проверить вариант и управлять откатом'))
		]);
		return E('div',{ 'class':'ytb-shell' },[
			yc.mobileNav('details'),yc.header(st),
			E('h2',{},_('Подробности')),
			E('p',{ 'class':'ytb-muted' },_('Результаты проверок, история, найденные варианты и журналы. Для ежедневного статуса откройте «Главная».')),
			links,
			accord(_('Последняя автопроверка'),[
				E('p',{},[last.when?_("%s · сайт %s%% · видеосерверы %s%%").format(last.when,last.site,last.nodes):_('Проверок ещё не было.'),' ',verdict]),
				E('p',{ 'class':'ytb-muted' },base.when? _('Сохранённый хороший результат: %s · сайт %s%% · видеосерверы %s%%').format(base.when,base.site,base.nodes):_('Хороший результат ещё не сохранён.')),
				hist.length?E('ol',{},hist):E('p',{ 'class':'ytb-muted' },_('Истории пока нет.')),
				E('p',{ 'class':'ytb-muted' },_('Автопроверка использует профиль Chrome. Она не подтверждает работу на iPhone или телевизоре.'))
			]),
			accord(_('Отчёт поиска настроек'),[
				reportSummary.length?E('ul',{},reportSummary.map(function(l){return E('li',{},l);})):E('p',{ 'class':'ytb-muted' },_('Отчёта пока нет.')),
				ladder.length?E('details',{},[E('summary',{},_('Порядок способов обхода')),E('ol',{},ladder.map(function(l){return E('li',{ 'class':'ytb-mono' },l.replace(/^--lua-desync=/,'').replace(/:strategy=\d+$/,''));}))]):'',
				E('details',{},[E('summary',{},_('Полный отчёт')),E('div',{ 'class':'ytb-pre' },reportText)]),
				E('details',{},[E('summary',{},_('Тепловая таблица')),d.counts?E('pre',{ 'class':'ytb-pre' },d.counts):E('p',{ 'class':'ytb-muted' },_('Таблицы нет.'))]),
				E('p',{},E('a',{href:L.url('admin/services/ytbest/details/search')},_('Открыть управление поиском')))
			]),
			accord(_('Текущий и найденный варианты'),[
				st.apply_allowed?yc.pill('ytb-ok',_('свежая проверка пройдена — вариант можно использовать')):
					(d.block?yc.pill('ytb-weak',_('применение недоступно: нужна свежая проверка')):yc.pill('ytb-unk',_('нового варианта пока нет'))),
				E('p',{ 'class':'ytb-muted' },_('Сейчас: %s · найдено строк: %d').format(d.cur.section||_('не определён'),yc.lines(d.block).length)),
				E('div',{ 'class':'ytb-grid' },[df.left,df.right]),
				d.bt?E('details',{},[E('summary',{},_('Результат последнего сравнения')),E('div',{ 'class':'ytb-pre' },d.bt)]):E('p',{ 'class':'ytb-muted' },_('Сравнение вариантов ещё не запускалось.')),
				E('p',{},E('a',{href:L.url('admin/services/ytbest/details/block')},_('Открыть проверку и откат')))
			]),
			accord(_('Видеосерверы'),[
				nodeRows.length?E('div',{ 'class':'ytb-scroll' },E('table',{ 'class':'table' },[E('tr',{ 'class':'tr table-titles' },[E('th',{ 'class':'th' },_('Адрес')),E('th',{ 'class':'th' },_('Результат последнего поиска'))])].concat(nodeRows))):E('p',{ 'class':'ytb-muted' },_('Список пуст.'))
			]),
			accord(_('Резервные копии'),[
				d.backups.length?E('ul',{},d.backups.map(function(b){return E('li',{},b.date+' · '+b.name);})):E('p',{ 'class':'ytb-muted' },_('Копий пока нет.')),
				E('p',{},E('a',{href:L.url('admin/services/ytbest/details/block')},_('Управление копиями и возвратом')))
			]),
			accord(_('Журналы'),[
				E('details',{},[E('summary',{},_('Журнал задач')),E('div',{ 'class':'ytb-pre' },log||_('Журнал пуст.'))]),
				E('details',{},[E('summary',{},_('Восстановления Zapret2')),E('div',{ 'class':'ytb-pre' },d.recover||_('Записей пока нет.'))])
			])
		]);
	}
});
