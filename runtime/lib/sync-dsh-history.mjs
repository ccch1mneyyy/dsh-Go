// The standalone host (also shipped as Flutter assets) and bridge npm package
// must both work without the source checkout or a dependency on one another.
// Edit the host modules; run this script to refresh the vendored bridge copies.
import { copyFile } from 'node:fs/promises';
for (const name of ['dsh-history.js', 'zstd-frames.js']) {
  await copyFile(new URL('../agent-host/lib/agents/' + name, import.meta.url),
    new URL('../bridge/dsh-go-bridge/lib/agents/' + name, import.meta.url));
}
