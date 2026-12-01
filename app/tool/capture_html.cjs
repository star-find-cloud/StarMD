const fs = require('node:fs');
const {spawn} = require('node:child_process');
const path = require('node:path');
const root = path.resolve(__dirname,'../build/ui-review');
const chrome = spawn('C:/Program Files/Google/Chrome/Application/chrome.exe', ['--headless','--disable-gpu','--no-first-run','--remote-allow-origins=*','--remote-debugging-port=9226',`--user-data-dir=${root}/cdp-profile`], {windowsHide:true,stdio:'ignore'});
(async()=>{
 let page;
 for(let i=0;i<50;i++) {try{page=await (await fetch('http://localhost:9226/json/new?about:blank',{method:'PUT'})).json();break;}catch{await new Promise(r=>setTimeout(r,200));}}
 if(!page) throw Error('Chrome startup failed');
 const ws = new WebSocket(page.webSocketDebuggerUrl); await new Promise(r=>ws.onopen=r);
 let id=0;const pending=new Map();ws.onmessage=e=>{const m=JSON.parse(e.data);if(m.id){pending.get(m.id)?.(m);pending.delete(m.id);}};
 const send=(method,params={})=>new Promise((resolve,reject)=>{const next=++id;pending.set(next,m=>m.error?reject(m.error):resolve(m.result));ws.send(JSON.stringify({id:next,method,params}));});
 await send('Page.enable'); await send('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
 for(const tab of ['md','git','ai','profile']) {
  await send('Page.navigate',{url:`file:///${root.replaceAll('\\','/')}/reference-${tab}.html`});
  await new Promise(r=>setTimeout(r,600));
  const result=await send('Page.captureScreenshot',{format:'png'});fs.writeFileSync(`${root}/html-${tab}.png`,Buffer.from(result.data,'base64'));
 }
 ws.close();chrome.kill();
})().catch(e=>{console.error(e);chrome.kill();process.exitCode=1;});
