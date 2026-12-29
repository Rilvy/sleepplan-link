import assert from 'node:assert/strict';
import { cleanCommand, cleanAck } from '../Protocol/sleepplan-protocol.mjs';
import { SleepPlanService } from '../Protocol/sleepplan-service.mjs';
import { readFileSync } from 'node:fs';
const lines=readFileSync(0,'utf8').trim().split('\n').map(t=>JSON.parse(t));
const q=[];
const s=new SleepPlanService({connected:()=>true,send:(_,v)=>q.push(v),now:()=>1000000});
s.bind({id:'peer',endsAt:1500000});
const report=[];
for(let i=0;i<lines.length;i+=2) {
  const cmd=cleanCommand(lines[i]);
  const ack=cleanAck(lines[i+1]);
  assert(cmd); assert(ack);
  assert.equal(ack.command_id,cmd.command_id);
  assert.equal(s.submit('peer',cmd).code,i===2?200:202);
  assert(s.acceptAck(ack, 'peer'));
  report.push([s.status().command.state, s.status().status.phase, s.status().status.end??0]);
}
console.log(report);
assert.deepEqual(report,[['acknowledged','confirming',1480],['acknowledged','confirming',1480],['acknowledged','confirming',1540],['failed','confirming',1540],['acknowledged','cancelled',0]]);
assert.equal(q.length,4)
