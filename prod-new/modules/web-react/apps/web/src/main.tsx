import '@ds-scope/theme/css';
import './app.css';
import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { App } from './App.tsx';
import { readConfig } from './config.ts';
import { StartupError } from './StartupError.tsx';
import { createSource } from './wiring.ts';

// The entry point: validate the configuration, then wire the real source. Tests do not import this file (it touches the document).
// The account shown is fixed for this slice; taking it from the address needs a router, which is not here yet.
const ACCOUNT_ID = 4821;

const host = document.getElementById('root');
if (host === null) throw new Error('index.html has no #root element');
const config = readConfig(import.meta.env);
createRoot(host).render(<StrictMode>{config.ok ? <App source={createSource(config.value)} accountId={ACCOUNT_ID} /> : <StartupError problem={config.problem} />}</StrictMode>);
