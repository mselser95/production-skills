import '@ds-scope/theme/css';
import './app.css';
import { createApp, h } from 'vue';
import App from './App.vue';
import { readConfig } from './config.ts';
import StartupError from './StartupError.vue';
import { createSource } from './wiring.ts';

// The entry point: validate the configuration, then wire the real source. Tests do not import this file (it touches the document).
// The account shown is fixed for this slice; taking it from the address needs a router, which is not here yet.
const ACCOUNT_ID = 4821;

const host = document.getElementById('root');
if (host === null) throw new Error('index.html has no #root element');
// Each variable is read BY NAME: the bundler inlines only the names written here, never the whole environment.
const config = readConfig({ VITE_API_BASE_URL: import.meta.env.VITE_API_BASE_URL });
const app = createApp({ render: () => (config.ok ? h(App, { source: createSource(config.value), accountId: ACCOUNT_ID }) : h(StartupError, { problem: config.problem })) });
// The last resort for an error no component caught (a handler, a watcher callback): swallowed on purpose, never shown, never sent anywhere.
app.config.errorHandler = () => undefined;
app.mount(host);
