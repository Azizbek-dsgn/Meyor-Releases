// Which ways of starting PowerShell from a program that quits right after actually run the script?
const fs = require('fs'), path = require('path'), { spawn, spawnSync } = require('child_process');
const dir = path.join(process.env.RUNNER_TEMP, 'probe'); fs.mkdirSync(dir, { recursive: true });
const ps = path.join(dir, 'mark.ps1'); fs.writeFileSync(ps, 'param([string]$File)\nStart-Sleep -Milliseconds 1500\nSet-Content -LiteralPath $File -Value "ran"\n');
const base = f => ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ps, '-File', f];
const args = f => ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', `& '${ps}' -File '${f}'`];
const hid = f => ['-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-Command', `& '${ps}' -File '${f}'`];
const V = {
  'detached+hide+WindowStyle': f => ['powershell.exe', hid(f), { detached: true, stdio: 'ignore', windowsHide: true }],
  'detached+hide': f => ['powershell.exe', args(f), { detached: true, stdio: 'ignore', windowsHide: true }],
  'detached': f => ['powershell.exe', args(f), { detached: true, stdio: 'ignore' }],
  'hide+WindowStyle': f => ['powershell.exe', hid(f), { stdio: 'ignore', windowsHide: true }],
  'hide': f => ['powershell.exe', args(f), { stdio: 'ignore', windowsHide: true }],
  'cmd-start': f => ['cmd.exe', ['/d', '/c', 'start', '""', '/min', 'powershell.exe', ...hid(f)], { detached: true, stdio: 'ignore', windowsHide: true }]
};
if (process.argv[2]) { const [c, a, o] = V[process.argv[2]](process.argv[3]); const p = spawn(c, a, o); p.on('error', e => console.log('spawn error', e.message)); p.on('exit', (code, s) => console.log('exit within 400ms', code, s)); p.unref(); setTimeout(() => process.exit(0), 400); }
else { let i = 0; const out = {}; for (const k of Object.keys(V)) { const f = path.join(dir, 'm' + i++); out[k] = f; const r = spawnSync(process.execPath, [__filename, k, f], { encoding: 'utf8' }); console.log(k, '|', r.stdout.trim()); }
  setTimeout(() => { for (const k in out) console.log((fs.existsSync(out[k]) ? 'RAN      ' : 'NEVER RAN') + ' ' + k); }, 20000); }
