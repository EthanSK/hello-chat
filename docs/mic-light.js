// The words and envelope are authored together. The demo has no audio input.
const phrase = ['Imagine','a','light','that','comes','on','when','you','have','an','idea.'];
const beats = [430,1280,1510,2260,2580,3080,4020,4460,4860,5280,5580];
const duration = 7400;
const syllables = [
  [470,.34],[715,.87],[944,.48],[1300,.25],[1650,1],[1910,.22],
  [2280,.4],[2660,.66],[2870,.32],[3200,.85],[3420,.31],
  [4080,.52],[4490,.45],[4940,.6],[5310,.25],[5680,.45],[6000,1],[6310,.63]
];
const levelAt = t => Math.min(1, syllables.reduce((level,[peak,gain]) =>
  level + gain * Math.exp(-(((t-peak)/(t<peak?68:147))**2)),0));

async function readingRoom(canvas) {
  const T = await import('./three/three.module.min.js');
  const {RoundedBoxGeometry} = await import('./three/RoundedBoxGeometry.js');
  const scene = new T.Scene();
  const camera = new T.OrthographicCamera(-4.3,4.3,3.87,-3.43,.1,60);
  camera.position.set(6.4,6.75,11);
  camera.lookAt(0,1.68,0);
  const renderer = new T.WebGLRenderer({canvas,alpha:true,antialias:true,powerPreference:'low-power'});
  renderer.setPixelRatio(Math.min(1.65,devicePixelRatio));
  const geometry = new Map(), paints = new Map();
  const paint = c => {
    if (typeof c !== 'string') return c;
    if (!paints.has(c)) paints.set(c,new T.MeshStandardMaterial({color:c,roughness:.83}));
    return paints.get(c);
  };
  function at(o,x,y,z,parent=scene) { o.position.set(x,y,z);parent.add(o);return o }
  function solid(shape,c,...args) { return at(new T.Mesh(shape,paint(c)),...args) }
  function box(c,x,y,z,w,h,d,r=0,parent=scene) {
    const key = [w,h,d,r].join(',');
    if (!geometry.has(key)) geometry.set(key,r ? new RoundedBoxGeometry(w,h,d,2,r) : new T.BoxGeometry(w,h,d));
    return solid(geometry.get(key),c,x,y,z,parent);
  }
  const pot = (c,x,y,z,a,b,h,group) => solid(new T.CylinderGeometry(a,b,h,32),c,x,y,z,group);
  const sphere = new T.SphereGeometry(1,20,14);
  function oval(c,x,y,z,w,h,d,group) { const o=solid(sphere,c,x,y,z,group);o.scale.set(w,h,d);return o }
  function flat(c) {return new T.MeshBasicMaterial({color:c})}
  // Soft, baked contact shadows keep this small scene inexpensive to relight.
  const stamp=document.createElement('canvas');stamp.width=stamp.height=128;
  const pen=stamp.getContext('2d'), gradient=pen.createRadialGradient(64,64,2,64,64,64);
  for (const [stop,a] of [[0,1],[.29,.62],[.68,.13],[1,0]]) gradient.addColorStop(stop,'rgba(255,255,255,'+a+')');
  pen.fillStyle=gradient;pen.fillRect(0,0,128,128);
  const soft=new T.CanvasTexture(stamp);
  function shadow(x,y,z,w,d) {
    const mat=new T.MeshBasicMaterial({map:soft,transparent:true,depthWrite:false,color:0x080b35,opacity:.85});
    const o=solid(new T.PlaneGeometry(w,d),mat,x,y,z);o.rotation.x=-Math.PI/2;
  }
  scene.add(new T.HemisphereLight(0xe3efff,0x7871b4,1.7));
  at(new T.DirectionalLight(0xffeee7,1.88),4,8,5);
  const ink='#121d4b', gold='#edaf5c', oak='#b97c61', periwinkle='#658aff', chalk='#ecf2ff';
  box('#1a255a',0,-.18,0,6.48,.35,4.98,.12);
  for(let n=0;n<14;n++)box(n%3===0?'#886786':'#7c6386',0,.005,-2.25+n*.35,6.37,.06,.345,.015);
  const back=box('#2244ac',0,2.05,-2.38,6.42,4.2,.18,.07);
  const side=box('#364baa',-3.13,2.05,0,.18,4.2,4.91,.07);
  box('#97bdff',0,4.16,-2.38,6.45,.055,.18,.025);
  box('#97bdff',-3.13,4.16,0,.18,.055,4.93,.025);
  box(ink,0,.15,-2.25,6.17,.21,.09);
  box(ink,-3.01,.15,0,.08,.21,4.78);
  // Arched dusk window, with a cobalt skyline, stars and the last lit windows.
  function arch(w,h,x,y,z,c) {
    const s = new T.Shape();s.moveTo(-w,0);s.lineTo(w,0);s.lineTo(w,h);
    s.absarc(0,h,w,0,Math.PI,false);s.closePath();
    solid(new T.ShapeGeometry(s,40),c,x,y,z);
  }
  arch(1.06,1.67,-1.53,1.1,-2.25,'#9eb9ff');
  arch(.95,1.6,-1.53,1.15,-2.23,flat('#0c1b74'));
  oval(flat('#fff9df'),-1.94,3.05,-2.18,.219,.219,.018);
  const star=flat('#dbecff');
  for(let i=0;i<17;i++)oval(star,-2.33+(i*83%161)/100,2.21+(i*31%80)/100,-2.175,.015,.015,.01);
  for(let i=0;i<9;i++){
    const h=.33+(i*31%66)/100;
    box(flat(i%2?'#3142b7':'#273292'),-2.36+.21*i,1.18+h/2,-2.17,.21,h,.02);
    for(let j=0;j<3;j++)if(j<h*3.4)box(flat(j===1?'#ffc388':'#98d6ff'),-2.39+.21*i,1.15+h-.16*j,-2.14,.047,.064,.02);
  }
  box(ink,-1.53,2.41,-2.11,.05,2.57,.055);
  box(ink,-1.53,2.29,-2.11,1.92,.055,.055);
  box('#b1bffe',-1.53,1.16,-2.14,2.27,.11,.35,.036);
  // A small print on the return wall and two floating shelves.
  box(ink,-3,2.65,.96,.12,1.68,1.21,.05);
  box(chalk,-2.92,2.65,.96,.043,1.53,1.06);
  oval('#ff9056',-2.88,2.93,1.08,.012,.26,.26);
  for(let i=0;i<4;i++)box(i%2?ink:periwinkle,-2.855,2.16+.113*i,.95,.04,.078,.79,.025).rotation.x=.22;
  for(let row=0;row<2;row++){
    const y=2.12+row*.91;
    box(oak,1.22,y,-2.08,2.59,.095,.41,.038);
    for(let j=0;j<6;j++){
      const h=.31+(j*7%15)*.014;
      box([chalk,'#7586f1',ink,'#eb886f'][j%4],.19+row*.91+j*.144,y+.05+h/2,-2.12,.134,h,.24,.012);
    }
  }
  pot('#f8c286',1.79,2.39,-2.1,.09,.2,.43);
  oval(periwinkle,2.17,2.34,-2.11,.17,.17,.17);
  // Woven rug, tailored sofa and contrasting cushions.
  shadow(.4,.041,-1.26,5.6,2.76);
  box('#283478',.36,.061,.83,4.2,.05,2.38,.025);
  const rug=box('#657be2',.36,.09,.83,4.05,.025,2.23,.012);
  for(const x of [-1.4,-1.31,2.04,2.13])box('#ceceff',x,.11,.83,.037,.01,2.21);
  for(const x of [-.99,2.48])for(const z of [-.53,-1.72])pot(ink,x,.22,z,.067,.05,.37);
  box('#1a2878',.75,.42,-1.12,3.94,.48,1.57,.17);
  box('#3247cd',.75,1.1,-1.79,3.98,1.32,.41,.19).rotation.x=-.12;
  for(const x of [-1.03,2.53])box('#253bd4',x,.89,-1.1,.47,.92,1.64,.18);
  for(const x of [-.026,1.526]){
    box('#3b58e5',x,.74,-1.03,1.52,.35,1.34,.14);
    box('#405feb',x,1.31,-1.52,1.51,.97,.36,.155).rotation.x=-.2;
  }
  const pillows=[];
  for(const [x,c,a] of [[-.46,'#ffad51',.32],[1.54,'#b2dcfc',-.23],[2.02,'#e16b93',-.35]]) {
    const o=box(c,x,1.25,-1.05,.65,.68,.285,.133);
    o.rotation.set(-.22,a*.6,a);pillows.push(o);
  }
  shadow(.73,.117,.84,2.24,1.59);
  for(const a of [0,2.1,4.2])pot(ink,.73+.45*Math.cos(a),.38,.84+.45*Math.sin(a),.07,.049,.53);
  pot(oak,.73,.68,.84,.82,.79,.12);
  pot('#eaa37c',.73,.75,.84,.81,.81,.035);
  for(const i of [-1,1])box('#fff1d9',.6+.215*i,.812,1,.436,.045,.535,.016).rotation.z=.115*i;
  pot(chalk,1.04,.907,.53,.121,.088,.263);
  pot(ink,1.04,1.04,.53,.104,.104,.012);
  solid(new T.TorusGeometry(.077,.023,8,20),chalk,1.15,.925,.53);
  function plant(x,y,z,size) {
    const group=at(new T.Group(),x,y,z);group.scale.setScalar(size);
    pot('#f7d8b0',0,.27,0,.319,.233,.54,group);
    pot('#3f264f',0,.54,0,.295,.3,.04,group);
    for(let i=0;i<10;i++){
      const a=i*2.4;
      const leaf=oval(i%2?'#35cfbd':'#008b95',.251*Math.cos(a),.86+i*.03,.251*Math.sin(a),.132,.49,.096,group);
      leaf.rotation.set(.78*Math.sin(a),0,-.78*Math.cos(a));
    }
  }
  shadow(-2.45,.046,1.58,1.74,1.34);plant(-2.47,.04,1.52,1.04);plant(.46,3.08,-2.09,.455);
  // The shade, its spill on real surfaces and its soft halo follow the same level.
  const x=-2.01,z=-.58;
  shadow(x,.04,z,1.76,1.38);
  pot(ink,x,.116,z,.43,.48,.135);pot(gold,x,1.19,z,.046,.048,2.13);
  const silk=flat('#ffe673');
  pot(silk,x,2.36,z,.385,.623,.785);
  pot(gold,x,1.965,z,.625,.62,.038);
  pot(gold,x,2.75,z,.392,.39,.03);
  const bulb=at(new T.PointLight(0xff991a,5,5.8,1.75),x,2.14,z+.25);
  const halo=at(new T.Sprite(new T.SpriteMaterial({map:soft,transparent:true,depthWrite:false,blending:T.AdditiveBlending})),x,2.27,z+.69);
  const low = new T.Color(), high = new T.Color();
  let lastPalette;
  return (v,palette) => {
    if (lastPalette!==palette) {
      const mixed=palette==='accent';
      side.material.color.set(mixed?'#16718a':'#364baa');
      back.material.color.set(mixed?'#422993':'#2244ac');
      rug.material.color.set(mixed?'#24899b':'#657be2');
      pillows[0].material.color.set(mixed?'#ff3886':'#ffad51');
      pillows[2].material.color.set(mixed?'#fc559b':'#e16b93');
      low.set(mixed?'#ad2460':'#c87e40');high.set(mixed?'#ff97d6':'#fff59d');
      bulb.color.set(mixed?'#ff2486':'#ff8b24');halo.material.color.copy(bulb.color);
      lastPalette=palette;
    }
    silk.color.copy(low).lerp(high,v);
    bulb.intensity=.3+v*14;halo.material.opacity=.075+v*.69;halo.scale.setScalar(2.16+v*1.89);
    const w=canvas.clientWidth,h=canvas.clientHeight;
    if(w && h && (Math.floor(w*renderer.getPixelRatio())!==canvas.width ||
        Math.floor(h*renderer.getPixelRatio())!==canvas.height)) {
      const halfHeight = 4.3*h/w;
      camera.top=halfHeight+.22;
      camera.bottom=-halfHeight+.22;
      camera.updateProjectionMatrix();
      renderer.setSize(w,h,false);
    }
    renderer.render(scene,camera);
  };
}

function player(el) {
  const one=selector=>el.querySelector(selector);
  const stage=one('[data-stage]'), canvas=one('canvas'), play=one('[data-transport]');
  const timeline=one('input'), clock=one('time'), note=one('.demo-caption');
  const scenes=el.querySelectorAll('[data-scene]'), bars=one('.wave-bars');
  const reduce=matchMedia('(prefers-reduced-motion: reduce)');
  let playing=!reduce.matches, visible=false, frame=0, last=0, position=playing?350:1650;
  let palette='blue', preparing=false, draw=null, lastWord=-2, lastBar=-2;
  note.replaceChildren();
  const words=phrase.map(word=>{
    const span=document.createElement('span');span.textContent=word;
    note.append(span,' ');return span;
  });
  const ticks=Array.from({length:69},(_,i)=>{
    const tick=document.createElement('i');
    tick.style.setProperty('--height',(9+88*levelAt((i+.5)*duration/69))+'%');
    bars.append(tick);return tick;
  });
  function paint(){
    const v=levelAt(position);
    if(draw)draw(v,palette);
    else{
      const light=one('.fallback-art b');
      light.style.background=palette==='blue'?'#ffdb70':'#ff69b6';
      light.style.boxShadow='0 0 70px 20px '+light.style.background;
      light.style.opacity=.31+v*.69;
    }
    timeline.value=position;
    clock.textContent='0:0'+Math.floor(position/1000);
    const wordIndex=beats.findLastIndex(t=>position>=t);
    const barIndex=Math.ceil(position*ticks.length/duration);
    if(wordIndex!==lastWord){
      words.forEach((word,i)=>word.classList.toggle('spoken',i<=wordIndex));
      lastWord=wordIndex;
    }
    if(barIndex!==lastBar){
      ticks.forEach((bar,i)=>bar.classList.toggle('spoken',i<barIndex));
      lastBar=barIndex;
    }
  }
  function advance(now){
    if(!last)last=now;
    if(now-last>=1000/30){
      position=(position+Math.min(100,now-last))%duration;
      last=now;
      paint();
    }
    frame=requestAnimationFrame(advance);
  }
  function update(){
    cancelAnimationFrame(frame);last=0;
    play.textContent=playing?'Ⅱ':'▶';
    play.title=playing?'Pause example':'Play example';
    play.setAttribute('aria-label',play.title);
    if(!visible||document.hidden)return;
    paint();
    if(playing)frame=requestAnimationFrame(advance);
    if(!preparing){
      preparing=true;
      readingRoom(canvas).then(render=>{
        draw=render;
        paint();
        stage.setAttribute('data-rendered','');
      }).catch(()=>{canvas.hidden=true});
    }
  }
  play.addEventListener('click',()=>{playing=!playing;update()});
  for(const button of scenes)button.addEventListener('click',()=>{
    palette=button.dataset.scene;
    for(const b of scenes)b.setAttribute('aria-pressed',String(b===button));
    paint();
  });
  timeline.addEventListener('input',()=>{position=Number(timeline.value);playing=false;update()});
  new ResizeObserver(()=>{if(visible)paint()}).observe(stage);
  new IntersectionObserver(([entry])=>{visible=entry.isIntersecting;update()}).observe(el);
  document.addEventListener('visibilitychange',update);
  reduce.addEventListener('change',()=>{playing=!reduce.matches;update()});
}
document.querySelectorAll('[data-room]').forEach(player);
