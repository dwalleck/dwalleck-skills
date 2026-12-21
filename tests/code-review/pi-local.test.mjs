import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

const read = path => readFileSync(new URL(path,import.meta.url),'utf8');
const local = new Function(`${read('../../repo-toolkit/scripts/PiLocalReport.js')}\nreturn localReviewRuns;`)();
const workflow = path => new (async()=>{}).constructor('args','runs',read(path));
const review = workflow('../../spec-review/scripts/pi-durable.js');
const code = workflow('../../code-review/scripts/pi-routed.js');
const common = {cwd:'/tree',model:'local/glimmer:high'};
const assignment = {repo_dir:'/tree',profile:'sensitive',required_axes:['ticket','correctness'],assigned_axes:['ticket','correctness'],assignment_id:'a',attempt_id:'b',candidate:{head_sha:'abc'}};
const jobs = assignment.assigned_axes.map(key=>({key,task:'Review',request_id:key}));
const result = axis => ({version:2,profile:'sensitive',axis,assignment_id:'a',attempt_id:'b',candidate:{head_sha:'abc'},status:'complete',reason:'',findings:[]});
const mock = respond => ({all:async calls=>calls.map(({key,schema})=>{
  assert.deepEqual(schema.type,['object','string']);
  return {key,status:'ok',ok:true,data:respond(key)};
})});

test('local reports accept native objects and one JSON layer without losing a sibling',async()=>{
  const run = value=>review({...common,assignment,jobs},local(mock(key=>key==='ticket'?result(key):value)));
  const valid=result('correctness');
  const rows=await run(JSON.stringify(valid));
  assert.deepEqual(rows.map(r=>r.data),[result('ticket'),valid]);
  for(const bad of ['{','null','[]',JSON.stringify(JSON.stringify(valid)),JSON.stringify({...valid,extra:1}),
    JSON.stringify({...valid,candidate:{head_sha:'stale'}}),JSON.stringify({...valid,reason:undefined}),
    JSON.stringify({...valid,findings:[{evidence:2}]}),JSON.stringify({...valid,status:'incomplete',reason:'missing input'})]) {
    assert.deepEqual((await run(bad)).map(r=>r.complete),[true,false]);
  }
});

test('audit rejects invalid nested types and invalid votes before synthesis',async()=>{
  const args={...common,profile:'audit',level:'medium',policy:'precision',cap:3,angles:['a'],brief:'brief',references:'refs',attempt:'t'};
  const run=(line,vote)=>code(args,local(mock(key=>JSON.stringify(key==='a'?
    {findings:[{file:'f',line,category:'correctness',summary:'s',failure_scenario:'case'}]}:{vote,evidence:'proof'}))));
  assert.equal((await run(1,'CONFIRMED')).kept.length,1);
  for(const line of [0,1.5,'1']) await assert.rejects(run(line,'CONFIRMED'),/Incomplete review stage/);
  await assert.rejects(run(1,'UNKNOWN'),/Incomplete review stage/);
});

test('repair retains exact binding and requires all checks after decoding',async()=>{
  const binding={attempt:'t',head:'pin'};
  const args={...common,profile:'repair',binding,ids:['1'],brief:'brief',references:'refs',attempt:'t'};
  const run=changes=>code(args,local(mock(()=>JSON.stringify({binding,checks:[{id:'1',verdict:'OPEN',evidence:'proof'}],regressionEvidence:'proof',negativeControlEvidence:'proof',findings:[],...changes}))));
  assert.equal((await run({})).checks[0].verdict,'OPEN');
  await assert.rejects(run({binding:{...binding,head:'foreign'}}),/Incomplete review stage/);
  await assert.rejects(run({checks:[]}),/Incomplete repair checks/);
});
