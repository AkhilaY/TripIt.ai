// App Store screenshots (6.9", 1320 x 2868): each app screenshot in a phone on white like the icon, with its caption.
// node render.js <folder with found, home, plan, library, map, invite, packing and edit .png> <output folder>
// Screenshots should have their own status bar painted out; a clean one is drawn. Keep real people's data out of them.
const [IN,OUT]=process.argv.slice(2);
const {chromium}=require('playwright');const fs=require('fs');
const uri=f=>'data:image/png;base64,'+fs.readFileSync(f).toString('base64');
const font=(w,f)=>`@font-face{font-family:A;font-weight:${w};src:url(data:font/ttf;base64,${fs.readFileSync(f).toString('base64')})}`;
const fonts=font(400,__dirname+'/../../Shared/Fonts/AlbertSans-Regular.ttf')+font(500,__dirname+'/../../Shared/Fonts/AlbertSans-Medium.ttf')+font(600,__dirname+'/../../Shared/Fonts/AlbertSans-SemiBold.ttf');
// name, caption, clock colour, and a card to lift off the phone: [left, top, right, bottom, corner] in screenshot pixels, its width
// here, and the edge it keeps (so it grows over empty space and not over its neighbour)
const shots=[['found','Save the places<br>from any post','dark',[44,882,1162,1384,44],1120,'bottom'],['home','Your next trip,<br>at a glance','dark',[60,621,1097,1262,92],1180],
 ['plan','Plan around<br>your bookings','light',[51,1050,1154,1201,42],1160,'bottom'],['library','Filed by city,<br>automatically','dark'],['map','Every day,<br>on the map','light'],
 ['invite','Plan it<br>together','dark',[93,1196,1113,1812,92],1160,'top'],['packing','Packed for<br>the weather','dark'],['edit','A daily edit<br>of ideas','light']];
const bar=c=>{const k=c==='light'?'#fff':'#000';return `<svg style="position:absolute;left:0;top:0;width:100%" viewBox="0 0 402 62"><text x="59" y="33" text-anchor="middle" dominant-baseline="middle" font-family="A" font-weight="600" font-size="17" fill="${k}">9:41</text>
<g fill="${k}"><rect x="289" y="31" width="3.2" height="5" rx="1"/><rect x="294" y="28.5" width="3.2" height="7.5" rx="1"/><rect x="299" y="26" width="3.2" height="10" rx="1"/><rect x="304" y="23.5" width="3.2" height="12.5" rx="1"/></g>
<g fill="none" stroke="${k}" stroke-width="2.4" stroke-linecap="round"><path d="M314.5 28.2a11 11 0 0 1 15 0"/><path d="M317.6 31.4a6.6 6.6 0 0 1 8.8 0"/></g><circle cx="322" cy="34.6" r="1.7" fill="${k}"/>
<rect x="337.5" y="23.8" width="24" height="12" rx="3.8" fill="none" stroke="${k}" stroke-opacity=".4"/><rect x="339.5" y="25.8" width="20" height="8" rx="2.2" fill="${k}"/><path d="M363 27.8v4.2a2.2 2.2 0 0 0 0-4.2" fill="${k}" fill-opacity=".4"/></svg>`};
const BG='#ffffff';
const lift=([img,,,box,w,keep])=>{if(!box)return '';const [l,t,r,b,c]=box,k=w/(r-l),h=(b-t)*k,f=994/1206,top=580+(keep==='top'?t*f:keep==='bottom'?b*f-h:(t+b)/2*f-h/2);
return `<div style="position:absolute;left:${(1320-w)/2}px;top:${top}px;width:${w}px;height:${h}px;border-radius:${c*k}px;background:url(${uri(IN+'/'+img+'.png')}) ${-l*k}px ${-t*k}px/${1206*k}px auto;box-shadow:0 40px 90px rgba(23,17,13,.26),0 6px 18px rgba(23,17,13,.10)"></div>`};
const page=(shot)=>{const [img,cap,b]=shot;return `<style>${fonts}*{box-sizing:border-box;margin:0}body{width:1320px;height:2868px;background:${BG};font-family:A;color:#17110d;overflow:hidden;position:relative}
h1{font-weight:600;font-size:124px;line-height:1.08;letter-spacing:-2.5px;text-align:center;padding-top:170px}
.p{position:absolute;left:50%;top:560px;width:1034px;height:2201px;transform:translateX(-50%);border-radius:160px;background:#0c0a09;padding:20px;box-shadow:0 50px 110px rgba(0,0,0,.20),0 0 0 3px #3b3633}
.s{position:relative;width:994px;height:2161px;border-radius:142px;overflow:hidden}.s img{width:100%;display:block}</style>
<h1>${cap}</h1><div class=p><div class=s><img src="${uri(IN+'/'+img+'.png')}">${bar(b)}</div></div>${lift(shot)}`};
(async()=>{const br=await chromium.launch();const pg=await br.newPage({viewport:{width:1320,height:2868}});
for(const [i,shot] of shots.entries()){if(!fs.existsSync(`${IN}/${shot[0]}.png`)){console.log('missing',shot[0]);continue}
await pg.setContent(page(shot));await pg.evaluate(()=>document.fonts.ready);await pg.screenshot({path:`${OUT}/${i+1}-${shot[0]}.png`});console.log('made',shot[0]);}
await br.close();})();
