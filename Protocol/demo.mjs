import { mockPair, samplePlan, summary } from './mock.mjs';
const {service, queue, peer, setOnline, step, acknowledge} = mockPair();
setOnline(false);
console.log('1.', service.submit(peer, samplePlan()).body.command.state);
setOnline(true); step(3);
console.log('2.', service.status().command.state);
step(3); acknowledge(queue[1]);
console.log('3.', service.status().command.state, '· attempts',queue.length,
            '· applied',service.status().status.applied_phase);
console.log('4. synthetic record coverage', summary().rolling_3_day.coverage);
