// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import remarkBaseLinks from './plugins/remark-base-links.mjs';

// SITE_ORIGIN and BASE_PATH come from CI (GitHub Pages); locally the site lives at the root.
const site = process.env.SITE_ORIGIN || undefined;
const base = process.env.BASE_PATH || '/';

// The landing lives in src/pages (/, /ru/), the docs in src/content/docs/docs (/docs/, /ru/docs/).
export default defineConfig({
	site,
	base,
	markdown: { remarkPlugins: [[remarkBaseLinks, { base }]] },
	integrations: [
		starlight({
			title: 'blu',
			description: 'Living blobs on your screen that run coding agents. Talk to them by voice or text.',
			logo: { src: './src/assets/blob.svg', alt: 'blu' },
			favicon: '/favicon.svg',
			customCss: ['./src/styles/docs.css'],
			defaultLocale: 'root',
			locales: {
				root: { label: 'English', lang: 'en' },
				ru: { label: 'Русский', lang: 'ru' },
			},
			sidebar: [
				{ label: 'Overview', translations: { ru: 'Обзор' }, slug: 'docs' },
				{
					label: 'Getting started',
					translations: { ru: 'Начало работы' },
					items: [
						{ slug: 'docs/start/install' },
						{ slug: 'docs/start/first-steps' },
					],
				},
				{
					label: 'Guides',
					translations: { ru: 'Руководства' },
					items: [
						{ slug: 'docs/guides/addressing' },
						{ slug: 'docs/guides/voice' },
						{ slug: 'docs/guides/agents' },
						{ slug: 'docs/guides/conversations' },
						{ slug: 'docs/guides/approvals' },
						{ slug: 'docs/guides/mcp' },
						{ slug: 'docs/guides/results' },
					],
				},
				{
					label: 'Reference',
					translations: { ru: 'Справочник' },
					items: [
						{ slug: 'docs/reference/commands' },
						{ slug: 'docs/reference/settings' },
						{ slug: 'docs/reference/prompts' },
						{ slug: 'docs/reference/data' },
					],
				},
				{
					label: 'Development',
					translations: { ru: 'Разработка' },
					items: [
						{ slug: 'docs/develop/build' },
						{ slug: 'docs/develop/architecture' },
						{ slug: 'docs/develop/testing' },
					],
				},
			],
		}),
	],
});
