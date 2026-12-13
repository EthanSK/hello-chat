import {get} from 'node:https';
import {transport} from './bridge.mjs';
import {createInterface} from 'node:readline';
export function takeover(e,ids) {
  if(e.button?.button_report?.event || e.relative_rotary?.rotary_report?.action)return 'dial';
  if(e.type==='scene' && e.status?.last_recall && e.status.active!=='inactive')return 'scene';
  if(e.type!=='light'||!ids.has(e.id))return false;
  if(e.on?.on===false)return 'off';
  if(e.color_temperature?.mirek!=null && e.color_temperature.mirek_valid!==false)return 'white light';
  const effect=e.effects_v2?.status?.effect??e.effects?.effect;
  return effect && effect!=='no_effect'?'effect':false;
}
export function handle(event,ids,stop){
  const reason=takeover(event,ids);
  if(reason)stop.abort(reason);
}
// Recheck the dial and scene recall timestamps across a connection gap.
export function controls(resources){
  return resources.map(r=>[r.id,r.button?.button_report?.updated??r.relative_rotary?.rotary_report?.updated??r.status?.last_recall])
    .filter(([,t])=>t).sort(([a],[b])=>a.localeCompare(b)).map(v=>v.join(' ')).join('\n');
}
export function listen(config,ids,stop,link,observe=()=>{}) {
  const {signal}=link;
  return new Promise((resolve,reject)=>{
    const lost=()=>{link.abort('connection');reject(Error('stream unavailable'))};
    const req=get({...transport(config),path:'/eventstream/clip/v2',signal,
      headers:{accept:'text/event-stream','hue-application-key':config.app_key}},res=>{
      clearTimeout(timeout);
      if(res.statusCode!==200){res.resume();lost();return}
      const input=createInterface({input:res,crlfDelay:Infinity});
      input.on('line',line=>{
        if(!line.startsWith('data:') || signal.aborted)return;
        try{
          for(const envelope of JSON.parse(line.slice(5))) for(const e of envelope.data){
            handle(e,ids,stop);
            observe(e);
          }
        }catch{lost()}
      });
      input.on('close',lost);input.on('error',lost);res.on('error',lost);resolve();
    });
    const timeout=setTimeout(()=>req.destroy(Error('stream timeout')),4500);
    req.setTimeout(45000,()=>req.destroy(Error('stream stale')));
    req.on('error',()=>{clearTimeout(timeout);lost()});
  });
}
