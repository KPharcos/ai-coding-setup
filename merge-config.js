// Merges ai-coding-setup's settings into existing config files (keeps a .bak copy). Used by setup.sh and setup.ps1.
// MODE=opencode | oc-plugin | json-set | llama-swap, the rest comes in environment variables.
const fs = require('fs'), path = require('path'), e = process.env;
function read(f) {
  if (!fs.existsSync(f)) return null;
  fs.copyFileSync(f, f + '.bak');
  return fs.readFileSync(f, 'utf8');
}
function load(f) {
  const raw = (read(f) || '').replace(/^\uFEFF/, '') || null;  // Windows editors add a BOM
  if (raw === null) return {};
  try { return JSON.parse(raw); } catch (_) {}
  try { return JSON.parse(raw.replace(/^\s*\/\/.*$/gm, '').replace(/,(\s*[}\]])/g, '$1')); }
  catch (_) {
    fs.copyFileSync(f, f + '.invalid');  // .bak is rewritten by every later merge; this copy keeps the original
    console.error('WARN: could not parse ' + f + ' - starting fresh, old file kept as ' + f + '.invalid');
    return {};
  }
}
function save(f, o) { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, typeof o === 'string' ? o : JSON.stringify(o, null, 2) + '\n'); }
// Set our values over the user's, and name every value that was replaced (.bak is rewritten by a later merge).
function force(o, values, name) {
  for (const [k, v] of Object.entries(values)) {
    if (o[k] !== undefined && JSON.stringify(o[k]) !== JSON.stringify(v))
      console.error(`NOTE: ${e.CFG_FILE}: ${name}${k} was ${JSON.stringify(o[k])}, now ${JSON.stringify(v)}`);
    o[k] = v;
  }
  return o;
}
const models = JSON.parse(e.MODELS || '[]');

if (e.MODE === 'opencode') {
  // One provider "local" (V1 "provider" key: OpenCode V2 migrates it and merges it with a V2 "providers" map,
  // so a file that already uses "providers" keeps working). Every model goes through llama-swap.
  const c = load(e.CFG_FILE);
  c.$schema = c.$schema || 'https://opencode.ai/config.json';
  c.provider = c.provider || {};
  // The Ollama provider older versions of this setup wrote (only local-coder) has no server any more.
  const ol = c.provider.ollama;
  if (ol && ol.models && Object.keys(ol.models).join() === 'local-coder') delete c.provider.ollama;
  const p = c.provider.local = c.provider.local || {};
  p.npm = '@ai-sdk/openai-compatible';
  p.name = p.name || 'Local models (llama-swap)';
  // No timeouts: 2147483647 ms (~24 days) is the largest value timers accept
  const NO_TIMEOUT = 2147483647;
  p.options = Object.assign({}, p.options, { baseURL: e.BASE_URL, apiKey: 'local',
    timeout: NO_TIMEOUT, headerTimeout: NO_TIMEOUT, chunkTimeout: NO_TIMEOUT });
  p.models = p.models || {};
  for (const m of models) p.models[m.id] = { name: m.name, limit: { context: m.ctx, output: Math.floor(m.ctx / 8) } };
  // small_model on the same model: another model would make llama-swap swap models in the middle of a session.
  c.model = 'local/' + e.MODEL;
  c.small_model = 'local/' + e.MODEL;
  // One model slot: a background summary request evicts the prompt cache, and hybrid models (Qwen4) then reread the whole prompt.
  c.compaction = force(Object.assign({}, c.compaction), { background: false }, 'compaction.');
  // Same reason: the title agent sends its own request to that slot. Off means sessions keep the default title.
  c.agent = c.agent || {};
  c.agent.title = force(Object.assign({}, c.agent.title), { disable: true }, 'agent.title.');
  c.mcp = c.mcp || {};
  const m = { type: 'remote', url: e.C7_URL, enabled: true };
  if (e.C7_KEY) m.headers = { CONTEXT7_API_KEY: e.C7_KEY };
  c.mcp.context7 = m;
  // Permissions in the V1 format (a "permission" object): OpenCode V1 refuses the V2 "permissions" array
  // ("V2 permissions are not supported by OpenCode V1"), while V2 still reads V1 fields. One file fits both.
  // All allowed by default; execute deny switches Code Mode off (local models write Node code there and fail).
  // Last matching rule wins, so the user's own rules go after ours and still win.
  const perm = { '*': 'allow', execute: 'deny' };
  const actionOnly = ['question', 'websearch', 'doom_loop'];  // V1 accepts only a plain effect for these
  const put = (action, resource, effect) => {
    const cur = perm[action];
    if (resource === '*' || actionOnly.includes(action)) {
      if (typeof cur === 'object') cur['*'] = effect; else perm[action] = effect;
      return;
    }
    const o = typeof cur === 'object' ? cur : (cur ? { '*': cur } : {});
    o[resource] = effect; perm[action] = o;
  };
  const oldV1 = typeof c.permission === 'string' ? { '*': c.permission } : (c.permission || {});
  for (const [k, v] of Object.entries(oldV1)) {
    if (typeof v === 'string') put(k, '*', v); else for (const [r, ef] of Object.entries(v || {})) put(k, r, ef);
  }
  // Convert V2 rules (from older versions of this setup or the user) to V1; ours are already in perm.
  const v1Name = { shell: 'bash', subagent: 'task' };
  for (const r of Array.isArray(c.permissions) ? c.permissions : []) {
    if (!r || !r.action || !r.effect) continue;
    const res = r.resource || '*';
    if (res === '*' && ((r.action === '*' && r.effect === 'allow') || (r.action === 'execute' && r.effect === 'deny'))) continue;
    put(v1Name[r.action] || r.action, res, r.effect);
  }
  delete c.permissions;
  c.permission = perm;
  save(e.CFG_FILE, c);
} else if (e.MODE === 'oc-plugin') {
  // V1 "plugin" key: OpenCode V2 reads it too (merged into its "plugins" list). REMOVE=1 takes it out.
  if (!e.REMOVE || fs.existsSync(e.CFG_FILE)) {
    const c = load(e.CFG_FILE);
    c.plugin = (Array.isArray(c.plugin) ? c.plugin : []).filter(x => x !== e.PLUGIN);
    if (!e.REMOVE) c.plugin.push(e.PLUGIN);
    if (!c.plugin.length) delete c.plugin;
    save(e.CFG_FILE, c);
  }
} else if (e.MODE === 'json-set') {
  // VALUES (JSON): always set; the user's other keys stay.
  save(e.CFG_FILE, force(load(e.CFG_FILE), JSON.parse(e.VALUES), ''));
} else if (e.MODE === 'llama-swap') {
  // Text edit, not a YAML round trip: every line we do not own stays byte-for-byte (BOM and line endings too).
  // We own only the model blocks we wrote (marked by the MARK line) whose id is in MODELS ({id, name, cmd,
  // cmdStop?, proxy?}), and add the two top-level keys only when missing.
  // shortcut: model blocks are found by indentation (the layout llama-swap's docs use); flow-style YAML is not handled.
  const MARK = '# ai-coding-setup: this entry is rewritten on every run';
  const raw = read(e.CFG_FILE);
  const bom = raw && raw[0] === '\uFEFF' ? '\uFEFF' : '', eol = raw && raw.includes('\r\n') ? '\r\n' : '\n';
  let lines = raw === null
    ? ['# On-demand local models for OpenCode, written by ai-coding-setup. The opencode wrapper starts and stops llama-swap.', 'models:']
    : raw.slice(bom.length).replace(/\r?\n$/, '').split(/\r?\n/);
  const top = k => lines.findIndex(l => l.startsWith(k + ':'));
  if (top('models') < 0) lines.push('models:');
  if (top('globalTTL') < 0) lines.splice(top('models'), 0, 'globalTTL: 1800   # unload an idle model after 30 min');
  if (top('healthCheckTimeout') < 0) lines.splice(top('models'), 0, 'healthCheckTimeout: 600   # a first start may prepare files');
  const start = top('models') + 1;
  let end = lines.findIndex((l, i) => i >= start && /^[^\s#]/.test(l));
  if (end < 0) end = lines.length;
  const section = lines.slice(start, end);
  const indentOf = l => l.length - l.trimStart().length;
  const first = section.find(l => l.trim() && !l.trim().startsWith('#'));
  const ki = first ? indentOf(first) : 2;
  // The whole key: quoted up to the closing quote, else up to ": " or a trailing ":" ("gpt-oss-20b:high":).
  const keyOf = t => { let m = /^(["'])(.*?)\1\s*:/.exec(t); if (m) return m[2]; m = /^(.*?):(\s|$)/.exec(t); return m ? m[1] : t; };
  const isKey = l => l.trim() && !l.trim().startsWith('#') && indentOf(l) === ki;
  const ids = new Set(models.map(m => m.id)), userIds = new Set(), kept = [];
  for (let i = 0; i < section.length;) {
    let j = i + 1;
    if (isKey(section[i])) while (j < section.length && (!section[j].trim() || indentOf(section[j]) > ki)) j++;  // a comment at key level ends a block
    const id = isKey(section[i]) ? keyOf(section[i].trim()) : null;
    if (id !== null && ids.has(id) && section.slice(i, j).some(l => l.trim() === MARK)) { i = j; continue; }
    if (id !== null && ids.has(id)) userIds.add(id);
    kept.push(...section.slice(i, j)); i = j;
  }
  while (kept.length && !kept[kept.length - 1].trim()) kept.pop();
  const pad = ' '.repeat(ki), block = (k, v) => [`${pad}  ${k}: |`, ...v.split('\n').map(x => `${pad}    ${x}`)];
  for (const m of models) {
    if (userIds.has(m.id)) { console.error(`WARN: kept your own llama-swap entry "${m.id}" in ${e.CFG_FILE}; it serves local/${m.id}.`); continue; }
    if (kept.length) kept.push('');
    kept.push(`${pad}${JSON.stringify(m.id)}:`, `${pad}  ${MARK}`, `${pad}  name: ${JSON.stringify(m.name)}`, ...block('cmd', m.cmd));
    if (m.cmdStop) kept.push(...block('cmdStop', m.cmdStop));
    if (m.proxy) kept.push(`${pad}  proxy: ${m.proxy}`, `${pad}  unloadTimeout: 60`);
  }
  lines = [...lines.slice(0, start), ...kept, ...(end < lines.length ? [''] : []), ...lines.slice(end)];
  save(e.CFG_FILE, bom + lines.join(eol) + eol);
}
