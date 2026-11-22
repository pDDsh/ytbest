const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');

const source = join(__dirname, '../../openwrt/luci-app-ytbest/htdocs/luci-static/resources/ytbest/common.js');
const common = vm.runInNewContext('String.prototype.format = function (...args) { let i = 0; return this.replace(/%[sd]/g, () => args[i++]); };\n' +
	'(function () {' + readFileSync(source, 'utf8') + '})()', {
	baseclass: { extend: value => value },
	rpc: { declare: () => () => {} },
	E: (tag, attributes, children) => ({ tag, attributes, children }),
	_: text => text
});

const timing = { est_sec: 65, now: 1030, started: 1000 };
assert.match(common.checkTiming({}), /Время окончания уточняется/);
assert.match(common.checkTiming({ ...timing, now: 1000 }), /прошло 0 с.*65 с/);
assert.match(common.checkTiming(timing), /65 с всего.*прошло 30 с.*35 с/);
assert.match(common.checkTiming({ ...timing, now: 1064 }), /примерно 1 с/);
assert.match(common.checkTiming({ ...timing, now: 1065 }), /65 с.*проверка ещё идёт/);
assert.match(common.checkTiming({ ...timing, now: 1090 }), /90 с.*проверка ещё идёт/);
assert.match(common.checkTiming({ ...timing, now: 990 }), /прошло 0 с/);
console.log('7 check timing scenarios passed');

const routine = { state: 'done', last_check_epoch: 10, last_check_verdict: 'ok', has_base: true };
const candidate = { ...routine, last_check_verdict: 'bad', report_epoch: 20, block_epoch: 20 };
const compared = { ...candidate, blocktest_epoch: 25, blocktest_verdict: 'better' };
const cases = [
	['iPhone variant same epoch as last apply', { ...routine, iphone_candidate: true, block_epoch: 20, apply_epoch: 20 }, 'blocktest', /iPhone готов к сравнению/],
	['iPhone variant passed comparison', { ...compared, iphone_candidate: true, blocktest_verdict: 'same', apply_allowed: true }, 'apply', /Применить стратегию для iPhone/],
	['iPhone variant degraded', { ...compared, iphone_candidate: true, blocktest_verdict: 'same' }, 'blocktest', /пока не готов к применению/],
	['no measurement', { state: 'none' }, 'check', /текущую стратегию/],
	['healthy', routine, 'check', /не нужен/],
	['bad without baseline', { ...routine, has_base: false, last_check_verdict: 'bad' }, 'fix', /Подобрать/],
	['changed servers', { ...routine, last_check_verdict: 'changed' }, 'check', /недостаточно/],
	['weak, possibly noise', { ...routine, last_check_verdict: 'weak' }, 'check', /10 минут/],
	['candidate awaits comparison', candidate, 'blocktest', /Сравнить/],
	['better but invalidated', { ...compared, apply_allowed: false }, 'blocktest', /Повторить сравнение/],
	['server authorizes application', { ...compared, apply_allowed: true }, 'apply', /Применить/],
	['same result after comparison', { ...compared, blocktest_verdict: 'same' }, 'check', /не дал улучшения/],
	['no candidate from current search', { ...candidate, kind: 'fix', block_epoch: 5 }, 'check', /не предложил/],
	['new check supersedes old candidate', { ...compared, apply_allowed: true, last_check_epoch: 30, last_check_verdict: 'bad' }, 'fix', /Подобрать/],
	['old check does not describe new configuration', { ...routine, apply_epoch: 11, last_check_verdict: 'bad' }, 'check', /текущую стратегию/]
];
for (const [name, status, kind, wording] of cases) {
	const action = common.nextStep(status);
	assert.equal(action.kind, kind, name);
	assert.match([action.title, action.text, action.label].join(' '), wording, name);
}
assert.equal(common.nextStep({ ...routine, running: true }), null);
assert.equal(common.nextStep({}), null);
console.log(cases.length + 2 + ' LuCI flow scenarios passed');

const comparisonSource = join(__dirname, '../../openwrt/luci-app-ytbest/htdocs/luci-static/resources/view/ytbest/block.js');
const comparison = vm.runInNewContext('(function () {' + readFileSync(comparisonSource, 'utf8')
	.replace(/return view\.extend\([\s\S]*$/, 'return comparison;') + '})()', { _: text => text });
const scoreReport = 'новый блок   : 15/20 (75 %)  по адресам: demo 15/20\nтекущий (ytbest): 9/20 (45 %)  по адресам: demo 9/20';
const stamp = { block_epoch: 20, blocktest_epoch: 25, apply_epoch: 5, blocktest_accepted: true };
const results = [
	['missing candidate', stamp, 'active', '', false, '', undefined, /пока нет/],
	['same configuration', stamp, 'active', 'active', true, scoreReport, undefined, /уже используется/],
	['missing current', stamp, '', 'new', false, scoreReport, undefined, /не найдена/],
	['current only', { ...stamp, blocktest_verdict: 'current' }, 'active', 'new', false, '', 'blocktest', /неизвестно/],
	['old report', { ...stamp, block_epoch: 30, blocktest_verdict: 'better' }, 'active', 'new', false, scoreReport, 'blocktest', /неизвестно/],
	['invalidated report', { ...stamp, blocktest_verdict: 'better' }, 'active', 'new', false, scoreReport, 'blocktest', /повторить/],
	['verified winner', { ...stamp, blocktest_verdict: 'better', apply_allowed: true }, 'active', 'new', false, scoreReport, 'apply', /Новая стратегия лучше/],
	['current won in last test', { ...stamp, blocktest_verdict: 'worse' }, 'active', 'new', false, scoreReport, 'blocktest', /текущая стратегия лучше/],
	['no meaningful improvement', { ...stamp, blocktest_verdict: 'same' }, 'active', 'new', false, scoreReport, 'blocktest', /разницы нет/],
	['result without counts', { ...stamp, blocktest_verdict: 'same' }, 'active', 'new', false, '', 'blocktest', /не дало ответа/]
];
for (const [name, state, current, next, same, report, action, title] of results) {
	const outcome = comparison(state, current, next, same, report);
	assert.equal(outcome.action, action, name);
	assert.match(outcome.title, title, name);
}
const verified = comparison({ ...stamp, blocktest_verdict: 'better', apply_allowed: true }, 'active', 'new', false, scoreReport);
assert.equal(verified.scores.current.join('/'), '9/20/45');
assert.equal(verified.scores.candidate.join('/'), '15/20/75');
assert.equal(comparison({ ...stamp, blocktest_verdict: 'same' }, 'active', 'new', false, scoreReport).secondary, true);
assert.equal(comparison({ ...stamp, blocktest_verdict: 'worse' }, 'active', 'new', false, scoreReport).repeat, true);
console.log(results.length + ' comparison scenarios passed');

const done = { state: 'done', kind: 'apply', rc: 0 };
assert.equal(common.applyOutcome(done, 'Готово').children[0].children, 'Стратегия включена');
const named = common.applyOutcome({ ...done, apply_section: 'ytbest_20261122_153012', apply_previous: 'ytbest' }, 'Готово');
assert.match(named.children[1].children, /ytbest_20261122_153012/);
assert.match(named.children[2].children, /выключены: ytbest/);
assert.equal(common.applyOutcome(done, 'Эта стратегия уже используется').children[0].children, 'Эта стратегия уже используется');
const rejected = common.applyOutcome({ ...done, rc: 1 }, 'Вернул. Новый блок не вставлен.');
assert.equal(rejected.children[0].children, 'Применение не завершилось');
assert.equal(rejected.children[3].tag, 'details');
assert.equal(rejected.children[3].children[1].children, 'Вернул. Новый блок не вставлен.');
console.log('4 apply feedback scenarios passed');

const homeSource = join(__dirname, '../../openwrt/luci-app-ytbest/htdocs/luci-static/resources/view/ytbest/home.js');
const home = vm.runInNewContext('String.prototype.format = function (...args) { let i = 0; return this.replace(/%[sd]/g, () => args[i++]); };\n' +
	'(function () {' + readFileSync(homeSource, 'utf8') + '})()', {
	view: { extend: value => value },
	yc: { ...common, mobileNav: () => '', themeButton: () => '' },
	ui: { createHandlerFn: (_, callback) => callback },
	L: { url: route => route },
	E: (tag, attributes, children) => ({ tag, attributes, children }),
	_: text => text,
	localStorage: { getItem: () => null }
});
const status = { ...routine, zapret_running: true };
const audit = '22.11.2026 12:10 site=100 nodes=45 v=ok';
function elements(node) {
	if (Array.isArray(node)) return node.flatMap(elements);
	if (!node || typeof node !== 'object') return [];
	return [node, ...elements(node.children)];
}
const healthy = elements(home.ytbDraw({ st: status, last: audit }));
const byClass = (nodes, name) => nodes.find(node => (node.attributes?.class || '').split(' ').includes(name));
const mainAction = nodes => nodes.filter(node => node.tag === 'button' && (node.attributes?.class || '').split(' ').includes('ytb-primary'));
assert.equal(mainAction(healthy).length, 1);
assert.equal(mainAction(healthy)[0].children, 'Проверить · ~1 мин');
assert.ok(healthy.some(node => node.children === 'Проблема только на iPhone'));
assert.ok(healthy.some(node => node.children === 'Полный подбор'));
assert.ok(healthy.some(node => node.children === 'Проверка роутера'));
assert.ok(healthy.some(node => node.children === 'Видео на iPhone'));
const metrics = byClass(healthy, 'ytb-measurements');
assert.equal(metrics.tag, 'details');
assert.equal(metrics.attributes.open, undefined);
assert.ok(elements(metrics).some(node => node.children === '45%'));
const poor = elements(home.ytbDraw({ st: { ...status, last_check_verdict: 'bad' }, last: audit.replace('v=ok', 'v=bad') }));
assert.equal(mainAction(poor)[0].children, 'Подобрать новую стратегию');
const afterApply = { ...status, apply_epoch: 12, kind: 'apply', state: 'done', rc: 0 };
const iphoneResult = elements(home.ytbDraw({ st: afterApply, last: audit, current: 'ytbest_20261122_172039' }));
assert.equal(mainAction(iphoneResult)[0].children, 'Видео работает');
assert.ok(iphoneResult.some(node => node.children === 'Есть проблема'));
assert.ok(iphoneResult.some(node => node.children === 'Вернуть прежние настройки'));
assert.ok(iphoneResult.some(node => node.children === 'Активная стратегия: ytbest_20261122_172039'));
assert.equal(iphoneResult.some(node => node.tag === 'select'), false);
const edited = elements(home.ytbDraw({ st: { ...status, apply_epoch: 12, apply_conflict: true, config_epoch: 18 }, last: audit }));
assert.ok(edited.some(node => node.tag === 'button' && node.children === 'Проблема только на iPhone' && !node.attributes.disabled));
assert.equal(byClass(edited, 'ytb-measurements'), undefined);
assert.ok(edited.some(node => node.children === 'Настройки изменились после проверки'));
const freshEdited = { ...status, apply_epoch: 12, config_epoch: 18, apply_conflict: true,
	kind: 'check', rc: 0, last_check_epoch: 20, check_elapsed_sec: 75 };
const afterCheck = elements(home.ytbDraw({ st: freshEdited, last: audit }));
assert.ok(afterCheck.some(node => node.children === 'Роутер получил ответ'));
assert.ok(afterCheck.some(node => node.children === 'Сайт 100% · видеосерверы 45%'));
assert.ok(afterCheck.some(node => node.children === 'Автопроверка заняла 75 с.'));
const failedCheck = elements(home.ytbDraw({ st: { ...freshEdited, rc: 1 }, last: audit, log: 'Ошибка запуска' }));
assert.ok(failedCheck.some(node => node.children === 'Проверка не завершилась'));
assert.ok(failedCheck.some(node => node.children === 'Ошибка запуска'));
assert.equal(failedCheck.some(node => node.children === 'Результат замера'), false);
const emptyCheck = elements(home.ytbDraw({ st: freshEdited, last: '' }));
assert.ok(emptyCheck.some(node => node.children === 'Проверка завершилась без итога'));

const checking = elements(home.ytbDraw({ st: { ...status, ...timing, running: true, kind: 'check' }, last: audit }));
assert.ok(checking.some(node => typeof node.children === 'string' && node.children.includes('осталось примерно 35 с')));
assert.equal(checking.filter(node => node.tag === 'button').length, 0);
assert.equal(byClass(checking, 'ytb-measurements'), undefined);
assert.equal(checking.find(node => node.tag === 'progress').attributes.value, undefined);
const late = elements(home.ytbDraw({ st: { ...status, ...timing, now: 1073, running: true, kind: 'check' }, last: audit }));
assert.ok(late.some(node => node.children === 'Прошло 73 с · проверка ещё идёт.'));
assert.equal(late.find(node => node.tag === 'progress').attributes.value, undefined);

const finished = elements(home.ytbDraw({ st: { ...status, kind: 'check', rc: 0, check_elapsed_sec: 68 }, last: audit }));
assert.ok(finished.some(node => node.children === 'Автопроверка заняла 68 с.'));
const restored = elements(home.ytbDraw({ st: { ...afterApply, rc: 1 }, log: 'Вернул. Новый блок не вставлен.', current: 'old' }));
assert.ok(restored.some(node => node.children === 'Прежняя стратегия восстановлена'));
assert.ok(restored.some(node => node.children === 'Активная стратегия: old'));
const searchActive = elements(home.ytbDraw({st: { ...status, running: true, kind: 'fix', zapret_stopped_by_ytbest: true }}));
assert.equal(searchActive.filter(node => node.children === 'Остановить и вернуть Zapret2').length,1);
console.log('35 homepage layout and check result assertions passed');

const searchSource = join(__dirname, '../../openwrt/luci-app-ytbest/htdocs/luci-static/resources/view/ytbest/search.js');
const search = vm.runInNewContext('String.prototype.format = function (...a) { let i=0; return this.replace(/%s/g, () => a[i++]); };' +
	'(function () {' + readFileSync(searchSource, 'utf8').replace(/return view\.extend\([\s\S]*$/, 'return { protocolSummary, searchDecision };') + '})()', {
	yc: common,
	_: text => text
});
const dual = search.protocolSummary('# ytbest-protocols tcp=1 quic=1 q_state=no-client q_ok=0 q_total=0');
assert.equal(dual.state, 'no-client');
assert.equal(dual.tcp && dual.quic, true);
assert.equal(search.protocolSummary('legacy report'), null);
const fresh = { ...compared, state: 'done', kind: 'fix', apply_allowed: true };
assert.equal(search.searchDecision(fresh, scoreReport, null).kind, 'apply');
assert.equal(search.searchDecision(fresh, scoreReport, null).green, true);
assert.equal(search.searchDecision(fresh, scoreReport, dual).green, false);
assert.equal(search.searchDecision({ ...fresh, apply_allowed: false }, scoreReport, dual).kind, 'blocktest');
assert.equal(search.searchDecision({ ...fresh, blocktest_verdict: 'same' }, scoreReport, dual).kind, undefined);
assert.equal(search.searchDecision({ ...fresh, running: true, kind: 'apply' }, scoreReport, dual), null);
const iphoneReady = search.searchDecision({ ...fresh, iphone_candidate: true, blocktest_verdict: 'same' }, scoreReport, dual);
assert.equal(iphoneReady.kind, 'apply');
assert.equal(iphoneReady.label, 'Применить стратегию для iPhone');
assert.equal(search.searchDecision({ ...fresh, iphone_candidate: true, blocktest_verdict: 'same', apply_allowed: false }, scoreReport, dual).kind, undefined);
console.log('12 post-search and protocol display assertions passed');

const fixCalls = [];
const searchView = vm.runInNewContext('(function () {' + readFileSync(searchSource, 'utf8') + '})()', {
	view: { extend: value => value },
	yc: {
		busy: () => false, applyOutcome: () => '', mobileNav: () => '', banners: () => '', progress: () => '', lastJob: () => '',
		confirm: (_, __, ___, ____, accept) => accept(),
		callFix: (...args) => fixCalls.push(args), act: () => {}
	},
	ui: { createHandlerFn: (_, callback) => callback },
	E: (tag, attributes, children) => ({ tag, attributes, children }),
	_: text => text
});
function searchForm() {
	const nodes = elements(searchView.ytbDraw({ st: { state: 'none' } }));
	const iphone = nodes.find(node => node.attributes?.['aria-describedby'] === 'ytb-search-iphone-hint');
	const sniff = nodes.find(node => node.tag === 'input' && node !== iphone);
	const start = nodes.find(node => node.tag === 'button' && node.children === 'Подобрать · ~25 мин');
	iphone.checked = iphone.attributes.checked === '';
	sniff.checked = sniff.attributes.checked === '';
	return { iphone, sniff, start };
}
let form = searchForm();
form.start.attributes.click();
form.iphone.attributes.change({ target: { checked: true } });
form.sniff.attributes.change({ target: { checked: false } });
form = searchForm();
form.start.attributes.click();
assert.deepEqual(fixCalls, [[1, 0], [0, 1]]);
console.log('Ordinary and iPhone search options submit the selected values');
