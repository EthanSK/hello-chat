// Offline connection regression checks for scripts/test.sh. No bridge, keys or
// lighting commands are used. — GPT-6.1 Sol
import test from 'node:test';
import assert from 'node:assert/strict';
import tls from 'node:tls';
import https from 'node:https';
import dns from 'node:dns';
import {syncBuiltinESMExports} from 'node:module';
import {EventEmitter} from 'node:events';
import {transport,api} from '../Resources/MicLight/bridge.mjs';

test('Bonjour requests retain the name and address selection in every connection and trust mode',()=>{
  for(const certificate of [undefined,'expected fingerprint']){
    const options=transport({bridge_ip:'hue-test.local',external:true,certificate});
    assert.equal(options.hostname,'hue-test.local');
    assert.equal(options.autoSelectFamily,true);
    assert.equal(typeof options.lookup,'function');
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
      options.agent.createConnection({},()=>{});
      options.agent.createConnection({},()=>{});
      assert.deepEqual(connections.map(o=>[o.host,o.autoSelectFamily,o.lookup]),[
        ['hue-test.local',true,options.lookup],['hue-test.local',true,options.lookup]]);
    }finally{tls.connect=original;syncBuiltinESMExports();options.agent.destroy()}
  }
});

test('Only unusable link-local addresses are filtered, preserving working IPv6 and IPv4 fallback',async()=>{
  const original=dns.lookup;
  let calls=0,addresses=[{address:'fe80::1234',family:6},{address:'fd00::2',family:6},
    {address:'192.168.1.2',family:4},{address:'fe80::1234%en0',family:6}];
  dns.lookup=(host,opts,cb)=>{calls++;assert.equal(opts.all,true);cb(null,addresses)};
  syncBuiltinESMExports();
  try{
    const options=transport({bridge_ip:'hue-test.local',external:true});
    const resolve=()=>new Promise((yes,no)=>options.lookup(options.hostname,{all:true},(e,a)=>e?no(e):yes(a)));
    assert.deepEqual(await resolve(),addresses.slice(1));
    addresses=[{address:'192.168.1.3',family:4}];assert.deepEqual(await resolve(),addresses);
    addresses=[{address:'fe80::1234',family:6}];await assert.rejects(resolve(),{code:'ENOTFOUND'});
    assert.equal(calls,3);
  }finally{dns.lookup=original;syncBuiltinESMExports()}
});

test('Numeric private bridges remain supported and foreign destinations remain rejected',()=>{
  assert.equal(transport({bridge_ip:'192.168.1.2',external:true}).hostname,'192.168.1.2');
  for(const bridge_ip of ['example.com','8.8.8.8','fe80::1234'])
    assert.throws(()=>transport({bridge_ip,external:true}));
  assert.throws(()=>transport({bridge_ip:'hue-test.local'}));
});

test('Request failures identify the phase without saving the app key, lamp ID or body',async()=>{
  const original=https.request;
  https.request=()=>{
    const req=new EventEmitter();
    req.end=()=>queueMicrotask(()=>{
      const socket=new EventEmitter();socket.connecting=true;
      req.emit('socket',socket);socket.emit('connect');socket.emit('secureConnect');
      req.emit('error',new Error('Aborted',{cause:new DOMException('Deadline','TimeoutError')}));
    });
    return req;
  };
  syncBuiltinESMExports();
  try{
    await assert.rejects(api({bridge_ip:'hue-test.local',external:true,app_key:'secret-key'},
      'light/private-lamp',{dimming:{brightness:47}}),error=>{
      assert.equal(error.bridgeRequest.phase,'request');assert.equal(error.bridgeRequest.method,'PUT');
      assert.equal(error.bridgeRequest.resource,'light');assert.equal(error.bridgeRequest.bytes,0);
      assert.doesNotMatch(JSON.stringify(error.bridgeRequest),/secret-key|private-lamp|brightness/);
      return true;
    });
  }finally{https.request=original;syncBuiltinESMExports()}
});

test('Diagnostics do not add connection listeners to reused TLS sockets',async()=>{
  const original=https.request,socket=new EventEmitter();socket.connecting=false;
  https.request=()=>{
    const req=new EventEmitter();
    req.end=()=>queueMicrotask(()=>{req.emit('socket',socket);req.emit('error',new Error('test'))});
    return req;
  };
  syncBuiltinESMExports();
  try{
    for(let i=0;i<20;i++)await assert.rejects(api({bridge_ip:'hue-test.local',external:true},'light'));
    assert.equal(socket.listenerCount('connect'),0);assert.equal(socket.listenerCount('secureConnect'),0);
  }finally{https.request=original;syncBuiltinESMExports()}
});
