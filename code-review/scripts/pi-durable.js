// Durable Subagents workflow body. Root owns the diff, deduplication and verdict policy.
// Each invocation is one independent batch, not a ticket or an approval.
const { stage, jobs, cwd, findingIds, models } = args;
const stages = ['find', 'verify', 'sweep', 'repair'];
const blank = x => typeof x !== 'string' || !x.trim();
if (!stages.includes(stage) || !cwd || !Array.isArray(jobs) || !jobs.length)
  throw new Error('Expected a review stage, checkout and nonempty jobs');
// Validate the entire route up front: a missing later stage must not inherit the host model.
if (models !== undefined && (!models || Object.keys(models).length !== stages.length ||
    stages.some(s => typeof models[s] !== 'string' || !/^[^\s/]+\/[^\s/][^\s]*$/.test(models[s]))))
  throw new Error('Expected models with a concrete provider/id for find, verify, sweep and repair');
if ((stage === 'sweep' || stage === 'repair') && jobs.length !== 1)
  throw new Error(`Use one fresh ${stage} reviewer`);
if (stage === 'repair' && (!Array.isArray(findingIds) || !findingIds.length || findingIds.some(blank) ||
    new Set(findingIds).size !== findingIds.length))
  throw new Error('Expected unique repair finding IDs from the prior report');
if (new Set(jobs.map(j => j.key)).size !== jobs.length || jobs.some(j => !j.key || !j.task))
  throw new Error('Every job needs a unique key and task');

const text = { type: 'string' };
const record = properties => ({type: 'object', properties, required: Object.keys(properties), additionalProperties: false});
const finding = record({file: text, line: {type: 'integer'}, summary: text, failure_scenario: text, category: text});
const findings = {type: 'array', items: finding};
let schema = record({findings});
if (stage === 'verify') {
  schema = record({vote: {type: 'string', enum: ['CONFIRMED', 'PLAUSIBLE', 'REFUTED']}, evidence: text});
} else if (stage === 'repair') {
  const check = record({id: {type: 'string', enum: findingIds},
    verdict: {type: 'string', enum: ['RESOLVED', 'OPEN', 'UNCERTAIN']}, evidence: text});
  schema = record({checks: {type: 'array', items: check}, regressionEvidence: text, findings});
}
const tools = ['read', 'grep', 'find', 'ls', 'ask', 'report'];
// The Lens loader can enable writes; lsp_navigation itself can apply edits.
if (args.lens === true) tools.push('symbol_search', 'read_symbol', 'read_enclosing', 'module_report');
const results = await runs.all(jobs.map(({key, task}) => ({
  key, task, agent: 'reviewer', cwd, isolation: 'none', writer: false, tools, schema,
  ...(models === undefined ? {} : {model: models[stage]})
})));
// A resumed call can finish normally with just an acknowledgment. Require a report.
if (results.length !== jobs.length) throw new Error('Incomplete review batch');
return results.map(({key, ok, status, data}, i) => {
  if (!ok || status !== 'ok' || key !== jobs[i].key || !data) throw new Error(`Incomplete review ${jobs[i].key}: ${status}`);
  if (stage === 'verify' ? blank(data.evidence) : data.findings.some(f =>
      f.line < 1 || [f.file, f.summary, f.failure_scenario, f.category].some(blank)))
    throw new Error(`Missing review evidence: ${key}`);
  if (stage === 'repair') {
    const remaining = new Set(findingIds);
    for (const check of data.checks) {
      if (!remaining.delete(check.id) || blank(check.evidence))
        throw new Error(`Unexpected, duplicate or unsupported repair: ${check.id}`);
    }
    if (remaining.size || blank(data.regressionEvidence)) throw new Error(`Incomplete repair evidence: ${key}`);
  }
  return {key, data};
});
