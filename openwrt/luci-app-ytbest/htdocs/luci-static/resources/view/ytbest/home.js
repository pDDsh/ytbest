'use strict';
'require view';
'require ui';
'require ytbest.common as yc';

function deviceKey(epoch) { return 'ytbest.devices.' + epoch; }
function deviceState(epoch) {
	try { return JSON.parse(localStorage.getItem(deviceKey(epoch)) || '{}') || {}; }
	catch (e) { return {}; }
}
function deviceSave(epoch, data) {
	try { localStorage.setItem(deviceKey(epoch), JSON.stringify(data)); }
	catch (e) {}
}

function quickGuide() {
	var steps = [
		[_('Проверьте текущую стратегию'), _('Займёт около минуты. Настройки не меняются.')],
		[_('Если видео не работает, запустите подбор'), _('Около 20–25 минут. В начале включите видео на телефоне или ПК в сети роутера.')],
		[_('Сравните и примените, если лучше'), _('Роутер сравнивает обе стратегии. Применение появится только при подтверждённом улучшении.')],
		[_('Проверьте видео после применения'), _('Если стало хуже, нажмите «Вернуть прежние настройки».')]
	];
	return E('section', { 'class': 'ytb-panel ytb-guide', 'aria-labelledby': 'ytb-guide-title' }, [
		E('h3', { id: 'ytb-guide-title' }, _('Как это работает')),
		E('ol', {}, steps.map(function(step) {
			return E('li', {}, [ E('strong', {}, step[0]), E('p', {}, step[1]) ]);
		})),
		E('p', { 'class': 'ytb-guide-note' }, _('Во время подбора и отдельного сравнения YouTube и Discord могут стать недоступны.'))
	]);
}

return view.extend({
	load: function() {
		return this.ytbFetch();
	},

	ytbFetch: function() {
		return Promise.all([yc.callStatus().catch(function(){return {}; }),yc.read('check.last'),yc.read(yc.T+'run.log')])
			.then(function(r){return {st:r[0]||{},last:r[1]||'',log:r[2]||''};});
	},

	ytbDraw: function(d) {
		var st=d.st||{}, self=this, check=yc.parseCheck(st.apply_epoch > st.last_check_epoch ? '' : d.last), step=yc.nextStep(st), phone=st.apply_epoch && !st.apply_conflict ? deviceState(st.apply_epoch).iphone : '';
		var allOk=phone==='ok', hasProblem=phone==='problem';
		var statusClass='ytb-unk', statusIcon='•', statusText=_('Текущая стратегия ещё не проверена'), statusDetail='';
		if (st.running || st.first_running) { statusClass='ytb-weak'; statusIcon='…'; statusText=_('Идёт задача ytbest'); statusDetail=st.phase_text||_('Состояние обновляется автоматически.'); }
		else if (check.verdict) {
			var v={ok:['ytb-ok','✓',_('Автопроверка пройдена'),_('Роутер проверил YouTube с профилем Chrome.')],weak:['ytb-weak','⚠',_('Видео может тормозить'),_('Результат хуже сохранённого хорошего результата.')],bad:['ytb-bad','✕',_('Нужны новые настройки'),_('Роутер не смог повторить сохранённый результат.')],cut:['ytb-bad','✕',_('Поток обрывается'),_('Соединение начинается, но данные не загружаются полностью.')],site:['ytb-bad','✕',_('YouTube не открылся'),_('Проверьте подключение и найдите новые настройки.')],changed:['ytb-weak','⚠',_('Видеосерверы изменились'),_('Сравнить результат с прежним пока нельзя.')],incomplete:['ytb-weak','⚠',_('Проверка неполная'),_('Повторите проверку, чтобы получить надёжный результат.')],nodata:['ytb-unk','?',_('Не удалось проверить'),_('Роутер не получил данных о видеосерверах.')]}[check.verdict];
			if(v){statusClass=v[0];statusIcon=v[1];statusText=v[2];statusDetail=v[3];}
		}
		if(hasProblem && !st.iphone_candidate && !st.running){statusClass='ytb-bad';statusIcon='✕';statusText=_('На iPhone есть проблема');statusDetail=_('Автопроверка роутера использует Chrome и могла не заметить проблему на телефоне.');}

		var active = st.running || st.first_running;
		var applied = !!st.apply_epoch;
		var busy = yc.busy(st);
		var justApplied = applied && !st.apply_conflict && !st.iphone_candidate && st.kind === 'apply' && st.state === 'done' && !st.rc &&
			st.now - st.apply_epoch < 900 && (d.log || '').indexOf('Эта стратегия уже используется') < 0;
		var measurements = check.when ? E('details', { 'class':'ytb-measurements', 'data-ytb-disclosure':'metrics' }, [
			E('summary', {}, _('Цифры последней автопроверки')),
			E('dl', { 'class': 'ytb-status-score' }, [
				[_('Сайт'), check.site < 0 ? '—' : check.site + '%'],
				[_('Видеосерверы'), check.nodes < 0 ? '—' : check.nodes + '%']
			].map(function(metric) {
				return E('div', {}, [E('dt', {}, metric[0]), E('dd', {}, metric[1])]);
			})),
			E('p', {}, _('Это доля успешных попыток с роутера. Процент по видеосерверам сам по себе не показывает, будет ли видео воспроизводиться.')),
			E('p',{ 'class':'ytb-status-time' },check.when)
		]) : '';
		var prepareIphone = E('button', { 'class': 'btn cbi-button-action', disabled: busy || st.state === undefined ? '' : null,
		click: ui.createHandlerFn(this, function() {
			var message = _('ytbest добавит настройку для iPhone к копии активной стратегии. Изменения вступят в силу после сравнения и применения.');
			if (st.block_epoch > (st.apply_epoch || 0)) message += ' ' + _('Эта копия займёт место последнего подготовленного варианта.');
			return yc.confirm(_('Подготовить стратегию для iPhone'), message, _('Подготовить'), 'cbi-button-action', function() {
				yc.act(yc.callIphone(), self);
			});
		})
	}, _('Подготовить стратегию для iPhone'));
		var action;
		if(active) {
			var taskName={fix:_('Поиск новых настроек'),start:_('Поиск новых настроек'),check:_('Автопроверка роутера'),apply:_('Использование новых настроек'),undo:_('Возврат прежних настроек'),blocktest:_('Сравнение вариантов'),nodes:_('Поиск видеосерверов')}[st.kind]||_('Задача ytbest');
			var taskBody=st.first_running?(st.first_msg||_('Первый запуск · этап %d из 2').format(st.first_step||1)):
				(st.kind === 'check' ? yc.checkTiming(st) :
				st.phase==='sniff'?_('Включите YouTube на компьютере или телефоне в сети этого роутера. Осталось %d:%02d.').format(Math.floor(Math.max(0,(st.started||st.now)+(st.sniff_sec||120)-st.now)/60),Math.max(0,(st.started||st.now)+(st.sniff_sec||120)-st.now)%60):
				_('Этап: %s · прошло %d мин.').format(st.phase_text||taskName,st.elapsed_min||0));
			action=E('div',{ 'class':'ytb-action-card ytb-blue' },[
				E('div',{ 'class':'ytb-kicker' },_('Текущая задача')),
				E('h3',{},taskName),E('p',{},taskBody),
				[ 'fix','start','blocktest','nodes' ].indexOf(st.kind)>=0||st.first_running?E('button',{ 'class':'btn cbi-button-negative',click:ui.createHandlerFn(this,function(){return yc.act(yc.callStop(),self);})},_('Остановить и вернуть прежние настройки')):'',
				E('details',{ 'data-ytb-disclosure':'live-job' },[E('summary',{},_('Журнал задачи')),E('div',{ 'class':'ytb-pre' },(d.log||'').split('\n').slice(-40).join('\n'))])
			]);
		} else if(hasProblem && !st.iphone_candidate) {
			action=E('div',{ 'class':'ytb-next' },[
				E('h3',{},_('Подготовьте вариант для iPhone')),
				E('p',{},_('Начните с поправки к текущей стратегии. Если видео перестало работать после применения, можно вернуть прежние настройки.')),
				prepareIphone
			]);
		} else if(justApplied && !allOk) {
			action=E('div',{ 'class':'ytb-next' },[
				E('h3',{},_('Проверьте видео')),
				E('p',{},_('Откройте YouTube на iPhone и отметьте результат ниже.'))
			]);
		} else if(st.state !== undefined && !st.zapret_running && !busy) {
			action=E('div',{ 'class':'ytb-next' },[
				E('h3',{},_('Zapret2 остановлен')),
				E('p',{},_('Запустите Zapret2, чтобы проверить текущую стратегию.')),
				E('button',{ 'class':'btn cbi-button-action ytb-primary',click:ui.createHandlerFn(this,function(){return yc.act(yc.callRecover(1),self);})},_('Запустить Zapret2'))
			]);
		} else if(step) {
			action=E('div',{ 'class':'ytb-next' },[
				E('h3',{},step.title),E('p',{},step.text),
				E('button',{ 'class':'btn cbi-button-action ytb-primary',disabled:busy?'':null,
					click:ui.createHandlerFn(this,function(){return yc.runStep(step,self);})},step.label)
			]);
		}

		var checklist = E('section', { 'class': 'ytb-device-check ytb-panel' }, [
			E('h3', {}, allOk ? _('Видео на iPhone работает') : _('Проверка видео на iPhone')),
			E('p', { 'class': 'ytb-muted' }, _('Откройте ролик на iPhone в Wi-Fi этого роутера. Если видео не запускается, подготовьте вариант для iPhone.')),
			st.apply_conflict ? E('p', { 'class': 'ytb-muted' }, _('Настройки менялись вручную. Вариант для iPhone будет основан на действующей стратегии.')) : '',
			applied && !st.apply_conflict ? E('div', { 'class': 'ytb-device-row' }, [
				E('label', { 'for': 'ytb-iphone-result' }, _('Результат на iPhone')),
				E('select', { id: 'ytb-iphone-result', disabled: active ? '' : null, change: function(ev) {
					deviceSave(st.apply_epoch, { iphone: ev.target.value });
					return self.ytbRefresh().then(function() {
						var select = document.getElementById('ytb-iphone-result');
						if (select && document.activeElement === document.body) select.focus({ preventScroll: true });
					});
				} }, [['', _('Не проверено')], ['ok', _('Работает')], ['problem', _('Есть проблема')]].map(function(option) {
					return E('option', { value: option[0], selected: option[0] === (phone || '') ? '' : null }, option[1]);
				}))
			]) : '',
			st.iphone_candidate ? E('p', {}, _('Вариант для iPhone подготовлен. Следующий шаг указан в карточке выше.')) :
				hasProblem ? '': prepareIphone,
			allOk ? E('button', { 'class': 'btn', disabled: busy || !st.zapret_running ? '' : null, click:ui.createHandlerFn(this,function(){
				return yc.confirm(_('Сохранить хороший результат'),_('Проверка сохранит текущую работу роутера как основу для будущих сравнений. Продолжить?'),_('Проверить и сохранить'), 'cbi-button-action',function(){yc.act(yc.callCheck(20,1),self);});
			})},_('Сохранить как хороший результат')):''
		]);

		var rollback=function(){
			var note=st.apply_conflict?_(' Конфигурацию меняли после ytbest; эти изменения будут сохранены отдельной копией и затем заменены прежними настройками.'):'';
			return yc.confirm(_('Вернуть прежние настройки'),_('Текущая конфигурация будет сохранена копией, затем восстановятся настройки до последнего применения ytbest.')+note,_('Вернуть'), 'cbi-button-negative',function(){yc.act(yc.callUndo('',st.apply_conflict?1:0),self);});
		};
		var undo=applied?E('button',{ 'class':'btn ytb-undo-link',disabled:busy?'':null,click:ui.createHandlerFn(this,function(){
			return rollback();
		})},_('Вернуть прежние настройки')):'';
		var repair=E('button',{ 'class':'btn',disabled:busy?'':null,click:ui.createHandlerFn(this,function(){
			return yc.runStep({kind:'fix'},self);
		})},_('Видео не работает — подобрать стратегию'));
		var manualSearch = !busy && st.zapret_running && !hasProblem && !justApplied && step && step.kind === 'check';
		var warning='';
		if(st.partial) warning=E('div',{ 'class':'ytb-banner ytb-yellow' },[
			E('div',{},[E('div',{ 'class':'ytb-title' },_('Предыдущий поиск прервался')),E('div',{},_('Проверенные результаты сохранены. Откройте подробности, чтобы посмотреть отчёт.'))]),
			E('a',{ 'class':'btn',href:L.url('admin/services/ytbest/details')},_('Открыть отчёт'))
		]);
		else if(st.busy_other) warning=E('div',{ 'class':'ytb-banner ytb-grey' },_('Сейчас запущена другая проверка (%s). Дождитесь её окончания.').format(st.busy_other));
		else if(st.state === undefined) warning=E('div',{ 'class':'ytb-banner ytb-grey' },_('Роутер не ответил. Обновите страницу.'));
		return E('div',{ 'class':'ytb-shell ytb-home' },[
			yc.mobileNav('overview'),
			E('div',{ 'class':'ytb-home-head' },[E('h2',{},_('YouTube на роутере')),undo]),
			warning,
			yc.applyOutcome(st, d.log),
			E('section',{ 'class':'ytb-panel ytb-statuscard' },[
				E('div',{ 'class':'ytb-status-heading' },[E('span',{ 'class':'ytb-status-icon '+statusClass,'aria-hidden':'true' },statusIcon),E('h3',{},statusText)]),
				statusDetail ? E('p',{},statusDetail) : '',
				!active && st.kind === 'check' && st.state === 'done' && st.rc === 0 && st.check_elapsed_sec >= 0 ?
					E('p', { 'class': 'ytb-status-time' }, _('Автопроверка заняла %d с.').format(st.check_elapsed_sec)) : '',
				st.apply_section && !st.apply_conflict ? E('p', { 'class':'ytb-status-time' }, _('Сейчас используется: %s').format(st.apply_section)) : '',
				action || '',
				manualSearch ? E('div', { 'class':'ytb-manual-action' }, [repair]) : '',
				!busy && st.zapret_running && check.verdict === 'changed' && step && step.kind === 'check' ? E('div', { 'class':'ytb-manual-action' }, E('button',{
					'class':'btn',click:ui.createHandlerFn(this,function(){return yc.runStep({kind:'nodes'},self);})
				},_('Обновить список видеосерверов'))) : '',
				measurements
			]),
			checklist,
			quickGuide(),
			E('div',{ 'class':'ytb-secondary-actions' },[
				!busy && st.zapret_running && !hasProblem && justApplied && !allOk ? E('button',{
					'class':'btn',click:ui.createHandlerFn(this,function(){return yc.runStep({kind:'check'},self);})
				},_('Проверить текущую стратегию')):'',
				!busy && st.zapret_running && !applied && !st.has_base && check.verdict === 'ok' && step && step.kind === 'check' ? E('button',{
					'class':'btn',click:ui.createHandlerFn(this,function(){
						return yc.confirm(_('Запомнить хороший результат'),_('Сначала убедитесь, что видео работает на телефоне и компьютере. Сохранить этот результат для будущих сравнений?'),_('Сохранить'),'cbi-button-action',function(){yc.act(yc.callCheck(20,1),self);});
					})
				},_('Запомнить хороший результат')):'',
				E('a',{href:L.url('admin/services/ytbest/details')},_('История и отчёты'))
			])
		]);
	},

	render: function(data) {
		yc.css();
		return E('div',{},yc.mount(this,data));
	},

	handleSaveApply:null,handleSave:null,handleReset:null
});
