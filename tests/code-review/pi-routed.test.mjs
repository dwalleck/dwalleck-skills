import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

const load = path => new (async () => {}).constructor('args','runs',readFileSync(new URL(path,import.meta.url),'utf8'));
const spec = load('../../spec-review/scripts/pi-durable.js');
const review = load('../../code-review/scripts/pi-routed.js');
const model='splash-8000/meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K:high';
const common={cwd:'/tmp/tree',model};
const assignment={repo_dir:common.cwd,assignment_id:'a',attempt_id:'t',profile:'sensitive',required_axes:['ticket','correctness'],assigned_axes:['ticket','correctness'],candidate:{head_sha:'abc'}};
const jobs=assignment.assigned_axes.map(key=>({key,task:`Read ${key}`,request_id:key}));
const fake = respond => ({all: async calls => calls.map(call => {
  assert.equal(call.model,model);
  assert.equal(call.writer,false);
  assert.ok(call.task.includes(JSON.stringify(call.schema)), 'worker must see the exact data schema');
  const example = JSON.parse(call.task.split('Example report arguments: ')[1]);
  assert.equal(example.outcome,'ok');
  assert.equal(typeof example.data,'object');
  assert.deepEqual(Object.keys(example.data).sort(), [...call.schema.required].sort());
  assert.match(call.task,/not a JSON string/);
  assert.equal(call.context,'fresh');
  assert.deepEqual(call.tools,['read','grep','find','ls','report']);
  return {key:call.key,ok:true,status:'ok',data:respond(call)};
})});
const base={...common,brief:'brief.md',attempt:'t',references:'refs'};

test('partial coverage keeps only an independent complete report, never an acknowledgment', async () => {
  const result=await spec({...common,assignment,jobs},fake(({key}) => key==='ticket' ? {...assignment,status:'complete',axis:key,findings:[]} : {ack:true}));
  assert.deepEqual(result.map(x=>x.complete),[true,false]);
  assert.equal(result[1].data,null);
  await assert.rejects(spec({...common,assignment,jobs:[jobs[0],jobs[0]]},fake(()=>{})),/Invalid pinned/);
});

test('neither stringified data nor a failed task can count as coverage',async()=>{
  const report={...assignment,axis:'ticket',status:'complete',findings:[]};
  const result=await spec({...common,assignment,jobs},{all:async()=>[
    {key:'ticket',ok:true,status:'ok',data:JSON.stringify(report)},
    {key:'correctness',ok:false,status:'failed',data:{...report,axis:'correctness'}}
  ]});
  assert.deepEqual(result.map(r=>r.data),[null,null]);
});

test('bounded repair dispatches only one reviewer and rejects missing checks',async()=>{
  const args={...base,profile:'repair',binding:{attempt:'t'},ids:['a','b']};
  let count=0;
  await assert.rejects(review(args,fake(({key})=>{
    count++; assert.equal(key,'repair'); return {checks:[{id:'a',evidence:'test'}]};
  })),/Incomplete repair/);
  assert.equal(count,1);
  const proof={checks:args.ids.map(id=>({id,evidence:'test'})),regressionEvidence:'green',negativeControlEvidence:'red'};
  for(const key of ['regressionEvidence','negativeControlEvidence']) {
    await assert.rejects(review(args,fake(()=>({...proof,[key]:'  '}))),/Incomplete repair evidence/);
  }
});

test('audit retains per-stage evidence, verifies duplicates once, sweeps only at max',async()=>{
  const f={file:'x',line:2,category:'correctness',summary:'broken',failure_scenario:'test'};
  const keys=[];
  const args={...base,profile:'audit',level:'max',policy:'max',angles:['a','b'],cap:8};
  const result=await review(args,fake(({key})=>{
    keys.push(key);
    if (key==='vote-0') return {vote:'CONFIRMED',evidence:'proof'};
    return {findings:key==='sweep'?[]:[f]};
  }));
  assert.deepEqual(keys,['a','b','vote-0','sweep']);
  assert.equal(result.kept.length,1);
  assert.equal(result.kept[0].evidence,'proof');
  await assert.rejects(review(args,{all:async()=>[]}),/Incomplete review/);
  const clean=await review({...args,level:'medium'},fake(()=>({findings:[]})));
  assert.deepEqual(clean.sweep,[]);
});
