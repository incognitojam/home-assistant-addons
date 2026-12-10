import { test, expect } from '../lib/fixtures.mjs';
import { docker } from '../lib/container.mjs';

const token = 'sk-ant-oat01-e2e-synthetic-token';

test.use({ addonEnv: { AUTO_LAUNCH_CLAUDE: 'false', AUTO_UPDATE_CLAUDE: 'false', CLAUDE_CODE_OAUTH_TOKEN: `  ${token.slice(0, 12)} ${token.slice(12)} ` } });

test('a long-lived token is used without being logged, and a saved login is flagged', async ({ addon }) => {
    const logs = await addon.logs();
    expect(logs).toMatch(/Claude authentication: long-lived token/);
    expect(logs).not.toMatch(/A \/login credential is still saved/);

    // Whitespace pasted with the token, including where it wrapped, is removed
    // before the token reaches the terminal.
    const env = await addon.exec('sh', '-c', `tr '\\0' '\\n' < /proc/$(pgrep -x ttyd)/environ`);
    expect(env).toMatch(new RegExp(`^CLAUDE_CODE_OAUTH_TOKEN=${token}$`, 'm'));

    await addon.exec('sh', '-c', `echo '{"claudeAiOauth":{"accessToken":"synthetic"}}' > /data/home/.claude/.credentials.json`);
    await docker('restart', '--time', '1', addon.name);
    await addon.waitForLog(/A \/login credential is still saved/, { timeout: 60_000 });
    await addon.exec('rm', '/data/home/.claude/.credentials.json');
    expect(await addon.logs()).not.toContain(token);
});
