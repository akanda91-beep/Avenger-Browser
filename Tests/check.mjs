import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { Script } from "node:vm";
const read = name => readFileSync(new URL("../" + name, import.meta.url), "utf8");
const source = read("Sources/ContentView.swift");
const project = read("project.yml");
assert.doesNotMatch(project, /NSAllowsArbitraryLoads|CODE_SIGNING_ALLOWED/);
assert.equal(project.match(/^    exactVersion:/gm)?.length, 2);
assert.doesNotMatch(source, /c\.host = "www\."|UserDefaults\.standard\.set\(d, forKey: k\)/);
assert.match(source, /AvRecords\.write\(data, k\)/);
assert.match(read("Sources/AvSession.swift"), /AvRecords\.write\(data, Self.key\)/);
assert.match(source, /isLoadingWeb = remote/);
assert.match(source, /guard remote else/);
assert.match(source, /AvPolicy\.completeRange/);
assert.equal(source.match(/t\.taskDescription = id\.uuidString/g)?.length, 2);
assert.match(source, /!view.canGoBack, !view.canGoForward/);
const scripts = source.split(/\r?\n/).filter(line => line.includes("setInterval("));
assert.equal(scripts.length, 3);
for (const line of scripts) {
    assert.match(line, /document\.hidden/);
    new Script("(function(){" + line.trim());
}
// Exercise the actual overlay scheduler without network or page access.
const handlers = {}, jobs = [];
let tick, scans = 0;
const listen = (name, fn) => { handlers[name] = fn; };
const document = {
    hidden: true, addEventListener: listen,
    querySelector: () => true,
    querySelectorAll: () => { scans++; return []; }
};
const overlay = scripts.find(line => line.includes("window.__avO"));
new Script("(function(){" + overlay.trim()).runInNewContext({
    window: { top: {} }, document, addEventListener: listen,
    setInterval: fn => { tick = fn; }, setTimeout: fn => jobs.push(fn)
});
tick();
assert.equal(jobs.length, 0);
document.hidden = false;
handlers.visibilitychange();
for (let i = 0; i < 50; i++) handlers.scroll();
assert.equal(jobs.length, 1);
jobs.shift()();
assert.equal(scans, 1);
handlers.play();
document.hidden = true;
jobs.shift()();
assert.equal(scans, 1);
console.log("Configuration, privacy, download and JavaScript checks passed");
