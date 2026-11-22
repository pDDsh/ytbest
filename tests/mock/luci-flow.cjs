const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');

const source = join(__dirname, '../../openwrt/luci-app-ytbest/htdocs/luci-static/resources/ytbest/common.js');
const common = vm.runInNewContext('(function () {' + readFileSync(source, 'utf8') + '})()', {
	baseclass: { extend: value => value },
	rpc: { declare: () => () => {} },
	_: text => text
});

const routine = { state: 'done', last_check_epoch: 10, last_check_verdict: 'ok', has_base: true };
const candidate = { ...routine, last_check_verdict: 'bad', report_epoch: 20, block_epoch: 20 };
const compared = { ...candidate, blocktest_epoch: 25, blocktest_verdict: 'better' };
const cases = [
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
