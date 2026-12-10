import { test, expect } from '@playwright/test';
import { AddonContainer } from '../lib/container.mjs';
import { IMAGE } from '../lib/fixtures.mjs';

// Without INGRESS_ONLY=false, only Supervisor's ingress proxy (172.30.32.2)
// may connect, so the published port, reached from the Docker gateway, is
// refused while ttyd itself is serving.
test('the terminal refuses clients other than the ingress proxy by default', async () => {
    const addon = new AddonContainer({
        image: IMAGE,
        env: { INGRESS_ONLY: 'true', AUTO_LAUNCH_CLAUDE: 'false', AUTO_UPDATE_CLAUDE: 'false' },
        readyLog: /Starting web terminal/,
        namePrefix: 'claude-terminal-e2e',
    });
    try {
        await addon.start({ waitForHttp: false });
        await expect.poll(async () => {
            await fetch(`${addon.baseUrl}/`).catch(() => {});
            return addon.logs();
        }, { timeout: 30_000 }).toMatch(/refusing connection from .* due to range option/);
        await expect(fetch(`${addon.baseUrl}/`)).rejects.toThrow();
        const status = await addon.exec('curl', '-s', '-o', '/dev/null', '-w', '%{http_code}', '--unix-socket', '/run/ttyd.sock', 'http://localhost/');
        expect(status).toBe('200');
    } finally {
        await addon.stop();
    }
});
