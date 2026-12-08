// Synthetic sample data for render-smoke.test.js. Nothing here was collected from a lab.
window.CC_DATA = (function () {
  const t = new Date().toISOString();
  const src = data => ({ status: 'ok', collectedUtc: t, errors: [], data });
  const vm = name => ({ name, state: 'Running', heartbeat: 'OkApplicationsHealthy', uptimeHours: 1, cpuPct: 1, vcpu: 2, memAssignedGB: 2, memDemandGB: 1,
    memStartupGB: 4, memMinGB: 1, memMaxGB: 4, meteredMaxMemMB: 4096, diskOnHostGB: 10, checkpoints: 0, nics: ['Network Adapter@Sample-Switch'] });
  const guest = { reachable: true, os: 'Sample OS 1.0', pendingReboot: false, defenderRealtime: true, defenderSignatureAgeDays: 1, firewallAllProfiles: true,
    timeSource: 'sample-source', clockSkewSeconds: 0, licenseDaysLeft: 90, diskCFreeGB: 20, secureChannel: null, autoServicesNotRunning: [] };
  return {
    generatedUtc: t,
    intervals: { infra: 60, guests: 300, ad: 300, security: 300, ops: 600 },
    sources: {
      infra: src({ host: { ramTotalGB: 32, ramAvailableGB: 8, committedGB: 20, cpuLoadPct: 5, cpuThreads: 8, diskCFreeGB: 200, diskCUsedGB: 100, uptimeHours: 1 },
        vms: ['VM-A', 'VM-B'].map(vm), connectivity: {} }),
      guests: src({ 'VM-A': guest, 'VM-B': { reachable: false, reason: 'sample unreachable guest' } }),
      ad: src({
        domain: { name: 'sample.test', netbios: 'SAMPLE', domainMode: 'Sample', forestMode: 'Sample', pdc: 'VM-A', schemaMaster: 'VM-A' }, collectedFrom: 'VM-A',
        counts: { groups: 1, computers: 2 }, dns: { srvTargets: ['vm-a.sample.test'], forwarders: [] }, pso: [{ name: 'PSO-Sample', minLength: 12, lockoutThreshold: 5 }],
        dcs: [{ name: 'VM-A', ip: '192.0.2.10', gc: true, os: 'Sample OS' }],
        replication: [{ server: 'VM-A', partner: 'VM-B', lastSuccessUtc: t, lastResult: 0, consecutiveFailures: 0 }],
        groups: { 'Sample Group': ['sample.user'], 'Empty Group': [], 'Unreadable Group': null },
        users: { total: 2, enabled: 2, disabled: 0, lockedOut: [], mustChangePassword: 1, passwordNeverExpires: [], passwordExpiringSoonest: [{ sam: 'sample.user', expiresUtc: t, daysLeft: 30 }] },
        gpos: [{ name: 'Sample-GPO', status: 'AllSettingsEnabled', modifiedUtc: t, computerVersion: 1, userVersion: 0 }] }),
      security: src({ windowHours: 24, dcsRead: ['VM-A'],
        counts: { failedAuth: 1, lockouts: 0, groupChanges: 0, privilegedGroupChanges: 0, accountsCreated: 0, passwordResets: 0, passwordChanges: 0, logCleared: 0 },
        topFailedAccounts: [{ account: 'sample.user', count: 1 }], recentFailures: [{ t, user: 'sample.user', reason: 'wrong password', source: '192.0.2.50' }],
        recentGroupChanges: [], recentLockouts: [], vulnerabilityFindings: { available: false, reason: 'sample' } }),
      ops: src({ patch: { 'VM-A': { lastRunUtc: t, before: '1.0', after: '1.1', installed: 1, failed: 0 }, 'VM-B': { lastRunUtc: null } },
        health: { lastRunUtc: t, summary: 'SUMMARY: 1 of 1 checks passed', failed: '' }, recentAutomation: [{ name: 'sample.log', whenUtc: t, sizeKB: 1, flagged: false }],
        checkpoints: [], backups: [{ name: 'Sample backup', ageDays: 1, sizeGB: 1 }], drift: [{ check: 'Sample check', expected: '1', actual: '1', ok: true }],
        scheduled: [{ when: '2000-01-01', what: 'Sample task', status: 'planned' }], incidents: [{ date: '2000-01-01', title: 'Sample incident', status: 'resolved', lesson: 'Sample lesson' }] })
    }
  };
})();
