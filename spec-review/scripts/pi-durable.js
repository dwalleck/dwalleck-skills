// Workflow body for pi-durable-subagents. Return independent reports even when a sibling fails.
const { assignment, cwd, model, jobs } = args;
const axes = { ticket: ['ticket'], sensitive: ['ticket','correctness'], foundation: ['foundation'], integration: ['spec','standards'] };
const required = axes[assignment.profile];
if (!required || !cwd || cwd !== assignment.repo_dir || !/^[^\s/]+\/[^\s]+$/.test(model) ||
    !Array.isArray(jobs) || !jobs.length || new Set(jobs.map(j => j.key)).size !== jobs.length ||
    JSON.stringify(required) !== JSON.stringify(assignment.required_axes) ||
    JSON.stringify(jobs.map(j => j.key)) !== JSON.stringify(assignment.assigned_axes) ||
    jobs.some(j => !required.includes(j.key) || !j.task || !j.request_id)) throw new Error('Invalid pinned Pi assignment');
const text = {type:'string'};
const record = properties => ({type:'object', properties, required:Object.keys(properties), additionalProperties:false});
const fixed = value => ({type:'string', enum:[value]});
const finding = record({category:text, verdict:text, location:text, requirement:text, scenario:text, evidence:text});
const candidate = record(Object.fromEntries(Object.entries(assignment.candidate).map(([k,v]) => [k,fixed(v)])));
// Durable validates data against the pinned schema but exposes it as unknown to the model.
function reportTask(task, schema, example) {
  return `${task}
Finish by calling the report tool, not by writing a file or answering in prose. Use outcome "ok" when the review ran, even for blocking defects. Put the actual findings in data. Pass data as a nested object, not a JSON string. Include all required fields and no extra keys. Replace example content with your own evidence.
Exact JSON Schema for data: ${JSON.stringify(schema)}
Example report arguments: ${JSON.stringify({outcome:'ok',data:example})}`;
}
const results = await runs.all(jobs.map(({key,task}) => {
  const schema = record({version:{type:'integer',enum:[2]}, profile:fixed(assignment.profile), axis:fixed(key),
    assignment_id:fixed(assignment.assignment_id), attempt_id:fixed(assignment.attempt_id), candidate,
    status:{type:'string',enum:['complete','incomplete']}, reason:text, findings:{type:'array',items:finding}});
  const example = {version:2, profile:assignment.profile, axis:key, assignment_id:assignment.assignment_id,
    attempt_id:assignment.attempt_id, candidate:assignment.candidate, status:'complete',reason:'',findings:[]};
  return {key, task:reportTask(task,schema,example), cwd, model, agent:'reviewer', writer:false,
    isolation:'none', context:'fresh', tools:['read','grep','find','ls','report'], schema};
}));
if (results.length !== jobs.length) throw new Error('Unreconciled review batch');
return results.map(({key,ok,status,data},i) => {
  if (key !== jobs[i].key) throw new Error('Mismatched worker');
  const valid = ok && status === 'ok' && data?.axis === key && data.attempt_id === assignment.attempt_id &&
    data.assignment_id === assignment.assignment_id && data.status === 'complete' && Array.isArray(data.findings);
  return {key,request_id:jobs[i].request_id,complete:!!valid,data:valid ? data : null};
});
