#!/usr/bin/env node
/**
 * Validate the built site: every internal link must stay under the Pages base
 * path, resolve to a built file, and any fragment must exist on the target
 * page. Run after `npm run build`.
 *
 * Usage: node website/scripts/check-links.mjs
 */

import { readdir, readFile, stat } from 'node:fs/promises';
import { dirname, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { SITE_BASE } from '../site.config.mjs';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const DIST = resolve(SCRIPT_DIR, '../dist');
const ORIGIN = 'https://site.invalid';
const BASE = SITE_BASE.endsWith('/') ? SITE_BASE : `${SITE_BASE}/`;

async function* walk(dir) {
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) yield* walk(path);
    else yield path;
  }
}

async function isFile(path) {
  try {
    return (await stat(path)).isFile();
  } catch {
    return false;
  }
}

const idCache = new Map();
async function idsOf(file) {
  if (!idCache.has(file)) {
    const html = await readFile(file, 'utf8');
    idCache.set(file, new Set([...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1])));
  }
  return idCache.get(file);
}

const errors = [];
let linkCount = 0;
let anchorCount = 0;

for await (const file of walk(DIST)) {
  if (!file.endsWith('.html')) continue;

  const html = await readFile(file, 'utf8');
  const relHtml = relative(DIST, file).split(sep).join('/');
  const pagePath = relHtml.endsWith('index.html') ? relHtml.slice(0, -'index.html'.length) : relHtml;
  const pageUrl = `${ORIGIN}${BASE}${pagePath}`;
  const docUrls = pageUrl.endsWith('/') ? [pageUrl, pageUrl.slice(0, -1)] : [pageUrl];
  const shown = relative(DIST, file);

  for (const match of html.matchAll(/\b(?:href|src)="([^"]*)"/g)) {
    const ref = match[1];
    if (!ref) continue;
    // External, protocol-relative, data:, mailto:, etc.
    if (/^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(ref)) continue;

    if (ref.startsWith('#')) {
      anchorCount++;
      const id = decodeURIComponent(ref.slice(1));
      if (!(await idsOf(file)).has(id)) errors.push(`${shown}: missing anchor ${ref}`);
      continue;
    }

    linkCount++;
    const seen = new Set();
    for (const docUrl of docUrls) {
      const url = new URL(ref, docUrl);
      const key = url.pathname + url.hash;
      if (seen.has(key)) continue;
      seen.add(key);

      if (!url.pathname.startsWith(BASE)) {
        errors.push(`${shown}: ${ref} escapes the base path (resolved to ${url.pathname})`);
        continue;
      }

      const rel = url.pathname.slice(BASE.length);
      const candidates = rel === ''
        ? ['index.html']
        : url.pathname.endsWith('/')
          ? [`${rel}index.html`]
          : [rel, `${rel}/index.html`];

      let target = null;
      for (const candidate of candidates) {
        const path = join(DIST, candidate);
        if (await isFile(path)) {
          target = path;
          break;
        }
      }

      if (!target) {
        errors.push(`${shown}: ${ref} points at a missing file`);
        continue;
      }

      if (url.hash && target.endsWith('.html')) {
        anchorCount++;
        const id = decodeURIComponent(url.hash.slice(1));
        if (!(await idsOf(target)).has(id)) {
          errors.push(`${shown}: ${ref} points at a missing anchor`);
        }
      }
    }
  }
}

if (errors.length) {
  console.error(`check-links: ${errors.length} problem(s) in ${linkCount} links`);
  for (const error of errors) console.error(`  ${error}`);
  process.exit(1);
}

console.log(`check-links: ${linkCount} internal links and ${anchorCount} anchors OK under ${BASE}`);