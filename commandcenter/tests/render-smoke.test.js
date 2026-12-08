// Smoke test: runs web\app.js against a data.js using a minimal DOM stand-in (no browser, no packages).
// It shows that every panel renders without throwing; it does not check appearance or the collectors.
// By default it uses the synthetic sample in tests\fixtures.
//   node tests/render-smoke.test.js                    # synthetic sample
//   node tests/render-smoke.test.js <folder>           # a folder holding index.html, app.js and a published data.js
const fs = require('fs'), path = require('path'), vm = require('vm');
const dir = process.argv[2] || path.join(__dirname, '..', 'web');
const dataFile = process.argv[2] ? path.join(dir, 'data.js') : path.join(__dirname, 'fixtures', 'data.sample.js');
const read = f => fs.readFileSync(path.join(dir, f), 'utf8');

class Node_ { constructor(tag) { this.tag = tag; this.children = []; this.attrs = {}; this.className = ''; this.textContent = ''; this.nodeType = 1; }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  append(...n) { for (const c of n) this.children.push(c); }
  replaceChildren(...n) { this.children = []; this.append(...n); }
  remove() {} }
const byId = {};
for (const m of read('index.html').matchAll(/id="([^"]+)"/g)) byId[m[1]] = new Node_('div');
const document = { getElementById: id => byId[id], createElement: t => new Node_(t), createTextNode: s => ({ nodeType: 3, textContent: String(s) }), head: new Node_('head') };
const timers = [];
const sandbox = { document, console, Date, Math, Object, JSON, Array, String, Number, isNaN, parseInt, parseFloat, setInterval: (f, ms) => timers.push([f, ms]) };
sandbox.window = sandbox;
vm.createContext(sandbox);
vm.runInContext(fs.readFileSync(dataFile, 'utf8'), sandbox);
vm.runInContext(read('app.js'), sandbox);

const count = (n, tag) => (n.tag === tag ? 1 : 0) + n.children.reduce((s, c) => s + (c.children ? count(c, tag) : 0), 0);
const cards = Object.keys(byId).filter(id => id.startsWith('c-') && !id.endsWith('-h'));
const failures = [];
for (const id of cards) { if (byId[id].children.length === 0) failures.push(id + ' is empty'); if (!byId[id].attrs['aria-labelledby']) failures.push(id + ' has no aria-labelledby'); }
if (byId.tiles.children.length < 8) failures.push('only ' + byId.tiles.children.length + ' summary tiles');
console.log(`panels: ${cards.length}, tiles: ${byId.tiles.children.length}, tables: ${cards.reduce((s, id) => s + count(byId[id], 'table'), 0)}, overall: "${byId.overall.textContent}"`);
console.log(`refresh text: ${byId.refresh.textContent}`);
console.log(`auto-reload timers: ${timers.length}`);
if (failures.length) { console.error('FAIL\n' + failures.join('\n')); process.exit(1); }
if (Object.values(byId).some(n => JSON.stringify(n.children).includes('part of this data was not collected'))) { console.error('FAIL\na panel could not be built from the data'); process.exit(1); }
console.log('PASS');
