// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import { BASE_PATH, REPO_URL, SITE_URL } from './site.config.mjs';

export default defineConfig({
  site: SITE_URL,
  base: BASE_PATH,
  integrations: [
    starlight({
      title: 'ai-sandbox',
      description:
        'Run Claude Code, Codex CLI, and OpenCode inside a Docker, bubblewrap, or macOS Seatbelt sandbox, with workspace-scoped writes and a deterministic git policy.',
      logo: {
        src: './src/assets/logo.svg',
        alt: 'ai-sandbox',
      },
      social: [{ icon: 'github', label: 'GitHub', href: REPO_URL }],
      editLink: { baseUrl: `${REPO_URL}/edit/main/` },
      defaultLocale: 'root',
      locales: {
        root: { label: 'English', lang: 'en' },
        'zh-cn': { label: '简体中文', lang: 'zh-CN' },
      },
    }),
  ],
});