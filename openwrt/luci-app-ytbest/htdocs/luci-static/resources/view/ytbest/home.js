'use strict';
'require view';
'require ui';
'require ytbest.common as yc';

function deviceKey(epoch) { return 'ytbest.devices.' + epoch; }
function phoneResult(st) {
	if (!st.apply_epoch || st.apply_conflict) return '';
	try { return (JSON.parse(localStorage.getItem(deviceKey(st.apply_epoch))) || {}).iphone || ''; }
	catch (e) { return ''; }
}

function measurements(check) {
	if (!check.when) return '';
	return E('details', { 'class': 'ytb-measurements', 'data-ytb-disclosure': 'metrics' }, [
		E('summary', {}, _('Цифры последней автопроверки')),
		E('dl', { 'class': 'ytb-status-score' }, [
			[_('Сайт'), check.site], [_('Видеосерверы'), check.nodes]
		].map(function(metric) {
			return E('div', {}, [E('dt', {}, metric[0]), E('dd', {}, metric[1] < 0 ? '—' : metric[1] + '%')]);
		})),
		E('p', {}, _('Доля успешных попыток с роутера. Воспроизведение видео проверяется на устройстве.')),
		E('p', { 'class': 'ytb-status-time' }, check.when)
	]);
}

function checkState(check) {
	return {
		ok: [_('Роутер получил ответ'), _('Если видео открывается, ничего менять не нужно.'), _('Пройдена'), 'ytb-ok'],
		weak: [_('Связь нестабильна'), _('Результат хуже сохранённого хорошего замера.'), _('Есть ухудшение'), 'ytb-weak'],
		bad: [_('Нужна новая стратегия'), _('Роутер не смог повторить сохранённый результат.'), _('Есть проблема'), 'ytb-bad'],
		cut: [_('Поток обрывается'), _('Соединение начинается, но данные не загружаются целиком.'), _('Есть проблема'), 'ytb-bad'],
		site: [_('YouTube не открылся'), _('Проверьте подключение и найдите новые настройки.'), _('Есть проблема'), 'ytb-bad'],
		changed: [_('Видеосерверы изменились'), _('Обновите список видеосерверов и повторите проверку.'), _('Серверы изменились'), 'ytb-weak'],
		incomplete: [_('Проверка неполная'), _('Повторите проверку, чтобы получить сопоставимый результат.'), _('Мало данных'), 'ytb-weak'],
		nodata: [_('Роутер не получил данных'), _('Повторите проверку.'), _('Нет данных'), 'ytb-unk']
	}[check.verdict] || [_('Текущая стратегия ещё не проверена'), _('Проверка займёт около минуты.'), _('Не проверена'), 'ytb-unk'];
}

function statusRow(label, value) {
	return E('div', { 'class': 'ytb-home-row' }, [E('dt', {}, label), E('dd', {}, value)]);
}

return view.extend({
	load: function() { return this.ytbFetch(); },

	ytbFetch: function() {
		return Promise.all([yc.callStatus().catch(function() { return {}; }), yc.read('check.last'),
			yc.read(yc.T + 'run.log'), yc.callCurrent().catch(function() { return {}; })])
			.then(function(r) {
				var current = r[3] || {};
				return { st: r[0] || {}, last: r[1], log: r[2], current: current.section };
			});
	},

	ytbDraw: function(d) {
		var st = d.st || {}, self = this, log = d.log || '';
		var active = st.running || st.first_running, busy = yc.busy(st), applied = !!st.apply_epoch;
		var checkDone = !active && st.kind === 'check' && st.state === 'done';
		var checkFailed = checkDone && st.rc > 0;
		var checked = st.last_check_epoch || 0;
		var outdated = !!checked && checked < Math.max(st.apply_epoch || 0, st.config_epoch || 0);
		// Manual edits invalidate an older measurement, but a new check measures the edited settings.
		var check = yc.parseCheck(outdated ? '' : d.last);
		var state = checkState(check), step = yc.nextStep(st, !outdated), phone = phoneResult(st);
		if (outdated)
			state = [_('Настройки изменились после проверки'), _('Запустите проверку действующей стратегии.'), _('Замер устарел'), 'ytb-unk'];
		if (checkFailed)
			state = [_('Проверка не завершилась'), _('Причина указана в журнале задачи.'), _('Ошибка проверки'), 'ytb-bad'];
		else if (checkDone && !outdated && !check.verdict)
			state = [_('Проверка завершилась без итога'), _('Откройте журнал или повторите проверку.'), _('Нет итога'), 'ytb-unk'];
		var hasProblem = phone === 'problem', allOk = phone === 'ok';
		var pending = step && (step.kind === 'apply' || step.kind === 'blocktest');
		var appliedNow = !active && !pending && !st.apply_conflict && st.kind === 'apply' &&
			st.state === 'done' && st.rc === 0 && applied && log.indexOf('Эта стратегия уже используется') < 0;
		var reverted = !active && ((st.kind === 'undo' && st.state === 'done' && st.rc === 0) ||
			(st.kind === 'apply' && log.indexOf('Вернул. Новый блок не вставлен.') >= 0));
		var applyFailed = !active && !reverted && st.kind === 'apply' &&
			(st.state === 'failed' || st.state === 'stopped' || (st.state === 'done' && st.rc > 0));
		var needsPhone = appliedNow && !phone;
		if (reverted || applyFailed || checkFailed || (checkDone && !outdated && !check.verdict))
			step = { kind: 'check' };
		var activeSection = d.current || (!st.apply_conflict && st.apply_section);
		var title = state[0], note = state[1], label = check.when ? _('Автопроверка · %s').format(check.when) : '';
		var actions = [], extras = [];

		function button(text, style, callback) {
			return E('button', {
				type: 'button', 'class': 'btn ' + style, disabled: busy || st.state === undefined ? '' : null,
				click: ui.createHandlerFn(self, callback)
			}, text);
		}

		function markPhone(result) {
			return function() {
				try { localStorage.setItem(deviceKey(st.apply_epoch), JSON.stringify({ iphone: result })); }
				catch (e) {}
				return self.ytbRefresh();
			};
		}

		function preparePhone() {
			var msg = _('Подготовим вариант на основе действующей стратегии. Перед включением его нужно сравнить с текущей.');
			if (st.block_epoch > (st.apply_epoch || 0))
				msg += ' ' + _('Подготовленный ранее вариант будет заменён.');
			return yc.confirm(_('Подготовить вариант для iPhone'), msg, _('Подготовить'), 'cbi-button-action', function() {
				return yc.act(yc.callIphone(), self);
			});
		}

		function rollback() {
			var msg = _('Роутер восстановит конфигурацию до последнего применения.');
			if (st.apply_conflict) msg += ' ' + _('Ручные изменения сохранятся в отдельной копии.');
			return yc.confirm(_('Вернуть прежние настройки'), msg, _('Вернуть'), 'cbi-button-negative', function() {
				return yc.act(yc.callUndo('', st.apply_conflict ? 1 : 0), self, true);
			});
		}

		if (active) {
			title = { check: _('Проверяем роутер'), fix: _('Подбираем стратегию'), start: _('Подбираем стратегию'),
				blocktest: _('Сравниваем стратегии'), apply: _('Включаем стратегию'), undo: _('Возвращаем прежние настройки'),
				nodes: _('Ищем видеосерверы') }[st.kind] || _('Задача выполняется');
			label = '';
			var left = Math.max(0, (st.started || st.now) + (st.sniff_sec || 120) - st.now);
			note = st.first_running ? st.first_msg || _('Идёт первичная настройка.') :
				st.kind === 'check' ? yc.checkTiming(st) :
				st.phase === 'sniff' ? _('Включите YouTube в Wi-Fi этого роутера. Осталось %d:%02d.').format(Math.floor(left / 60), left % 60) :
				_('Этап: %s · прошло %d мин.').format(st.phase_text || title, st.elapsed_min || 0);
			if (st.zapret_stopped_by_ytbest) extras.push(E('p', { 'class': 'ytb-notice' }, _('YouTube и Discord могут быть недоступны до завершения задачи.')));
			if (st.kind === 'check' || st.total > 0) {
				var progress = { 'class': 'ytb-home-progress', max: 100, 'aria-label': _('Ход задачи') };
				if (st.total > 0) progress.value = st.percent;
				extras.push(E('progress', progress));
			}
			if (['fix', 'start', 'blocktest', 'nodes'].indexOf(st.kind) >= 0 || st.first_running)
				actions.push(E('button', { type: 'button', 'class': 'btn cbi-button-negative', click: ui.createHandlerFn(self, function() { return yc.act(yc.callStop(), self, true); }) }, _('Остановить и вернуть Zapret2')));
			extras.push(E('details', { 'data-ytb-disclosure': 'live-job' }, [
				E('summary', {}, _('Журнал задачи')), E('div', { 'class': 'ytb-pre' }, log.split('\n').slice(-40).join('\n'))
			]));
		} else if (st.state === undefined) {
			title = _('Роутер не ответил');
			note = _('Обновите страницу.');
		} else if (!st.zapret_running && !busy) {
			title = _('Zapret2 остановлен');
			note = _('Запустите Zapret2, чтобы проверить стратегию.');
			actions.push(button(_('Запустить Zapret2'), 'cbi-button-action ytb-primary', function() { return yc.act(yc.callRecover(1), self); }));
		} else if (needsPhone) {
			title = _('Новая стратегия включена');
			note = _('Откройте ролик на iPhone в Wi-Fi этого роутера.');
			actions.push(button(_('Видео работает'), 'cbi-button-action ytb-primary', markPhone('ok')));
			actions.push(button(_('Есть проблема'), 'ytb-quiet', markPhone('problem')));
		} else if (hasProblem && !pending) {
			title = _('На iPhone есть проблема');
			note = _('Можно подготовить поправку к действующей стратегии.');
			actions.push(button(_('Подготовить вариант для iPhone'), 'cbi-button-action ytb-primary', preparePhone));
		} else {
			if (reverted) {
				title = _('Прежняя стратегия восстановлена');
				note = st.kind === 'apply' ? _('Контрольный замер обнаружил ухудшение. Роутер вернул прежние настройки.') : _('Роутер вернул сохранённую конфигурацию.');
				label = '';
			} else if (applyFailed) {
				title = _('Применение не завершилось');
				note = _('Проверьте результат в журнале.');
				extras.push(yc.lastJob(st, log));
			} else if (appliedNow) {
				title = _('Новая стратегия включена');
				note = _('Продолжайте пользоваться видео на iPhone.');
			} else if (!checkDone && step && (pending || step.kind === 'fix')) {
				title = step.title;
				note = step.text;
			}
			if (step) {
				actions.push(button(step.kind === 'check' ? _('Проверить · ~1 мин') : step.label, 'cbi-button-action ytb-primary',
					function() { return yc.runStep(step, self); }));
			}
			if ((!pending && step && step.kind === 'check') || (st.apply_conflict && !st.iphone_candidate))
				actions.push(button(_('Проблема только на iPhone'), 'ytb-quiet', preparePhone));
		}

		if (!active) {
			if (activeSection)
				extras.push(E('p', { 'class': 'ytb-status-time' }, _('Активная стратегия: %s').format(activeSection)));
			if (checkDone && (checkFailed || !check.verdict) && !outdated) extras.push(yc.lastJob(st, log));
			if (checkDone && st.rc === 0 && !outdated && st.check_elapsed_sec >= 0)
				extras.push(E('p', { 'class': 'ytb-status-time' }, _('Автопроверка заняла %d с.').format(st.check_elapsed_sec)));
			if (!busy && st.zapret_running && check.verdict === 'changed' && step && step.kind === 'check')
				extras.push(button(_('Обновить список видеосерверов'), 'ytb-quiet', function() { return yc.runStep({ kind: 'nodes' }, self); }));
			if (!busy && st.zapret_running && (allOk || (!applied && !st.has_base && check.verdict === 'ok' && step && step.kind === 'check')))
				extras.push(button(_('Сохранить хороший результат'), 'ytb-quiet', function() {
					return yc.confirm(_('Сохранить хороший результат'),
						_('Сначала убедитесь, что видео работает. Роутер сохранит замер для будущих сравнений.'),
						_('Проверить и сохранить'), 'cbi-button-action', function() { return yc.runStep({ kind: 'check_save' }, self); });
				}));
			if (applied && !busy)
				extras.push(button(_('Вернуть прежние настройки'), 'ytb-quiet', rollback));
			extras.push(measurements(check));
		}

		var rows = active ? '' : E('dl', { 'class': 'ytb-home-rows' }, [
			statusRow(_('Проверка роутера'), yc.pill(state[3], state[2])),
			checkDone && !checkFailed && check.verdict ? statusRow(_('Результат замера'),
				_('Сайт %s · видеосерверы %s').format(check.site < 0 ? '—' : check.site + '%', check.nodes < 0 ? '—' : check.nodes + '%')) : '',
			statusRow(_('Видео на iPhone'), yc.pill(allOk ? 'ytb-ok' : hasProblem ? 'ytb-bad' : 'ytb-unk',
				allOk ? _('Работает') : hasProblem ? _('Есть проблема') : _('Не проверено')))
		]);
		return E('div', { 'class': 'ytb-shell ytb-home' }, [
			yc.mobileNav('overview'),
			E('header', { 'class': 'ytb-home-head' }, [E('h2', {}, _('YouTube на роутере')), yc.themeButton()]),
			st.partial && !active ? E('p', { 'class': 'ytb-notice' }, _('Предыдущий подбор прервался. Частичный отчёт доступен в подробностях.')) : '',
			st.busy_other && !active ? E('p', { 'class': 'ytb-notice' }, _('Сейчас идёт другая проверка. Дождитесь её окончания.')) : '',
			E('section', { 'class': 'ytb-panel ytb-statuscard', 'aria-labelledby': 'ytb-home-status' }, [
				E('div', { 'class': 'ytb-home-hero' }, [
					label ? E('p', { 'class': 'ytb-status-time' }, label) : '',
					E('h3', { id: 'ytb-home-status' }, title), E('p', {}, note)
				]),
				E('div', { 'class': 'ytb-home-body' }, [
					rows,
					actions.length ? E('div', { 'class': 'ytb-home-actions' }, actions) : '',
					E('div', { 'class': 'ytb-home-extra' }, extras)
				])
			]),
			!active ? E('div', { 'class': 'ytb-secondary-actions' }, [
				E('a', { href: L.url('admin/services/ytbest/details/search') }, _('Полный подбор')),
				E('a', { href: L.url('admin/services/ytbest/details') }, _('История и отчёты'))
			]) : ''
		]);
	},

	render: function(data) { yc.css(); return yc.mount(this, data); },
	handleSaveApply: null, handleSave: null, handleReset: null
});
