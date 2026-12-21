import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

// Durable evaluates a workflow body with injected args and runs, not an ES module.
const AsyncFunction = (async () => {}).constructor;
const source = readFileSync(new URL('../../code-review/scripts/pi-durable.js', import.meta.url), 'utf8');
const run = new AsyncFunction('args', 'runs', source);
const job = {key: 'repair', task: 'Check C1 and C2 against the previous report'};
const args = {stage: 'repair', cwd: '/fixture', findingIds: ['C1', 'C2'], jobs: [job]};
const c1 = {id: 'C1', verdict: 'RESOLVED', evidence: 'Negative control now fails on an omitted field.'};
const c2 = {id: 'C2', verdict: 'OPEN', evidence: 'The empty batch still bypasses the guard.'};
const report = {checks: [c2, c1], regressionEvidence: 'Checked both callers of the new guard.', findings: []};
const reply = data => ({all: async () => [{key: job.key, status: 'ok', ok: true, data}]});

test('one read-only reviewer covers the batch and preserves unresolved verdicts', async () => {
  const calls = [];
  const result = await run(args, {all: async jobs => {
    calls.push(...jobs);
    return reply(report).all();
  }});
  assert.equal(calls.length, 1);
  const [worker] = calls;
  assert.equal(worker.agent, 'reviewer');
  assert.equal(Object.hasOwn(worker, 'model'), false);
  assert.equal(worker.writer, false);
  assert.equal(worker.task, job.task);
  assert.deepEqual(worker.tools, ['read', 'grep', 'find', 'ls', 'ask', 'report']);
  const check = worker.schema.properties.checks.items;
  assert.deepEqual(check.properties.id.enum, ['C1', 'C2']);
  assert.deepEqual(check.properties.verdict.enum, ['RESOLVED', 'OPEN', 'UNCERTAIN']);
  assert.deepEqual(result, [{key: 'repair', data: report}]);
});

test('Lens adds only read-only inspection tools to every review stage', async () => {
  const tools = ['read', 'grep', 'find', 'ls', 'ask', 'report'];
  for (const stage of ['find', 'verify', 'sweep', 'repair']) {
    const data = stage === 'repair' ? report : stage === 'verify'
      ? {vote: 'CONFIRMED', evidence: 'Guard.cs:4 bypasses empty batches.'} : {findings: []};
    const calls = [];
    await run({...args, stage, lens: true}, {all: async jobs => {
      calls.push(...jobs);
      return reply(data).all();
    }});
    assert.equal(calls.length, 1, stage);
    assert.equal(calls[0].writer, false, stage);
    assert.deepEqual(calls[0].tools, [...tools, 'symbol_search', 'read_symbol', 'read_enclosing', 'module_report'], stage);
  }
});

const models = {
  find: 'first/finder:high', verify: 'second/verifier', sweep: 'third/sweep', repair: 'fourth/repair'
};

test('every reviewer uses the concrete model pinned for its stage', async () => {
  for (const [stage, model] of Object.entries(models)) {
    const jobs = stage === 'verify' || stage === 'find' ? [job, {...job, key: 'other'}] : [job];
    const data = stage === 'verify' ? {vote: 'REFUTED', evidence: 'Guard.cs:4 rejects empty batches.'}
      : stage === 'repair' ? report : {findings: []};
    await run({...args, stage, models, jobs}, {all: async calls => {
      assert.deepEqual(calls.map(c => c.model), jobs.map(() => model), stage);
      return calls.map(({key}) => ({key, status: 'ok', ok: true, data}));
    }});
  }
});

test('invalid routes stop before any dispatch, including a missing later stage', async () => {
  const noDispatch = {all: () => assert.fail('unexpected dispatch')};
  for (const invalid of [null, {}, {find: models.find}, {...models, typo: 'first/model'},
    ...['', 'pool', 'first/', '/model', 'first/model second/model', 42].map(verify => ({...models, verify}))]) {
    await assert.rejects(run({...args, stage: 'find', models: invalid}, noDispatch), /models/);
  }
});

test('ambiguous assignments fail before dispatch', async () => {
  const noDispatch = {all: () => assert.fail('unexpected dispatch')};
  await assert.rejects(run({...args, jobs: [job, {...job, key: 'extra'}]}, noDispatch), /one fresh repair/);
  for (const findingIds of [undefined, [], [' '], ['C1', 'C1']]) {
    await assert.rejects(run({...args, findingIds}, noDispatch), /unique repair finding IDs/);
  }
});

test('incomplete or duplicate coverage cannot stand in for a repair check', async () => {
  await assert.rejects(run(args, reply(undefined)), /Incomplete review/);
  await assert.rejects(run(args, reply({...report, checks: [c1]})), /Incomplete repair/);
  for (const invalid of [c1, {...c2, id: 'C9'}, {...c2, evidence: ' '}]) {
    await assert.rejects(run(args, reply({...report, checks: [c1, invalid]})), /repair:/);
  }
  await assert.rejects(run(args, reply({...report, regressionEvidence: ''})), /Incomplete repair/);
});

test('repair reports retain new regressions and reject unsupported findings', async () => {
  const issue = {file: 'Guard.cs', line: 4, summary: 'Wrong branch', category: 'correctness',
    failure_scenario: 'Valid empty input now throws.'};
  const data = {...report, findings: [issue]};
  const [result] = await run(args, reply(data));
  assert.deepEqual(result.data.findings, [issue]);
  await assert.rejects(run(args, reply({...report, findings: [{...issue, line: 0}]})), /Missing review evidence/);
});
