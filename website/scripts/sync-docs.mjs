#!/usr/bin/env node
/**
 * Generate the Starlight documentation pages from the canonical Markdown.
 *
 * README.md and docs/*.md are the source of truth for the English docs; this
 * script copies them into the site content directory, prepends Starlight
 * frontmatter, strips the leading H1, and rewrites relative Markdown links to
 * the site URLs. Never edit the generated pages: edit README.md or docs/*.md.
 *
 * Site-owned pages (the landing page and zh-cn/) are not touched.
 *
 * Usage: node website/scripts/sync-docs.mjs
 *   SITE_CONTENT_DIR overrides the output directory (used by tests).
 */

import { mkdir, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { REPO_URL, SITE_BASE } from '../site.config.mjs';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = resolve(SCRIPT_DIR, '../..');
const OUT_DIR = resolve(process.env.SITE_CONTENT_DIR ?? join(SCRIPT_DIR, '../src/content/docs'));

const PAGES = [
  {
    source: 'docs/faq.md',
    output: 'faq.md',
    title: 'FAQ',
    description: 'Running multiple sessions, shared OpenCode state, and isolation options.',
    order: 2,
  },
  {
    source: 'docs/configuration.md',
    output: 'configuration.md',
    title: 'Configuration',
    description: 'Every configuration knob, its default, and its precedence.',
    order: 3,
  },
  {
    source: 'docs/architecture.md',
    output: 'architecture.md',
    title: 'Architecture',
    description: 'Architecture, mounts, container environment, and the git operation policy.',
    order: 4,
  },
  {
    source: 'docs/tradeoffs.md',
    output: 'tradeoffs.md',
    title: 'Tradeoffs',
    description: 'Why the sandbox is built the way it is, and which alternatives were rejected.',
    order: 5,
  },
];

// Canonical repo path -> link target. The user-facing docs become absolute site
// URLs; README.md and docs/development.md are GitHub-facing (front page and
// contributor notes), so links to them stay on GitHub. Absolute (base-prefixed)
// links keep working regardless of the URL the page is served at (with or
// without a trailing slash, dev or preview or GitHub Pages).
const SITE_LINKS = {
  'README.md': `${REPO_URL}/blob/main/README.md`,
  'docs/faq.md': `${SITE_BASE}faq/`,
  'docs/configuration.md': `${SITE_BASE}configuration/`,
  'docs/architecture.md': `${SITE_BASE}architecture/`,
  'docs/tradeoffs.md': `${SITE_BASE}tradeoffs/`,
  'docs/development.md': `${REPO_URL}/blob/main/docs/development.md`,
};

/** Rendered replacements for placeholders that only make sense on GitHub. */
const TEXT_REPLACEMENTS = [
  ['git clone <repo-url>', `git clone ${REPO_URL}.git`],
];

/** Marks generated pages so unpublished docs can be cleaned up safely. */
const GENERATED_MARKER = 'by website/scripts/sync-docs.mjs. Do not edit.';

function fail(message) {
  console.error(`sync-docs: ${message}`);
  process.exit(1);
}

function stripLeadingHeading(body, source) {
  const lines = body.split('\n');
  if (!lines[0]?.startsWith('# ')) {
    fail(`${source} must start with a level-one heading`);
  }
  lines.shift();
  while (lines[0] !== undefined && lines[0].trim() === '') lines.shift();
  return lines.join('\n');
}

function rewriteLinks(body, source) {
  const sourceDir = dirname(source);
  const lines = body.split('\n');
  let inFence = false;

  const rewritten = lines.map((line) => {
    if (/^\s*(?:```|~~~)/.test(line)) {
      inFence = !inFence;
      return line;
    }
    if (inFence) return line;

    return line.replace(/\]\(([^)\s]+?)(#[^)]*)?\)/g, (match, target, fragment = '') => {
      if (/^(?:[a-z][a-z0-9+.-]*:|\/|#)/i.test(target)) return match;

      let canonical;
      try {
        canonical = join(sourceDir, decodeURI(target));
      } catch {
        fail(`cannot parse link "${target}" in ${source}`);
      }

      const siteLink = SITE_LINKS[canonical];
      if (!siteLink) {
        fail(`unhandled local link "${target}" in ${source}; add it to SITE_LINKS`);
      }
      return `](${siteLink}${fragment})`;
    });
  });

  const output = rewritten.join('\n');
  const leftover = output.match(/\]\((?!https?:\/\/)[^)\s]+\.md(?:#[^)]*)?\)/);
  if (leftover) {
    fail(`a .md link remained after rewriting in ${source}: ${leftover[0]}`);
  }
  return output;
}

function frontmatter(page) {
  return [
    '---',
    `title: ${JSON.stringify(page.title)}`,
    `description: ${JSON.stringify(page.description)}`,
    'sidebar:',
    `  order: ${page.order}`,
    `editUrl: ${JSON.stringify(`${REPO_URL}/edit/main/${page.source}`)}`,
    '---',
  ].join('\n');
}

async function main() {
  await mkdir(OUT_DIR, { recursive: true });

  let updated = 0;
  for (const page of PAGES) {
    const sourcePath = join(REPO_ROOT, page.source);
    let body;
    try {
      body = await readFile(sourcePath, 'utf8');
    } catch (error) {
      fail(`cannot read ${page.source}: ${error.message}`);
    }

    for (const [from, to] of TEXT_REPLACEMENTS) body = body.split(from).join(to);

    body = stripLeadingHeading(body, page.source);
    body = rewriteLinks(body, page.source);

    const comment = `<!-- Generated from ${page.source} ${GENERATED_MARKER} -->`;
    const content = `${frontmatter(page)}\n\n${comment}\n\n${body.trimEnd()}\n`;

    const outPath = join(OUT_DIR, page.output);
    const previous = await readFile(outPath, 'utf8').catch(() => null);
    if (previous === content) {
      console.log(`unchanged  ${page.source} -> ${page.output}`);
      continue;
    }
    await writeFile(outPath, content);
    console.log(`generated  ${page.source} -> ${page.output}`);
    updated += 1;
  }

  // Drop pages this run no longer generates (e.g. a doc that was unpublished),
  // so an old copy cannot linger and get published. Only files carrying the
  // generated marker are removed.
  const expected = new Set(PAGES.map((page) => page.output));
  for (const entry of await readdir(OUT_DIR, { withFileTypes: true })) {
    if (!entry.isFile() || !entry.name.endsWith('.md') || expected.has(entry.name)) continue;
    const stalePath = join(OUT_DIR, entry.name);
    const stale = await readFile(stalePath, 'utf8').catch(() => '');
    if (!stale.includes(GENERATED_MARKER)) continue;
    await rm(stalePath);
    console.log(`removed    stale generated page ${entry.name}`);
  }

  console.log(`sync-docs: ${PAGES.length} page(s), ${updated} updated`);
}

await main();