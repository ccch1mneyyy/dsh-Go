// What the Windows firewall says about this host's program (docs/design/desktop.md, "Windows 防火墙"):
// read only, no elevation. `allowed`: an enabled inbound allow rule for the program on private networks;
// `blocked`: an enabled inbound block rule (it wins); `missing`: neither; null: not Windows or not known.
import { execFile } from 'node:child_process';

const SCRIPT = `
$rules = Get-NetFirewallApplicationFilter -Program $env:DSH_GO_PROGRAM -ErrorAction SilentlyContinue |
  Get-NetFirewallRule -ErrorAction SilentlyContinue |
  Where-Object { $_.Enabled -eq 'True' -and $_.Direction -eq 'Inbound' -and "$($_.Profile)" -match 'Any|Private' }
if ($rules | Where-Object { $_.Action -eq 'Block' }) { 'blocked' }
elseif ($rules | Where-Object { $_.Action -eq 'Allow' }) { 'allowed' }
else { 'missing' }`;

export function firewallState(program = process.execPath, { platform = process.platform, timeoutMs = 10_000 } = {}) {
  if (platform !== 'win32') return Promise.resolve(null);
  return new Promise(resolve => {
    execFile('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', SCRIPT], {
      env: { ...process.env, DSH_GO_PROGRAM: program }, timeout: timeoutMs, windowsHide: true,
    }, (failure, stdout) => {
      const answer = String(stdout).trim();
      resolve(failure || !['allowed', 'blocked', 'missing'].includes(answer) ? null : answer);
    });
  });
}
