import { defineConfig, devices } from '@playwright/test';

// End-to-end tests against the local Supabase stack (`supabase start` + `supabase db reset`
// + `node scripts/demo-images.mjs --local`, run from the repository root).
// The specs share one database, so they run one file at a time.
const APP = 'http://127.0.0.1:5173';
// Same app built with VITE_DEMO_MODE=true (one-click logins, banner, locked demo accounts).
const DEMO = 'http://127.0.0.1:5174';
const DEMO_SPEC = /demo-mode\.spec\.js/;
// Same app with the chat's assistant switched on (VITE_AGENT_API_URL), pointing at an address nothing listens on:
// support-assistant.spec.js answers those requests itself (page.route), so no test ever reaches the real agent.
const ASSISTANT = 'http://127.0.0.1:5175';
const FAKE_AGENT = 'http://127.0.0.1:5199/agent';
const ASSISTANT_SPEC = /support-assistant\.spec\.js/;

export default defineConfig({
    testDir: './e2e',
    workers: 1,
    fullyParallel: false,
    forbidOnly: Boolean(process.env.CI),
    retries: 0,
    timeout: 60_000,
    expect: { timeout: 15_000 },
    reporter: process.env.CI ? [['list'], ['html', { open: 'never' }]] : 'list',
    use: {
        ...devices['Desktop Chrome'],
        // The dashboards need a desktop-sized window (sidebar + tables).
        viewport: { width: 1440, height: 900 },
        screenshot: 'only-on-failure',
        trace: 'retain-on-failure',
        // Every browser starts with the chat's "Got a question?" invitation dismissed, so it never covers what a
        // spec clicks; support-chat-teaser.spec.js starts without it.
        storageState: 'e2e/fixtures/no-chat-teaser.json',
    },
    projects: [
        { name: 'app', testIgnore: [DEMO_SPEC, ASSISTANT_SPEC], use: { baseURL: APP } },
        { name: 'demo-mode', testMatch: DEMO_SPEC, use: { baseURL: DEMO } },
        { name: 'assistant', testMatch: ASSISTANT_SPEC, use: { baseURL: ASSISTANT } },
    ],
    webServer: [
        {
            // Port 5173 matches the Auth redirect URLs in supabase/config.toml.
            command: 'npm run dev -- --host 127.0.0.1',
            url: APP,
            reuseExistingServer: !process.env.CI,
            timeout: 120_000,
            env: { VITE_AGENT_API_URL: '' }, // no assistant: the other specs never call an agent
        },
        {
            command: 'npm run dev -- --host 127.0.0.1 --port 5174',
            url: DEMO,
            reuseExistingServer: !process.env.CI,
            timeout: 120_000,
            env: { VITE_DEMO_MODE: 'true', VITE_DEMO_PASSWORD: process.env.E2E_PASSWORD ?? 'OopsDemo@2026', VITE_AGENT_API_URL: '' },
        },
        {
            command: 'npm run dev -- --host 127.0.0.1 --port 5175',
            url: ASSISTANT,
            reuseExistingServer: !process.env.CI,
            timeout: 120_000,
            env: { VITE_AGENT_API_URL: FAKE_AGENT },
        },
    ],
});
