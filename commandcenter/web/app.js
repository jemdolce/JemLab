// Renders window.CC_DATA (written by Publish-CCData.ps1).
// Built with createElement and text nodes only, never innerHTML, so collected text cannot become markup.
'use strict';
const $ = id => document.getElementById(id);
function el(tag, attrs, ...kids) { const e = document.createElement(tag); for (const k in (attrs||{})) { if (k === 'class') e.className = attrs[k]; else e.setAttribute(k, attrs[k]); } for (const c of kids.flat()) { if (c == null || c === false) continue; e.append(c.nodeType ? c : document.createTextNode(String(c))); } return e; }
const ago = s => s == null ? 'never' : s < 90 ? s + ' s ago' : s < 5400 ? Math.round(s/60) + ' min ago' : s < 172800 ? Math.round(s/3600) + ' h ago' : Math.round(s/86400) + ' d ago';
const when = iso => { if (!iso) return '—'; const d = new Date(iso); return isNaN(d) ? '—' : d.toLocaleString([], {month:'short', day:'numeric', hour:'2-digit', minute:'2-digit'}); };
function fresh(src, iv) { // freshness chip for a source
  if (!src || src.status === 'unavailable' && src.ageSeconds == null) return el('span', {class:'fresh'}, el('i', {class:'dot bad'}), 'no data');
  const a = src.ageSeconds, cls = a <= iv*2.5 ? 'ok' : a <= iv*10 ? 'warn' : 'bad';
  return el('span', {class:'fresh'}, el('i', {class:'dot ' + cls}), (src.status === 'ok' ? '' : src.status + ' · '), ago(a));
}
function card(id, title, src, iv, body, why) {
  const c = $(id); c.setAttribute('aria-labelledby', id + '-h'); c.replaceChildren(el('h2', {id: id + '-h'}, title, fresh(src, iv)));
  if (!src || !src.data || (why && src.status === 'unavailable')) { c.append(el('div', {class:'na-box'}, 'Unavailable: ' + (src && src.errors && src.errors.length ? src.errors.join('; ') : 'no data collected yet'))); return; }
  try { c.append(body()); } catch (e) { c.append(el('div', {class:'na-box'}, 'Unavailable: part of this data was not collected')); }
  if (src.status === 'partial' && src.errors && src.errors.length) c.append(el('div', {class:'sub warntx'}, 'Partial data: ' + src.errors.join('; ')));
}
function table(head, rows) { return el('table', {}, el('thead', {}, el('tr', {}, head.map(h => el('th', {}, h)))), el('tbody', {}, rows.map(r => el('tr', {}, r.map(c => el('td', {}, c)))))); }
const yn = (v, goodWhenTrue = true) => v == null ? el('span', {class:'na-box'}, 'n/a') : el('span', {class: (v === goodWhenTrue) ? 'good' : 'badtx'}, v ? 'yes' : 'no');
function tile(label, value, cls, sub) { return el('div', {class:'tile t-' + cls}, el('div', {class:'n'}, value), el('div', {class:'l'}, label), sub ? el('div', {class:'sub'}, sub) : null); }

// any one of these turns the overall status red
const SEVERE = ['A VM is not running', 'AD replication failures', 'Security log was cleared', 'The host has stopped publishing'];

function load() {
  const d = window.CC_DATA;
  if (!d) { $('overall').className = 'pill bad'; $('overall').textContent = 'no data file'; return; }
  const now = Date.now();
  for (const k in d.sources) { const s = d.sources[k]; s.ageSeconds = s.collectedUtc ? Math.max(0, Math.round((now - Date.parse(s.collectedUtc)) / 1000)) : null; }
  const S = d.sources, IV = d.intervals, I = S.infra, G = S.guests, A = S.ad, X = S.security, O = S.ops;
  const issues = [];
  if (now - Date.parse(d.generatedUtc) > 300000) issues.push('The host has stopped publishing');
  // tiles
  const t = $('tiles'); t.replaceChildren();
  const vms = I.data ? I.data.vms : null;
  if (vms) { const up = vms.filter(v => v.state === 'Running').length; t.append(tile('VMs running', up + ' / ' + vms.length, up === vms.length ? 'ok' : 'bad')); if (up < vms.length) issues.push('A VM is not running'); } else { t.append(tile('VMs running', 'n/a', 'na', 'infra unavailable')); issues.push('Infrastructure data unavailable'); }
  if (A.data && A.data.replication) { const bad = A.data.replication.filter(r => r.consecutiveFailures > 0 || r.lastResult !== 0).length; t.append(tile('AD replication', bad ? bad + ' failing' : 'healthy', bad ? 'bad' : 'ok', A.data.replication.length + ' links')); if (bad) issues.push('AD replication failures'); } else { t.append(tile('AD replication', 'n/a', 'na', 'ad unavailable')); issues.push('AD data unavailable'); }
  if (X.data) { const c = X.data.counts; t.append(tile('Failed sign-ins (24 h)', c.failedAuth, c.failedAuth > 20 ? 'bad' : c.failedAuth ? 'warn' : 'ok'), tile('Lockouts (24 h)', c.lockouts, c.lockouts ? 'warn' : 'ok'), tile('Privileged group changes', c.privilegedGroupChanges, c.privilegedGroupChanges ? 'warn' : 'ok', '24 h')); if (c.logCleared) issues.push('Security log was cleared'); } else t.append(tile('Security events', 'n/a', 'na', 'security unavailable'));
  if (A.data && A.data.users) { const lo = A.data.users.lockedOut.length; t.append(tile('Locked out now', lo, lo ? 'bad' : 'ok')); if (lo) issues.push('Account(s) locked out'); }
  if (O.data) {
    const p = O.data.patch, names = Object.keys(p), patched = names.filter(n => p[n].lastRunUtc && p[n].failed === 0).length;
    t.append(tile('Patched via cycle', patched + ' / ' + names.length, patched === names.length ? 'ok' : 'warn', 'see Operations'));
    const h = O.data.health; t.append(tile('Last health run', h ? (h.summary.replace('SUMMARY: ', '').replace(' checks passed', '')) : 'never', h && !h.failed ? 'ok' : 'warn', h ? when(h.lastRunUtc) : ''));
    const dr = O.data.drift.filter(x => !x.ok).length; t.append(tile('Config drift', dr ? dr + ' item(s)' : 'none', dr ? 'bad' : 'ok')); if (dr) issues.push('Configuration drift');
    const bk = O.data.backups[0]; t.append(tile('Newest backup', bk ? Math.round(bk.ageDays) + ' d old' : 'none', bk && bk.ageDays < 14 ? 'ok' : 'warn', bk ? bk.sizeGB + ' GB' : 'no export exists'));
  }
  if (I.data) { const h = I.data.host; t.append(tile('Host RAM available', h.ramAvailableGB + ' GB', h.ramAvailableGB < 2 ? 'bad' : h.ramAvailableGB < 4 ? 'warn' : 'ok', 'of ' + h.ramTotalGB + ' GB'), tile('Host disk free', h.diskCFreeGB + ' GB', h.diskCFreeGB < 100 ? 'warn' : 'ok')); if (h.ramAvailableGB < 2) issues.push('Host memory is low'); }
  // freshness
  card('c-fresh', 'Data sources', null, 0, () => null);
  const fc = $('c-fresh'); fc.replaceChildren(el('h2', {id: 'c-fresh-h'}, 'Data sources and freshness'));
  fc.append(table(['Source', 'Status', 'Collected', 'Notes'], Object.keys(S).map(k => [k, el('span', {class:'pill ' + (S[k].status === 'ok' ? 'ok' : S[k].status === 'partial' ? 'warn' : 'bad')}, S[k].status), fresh(S[k], IV[k]), (S[k].errors || []).slice(0, 2).join('; ')])));
  const stale = Object.keys(S).filter(k => S[k].ageSeconds == null || S[k].ageSeconds > IV[k] * 10); if (stale.length) issues.push('Stale data: ' + stale.join(', '));
  // host
  card('c-host', 'Host resources', I, IV.infra, () => { const h = I.data.host; const rows = [['RAM available', h.ramAvailableGB + ' of ' + h.ramTotalGB + ' GB'], ['Committed memory', h.committedGB + ' GB'], ['CPU load', h.cpuLoadPct + '% (' + h.cpuThreads + ' threads)'], ['Disk C: free', h.diskCFreeGB + ' GB (used ' + h.diskCUsedGB + ' GB)'], ['Host uptime', h.uptimeHours + ' h']]; return table(['Metric', 'Value'], rows); }, true);
  // VMs
  card('c-vms', 'Virtual machines', I, IV.infra, () => table(['VM', 'State', 'Heartbeat', 'Uptime', 'vCPU / load', 'Memory assigned / demand', 'Metered max memory', 'Limits start / min / max', 'Disk on host', 'Checkpoints', 'NICs'],
    I.data.vms.map(v => { const max = v.memMaxGB || 1; return [v.name, el('span', {class:'pill ' + (v.state === 'Running' ? 'ok' : 'bad')}, v.state), v.heartbeat, v.uptimeHours + ' h', v.vcpu + ' / ' + (v.cpuPct ?? '—') + '%',
      [el('div', {}, v.memAssignedGB + ' / ' + v.memDemandGB + ' GB'), el('div', {class:'bar'}, el('i', {style:'width:' + Math.min(100, 100 * v.memAssignedGB / max) + '%'}), el('b', {style:'left:' + Math.min(100, 100 * v.memDemandGB / max) + '%'}))],
      v.meteredMaxMemMB != null ? v.meteredMaxMemMB + ' MB' : 'n/a', v.memStartupGB + ' / ' + v.memMinGB + ' / ' + v.memMaxGB + ' GB', v.diskOnHostGB + ' GB', v.checkpoints, v.nics.join(', ')]; })), true);
  // guests
  card('c-guests', 'Guest health and compliance', G, IV.guests, () => table(['VM', 'Reachable', 'OS / build', 'Reboot pending', 'Defender RT / signatures', 'Firewall on', 'Time source (skew)', 'Licence days', 'C: free', 'Secure channel', 'Auto services not running'],
    Object.keys(G.data).map(n => { const g = G.data[n]; if (!g.reachable) return [n, el('span', {class:'badtx'}, 'no'), el('span', {class:'na-box'}, g.reason || 'unreachable'), '', '', '', '', '', '', '', ''];
      return [n, el('span', {class:'good'}, 'yes'), g.os, yn(g.pendingReboot, false), el('span', {}, yn(g.defenderRealtime), ' / ', el('span', {class: (g.defenderSignatureAgeDays ?? 999) > 7 ? 'warntx' : 'good'}, (g.defenderSignatureAgeDays ?? '?') + ' d old')), yn(g.firewallAllProfiles), (g.timeSource || '').trim() + ' (' + g.clockSkewSeconds + ' s)', g.licenseDaysLeft ?? '—', g.diskCFreeGB + ' GB', g.secureChannel == null ? '—' : yn(g.secureChannel), (g.autoServicesNotRunning || []).length ? (g.autoServicesNotRunning || []).slice(0, 4).map(s => el('span', {class:'chip'}, s)) : 'none']; })), true);
  // Active Directory
  card('c-ad', 'Active Directory', A, IV.ad, () => { const a = A.data; return el('div', {}, table(['Item', 'Value'], [['Domain', a.domain.name + ' (' + a.domain.netbios + ')'], ['Functional level', a.domain.domainMode + ' / forest ' + a.domain.forestMode], ['PDC emulator', a.domain.pdc], ['Schema master', a.domain.schemaMaster], ['Collected from', a.collectedFrom],
    ['Objects', a.counts ? a.counts.groups + ' groups, ' + a.counts.computers + ' computers' : '—'], ['DNS SRV targets', (a.dns ? a.dns.srvTargets.join(', ') : '—')], ['DNS forwarders', a.dns && a.dns.forwarders.length ? a.dns.forwarders.join(', ') : 'none (isolated by design)'], ['Password policies', (a.pso || []).map(p => p.name + ' (min ' + p.minLength + ', lockout ' + p.lockoutThreshold + ')').join('; ')]]), el('h2', {style:'margin-top:10px'}, 'Domain controllers'), table(['Name', 'IP', 'Global catalog', 'OS'], a.dcs.map(d => [d.name, d.ip, yn(d.gc), d.os]))); }, true);
  card('c-repl', 'Replication', A, IV.ad, () => table(['Server', 'Partner', 'Last success', 'Result', 'Failures'], A.data.replication.map(r => [r.server, r.partner, when(r.lastSuccessUtc), r.lastResult === 0 ? el('span', {class:'good'}, 'OK') : el('span', {class:'badtx'}, r.lastResult), r.consecutiveFailures])), true);
  card('c-groups', 'Privileged and tier groups', A, IV.ad, () => table(['Group', 'Members'], Object.keys(A.data.groups).map(g => [g, A.data.groups[g] == null ? el('span', {class:'na-box'}, 'unavailable') : A.data.groups[g].length ? A.data.groups[g].map(m => el('span', {class:'chip'}, m)) : el('span', {class:'na-box'}, 'empty')])), true);
  card('c-users', 'Users and passwords', A, IV.ad, () => { const u = A.data.users; return el('div', {}, table(['Metric', 'Value'], [['Accounts', u.total + ' (' + u.enabled + ' enabled, ' + u.disabled + ' disabled)'], ['Locked out now', u.lockedOut.length ? u.lockedOut.join(', ') : 'none'], ['Password change required at next sign-in', u.mustChangePassword ?? 'n/a'], ['Password never expires', u.passwordNeverExpires.join(', ') || 'none']]), el('h2', {style:'margin-top:10px'}, 'Passwords expiring soonest'), table(['Account', 'Expires', 'Days left'], u.passwordExpiringSoonest.map(p => [p.sam, when(p.expiresUtc), p.daysLeft]))); }, true);
  card('c-gpo', 'Group Policy objects', A, IV.ad, () => table(['GPO', 'Status', 'Modified', 'Computer version', 'User version'], A.data.gpos.map(g => [g.name, g.status, when(g.modifiedUtc), g.computerVersion, g.userVersion])), true);
  // security
  card('c-sec', 'Security activity (24 h)', X, IV.security, () => { const c = X.data.counts; return el('div', {}, table(['Event', 'Count'], [['Failed authentications', c.failedAuth], ['Account lockouts', c.lockouts], ['Group membership changes', c.groupChanges], ['…of which privileged groups', c.privilegedGroupChanges], ['Accounts created', c.accountsCreated], ['Password resets / changes', c.passwordResets + ' / ' + c.passwordChanges], ['Security log cleared', c.logCleared]]),
    el('h2', {style:'margin-top:10px'}, 'Most failed accounts'), X.data.topFailedAccounts.length ? table(['Account', 'Failures'], X.data.topFailedAccounts.map(f => [f.account, f.count])) : el('div', {class:'sub'}, 'none'),
    el('h2', {style:'margin-top:10px'}, 'Vulnerability findings'), el('div', {class:'na-box'}, 'Unavailable: ' + X.data.vulnerabilityFindings.reason)); }, true);
  card('c-secevents', 'Recent security events', X, IV.security, () => el('div', {}, el('h2', {}, 'Failed sign-ins'), X.data.recentFailures.length ? table(['When', 'Account', 'Reason', 'Source'], X.data.recentFailures.map(f => [when(f.t), f.user, f.reason, f.source])) : el('div', {class:'sub'}, 'none'),
    el('h2', {style:'margin-top:10px'}, 'Group changes'), X.data.recentGroupChanges.length ? table(['When', 'Group', 'Change', 'Member', 'By'], X.data.recentGroupChanges.map(f => [when(f.t), el('span', {class: f.privileged ? 'warntx' : ''}, f.group), f.change, f.member, f.by])) : el('div', {class:'sub'}, 'none'),
    el('h2', {style:'margin-top:10px'}, 'Lockouts'), X.data.recentLockouts.length ? table(['When', 'Account', 'Source machine'], X.data.recentLockouts.map(f => [when(f.t), f.account, f.sourceMachine])) : el('div', {class:'sub'}, 'none')), true);
  // operations
  card('c-patch', 'Patch status and health', O, IV.ops, () => el('div', {}, table(['VM', 'Last patch run', 'Before', 'After', 'Installed / failed'], Object.keys(O.data.patch).map(n => { const p = O.data.patch[n]; return p.lastRunUtc ? [n, when(p.lastRunUtc), p.before, p.after, p.installed + ' / ' + p.failed] : [n, el('span', {class:'warntx'}, 'never'), '', '', '']; })),
    el('div', {class:'sub', style:'margin-top:8px'}, O.data.health ? 'Latest health run ' + when(O.data.health.lastRunUtc) + ': ' + O.data.health.summary + (O.data.health.failed ? ' | ' + O.data.health.failed : '') : 'No health run recorded.')), true);
  card('c-drift', 'Configuration drift (baseline vs live)', O, IV.ops, () => table(['Check', 'Expected', 'Actual', 'State'], O.data.drift.map(x => [x.check, x.expected, x.actual, el('span', {class: x.ok ? 'good' : 'badtx'}, x.ok ? 'matches' : 'DRIFT')])), true);
  card('c-cp', 'Checkpoints and backups', O, IV.ops, () => el('div', {}, table(['VM', 'Checkpoint', 'Age (days)'], O.data.checkpoints.map(c => [c.vm, c.name, c.ageDays])), el('h2', {style:'margin-top:10px'}, 'Backup exports'), O.data.backups.length ? table(['Export', 'Age (days)', 'Size', 'Note'], O.data.backups.map(b => [b.name, b.ageDays, b.sizeGB + ' GB', b.note || ''])) : el('div', {class:'na-box'}, 'No backups found')), true);
  card('c-sched', 'Scheduled maintenance and deadlines', O, IV.ops, () => table(['When', 'What', 'Status'], O.data.scheduled.map(s => [s.when, s.what, el('span', {class:'chip'}, s.status)])), true);
  card('c-inc', 'Incident history', O, IV.ops, () => table(['Date', 'Incident', 'Status', 'Lesson'], O.data.incidents.map(i => [i.date, i.title, el('span', {class:'pill ' + (i.status === 'resolved' ? 'ok' : 'warn')}, i.status), i.lesson])), true);
  card('c-auto', 'Recent automation runs (from logs)', O, IV.ops, () => table(['Log', 'When', 'Size', 'Flags'], O.data.recentAutomation.map(a => [a.name, when(a.whenUtc), a.sizeKB + ' KB', a.flagged ? el('span', {class:'warntx'}, 'contains an error or failure line') : el('span', {class:'good'}, 'clean')])), true);
  const o = $('overall'); const count = issues.length; const severe = issues.some(i => SEVERE.includes(i)); o.className = 'pill ' + (count === 0 ? 'ok' : severe || count > 2 ? 'bad' : 'warn'); o.textContent = count === 0 ? 'all clear' : count + ' item(s) need attention'; o.title = issues.join('\n');
  $('refresh').textContent = 'read-only · last refresh ' + new Date().toLocaleTimeString();
}
// Reloads data.js in place so the scroll position survives; the host republishes the file every minute.
function reloadData() {
  const s = document.createElement('script');
  s.src = 'data.js?' + Date.now();
  s.onload = () => { s.remove(); load(); };
  s.onerror = () => s.remove();
  document.head.append(s);
}
load(); setInterval(reloadData, 30000);
