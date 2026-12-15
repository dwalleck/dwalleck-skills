// Durable Subagents workflow body. Root owns the diff, deduplication and verdict policy.
// Each invocation is one independent batch, not a ticket or an approval.
const { stage, jobs, cwd } = args;
if (!['find', 'verify', 'sweep'].includes(stage) || !cwd || !Array.isArray(jobs) || !jobs.length)
  throw new Error('Expected a review stage, checkout and nonempty jobs');
if (stage === 'sweep' && jobs.length !== 1) throw new Error('Use one fresh gap reviewer');
if (new Set(jobs.map(j => j.key)).size !== jobs.length || jobs.some(j => !j.key || !j.task))
  throw new Error('Every job needs a unique key and task');

const text = { type: 'string' };
const record = properties => ({type: 'object', properties, required: Object.keys(properties), additionalProperties: false});
const finding = record({file: text, line: {type: 'integer'}, summary: text, failure_scenario: text, category: text});
const schema = stage === 'verify'
  ? record({vote: {type: 'string', enum: ['CONFIRMED', 'PLAUSIBLE', 'REFUTED']}, evidence: text})
  : record({findings: {type: 'array', items: finding}});
const results = await runs.all(jobs.map(({key, task}) => ({
  key, task, agent: 'reviewer', cwd, isolation: 'none', writer: false,
  tools: ['read', 'grep', 'find', 'ls', 'ask', 'report'], schema
})));
// A resumed call can finish normally with just an acknowledgment. Require a report.
const blank = x => typeof x !== 'string' || !x.trim();
if (results.length !== jobs.length) throw new Error('Incomplete review batch');
return results.map(({key, ok, status, data}, i) => {
  if (!ok || status !== 'ok' || key !== jobs[i].key || !data) throw new Error(`Incomplete review ${jobs[i].key}: ${status}`);
  if (stage === 'verify' ? blank(data.evidence) : data.findings.some(f =>
      f.line < 1 || [f.file, f.summary, f.failure_scenario, f.category].some(blank)))
    throw new Error(`Missing review evidence: ${key}`);
  return {key, data};
});
