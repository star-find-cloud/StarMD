// Run from app/ with Node. Reads the production JS verbatim. No device, web or network.
'use strict';
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(
  'android/app/src/main/kotlin/dev/starmd/app/OfflineHtmlView.kt', 'utf8');
const js = source.split('private val viewportProbe get() = """')[1].split('""".trimIndent()')[0].trim();

// Optional: save stdout as a local HTML sample. Open it via the real editor.
// Uses the actual browser for layout. Only the text of the header changes.
if (process.argv.includes('--sample')) {
  process.stdout.write('<!doctype html><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width">' +
    '<style>body{margin:0;font:18px sans-serif}header{padding:14px}main{display:grid;' +
    'grid-template-columns:420px 540px}main div{padding:24px;background:#29406d;color:white}' +
    'main div+div{background:#097762}</style><header></header>' +
    '<main><div>Orders &#183; 420px</div><div>Detail &#183; 540px</div></main>' +
    '<script>function read(){const m=' + js + ';const last=document.querySelector("main div+div");' +
    'document.querySelector("header").textContent="Viewport "+m.viewport+" / layoutWidth "+m.layoutWidth+' +
    '" / columns end "+last.getBoundingClientRect().right;}read();addEventListener("resize",read)</script>');
  process.exit(0);
}

function node(tag, width, children = [], left = 0, minWidth = '0px') {
  const box = { left, width, right: left + width, top: 0, height: 80, bottom: 80 };
  return {tag, children, minWidth, clientWidth: width, clientHeight: 600,
    scrollWidth: Math.max(width, ...children.map(c => c.getBoundingClientRect().right)),
    matches: selector => selector.split(',').some(s => s.trim() === tag),
    getClientRects: () => [box], getBoundingClientRect: () => box};
}
function measure(main, meta = 'width=device-width', viewport = 358, min = 0) {
  const body = node('body', Math.max(viewport, min), [main], 0, min+'px');
  const root = node('html', viewport, [body]);
  return vm.runInNewContext(js, {
    document: {documentElement: root, body, querySelector: () => ({content:meta})},
    getComputedStyle: element => ({minWidth:element.minWidth}),
  });
}
const main = (w=358) => node('main', w, [
  node('div',420), node('div',540,[],420),
]);
const fluid = node('main',358,[node('div',120),node('div',238,[],120)]);
let failures = 0;
function check(name,m,expected) {
  console.log(name, JSON.stringify(m), 'expected layoutWidth',expected);
  if (m.layoutWidth !== expected) failures++;
}
check('responsive', measure(fluid), 358);
for (const tag of ['img','table']) {
  check('wide '+tag, measure(node('main',358,[node(tag,1280)])), 358);
}
check('explicit desktop container',measure(main(960)),960);
check('auto main with fixed desktop tracks',measure(main()),960);
const declared = measure(fluid,'width=800, height=360');
console.log('declared', JSON.stringify(declared));
if (declared.declaredWidth !== 800 || declared.declaredHeight !== 360) failures++;
// Diagnostic only. Feed a new measured view width back as the next CSS width.
// No assertion on rounding, device scheduling or native view limits.
let width=358;
const series=[width];
for(let i=0;i<5;i++){
  const m=measure(fluid,'width=device-width',width,Math.round(width*1.1));
  width = m.layoutWidth > width+1 ? m.layoutWidth : width;
  series.push(width);
}
console.log('min-width:110vw, illustrative remeasurements',series.join(' -> '));
process.exitCode=failures?1:0;
