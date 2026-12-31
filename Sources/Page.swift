let controlPage = #"""
<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="theme-color" content="#f7e3e6" media="(prefers-color-scheme:light)">
<meta name="theme-color" content="#1c0812" media="(prefers-color-scheme:dark)">
<title>CSS</title>
<style>
:root{color-scheme:light dark;--ink:#35101f;--berry:#c2184f;--deep:#a50f3f;--bright:#e8447a;--foam:#f58aac;--solid:#35101f;--onsolid:#fff;
--bg:#f7e3e6;--w1:#f4b9c4;--w2:#ee94a9;--w3:#e77692;
--glass:linear-gradient(150deg,#ffffff9e,#ffffff42 60%,#ffffff6b);--rim:inset 1px 1.5px 0 #ffffffe6,inset -1px -1px 0 #ffffff8c;--drop:0 16px 36px -14px #6b1a3859;
--pill:#ffffffa6;--pillrim:inset 0 1px 0 #fff,0 6px 16px -6px #6b1a3859;--well:#35101f14;--picked:#fffffff2;--off:#35101f33;--focus:#35101f}
@media(prefers-color-scheme:dark){:root{--ink:#fdeaf0;--berry:#d42a62;--deep:#9c123f;--bright:#f0608f;--foam:#ff9dbb;--solid:#fdeaf0;--onsolid:#35101f;
--bg:#1c0812;--w1:#2d0d1c;--w2:#431229;--w3:#5a1735;
--glass:linear-gradient(150deg,#ffffff2b,#ffffff0f 60%,#ffffff1f);--rim:inset 1px 1.5px 0 #ffffff66,inset -1px -1px 0 #ffffff24;--drop:0 18px 38px -14px #000000b3;
--pill:#ffffff1f;--pillrim:inset 0 1px 0 #ffffff47,0 6px 16px -6px #00000080;--well:#00000040;--picked:#ffffff38;--off:#ffffff33;--focus:#fdeaf0}}
*{box-sizing:border-box}[hidden]{display:none!important}
body{margin:0;min-height:100vh;min-height:100dvh;background:var(--bg);color:var(--ink);font:16px/1.4 ui-rounded,"SF Pro Rounded",-apple-system,system-ui,sans-serif;-webkit-text-size-adjust:100%}
#sea{position:fixed;inset:0;width:100%;height:100%;z-index:-1}
main{max-width:480px;margin:auto;padding:max(24px,calc(env(safe-area-inset-top) + 10px)) 16px calc(110px + env(safe-area-inset-bottom))}
h1,h2,p{margin:0}h1{font-size:34px;line-height:1.05;font-weight:750;letter-spacing:-.03em}h2{font-size:18px;line-height:1.25;font-weight:650;letter-spacing:-.01em;overflow-wrap:anywhere}
button,input{font:inherit;color:inherit;-webkit-tap-highlight-color:transparent}button{border:0;padding:0;background:none;cursor:pointer;touch-action:manipulation}
:focus-visible,.tube:has(:focus-visible){outline:3px solid var(--focus);outline-offset:3px}h1:focus{outline:0}
.glass{background:var(--glass);-webkit-backdrop-filter:blur(22px) saturate(1.7);backdrop-filter:blur(22px) saturate(1.7);box-shadow:var(--rim),var(--drop)}
.row{display:flex;gap:12px;align-items:center}.grow{flex:1;min-width:0}.small{font-size:15px}
.round{width:50px;height:50px;border-radius:25px;flex:none;display:grid;place-items:center}
.pill{min-height:50px;padding:0 20px;border-radius:25px;font-weight:600;background:var(--pill);box-shadow:var(--pillrim)}.pill:disabled{opacity:.65;cursor:default}
.wide{width:100%}.main{background:var(--berry);color:#fff;box-shadow:none}
button[aria-pressed=true].pill{background:var(--solid);color:var(--onsolid)}
.panel{border-radius:34px;padding:18px 16px 16px;margin-top:14px}.panel h2,.panel>p{margin-left:6px;margin-right:6px}
.say{margin:12px 6px 0;font-size:15px}.warn{border-radius:26px;padding:14px 18px;margin-top:14px;font-size:15px;font-weight:500}
#meter{height:8px;border-radius:4px;background:var(--well);overflow:hidden;margin:14px 4px 0}#meter i{display:block;height:100%;width:0;border-radius:4px;background:var(--berry);transition:width .5s}
#list{display:flex;gap:6px;margin:4px -16px 0;padding:14px 16px 10px;overflow-x:auto;scrollbar-width:none;justify-content:safe space-around}#list::-webkit-scrollbar{display:none}
.unit{display:flex;flex-direction:column;align-items:center;gap:10px;flex:0 0 84px}
.tube{position:relative;width:78px;height:clamp(180px,30vh,300px);border-radius:39px;overflow:hidden;touch-action:pan-x;cursor:ns-resize;user-select:none;-webkit-user-select:none}
.tube::after{content:"";position:absolute;left:13px;top:22px;bottom:34px;width:7px;border-radius:4px;background:linear-gradient(#ffffffd9,#ffffff26);pointer-events:none}
@media(prefers-color-scheme:dark){.tube::after{background:linear-gradient(#ffffff73,#ffffff14)}}
.liq{position:absolute;left:5px;right:5px;bottom:5px;height:calc(62px + (100% - 82px)*var(--v,0));border-radius:14px 14px 34px 34px;background:linear-gradient(90deg,var(--bright),var(--berry) 45%,var(--deep));box-shadow:inset 3px 0 5px #ffffff59,inset -3px -4px 8px #6b0a2a80;transition:height .3s}
.liq::before{content:"";position:absolute;left:0;right:0;top:-7px;height:15px;border-radius:50%;background:var(--foam)}
.held .liq{transition:none}.idle .liq{filter:grayscale(.85) brightness(.8)}
.playing .liq::before{animation:lap 2.6s ease-in-out infinite alternate}@keyframes lap{from{transform:rotate(-3deg)}to{transform:rotate(3deg)}}
.tube b{position:absolute;left:0;right:0;bottom:24px;text-align:center;font-size:17px;font-weight:700;color:#fff;z-index:1;pointer-events:none}
.tube input{position:absolute;inset:0;width:100%;height:100%;margin:0;opacity:0;pointer-events:none;writing-mode:vertical-lr;direction:rtl}
.num,.tube b,output{font-variant-numeric:tabular-nums}
.sw{position:relative;width:58px;height:34px;border-radius:17px;flex:none;background:var(--off);transition:background .25s}.sw::before{content:"";position:absolute;inset:-6px}
.sw i{position:absolute;top:3px;left:3px;width:32px;height:28px;border-radius:14px;background:linear-gradient(#fff,#f6eef0);box-shadow:0 2px 6px #0003;transition:transform .3s cubic-bezier(.3,1.3,.5,1)}
.sw[aria-checked=true]{background:var(--berry)}.sw[aria-checked=true] i{transform:translateX(20px)}
.name{width:84px;min-height:46px;padding:5px 8px;border-radius:23px;font-size:14px;line-height:1.18;font-weight:650}.name span{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden;overflow-wrap:anywhere}
.name[aria-pressed=true]{background:var(--picked);box-shadow:var(--pillrim)}
.step{display:flex;gap:6px;align-items:center;margin:12px 0}.step button{width:47px;height:46px;border-radius:23px;font-size:15px;font-weight:600;background:var(--pill);box-shadow:inset 0 1px 0 #ffffff80}
@media(prefers-color-scheme:dark){.step button{box-shadow:inset 0 1px 0 #ffffff47}}
output{flex:1;min-width:0;text-align:center;font-size:15px;font-weight:600;white-space:nowrap}
.seg{display:flex;gap:4px;padding:4px;border-radius:27px;background:var(--well)}.seg button{flex:1;height:46px;border-radius:23px;font-size:15px;font-weight:600}.seg [aria-pressed=true]{background:var(--picked);box-shadow:0 2px 8px #6b1a3833}
#dock{position:fixed;left:0;right:0;bottom:0;padding:10px 16px calc(18px + env(safe-area-inset-bottom));display:flex;justify-content:center;pointer-events:none}
#dock div{display:grid;grid-template-columns:1fr 1fr 1fr 50px;gap:6px;width:100%;max-width:448px;padding:6px;border-radius:32px;pointer-events:auto}#dock .glass{background:color-mix(in srgb,var(--w1) 86%,transparent)}#dock button{padding:0 4px;font-size:14px;white-space:nowrap}#dock .pill{box-shadow:inset 0 1px 0 #ffffff73}#stop{display:grid;place-items:center}
#pin{width:100%;height:72px;border:0;border-radius:36px;margin-top:14px;padding:0 20px;text-align:center;font-size:34px;font-weight:600;letter-spacing:.16em;background:var(--pill);outline:2px solid var(--berry);outline-offset:0}#pin:focus{outline-width:4px}
.two{display:flex;gap:10px;margin-top:14px}.two>*{flex:1}.item{border-radius:34px;padding:14px 14px 14px 22px;margin-top:14px;min-height:78px}
@media(max-width:359px){.step{gap:3px}.step button{width:40px}output{font-size:13px}#dock{padding-left:8px;padding-right:8px}#dock button{font-size:12px}#dock div{gap:4px}}
@media(min-width:820px){main{max-width:920px}#speakers{display:grid;grid-template-columns:minmax(0,1fr) 380px;gap:0 32px;align-items:start}#list{margin:0}.tube{height:min(46vh,380px)}#side{padding-top:4px}#add{max-width:480px;margin:auto}}
@media(prefers-reduced-motion:reduce){*,*::before{transition:none!important;animation:none!important}}
@media(prefers-reduced-transparency:reduce){.glass{background:var(--bg);-webkit-backdrop-filter:none;backdrop-filter:none}}
</style></head><body>
<svg id="sea" aria-hidden="true" viewBox="0 0 390 844" preserveAspectRatio="none"><path style="fill:var(--w1)" d="M0 330C80 270 130 380 215 330S330 260 390 320V844H0Z"/><path style="fill:var(--w2)" d="M0 520C90 460 150 570 240 515S340 470 390 505V844H0Z"/><path style="fill:var(--w3)" d="M0 700C70 650 170 750 250 700S350 660 390 690V844H0Z"/></svg>
<main>
<div id="home">
<div class="row"><div class="grow"><h1 id="title" tabindex="-1">CSS</h1><p class="small" id="status" role="status">Connecting to your Mac</p></div>
<button class="round glass" id="open" aria-label="Add an AirPlay speaker"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg></button></div>
<div id="meter" aria-hidden="true"><i id="level"></i></div>
<div id="speakers"><div id="list"></div><div id="side">
<section class="panel glass" id="panel" hidden><div class="row"><div class="grow"><h2 id="who"></h2><p class="small" id="info" style="margin:0 6px"></p></div></div>
<div id="more"><div class="step" role="group" aria-label="Timing"><button data-ms="-50" aria-label="50 ms earlier">−50</button><button data-ms="-5" aria-label="5 ms earlier">−5</button><output id="out"></output><button data-ms="5" aria-label="5 ms later">+5</button><button data-ms="50" aria-label="50 ms later">+50</button></div>
<div class="seg" id="seg" role="group" aria-label="Sides"><button data-ch="1">Left</button><button data-ch="0">Both sides</button><button data-ch="2">Right</button></div></div></section>
<div id="notes"></div>
<p class="say" id="aligned" role="status" hidden></p><p class="say" id="phone" hidden></p>
</div></div></div>
<div id="add" hidden>
<div class="row"><button class="round glass" id="back" aria-label="Back to speakers"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M14.5 5.5 8 12l6.5 6.5"/></svg></button><h1 id="addtitle" tabindex="-1" style="font-size:28px">Add a speaker</h1></div>
<p class="say" id="netsay" role="status"></p>
<p class="warn glass" id="netnote" hidden></p>
<section class="panel glass" id="pair" hidden><h2 id="pairname"></h2><p class="small" id="pairsay" role="status"></p>
<form id="pairform"><input id="pin" inputmode="numeric" autocomplete="off" maxlength="8" aria-label="Code shown by the speaker"></form>
<div class="two"><button class="pill" id="pincancel" type="button">Cancel</button><button class="pill main" id="pinok" form="pairform">Pair</button></div></section>
<div id="found"></div>
<button class="pill wide" id="search" style="margin-top:14px">Look again</button>
<div id="mine"></div>
</div>
</main>
<div id="dock"><div class="glass"><button class="pill" id="play">Mac sound</button><button class="pill" id="align">Line up</button><button class="pill" id="test">Timing test</button><button class="pill main" id="stop" aria-label="Stop"><svg width="20" height="20" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><rect x="5" y="5" width="14" height="14" rx="4"/></svg></button></div></div>
<script>
if(location.hash.length>1)try{localStorage.key_=location.hash.slice(1)}catch(e){}
let key=location.hash.slice(1);if(!key)try{key=localStorage.key_||''}catch(e){}
const $=id=>document.getElementById(id),cards=new Map();let busy=0,foundSig='',mineSig='',noteSig='',sel='',step='',last=null;
async function api(path,body){
  const r=await fetch('/api/'+path,{method:body?'POST':'GET',headers:{'X-Key':key},body:body&&JSON.stringify(body)});
  const j=await r.json();if(!r.ok)throw Error(j.error);return j}
function say(t){$('status').textContent=t;if(!$('add').hidden)$('netsay').textContent=t}
async function send(path,body){busy++;try{show(await api(path,body))}catch(e){say(e.message)}finally{busy--}}
function el(tag,props,...kids){const e=Object.assign(document.createElement(tag),props);e.append(...kids);return e}
const words=ms=>ms===0?'0 ms':Math.abs(ms)+' ms '+(ms>0?'later':'earlier');
function pick(uid){sel=uid;if(last)show(last)}
function card(s){
  const c={v:0,uid:s.uid};
  c.liq=el('div',{className:'liq'});c.pct=el('b',{});c.vol=el('input',{type:'range',min:0,max:100});c.vol.ariaLabel='Volume, '+s.name;
  c.tube=el('div',{className:'tube glass'},c.liq,c.pct,c.vol);
  c.sw=el('button',{className:'sw',onclick:()=>{sel=c.uid;send('speaker',{uid:c.uid,enabled:!c.on})}},el('i',{}));c.sw.setAttribute('role','switch');c.sw.ariaLabel=s.name;
  c.label=el('span',{textContent:s.name});c.name=el('button',{className:'name',onclick:()=>pick(c.uid)},c.label);
  c.root=el('div',{className:'unit'},c.tube,c.sw,c.name);
  c.level=v=>{c.v=v;c.vol.value=v;c.liq.style.setProperty('--v',v/100);c.pct.textContent=c.on?v+'%':'Off'};
  c.save=()=>{c.held=Date.now();send('speaker',{uid:c.uid,volume:c.v/100})};
  c.vol.oninput=()=>{c.held=Date.now();c.level(+c.vol.value)};c.vol.onchange=c.save;
  // Dragging moves the level from where it is, so a stray tap never makes a speaker suddenly loud.
  let drag=null;
  c.tube.onpointerdown=e=>{if(e.button)return;drag={id:e.pointerId,y:e.clientY,from:c.v,moved:false};c.tube.setPointerCapture(e.pointerId)};
  c.tube.onpointermove=e=>{if(!drag||e.pointerId!==drag.id||!c.on)return;const dy=drag.y-e.clientY;if(!drag.moved&&Math.abs(dy)<4)return;
    if(!drag.moved){drag.moved=true;pick(c.uid)}c.held=Infinity;c.tube.classList.add('held');
    c.level(Math.round(Math.max(0,Math.min(100,drag.from+dy/(c.tube.clientHeight-82)*100))))};
  const end=e=>{if(!drag||e.pointerId!==drag.id)return;const d=drag;drag=null;c.tube.classList.remove('held');if(d.moved)c.save();else if(e.type==='pointerup')pick(c.uid)};
  c.tube.onpointerup=end;c.tube.onpointercancel=end;
  return c}
const chosen=()=>last&&last.speakers.find(s=>s.uid===sel);
function show(st){
  last=st;
  const n=st.speakers.filter(s=>s.playing).length;
  $('status').textContent=st.mode==='off'?'Stopped':(st.mode==='align'?'Lining up ':st.mode==='test'?'Clicking on ':st.mode==='airplay'?'Playing from AirPlay on ':'Playing Mac sound on ')+n+(n===1?' speaker':' speakers');
  $('play').ariaPressed=st.mode==='mac';$('test').ariaPressed=st.mode==='test';$('align').ariaPressed=st.mode==='align';
  $('aligned').textContent=st.alignment||'';$('aligned').hidden=!st.alignment;
  const ap=st.airplay||{};$('phone').hidden=!ap.ready;$('phone').textContent=ap.receiving?'Your iPhone is playing through '+ap.name+'.':'To play from your iPhone, pick '+ap.name+' in its AirPlay list.';
  $('level').style.width=Math.min(100,Math.sqrt(st.level)*100)+'%';
  const notes=[];if(st.problem)notes.push(st.problem);
  else if(st.bluetoothMic)notes.push('Your Mac is using '+st.bluetoothMic+' as its microphone, which lowers its sound quality. On the Mac, go to System Settings, Sound, Input and pick another microphone.');
  for(const s of st.speakers)if(s.problem)notes.push(s.name+': '+s.problem);
  if(JSON.stringify(notes)!==noteSig){noteSig=JSON.stringify(notes);$('notes').replaceChildren(...notes.map(t=>el('p',{className:'warn glass',textContent:t})))}
  const seen=new Set();
  if(!st.speakers.some(s=>s.uid===sel))sel=(st.speakers.find(s=>s.enabled)||st.speakers[0]||{uid:''}).uid;
  for(const s of st.speakers){seen.add(s.uid);let c=cards.get(s.uid);
    if(!c){c=card(s);cards.set(s.uid,c);$('list').append(c.root)}
    c.on=s.enabled;c.sw.ariaChecked=s.enabled;c.vol.disabled=!s.enabled;c.name.ariaPressed=s.uid===sel;
    c.tube.classList.toggle('idle',!s.enabled||!s.connected);c.tube.classList.toggle('playing',s.playing&&st.level>.001);
    c.level(Date.now()-c.held<1500||c.held===Infinity?c.v:Math.round(s.volume*100))}
  for(const[u,c]of cards)if(!seen.has(u)){c.root.remove();cards.delete(u)}
  const s=chosen();$('panel').hidden=!s;
  if(s){$('who').textContent=s.name;$('info').textContent=(s.connected?s.kind:'Not connected')+(s.enabled?'':', off');$('more').hidden=!s.enabled;$('out').textContent=words(s.trimMs);
    for(const b of $('seg').children)b.ariaPressed=+b.dataset.ch===s.channel}
  const net=st.network||{},pr=net.pairing,list=net.found||[];
  $('search').textContent=net.searching?'Looking':net.searched?'Look again':'Look for speakers';$('search').disabled=!!net.searching;
  $('netsay').textContent=net.searched&&!net.searching&&!list.length?'No new AirPlay speakers found. Check that the speaker is on and on the same Wi-Fi.':'Apple TVs, HomePods and other AirPlay speakers on your Wi-Fi show up here. Bluetooth speakers connect to the Mac and appear in CSS by themselves.';
  $('netnote').textContent=net.problem||'';$('netnote').hidden=!net.problem;
  if(JSON.stringify(list)!==foundSig){foundSig=JSON.stringify(list);
    $('found').replaceChildren(...list.map(f=>el('div',{className:'row item glass'},el('h2',{className:'grow',textContent:f.name}),el('button',{className:'pill',textContent:f.needsCode?'Pair':'Add',onclick:()=>send('airplay',{action:'pair',host:f.host})}))))}
  const mine=st.speakers.filter(s=>s.network).map(s=>({uid:s.uid,name:s.name}));
  if(JSON.stringify(mine)!==mineSig){mineSig=JSON.stringify(mine);
    $('mine').replaceChildren(...mine.map(s=>el('div',{className:'row item glass'},el('div',{className:'grow'},el('h2',{textContent:s.name}),el('p',{className:'small',textContent:'Already in CSS'})),el('button',{className:'pill',textContent:'Forget',ariaLabel:'Forget '+s.name,onclick:()=>{if(confirm('Forget '+s.name+'? To use it again you would pair it again.'))send('airplay',{action:'forget',uid:s.uid})}}))))}
  $('pair').hidden=!pr;$('found').hidden=!!pr;$('search').hidden=!!pr;
  if(pr){$('pairname').textContent=pr.name;$('pairsay').textContent=pr.step==='code'?'Type the code that '+pr.name+' is showing.':pr.step==='failed'?(pr.message||'Pairing with '+pr.name+' failed.'):pr.step==='working'?'Pairing with '+pr.name:'Asking '+pr.name+' to show a code';
    const code=pr.step==='code';$('pairform').hidden=!code;$('pinok').hidden=!code;$('pincancel').textContent=pr.step==='failed'?'Close':'Cancel';if(code&&step!=='code'&&!$('add').hidden)$('pin').focus()}
  step=pr?pr.step:'';
}
function view(add){$('home').hidden=add;$('add').hidden=!add;$('dock').hidden=add;scrollTo(0,0);$(add?'addtitle':'title').focus();
  if(add&&last&&!(last.network||{}).searched&&!(last.network||{}).searching)send('airplay',{action:'search'})}
$('open').onclick=()=>view(true);$('back').onclick=()=>view(false);
for(const b of document.querySelectorAll('[data-ms]'))b.onclick=()=>{const s=chosen();if(!s)return;s.trimMs+=+b.dataset.ms;$('out').textContent=words(s.trimMs);send('speaker',{uid:s.uid,trimMs:s.trimMs})};
for(const b of $('seg').children)b.onclick=()=>send('speaker',{uid:sel,channel:+b.dataset.ch});
$('search').onclick=()=>send('airplay',{action:'search'});$('pincancel').onclick=()=>{$('pin').value='';send('airplay',{action:'cancel'})};
$('pairform').onsubmit=e=>{e.preventDefault();const pin=$('pin').value;$('pin').value='';send('airplay',{action:'code',pin})};
$('play').onclick=()=>send('mode',{mode:'mac'});$('test').onclick=()=>send('mode',{mode:'test'});$('align').onclick=()=>send('mode',{mode:'align'});$('stop').onclick=()=>send('mode',{mode:'off'});
async function poll(){if(!busy&&!document.hidden)try{const s=await api('state');if(!busy)show(s)}catch(e){say(e.message==='Load failed'||e.message==='Failed to fetch'?"Can't reach your Mac. Check that it's awake and on the same Wi-Fi.":e.message)}
  setTimeout(poll,700)}poll();
</script></body></html>
"""#
