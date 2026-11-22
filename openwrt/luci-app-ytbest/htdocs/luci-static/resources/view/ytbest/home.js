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

return view.extend({
	load: function() {
		return this.ytbFetch();
	},

	ytbFetch: function() {
		return Promise.all([yc.callStatus().catch(function(){return {}; }),yc.read('check.last'),yc.read(yc.T+'run.log')])
			.then(function(r){return {st:r[0]||{},last:r[1]||'',log:r[2]||''};});
	},

	ytbDraw: function(d) {
		var st=d.st||{}, self=this, check=yc.parseCheck(d.last), step=yc.nextStep(st), devices=st.apply_conflict?{}:deviceState(st.apply_epoch), names=[['pc',_('Компьютер')],['phone',_('iPhone или телефон')],['tv',_('Телевизор или другое')]];
		var checks=names.map(function(x){return devices[x[0]]||'';}), allOk=checks.every(function(x){return x==='ok';}), hasProblem=checks.some(function(x){return x==='problem';});
		var statusClass='ytb-unk', statusIcon='•', statusText=_('Роутер ещё не проверялся'), statusDetail=_('Запустите автопроверку, когда видео работает нормально на ваших устройствах.');
		if (st.running || st.first_running) { statusClass='ytb-weak'; statusIcon='…'; statusText=_('Идёт задача ytbest'); statusDetail=st.phase_text||_('Состояние обновляется автоматически.'); }
		else if (check.verdict) {
			var v={ok:['ytb-ok','✓',_('Автопроверка пройдена'),_('Роутер проверил YouTube с профилем Chrome.')],weak:['ytb-weak','⚠',_('Видео может тормозить'),_('Результат хуже сохранённого хорошего результата.')],bad:['ytb-bad','✕',_('Нужны новые настройки'),_('Роутер не смог повторить сохранённый результат.')],cut:['ytb-bad','✕',_('Поток обрывается'),_('Соединение начинается, но данные не загружаются полностью.')],site:['ytb-bad','✕',_('YouTube не открылся'),_('Проверьте подключение и найдите новые настройки.')],changed:['ytb-weak','⚠',_('Видеосерверы изменились'),_('Сравнить результат с прежним пока нельзя.')],incomplete:['ytb-weak','⚠',_('Проверка неполная'),_('Повторите проверку, чтобы получить надёжный результат.')],nodata:['ytb-unk','?',_('Не удалось проверить'),_('Роутер не получил данных о видеосерверах.')]}[check.verdict];
			if(v){statusClass=v[0];statusIcon=v[1];statusText=v[2];statusDetail=v[3];}
		}
		if(hasProblem){statusClass='ytb-bad';statusIcon='✕';statusText=_('На устройстве есть проблема');statusDetail=_('Автопроверка роутера использует Chrome и могла не заметить проблему на телефоне.');}

		var active = st.running || st.first_running;
		var applied = !!st.apply_epoch;
		var busy = yc.busy(st);
		var score = check.when ? E('dl', { 'class': 'ytb-status-score' }, [
			[_('Сайт'), check.site < 0 ? '—' : check.site + '%'],
			[_('Видеосерверы'), check.nodes < 0 ? '—' : check.nodes + '%']
		].map(function(metric) {
			return E('div', {}, [E('dt', {}, metric[0]), E('dd', {}, metric[1])]);
		})) : '';
		var action;
		if(active) {
			var taskName={fix:_('Поиск новых настроек'),start:_('Поиск новых настроек'),check:_('Автопроверка роутера'),apply:_('Использование новых настроек'),undo:_('Возврат прежних настроек'),blocktest:_('Сравнение вариантов'),nodes:_('Поиск видеосерверов')}[st.kind]||_('Задача ytbest');
			var taskBody=st.first_running?(st.first_msg||_('Первый запуск · этап %d из 2').format(st.first_step||1)):
				(st.phase==='sniff'?_('Включите YouTube на компьютере или телефоне в сети этого роутера. Осталось %d:%02d.').format(Math.floor(Math.max(0,(st.started||st.now)+(st.sniff_sec||120)-st.now)/60),Math.max(0,(st.started||st.now)+(st.sniff_sec||120)-st.now)%60):
				_('Этап: %s · прошло %d мин.').format(st.phase_text||taskName,st.elapsed_min||0));
			action=E('div',{ 'class':'ytb-action-card ytb-blue' },[
				E('div',{ 'class':'ytb-kicker' },_('Текущая задача')),
				E('h3',{},taskName),E('p',{},taskBody),
				[ 'fix','start','blocktest','nodes' ].indexOf(st.kind)>=0||st.first_running?E('button',{ 'class':'btn cbi-button-negative',click:ui.createHandlerFn(this,function(){return yc.act(yc.callStop(),self);})},_('Остановить и вернуть прежние настройки')):'',
				E('details',{},[E('summary',{},_('Журнал задачи')),E('div',{ 'class':'ytb-pre' },(d.log||'').split('\n').slice(-40).join('\n'))])
			]);
		} else if(hasProblem && st.apply_epoch) {
			action=E('div',{ 'class':'ytb-action-card ytb-red' },[
				E('div',{ 'class':'ytb-kicker' },_('Рекомендуемое действие')),
				E('h3',{},_('Верните прежние настройки')),
				E('p',{},_('Откат вернёт конфигурацию, которая была до последнего применения ytbest.')),
				E('button',{ 'class':'btn cbi-button-negative',click:ui.createHandlerFn(this,function(){return rollback();})},_('Вернуть прежние настройки'))
			]);
		} else if(step && step.kind !== 'goto_block' && !(applied && step.kind === 'check_save')) {
			action=E('div',{ 'class':'ytb-action-card '+(step.kind==='apply'?'ytb-yellow':'ytb-blue') },[
				E('div',{ 'class':'ytb-kicker' },_('Следующее действие')),
				E('h3',{},step.title),E('p',{},step.text),
				E('button',{ 'class':'btn cbi-button-action ytb-primary',disabled:yc.busy(st)&&step.kind!=='goto_block'?'':null,
					click:ui.createHandlerFn(this,function(){return yc.runStep(step,self);})},step.label)
			]);
		} else {
			action=E('div',{ 'class':'ytb-action-card ytb-blue' },[
				E('div',{ 'class':'ytb-kicker' },_('Следующее действие')),
				E('h3',{},_('Автопроверка роутера')),
				E('p',{},_('Занимает около минуты. YouTube и Discord остаются доступны.')),
				E('button',{ 'class':'btn cbi-button-action ytb-primary',disabled:!st.zapret_running||yc.busy(st)?'':null,
					click:ui.createHandlerFn(this,function(){return yc.act(yc.callCheck(20,0),self);})},_('Проверить сейчас · ~1 мин'))
			]);
		}

		var checklist = applied ? E('section', { 'class': 'ytb-device-check ytb-panel' }, [
			E('h3', {}, _('Проверка на устройствах')),
			E('p', { 'class': 'ytb-muted' }, st.apply_conflict
				? _('Настройки изменились после применения. Прежние ответы больше не действуют.')
				: _('Откройте видео на каждом устройстве и отметьте результат. Ответы сохраняются в этом браузере.')),
			st.apply_conflict ? '' : E('div', { 'class': 'ytb-device-list' }, names.map(function(device) {
				var id = 'ytb-device-' + device[0];
				var options = [['', _('Не проверено')], ['ok', _('Работает')], ['problem', _('Есть проблема')], ['later', _('Позже')]];
				return E('div', { 'class': 'ytb-device-row' }, [
					E('label', { 'for': id }, device[1]),
					E('select', { id: id, disabled: active ? '' : null, change: function(ev) {
						devices[device[0]] = ev.target.value;
						deviceSave(st.apply_epoch, devices);
						self.ytbRefresh().then(function() {
							var select = document.getElementById(id);
							if (select && document.activeElement === document.body) select.focus({ preventScroll: true });
						});
					} }, options.map(function(option) {
						return E('option', { value: option[0], selected: option[0] === (devices[device[0]] || '') ? '' : null }, option[1]);
					}))
				]);
			})),
			allOk ? E('button', { 'class': 'btn cbi-button-action', disabled: busy ? '' : null, click:ui.createHandlerFn(this,function(){
				return yc.confirm(_('Сохранить хороший результат'),_('Проверка сохранит текущую работу роутера как основу для будущих сравнений. Продолжить?'),_('Проверить и сохранить'), 'cbi-button-action',function(){yc.act(yc.callCheck(20,1),self);});
			})},_('Сохранить как хороший результат')):''
		]) : '';

		var rollback=function(){
			var note=st.apply_conflict?_(' Конфигурацию меняли после ytbest; эти изменения будут сохранены отдельной копией и затем заменены прежними настройками.'):'';
			return yc.confirm(_('Вернуть прежние настройки'),_('Текущая конфигурация будет сохранена копией, затем восстановятся настройки до последнего применения ytbest.')+note,_('Вернуть'), 'cbi-button-negative',function(){yc.act(yc.callUndo('',st.apply_conflict?1:0),self);});
		};
		var undo=applied && (!hasProblem || active)?E('button',{ 'class':'btn ytb-undo-link',disabled:busy?'':null,click:ui.createHandlerFn(this,function(){
			return rollback();
		})},_('Вернуть прежние настройки')):'';
		var repair=E('button',{ 'class':'btn',disabled:yc.busy(st)?'':null,click:ui.createHandlerFn(this,function(){
			return yc.confirm(_('Видео не работает'),_('Поиск новых настроек займёт около 20–25 минут. Во время поиска YouTube и Discord в доме будут недоступны. Первые две минуты включите видео на компьютере или телефоне.'),_('Начать поиск'), 'cbi-button-action',function(){yc.act(yc.callFix(1),self);});
		})},_('Видео не работает'));
		var warning='';
		if(st.partial) warning=E('div',{ 'class':'ytb-banner ytb-yellow' },[
			E('div',{},[E('div',{ 'class':'ytb-title' },_('Предыдущий поиск прервался')),E('div',{},_('Проверенные результаты сохранены. Откройте подробности, чтобы посмотреть отчёт.'))]),
			E('a',{ 'class':'btn',href:L.url('admin/services/ytbest/details')},_('Открыть отчёт'))
		]);
		else if(st.busy_other) warning=E('div',{ 'class':'ytb-banner ytb-grey' },_('Сейчас запущена другая проверка (%s). Дождитесь её окончания.').format(st.busy_other));
		else if(!st.zapret_running&&!st.zapret_stopped_by_ytbest&&!st.running) warning=E('div',{ 'class':'ytb-banner ytb-grey' },[
			E('span',{},_('Запуск Zapret2 нужен для автопроверки.')),
			E('button',{ 'class':'btn',click:ui.createHandlerFn(this,function(){return yc.act(yc.callRecover(1),self);})},_('Запустить Zapret2'))
		]);
		return E('div',{ 'class':'ytb-shell ytb-home' },[
			yc.mobileNav('overview'),
			E('div',{ 'class':'ytb-home-head' },[E('h2',{},_('YouTube')),undo]),
			warning,
			E('section',{ 'class':'ytb-panel ytb-statuscard' },[
				E('div',{ 'class':'ytb-status-heading' },[E('span',{ 'class':'ytb-status-icon '+statusClass,'aria-hidden':'true' },statusIcon),E('h3',{},statusText)]),
				E('p',{},statusDetail),score,
				check.when?E('p',{ 'class':'ytb-muted ytb-status-time' },_('Последняя автопроверка: %s').format(check.when)):''
			]),
			E('div',{ 'class':'ytb-home-grid' },[action,checklist]),
			E('div',{ 'class':'ytb-secondary-actions' },[
				!active && !hasProblem && (!step || step.kind !== 'fix') ? repair : '',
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
