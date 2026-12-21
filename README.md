# Hello-Zen

Hello-Zen is a multi-tenant restaurant management platform (Arabic + English).

**Current stage:** Phase 1 (Platform Foundation). The database (organization,
people, roles, invitations, audit log) is in `supabase/`. The app has the login
screens: sign in, forgot password, choose a password from an invite link,
two-step login, and "My workplaces". Business screens come in later steps.

---

## What is in this project (folder by folder)

| File or folder | What it is for |
| --- | --- |
| `index.html` | The single HTML page the browser loads. React fills it in. |
| `src/` | All the app's source code (the part we write). |
| `src/main.tsx` | The starting point. It loads the styles, the language system and the main page. |
| `src/App.tsx` | Decides which screen to show (sign in, two-step login, my workplaces…). |
| `src/screens/` | One file per screen: `SignIn`, `ForgotPassword`, `SetPassword`, `Mfa` (two-step login), `Workplaces`, `PlatformHome` (restaurant groups), `OrgHome` + `OrgStructure` + `OrgStaff` + `OrgCompanies` + `OrgHistory` (a group's brands, branches, staff, companies and history). |
| `src/platform/` | Database calls for the Platform screens (list, create, suspend groups; invite Owners). |
| `src/org/` | Database calls for the restaurant-group screens (brands, branches, companies, staff, invites, ending roles; `audit.ts` reads the history). |
| `src/components/ui.tsx` | Shared building blocks: page frame, card, text box, button, messages. |
| `src/auth/` | Loading "my workplaces" from the database, and small login rules. |
| `src/index.css` | Global styles. It switches on Tailwind CSS. |
| `src/i18n/` | The language system ("i18n" is short for "internationalization"). |
| `src/i18n/translations.ts` | Every piece of on-screen text, in English and Arabic. |
| `src/i18n/LanguageProvider.tsx` | Remembers the chosen language and sets right-to-left layout for Arabic. |
| `src/i18n/LanguageContext.ts`, `useLanguage.ts` | Small helpers that let any screen read the current language. |
| `src/lib/supabase.ts` | The connection to Supabase. It reads its settings from `.env`. |
| `src/vite-env.d.ts` | Tells TypeScript which `.env` settings exist. |
| `public/` | Files served as-is, such as the browser tab icon (`favicon.svg`). |
| `package.json` | The project's "shopping list" of tools and libraries, plus shortcut commands (`npm run dev` etc.). |
| `package-lock.json` | The exact versions installed, so every computer gets the same ones. Never edit by hand. |
| `vite.config.ts` | Settings for Vite, the tool that runs and builds the app. |
| `tsconfig*.json` | Settings for TypeScript, which checks the code for mistakes before it runs. |
| `.oxlintrc.json` | Settings for the "linter", a tool that spots common coding mistakes. |
| `.env.example` | An **empty template** of the settings the app needs. Safe to share. |
| `.gitignore` | A list of files Git must never upload, including `.env`, `node_modules` and `dist`. |

Folders you may see on your computer that are **not** in GitHub:
`node_modules/` (downloaded libraries, created by `npm install`) and `dist/`
(the finished build, created by `npm run build`).

## The tools used

- **React**: builds the screens out of small pieces called components.
- **TypeScript**: JavaScript with type checking, so many mistakes are caught early.
- **Tailwind CSS**: styling with short class names (for example `text-center`).
- **Vite**: runs the app on your computer and builds it for hosting.
- **Supabase**: our database, login and file storage service.

## Running it on your Windows computer

1. Install **Node.js** (the "LTS" version) from https://nodejs.org and accept the defaults.
2. Install **Git** from https://git-scm.com/download/win and accept the defaults.
3. Open **PowerShell** (press the Windows key, type `PowerShell`, press Enter).
4. Download the code (you only do this once):
   ```powershell
   git clone https://github.com/badawishtayyeh-glitch/hello-zen.git
   cd hello-zen
   ```
5. Install the libraries (again after any change to `package.json`):
   ```powershell
   npm install
   ```
6. Start the app:
   ```powershell
   npm run dev
   ```
   Open the address it prints (usually http://localhost:5173) in your browser.
   Press `Ctrl + C` in PowerShell to stop it.

The app works without Supabase settings. At the bottom of the page it will say
"Supabase settings not set yet". That is expected for now.

## Connecting to Supabase (optional for now)

1. Copy the template: `Copy-Item .env.example .env`
2. Open `.env` in Notepad: `notepad .env`
3. In the Supabase dashboard, open the **hello-zen-dev** project, then **Project
   Settings > API** (or the **Connect** button). Copy the **Project URL** and the
   **publishable (anon)** key into `.env`.
4. Stop and restart `npm run dev`. The page should now say "Supabase settings found".

Safety rules:
- **Never** put the `service_role` / secret key in `.env` or anywhere in this app.
- **Never** commit `.env`. Git already ignores it.
- Never paste keys into chats or screenshots.

## Other commands

| Command | What it does |
| --- | --- |
| `npm run dev` | Runs the app locally with live reload. |
| `npm run build` | Checks types and creates the production files in `dist/`. |
| `npm run lint` | Looks for common coding mistakes. |
| `npm run preview` | Shows the built `dist/` version locally. |

## Adding text in a new language key

Open `src/i18n/translations.ts`, add the same key to both `en` and `ar`, then use it
in a screen with `t('yourKey')`. TypeScript reports an error if one language is missing it.
