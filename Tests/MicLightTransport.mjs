// Offline connection regression checks for scripts/test.sh. No bridge, keys or
// lighting commands are used. — GPT-6.1 Sol
import test from 'node:test';
import assert from 'node:assert/strict';
import tls from 'node:tls';
import {syncBuiltinESMExports} from 'node:module';
import {EventEmitter} from 'node:events';
import {transport} from '../Resources/MicLight/bridge.mjs';

test('Bonjour requests retain the name and select IPv4 for every connection and trust mode',()=>{
  for(const certificate of [undefined,'expected fingerprint']){
    const options=transport({bridge_ip:'hue-test.local',external:true,certificate});
    assert.equal(options.hostname,'hue-test.local');
    assert.equal(options.family,4);
    if(!certificate){assert.equal(options.rejectUnauthorized,false);continue}
    const original=tls.connect,connections=[];
    tls.connect=opts=>{
      connections.push(opts);
      const socket=new EventEmitter();socket.destroy=()=>{};
      socket.getPeerCertificate=()=>({fingerprint256:certificate});
      queueMicrotask(()=>socket.emit('secureConnect'));
      return socket;
    };
    syncBuiltinESMExports();
    try{
      options.agent.createConnection({family:6},()=>{});
      options.agent.createConnection({family:6},()=>{});
      assert.deepEqual(connections.map(o=>[o.host,o.family]),[
        ['hue-test.local',4],['hue-test.local',4]]);
    }finally{tls.connect=original;syncBuiltinESMExports();options.agent.destroy()}
  }
});

test('Numeric private bridges remain supported and foreign destinations remain rejected',()=>{
  assert.equal(transport({bridge_ip:'192.168.1.2',external:true}).hostname,'192.168.1.2');
  for(const bridge_ip of ['example.com','8.8.8.8','fe80::1234'])
    assert.throws(()=>transport({bridge_ip,external:true}));
  assert.throws(()=>transport({bridge_ip:'hue-test.local'}));
});
