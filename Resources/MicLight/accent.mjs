// Compare chromaticity in CIE 1976 u′v′. Loudness alone should control brightness. — GPT-6.3 Astra
function uv({x,y}){
  const divisor = 3-2*x+12*y;
  return {u:4*x/divisor,v:9*y/divisor};
}
const white = uv({x:.3127,y:.329});
const distance = (a,b)=>Math.hypot(a.u-b.u,a.v-b.v);
function colourOf(lamp){
  // Temperature-mode bulbs can still expose xy from their last colour. Approximate the white locus
  // between cool and warm whites for selection only. Restoration always uses the original mirek. — GPT-6.3 Astra
  const m=lamp.color_temperature?.mirek;
  if(m==null || lamp.color_temperature.mirek_valid===false)return lamp.color.xy;
  const anchors=[[153,.313,.329],[250,.381,.377],[370,.459,.41],[500,.527,.413]];
  const index=anchors.findIndex(([max])=>m<=max);
  const [end,x1,y1]=anchors[index<0?3:Math.max(1,index)];
  const [start,x0,y0]=anchors[index<0?2:Math.max(0,index-1)];
  const t=Math.min(1,Math.max(0,(m-start)/(end-start)));
  return {x:x0+t*(x1-x0),y:y0+t*(y1-y0)};
}
function inside({x,y},{red,green,blue}){
  const side=(a,b)=>(b.x-a.x)*(y-a.y)-(b.y-a.y)*(x-a.x);
  return side(red,green)>=0 && side(green,blue)>=0 && side(blue,red)>=0;
}

// Move from neutral away from the background hue. Stop inside this bulb's colour triangle. — GPT-6.3 Astra
function complement(points,gamut){
  let u=0,v=0;
  for(const p of points){u+=white.u-p.u;v+=white.v-p.v}
  if(Math.hypot(u,v)<.012*points.length){u=-.055;v=-.09}
  const magnitude=Math.hypot(u,v);
  for(let radius=.15;radius>0;radius-=.004){
    const a=white.u+radius*u/magnitude,b=white.v+radius*v/magnitude;
    const divisor=6*a-16*b+12;
    const xy={x:+(9*a/divisor).toFixed(4),y:+(4*b/divisor).toFixed(4)};
    if(inside(xy,gamut))return xy;
  }
  throw Error('No usable complement');
}
function mixed(points){
  const vivid=points.filter(p=>distance(p,white)>.025);
  return vivid.some(a=>vivid.some(b=>{
    const dot=(a.u-white.u)*(b.u-white.u)+(a.v-white.v)*(b.v-white.v);
    return dot < Math.cos(Math.PI/4)*distance(a,white)*distance(b,white);
  }));
}

// In a mixed scheme, use the most distinct existing colour on its own lamp. This avoids
// duplicating the outlier elsewhere and leaves the rest of the palette in place. — GPT-6.3 Astra
export function roomAccent(lamps){
  const points=lamps.map(l=>uv(colourOf(l)));
  if(!mixed(points))return {lamp:lamps[0],accent:complement(points,lamps[0].color.gamut),kind:'complement'};
  const scores=points.map((p,i)=>{
    const gaps=points.filter((_,j)=>j!==i).map(q=>distance(p,q));
    return Math.min(...gaps)+.1*gaps.reduce((a,b)=>a+b,0)/gaps.length;
  });
  const lamp=lamps[scores.indexOf(Math.max(...scores))];
  return {lamp,accent:colourOf(lamp),kind:'palette'};
}

// Discover rooms by ID. A rename follows the room; neither a favourite bulb nor a
// matching room name grants access outside Home or to the motion-controlled hallway.
export const protectedRoom = (r,policy={}) => r.metadata.archetype==='hallway' || policy.exclude?.(r)===true;
export function selectAccents(lamps,zone,rooms,radio,policy={}){
  const plans=[];
  for(const r of rooms){
    if(protectedRoom(r,policy))continue;
    const room=r.metadata.name, first=policy.preferred?.get(room),members=r.children;
    const eligible=lamps.filter(l=>l.on.on && l.dimming?.brightness>0 && l.mode==='normal' &&
      l.dynamics.status==='none' && (l.effects_v2?.status?.effect??l.effects?.status??'no_effect')==='no_effect' &&
      l.color?.gamut_type==='C' && l.color.gamut && l.color.xy &&
      (!zone || zone.children.some(c=>c.rtype==='light' && c.rid===l.id)) &&
      members.some(c=>c.rid===l.owner.rid) &&
      radio.some(c=>c.owner.rid===l.owner.rid && c.status==='connected'));
    eligible.sort((a,b)=>Number(b.id===first)-Number(a.id===first) || a.id.localeCompare(b.id));
    if(eligible.length)plans.push({room,roomID:r.id,...roomAccent(eligible)});
  }
  return plans;
}
