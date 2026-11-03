# blu site

The landing page (Astro) and the user guide (Starlight) for blu.

| Path | URL | What |
|---|---|---|
| `src/pages/index.astro`, `src/pages/ru/index.astro` | `/`, `/ru/` | the landing, one component `src/components/Landing.astro`, texts in `src/i18n/landing.ts` |
| `src/content/docs/docs/` | `/docs/` | the guide in English (the default) |
| `src/content/docs/ru/docs/` | `/ru/docs/` | its Russian translation, same file names |

```sh
cd site
npm ci
npm run dev        # http://localhost:4321
npm run build      # into dist/
```

Links inside the docs are written from the site root (`/docs/start/install/`); `plugins/remark-base-links.mjs` adds
the base path, so the same files work at a domain root and under a GitHub Pages project path. In Astro code use
`url()` from `src/i18n/landing.ts`. CI passes `SITE_ORIGIN` and `BASE_PATH`; locally the site lives at `/`.

The landing's language menu comes from `languages` in `src/i18n/landing.ts`; a new language is an entry there, its
strings object, a page in `src/pages/<lang>/` and a Starlight locale in `astro.config.mjs`.

A new page: add the English file, its Russian twin under `ru/`, and the slug to `sidebar` in `astro.config.mjs`.
Names of UI items in the guide match the app's String Catalog (`blu/Localizable.xcstrings`): in Russian a blob is
"пятно".

## Deploy (GitHub Pages)

`.github/workflows/pages.yml` builds the site on pull requests and deploys it on a push to `dev` (only when `site/`
changes) or by hand (Actions ▸ Pages ▸ Run workflow). The base path and the origin come from
`actions/configure-pages`, so a project site (`https://<owner>.github.io/<repo>/`) and a custom domain both work.

Once per repository:
1. Settings ▸ Pages ▸ Source: **GitHub Actions**.
2. Settings ▸ Environments ▸ `github-pages` ▸ Deployment branches: allow `dev` (by default only the default branch
   may deploy).
