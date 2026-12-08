import { registerRootComponent } from 'expo';
import { createElement } from 'react';
import { Root } from './src/App.tsx';
import { readConfig } from './src/shared/config.ts';
import { createSource } from './src/shared/wiring.ts';

// The entry point: validate the configuration, then wire the real source. Tests do not import this file (it registers the app).
// The account shown is fixed for this slice; taking it from a link would need a deep-link scheme, which this app deliberately does not declare.
const ACCOUNT_ID = 4821;

// Each variable is read BY NAME: the bundler inlines only the names written here, never the whole environment (`process.env` as an object is not inlined).
const config = readConfig({ EXPO_PUBLIC_API_BASE_URL: process.env.EXPO_PUBLIC_API_BASE_URL }, { allowLocalHttp: __DEV__ });

registerRootComponent(() => createElement(Root, { config, createSource, accountId: ACCOUNT_ID }));
