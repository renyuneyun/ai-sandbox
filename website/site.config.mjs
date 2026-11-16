// Single source of truth for the published site location. `astro.config.mjs`,
// scripts/sync-docs.mjs, and docs/development.md all refer to these values.
// For a custom domain, set SITE_URL to the domain and BASE_PATH to '/';
// otherwise keep the repository name as the base path. Changing either also
// requires updating the domain settings in GitHub Pages.
export const SITE_URL = 'https://renyuneyun.github.io';
export const BASE_PATH = '/ai-sandbox';

/** Site root with a trailing slash, for building absolute internal links. */
export const SITE_BASE = BASE_PATH.endsWith('/') ? BASE_PATH : `${BASE_PATH}/`;

export const REPO_URL = 'https://github.com/renyuneyun/ai-sandbox';