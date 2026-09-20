const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const scanner = require('../VelaIPA/Resources/LinkScanner.js');

test('preserves signed URL octets, plus signs, order and duplicate keys', () => {
  const url = 'https://cdn.example/app.ipa?sig=a%2Fb%2Bc+z&x=1&x=2';
  assert.deepEqual(scanner.scan(`<a href="${url}">Install</a>`), [{raw:url,kind:'ipa'}]);
});
test('HTML entity decoding', () => {
  assert.equal(scanner.scan('<a href="https://cdn.test/a.ipa?x=1&amp;y=2">x</a>')[0].raw,'https://cdn.test/a.ipa?x=1&y=2');
});
test('escaped JSON and unicode ampersand', () => {
  const text = String.raw`{"url":"https:\/\/cdn.test\/a.ipa?x=1\u0026y=2"}`;
  assert.equal(scanner.scan(text)[0].raw, 'https://cdn.test/a.ipa?x=1&y=2');
});
test('install wrapper retained as one entry', () => {
  const url = 'itms-services://?action=download-manifest&url=https%3A%2F%2Fcdn.test%2Fmanifest%3Fsig%3DA%252BB';
  assert.deepEqual(scanner.scan(url),[{raw:url,kind:'install'}]);
});
test('relative IPA and manifest links', () => {
  assert.deepEqual(scanner.scan(`"../a.ipa?t=1" '/manifest.plist'`),[
    {raw:'../a.ipa?t=1',kind:'ipa'}, {raw:'/manifest.plist',kind:'manifest'}]);
});
test('deduplicates DOM and script references', () => {
  assert.equal(scanner.scan(`"https://cdn.test/a.ipa" "https://cdn.test/a.ipa"`).length,1);
});
test('never treats TestFlight invitation as IPA', () => {
  assert.equal(scanner.scan('https://testflight.apple.com/join/abcdef')[0].kind,'testflight');
});
test('suffix boundary does not match .ipa.png', () => {
  assert.equal(scanner.scan('https://cdn.test/a.ipa.png').length,0);
});
test('query-free uppercase IPA path', () => {
  assert.equal(scanner.scan('https://cdn.test/APP.IPA')[0].kind,'ipa');
});
test('caps discoveries to avoid page flooding', () => {
  assert.equal(scanner.scan(Array.from({length:500},(_,i)=>`"https://cdn.test/${i}.ipa"`).join(' ')).length,128);
});
test('ignores unrelated links', () => {
  assert.deepEqual(scanner.scan('<a href="https://example.test/login">Log in</a>'),[]);
});

function browser(response) {
  const sent=[];
  const events={};
  const storage={UDID:null,UDIDV3:null};
  const context={URL, URLSearchParams, Set, setTimeout, clearTimeout, console, TextDecoder, TextEncoder, Uint8Array,
    location:{search:'',href:'https://site.test/install'},
    localStorage:{getItem:key=>storage[key] || null,setItem:(key,value)=>{storage[key]=String(value)}},
    document:{baseURI:'https://site.test/install',cookie:'',documentElement:{outerHTML:'<html></html>'},addEventListener(){}},
    MutationObserver:class{observe(){}}, XMLHttpRequest:function(){
      this.listeners={};this.responseURL='';this.status=0;this.responseType='';this.responseText='';
    },
    fetch:async()=>response,addEventListener:(name,callback)=>{events[name]=callback;},
    webkit:{messageHandlers:{vela:{postMessage:x=>sent.push(x)}}}};
  context.XMLHttpRequest.prototype.open=function(){};
  context.XMLHttpRequest.prototype.send=function(){};
  context.XMLHttpRequest.prototype.addEventListener=function(name,cb){this.listeners[name]=cb};
  context.XMLHttpRequest.prototype.getResponseHeader=function(){return null};
  context.window=context;
  vm.createContext(context);
  for(const filename of ['LinkScanner.js','BrowserProbe.js'])
    vm.runInContext(fs.readFileSync(path.join(__dirname,'../VelaIPA/Resources',filename),'utf8'),context);
  return {context,sent,events};
}
function links(sent) { return sent.filter(x => !x.event && typeof x.url === 'string' && typeof x.source === 'string'); }
function diagnostics(sent) { return sent.filter(x => x.event === 'diagnostic'); }
function semantics(sent) { return sent.filter(x => x.event === 'semantic'); }
function storageEvents(sent) { return sent.filter(x => x.event === 'storage'); }
test('browser hook returns exact original response while observing small JSON', async()=>{
  let clones=0;
  const response={url:'https://site.test/api',headers:{get:k=>k==='content-type'?'application/json':'100'},
    clone:()=>{clones++;return {text:async()=>'"https://cdn.test/app.ipa?sig=A%2BB"'}}};
  const {context,sent}=browser(response);
  assert.equal(await context.fetch('/api'),response);
  await new Promise(r=>setImmediate(r));
  assert.equal(clones,1);assert.equal(links(sent)[0].url,'https://cdn.test/app.ipa?sig=A%2BB');
  assert.ok(diagnostics(sent).some(x=>x.stage==='fetch-response'));
});
test('browser extracts plistFullPath even when the manifest URL has no .plist suffix',async()=>{
  let clones=0;
  const body=JSON.stringify({data:{data:{plistFullPath:'https://cdn.test/install/manifest?id=abc'}}});
  const response={url:'https://site.test/api/ipa/plistInfo/1',status:200,
    headers:{get:k=>k==='content-type'?'application/json':k==='content-length'?String(body.length):null},
    clone:()=>{clones++;return {text:async()=>body}}};
  const {context,sent}=browser(response);await context.fetch('/api/ipa/plistInfo/1');
  await new Promise(r=>setImmediate(r));
  assert.equal(clones,1);
  assert.equal(links(sent)[0].url,'https://cdn.test/install/manifest?id=abc');
  assert.equal(links(sent)[0].source,'接口清单');
});
test('browser reports only safe semantic MDM state without leaking identifiers',async()=>{
  const body=JSON.stringify({data:{status:2,udid:'DEVICE-SECRET-1234567890',mobileConfig:'/storage/mdm/SECRET.mobileconfig'}});
  const response={url:'https://site.test/api/device/install/query',status:200,
    headers:{get:k=>k==='content-type'?'application/json':k==='content-length'?String(body.length):null},
    clone:()=>({text:async()=>body})};
  const {context,sent}=browser(response);
  context.document.cookie='UDID=COOKIE-SECRET; other=x';
  context.localStorage.setItem('UDID','LOCAL-SECRET');
  await context.fetch('/api/device/install/query');
  await new Promise(r=>setImmediate(r));
  const state=semantics(sent)[0];
  assert.equal(state.endpoint,'/api/device/install/query');
  assert.equal(state.dataStatus,'2');
  assert.equal(state.hasUDID,'yes');
  assert.equal(state.hasMobileConfig,'yes');
  const serialized=JSON.stringify(sent);
  assert.equal(serialized.includes('DEVICE-SECRET'),false);
  assert.equal(serialized.includes('COOKIE-SECRET'),false);
  assert.equal(serialized.includes('LOCAL-SECRET'),false);
  assert.ok(storageEvents(sent).some(x=>x.cookieUDID==='yes' && x.localUDID==='yes'));
});
test('storage snapshot treats empty UDID cookie and localStorage as missing',()=>{
  const {context,sent,events}=browser({});
  context.document.cookie='UDID=%22%22; UDIDV3=';
  context.localStorage.setItem('UDID','');
  events['vela-diagnostic-snapshot']();
  const last=storageEvents(sent).at(-1);
  assert.equal(last.cookieUDID,'no');
  assert.equal(last.cookieUDIDV3,'no');
  assert.equal(last.localUDID,'no');
});
test('semantic polling emits milestone repeat counts without leaking response values',async()=>{
  const body=JSON.stringify({data:{status:0,udid:'SECRET-DEVICE'}});
  const response={url:'https://site.test/api/device/install/query',status:200,
    headers:{get:k=>k==='content-type'?'application/json':k==='content-length'?String(body.length):null},
    clone:()=>({text:async()=>body})};
  const {context,sent}=browser(response);
  for(let i=0;i<5;i++) {
    await context.fetch('/api/device/install/query');
    await new Promise(r=>setImmediate(r));
  }
  assert.deepEqual(semantics(sent).map(x=>x.repeat),['1','2','3','5']);
  assert.equal(JSON.stringify(sent).includes('SECRET-DEVICE'),false);
});
test('browser records XHR error timeout and abort diagnostics',()=>{
  const {context,sent}=browser({});
  const xhr=new context.XMLHttpRequest();
  xhr.open('GET','/api/app/AppDataInfo/demo');
  xhr.send();
  xhr.listeners.error.call(xhr);
  xhr.listeners.timeout.call(xhr);
  xhr.listeners.abort.call(xhr);
  const stages=diagnostics(sent).map(x=>x.stage);
  assert.ok(stages.includes('xhr-error'));
  assert.ok(stages.includes('xhr-timeout'));
  assert.ok(stages.includes('xhr-abort'));
});
test('browser hook never clones IPA download body',async()=>{
  let clones=0;
  const response={url:'https://cdn.test/app.ipa',headers:{get:k=>k==='content-type'?'application/octet-stream':'999999999'},clone:()=>{clones++}};
  const {context,sent}=browser(response);
  await context.fetch('/download');assert.equal(clones,0);assert.equal(links(sent).length,1);
});
test('browser streams an unbounded small JSON response with a hard cap',async()=>{
  let reads=0, cancelled=false;
  const payload=new TextEncoder().encode('"https://cdn.test/stream.ipa?sig=A%2BB"');
  const response={url:'https://site.test/api',status:200,headers:{get:k=>k==='content-type'?'application/json':null},
    clone:()=>({body:{getReader:()=>({read:async()=>reads++===0?{done:false,value:payload}:{done:true},cancel:()=>{cancelled=true}})}})};
  const {context,sent}=browser(response);await context.fetch('/api');
  await new Promise(r=>setImmediate(r));await new Promise(r=>setImmediate(r));
  assert.equal(cancelled,false);assert.equal(links(sent)[0].url,'https://cdn.test/stream.ipa?sig=A%2BB');
});
test('browser aborts an unbounded text response once it exceeds the cap',async()=>{
  let cancelled=false,reads=0;
  const response={url:'https://site.test/api',status:200,headers:{get:k=>k==='content-type'?'application/json':null},
    clone:()=>({body:{getReader:()=>({read:async()=>reads++===0?{done:false,value:new Uint8Array(524289)}:{done:true},cancel:()=>{cancelled=true}})}})};
  const {context,sent}=browser(response);await context.fetch('/api');
  await new Promise(r=>setImmediate(r));assert.equal(cancelled,true);assert.equal(links(sent).length,0);
});
test('browser skips large text response copies',async()=>{
  let clones=0;
  const response={url:'https://site.test/api',headers:{get:k=>k==='content-type'?'application/json':'9999999'},clone:()=>{clones++}};
  const {context}=browser(response);await context.fetch('/api');assert.equal(clones,0);
});
test('browser does not emit duplicate requests',async()=>{
  const response={url:'https://cdn.test/app.ipa',headers:{get:()=>null}};
  const {context,sent}=browser(response);await context.fetch('/a');await context.fetch('/a');assert.equal(links(sent).length,1);
});
test('explicit rescan redelivers a previously discovered install entry',()=>{
  const {context,sent,events}=browser({});
  context.document.documentElement.outerHTML='<a href="itms-services://?action=download-manifest&amp;url=https%3A%2F%2Fsite.test%2Fmanifest.plist">Install</a>';
  events.load();events.load();
  assert.equal(links(sent).length,1);
  events['vela-rescan']();
  assert.equal(links(sent).length,2);
  assert.equal(links(sent)[1].url,links(sent)[0].url);
});
test('rescan detects replacement signed URL after initial scan',()=>{
  const {context,sent,events}=browser({});
  context.document.documentElement.outerHTML='<a href="https://cdn.test/a.ipa?sig=old">Old</a>';
  events.load();
  context.document.documentElement.outerHTML='<a href="https://cdn.test/a.ipa?sig=new%2Bvalue">New</a>';
  events['vela-rescan']();
  assert.equal(links(sent).length,2);
  assert.equal(links(sent)[1].url,'https://cdn.test/a.ipa?sig=new%2Bvalue');
});

