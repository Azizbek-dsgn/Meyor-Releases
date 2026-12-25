// Old Hustler installed and left with a background copy (an AI's MCP server) → the silent installer started by a program that quits at once.
const fs = require('fs'), path = require('path'), { spawn, execFileSync } = require('child_process'); const T = process.env.RUNNER_TEMP;
if (process.argv[2] === 'go') { spawn(process.argv[3], ['/S', '--force-run'], { detached: true, stdio: 'ignore', windowsHide: true }).unref(); setTimeout(() => process.exit(0), 400); }
else (async () => {
  const wait = ms => new Promise(r => setTimeout(r, ms)), ps = c => execFileSync('powershell.exe', ['-NoProfile', '-Command', c], { encoding: 'utf8' }).trim();
  const get = v => { const f = path.join(T, v + '.exe'); execFileSync('curl.exe', ['-sSLfo', f, `https://github.com/Azizbek-dsgn/Meyor-Releases/releases/download/v${v}/Meyor-${v}-win-x64.exe`]); return f; };
  const exe = () => ps("Get-ChildItem \"$env:LOCALAPPDATA\\Programs\" -Recurse -Filter Hustler.exe -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName"), ver = f => ps(`(Get-Item '${f}').VersionInfo.ProductVersion`);
  execFileSync(get('0.9.20'), ['/S']); await wait(3000); const f = exe(); console.log('RESULT before', ver(f));
  const idle = path.join(T, 'idle.js'); fs.writeFileSync(idle, 'setInterval(()=>{},1000)');
  spawn(f, [idle], { detached: true, stdio: 'ignore', env: { ...process.env, ELECTRON_RUN_AS_NODE: '1' } }).unref(); await wait(2000); console.log('RESULT background copies', ps('@(Get-Process Hustler -ErrorAction SilentlyContinue).Count'));
  execFileSync(process.execPath, [__filename, 'go', get('0.9.28')]);
  for (let i = 0; i < 30; i++) { await wait(3000); let v = ''; try { v = ver(f); } catch {} if (/^0\.9\.28/.test(v)) break; }
  await wait(8000); console.log('RESULT after', ver(exe()), 'open windows:', ps('@(Get-Process Hustler -ErrorAction SilentlyContinue).Count'));
})();
