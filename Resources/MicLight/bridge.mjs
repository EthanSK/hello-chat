// The pairing request contains no secret. Pin the certificate returned at the
// physical button press before sending the app key on any subsequent request.
import assert from 'node:assert/strict';
import {isIPv4} from 'node:net';
import {connect} from 'node:tls';
import {Agent,request} from 'node:https';
import {lookup} from 'node:dns';

export function local(address){
  return (typeof address==="string" && /^[a-z0-9][a-z0-9-]{0,62}\.local$/i.test(address)) || isIPv4(address) && /^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)/.test(address);
}
export function transport(config){
  const hostname=config.bridge_ip;
  assert(local(hostname));
  const connection={hostname,lookup:bridgeLookup,autoSelectFamily:true};
  if(!config.certificate){
    // A configured, externally owned transport may have its own trust policy.
    assert(config.external===true);
    return {...connection,rejectUnauthorized:false};
  }
  const agent=new Agent({keepAlive:false});
  agent.createConnection=(options,done)=>{
    const socket=connect({...options,...connection,rejectUnauthorized:false,host:hostname});
    const fail=error=>{socket.destroy();done(error)};
    socket.once('error',fail);
    socket.once('secureConnect',()=>{
      socket.off('error',fail);
      if(socket.getPeerCertificate().fingerprint256!==config.certificate)return fail(Error('Bridge changed'));
      done(null,socket);
    });
  };
  return {...connection,agent};
}
// Bonjour can return link-local IPv6 without the required interface scope.
// Exclude only that unusable route; let Node choose between the remaining
// IPv4 and IPv6 addresses, resolving the saved name for every new connection.
// Never pin a DHCP address. Found and fixed by GPT-6.1 Sol.
function bridgeLookup(hostname,options,callback){
  lookup(hostname,{...options,all:true},(error,addresses)=>{
    if(error)return callback(error);
    const usable=addresses.filter(a=>!/^fe[89ab][0-9a-f]:/i.test(a.address)||a.address.includes('%'));
    if(!usable.length)return callback(Object.assign(new Error('No usable bridge address'),{code:'ENOTFOUND'}));
    if(options.all)callback(null,usable);
    else callback(null,usable[0].address,usable[0].family);
  });
}
export function api(config,resource,body){
  return new Promise((resolve,reject)=>{
    const started=performance.now(),method=body?'PUT':'GET';
    let phase='connecting',bytes=0,status;
    // Keep connection evidence without retaining credentials, payloads or IDs.
    // Found and fixed by GPT-6.1 Sol.
    const fail=error=>{
      error.bridgeRequest={method,resource:resource.split('/')[0],phase,bytes,status,
        elapsedMs:Math.round(performance.now()-started)};
      reject(error);
    };
    const req=request({...transport(config),path:'/clip/v2/resource/'+resource,
      method,signal:AbortSignal.timeout(3500),
      headers:{'hue-application-key':config.app_key,'content-type':'application/json'}},res=>{
      phase='response';status=res.statusCode;
      let data='';res.on('data',b=>{bytes+=b.length;data+=b;if(data.length>8388608)res.destroy(Error('Response too large'))});res.on('error',fail);
      res.on('end',()=>{try{
        const result=JSON.parse(data);
        if(res.statusCode!==200 || result.errors.length || !Array.isArray(result.data) ||
          (body && result.data[0]?.rid!==resource.split('/')[1]))throw Error('Bridge unavailable');
        resolve(result.data);
      }catch(err){fail(err)}});
    });
    req.on('socket',socket=>{
      if(socket.connecting){
        socket.once('connect',()=>{phase='tls'});
        socket.once('secureConnect',()=>{phase='request'});
      }else if(socket.secureConnecting){
        phase='tls';socket.once('secureConnect',()=>{phase='request'});
      }else phase='request';
    });
    req.on('error',fail);req.end(body?JSON.stringify(body):undefined);
  });
}
export function pair(bridge_ip){
  assert(local(bridge_ip));
  return new Promise((resolve,reject)=>{
    const req=request({hostname:bridge_ip,path:'/api',method:'POST',agent:false,
      signal:AbortSignal.timeout(4500),rejectUnauthorized:false,
      headers:{'content-type':'application/json'}},res=>{
      const certificate=res.socket.getPeerCertificate().fingerprint256;
      let data='';
      res.on('data',part=>{data+=part;if(data.length>4096)res.destroy(Error('Response too large'))});
      res.on('error',reject);
      res.on('end',()=>{try{
        const app_key=JSON.parse(data)?.[0]?.success?.username;
        assert(res.statusCode===200 && typeof certificate==='string' && certificate.length===95);
        assert(typeof app_key==='string' && /^[A-Za-z0-9_-]{10,128}$/.test(app_key));
        resolve({bridge_ip,certificate,app_key});
      }catch(err){reject(err)}});
    });
    req.on('error',reject);
    req.end(JSON.stringify({devicetype:'HelloChat#MicLight'}));
  });
}
