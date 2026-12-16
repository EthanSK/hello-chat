// The pairing request contains no secret. Pin the certificate returned at the
// physical button press before sending the app key on any subsequent request.
import assert from 'node:assert/strict';
import {isIPv4} from 'node:net';
import {connect} from 'node:tls';
import {Agent,request} from 'node:https';

export function local(address){
  return (typeof address==="string" && /^[a-z0-9][a-z0-9-]{0,62}\.local$/i.test(address)) || isIPv4(address) && /^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)/.test(address);
}
export function transport(config){
  const hostname=config.bridge_ip;
  assert(local(hostname));
  // Bonjour can return an unscoped link-local IPv6 address that stalls until
  // the request deadline. Resolve the saved name over IPv4 on every new
  // connection; never pin a DHCP address or change the bridge's trust policy.
  // Found and fixed by GPT-6.1 Sol.
  const family=4;
  if(!config.certificate){
    // A configured, externally owned transport may have its own trust policy.
    assert(config.external===true);
    return {hostname,family,rejectUnauthorized:false};
  }
  const agent=new Agent({keepAlive:false});
  agent.createConnection=(options,done)=>{
    const socket=connect({...options,family,rejectUnauthorized:false,host:hostname});
    const fail=error=>{socket.destroy();done(error)};
    socket.once('error',fail);
    socket.once('secureConnect',()=>{
      socket.off('error',fail);
      if(socket.getPeerCertificate().fingerprint256!==config.certificate)return fail(Error('Bridge changed'));
      done(null,socket);
    });
  };
  return {hostname,family,agent};
}
export function api(config,resource,body){
  return new Promise((resolve,reject)=>{
    const req=request({...transport(config),path:'/clip/v2/resource/'+resource,
      method:body?'PUT':'GET',signal:AbortSignal.timeout(3500),
      headers:{'hue-application-key':config.app_key,'content-type':'application/json'}},res=>{
      let data='';res.on('data',b=>{data+=b;if(data.length>8388608)res.destroy(Error('Response too large'))});res.on('error',reject);
      res.on('end',()=>{try{
        const result=JSON.parse(data);
        if(res.statusCode!==200 || result.errors.length || !Array.isArray(result.data) ||
          (body && result.data[0]?.rid!==resource.split('/')[1]))throw Error('Bridge unavailable');
        resolve(result.data);
      }catch(err){reject(err)}});
    });
    req.on('error',reject);req.end(body?JSON.stringify(body):undefined);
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
