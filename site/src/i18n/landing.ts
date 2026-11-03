export type Lang = 'en' | 'ru';

/** The landing's languages, in menu order; `path` is the page under the site's base. */
export const languages: { lang: Lang; label: string; path: string }[] = [
	{ lang: 'en', label: 'English', path: '' },
	{ lang: 'ru', label: 'Русский', path: 'ru/' },
];

type Blob = 'blue' | 'red' | 'green' | 'yellow' | 'purple';

export interface LandingStrings {
	lang: Lang;
	title: string;
	description: string;
	nav: { docs: string; features: string; how: string; language: string };
	theme: { label: string; auto: string; light: string; dark: string };
	hero: { kicker: string; title: string; titleAccent: string; lead: string; primary: string; secondary: string; note: string };
	demo: { label: string; lines: { blob: Blob; said: string; reply: string }[] };
	features: { title: string; items: { title: string; text: string }[] };
	how: { title: string; steps: { title: string; text: string }[] };
	agents: { title: string; text: string };
	cta: { title: string; text: string; button: string; requirements: string };
	footer: string;
	docsHref: string;
}

const en: LandingStrings = {
	lang: 'en',
	title: 'blu — talk to your projects',
	description: 'A native macOS app: every project is a living blob on your screen. Talk to it by voice or text, and a coding agent does the work.',
	nav: { docs: 'Docs', features: 'Features', how: 'How it works', language: 'Language' },
	theme: { label: 'Theme', auto: 'Auto', light: 'Light', dark: 'Dark' },
	hero: {
		kicker: 'macOS app · voice · coding agents',
		title: 'Your projects are alive.',
		titleAccent: 'Just talk to them.',
		lead: 'Every project is a colored blob floating on your screen. Say "Blue, fix the menu" — and Claude or Codex gets to work in that project, while you keep doing yours.',
		primary: 'Get started',
		secondary: 'How it works',
		note: 'A native Swift app for macOS 27 on Apple Silicon.',
	},
	demo: {
		label: 'What it sounds like',
		lines: [
			{ blob: 'blue', said: 'Blue, fix the menu on mobile.', reply: 'On it — Claude is working in Lantern.' },
			{ blob: 'green', said: 'The one on the right, what’s up?', reply: 'Bot finished: tests pass, 3 files changed.' },
			{ blob: 'red', said: 'Red, no, change the footer instead.', reply: 'Refined the task for Portfolio.' },
			{ blob: 'purple', said: 'Landing, show the result.', reply: 'Opening the preview around the blob.' },
			{ blob: 'yellow', said: 'Separately: Blog, update the README.', reply: 'Started a new conversation in its own worktree.' },
		],
	},
	features: {
		title: 'A desk of agents you can talk to',
		items: [
			{ title: 'Address by anything', text: 'By name, alias, color or place on the screen: "the top one", "blue on the right". If two fit, blu asks back — it never guesses.' },
			{ title: 'Voice that keeps up', text: 'A full-duplex voice (GPT-Live) hears you, interrupts gracefully and tells you when a task is done. Or type on ⌥Space.' },
			{ title: 'Real coding agents', text: 'Claude and Codex over the Agent Client Protocol, with your own sign-in. blu never reads your tokens.' },
			{ title: 'Parallel, safely', text: 'Each conversation gets its own git worktree and branch, so several tasks run at once and your working copy stays untouched.' },
			{ title: 'Ask once, allow similar', text: 'Permission requests come to the blob and the voice. "Always allow similar" turns into a rule for the project.' },
			{ title: 'MCP per project', text: 'Give each project its own MCP servers — a tracker, a database, a browser. Secrets stay in the Keychain.' },
		],
	},
	how: {
		title: 'How it works',
		steps: [
			{ title: 'Drop a folder on a blob', text: 'Create a blob, drop a project folder from Finder onto it — it takes the folder’s name.' },
			{ title: 'Say what you want', text: 'A language model works out who you mean and turns your words into a clean task for the agent.' },
			{ title: 'The agent works', text: 'The blob shimmers while it works, asks for permission when needed, and reports back by voice.' },
			{ title: 'See the result', text: 'Click the blob: it scatters around a live preview of the result, or opens the agent’s answer.' },
		],
	},
	agents: {
		title: 'Bring your own agent',
		text: 'blu does the talking and the routing. The work is done by the agents you already use — Claude Code and Codex — in your folders, with your logins.',
	},
	cta: {
		title: 'Meet your blobs',
		text: 'Build blu, add an OpenAI key for the voice and the command parser, sign in to Claude or Codex — and start talking.',
		button: 'Read the guide',
		requirements: 'Requires macOS 27, Apple Silicon, an OpenAI API key; Claude Code or Codex for real agents.',
	},
	footer: 'blu — a native macOS app. Built with Swift, SwiftUI and Metal.',
	docsHref: 'docs/',
};

const ru: LandingStrings = {
	lang: 'ru',
	title: 'blu — говорите со своими проектами',
	description: 'Нативное приложение для macOS: каждый проект — живое пятно на экране. Говорите с ним голосом или текстом, а работу делает кодинг-агент.',
	nav: { docs: 'Документация', features: 'Возможности', how: 'Как это работает', language: 'Язык' },
	theme: { label: 'Тема', auto: 'Авто', light: 'Светлая', dark: 'Тёмная' },
	hero: {
		kicker: 'приложение для macOS · голос · кодинг-агенты',
		title: 'Ваши проекты живые.',
		titleAccent: 'Просто говорите с ними.',
		lead: 'Каждый проект — цветное пятно, парящее на экране. Скажите «Синий, почини меню» — и Claude или Codex возьмётся за работу в этом проекте, пока вы заняты своим.',
		primary: 'Начать',
		secondary: 'Как это работает',
		note: 'Нативное приложение на Swift для macOS 27 на Apple Silicon.',
	},
	demo: {
		label: 'Как это звучит',
		lines: [
			{ blob: 'blue', said: 'Синий, почини меню на мобильном.', reply: 'Взялся — Claude работает в Lantern.' },
			{ blob: 'green', said: 'Правый, как дела?', reply: 'Bot закончил: тесты зелёные, изменено 3 файла.' },
			{ blob: 'red', said: 'Красный, нет, лучше поменяй футер.', reply: 'Уточнил задачу для Portfolio.' },
			{ blob: 'purple', said: 'Лендинг, покажи результат.', reply: 'Открываю превью вокруг пятна.' },
			{ blob: 'yellow', said: 'Отдельно: блог, обнови README.', reply: 'Начал новый разговор в своём worktree.' },
		],
	},
	features: {
		title: 'Рабочий стол агентов, с которыми можно говорить',
		items: [
			{ title: 'Обращение как угодно', text: 'По имени, псевдониму, цвету или месту на экране: «верхний», «синий справа». Если подходят двое — blu переспросит, а не угадает.' },
			{ title: 'Голос, который успевает', text: 'Полнодуплексный голос (GPT-Live) слышит вас, даёт себя перебить и сам сообщает, когда задача готова. Или пишите на ⌥Space.' },
			{ title: 'Настоящие кодинг-агенты', text: 'Claude и Codex по Agent Client Protocol, с вашим собственным входом. blu никогда не читает ваши токены.' },
			{ title: 'Параллельно и безопасно', text: 'У каждого разговора свой git worktree и своя ветка: несколько задач идут сразу, а ваша рабочая копия не меняется.' },
			{ title: 'Спросил раз — разрешай похожее', text: 'Запросы разрешений приходят на пятно и в голос. «Всегда разрешать похожее» становится правилом проекта.' },
			{ title: 'MCP для каждого проекта', text: 'Дайте проекту свои MCP-серверы — трекер, базу, браузер. Секреты хранятся в Связке ключей.' },
		],
	},
	how: {
		title: 'Как это работает',
		steps: [
			{ title: 'Бросьте папку на пятно', text: 'Создайте пятно и перетащите на него папку проекта из Finder — оно возьмёт её имя.' },
			{ title: 'Скажите, что нужно', text: 'Языковая модель понимает, кого вы имеете в виду, и превращает слова в чистую задачу для агента.' },
			{ title: 'Агент работает', text: 'Пятно переливается во время работы, просит разрешения, когда нужно, и отчитывается голосом.' },
			{ title: 'Смотрите результат', text: 'Кликните по пятну: оно рассыпается вокруг живого превью результата или открывает ответ агента.' },
		],
	},
	agents: {
		title: 'Ваш агент — ваш выбор',
		text: 'blu разговаривает и распределяет задачи. Работу делают агенты, которыми вы уже пользуетесь, — Claude Code и Codex — в ваших папках, под вашими логинами.',
	},
	cta: {
		title: 'Познакомьтесь со своими пятнами',
		text: 'Соберите blu, добавьте ключ OpenAI для голоса и разбора команд, войдите в Claude или Codex — и начинайте говорить.',
		button: 'Читать руководство',
		requirements: 'Нужны macOS 27, Apple Silicon, ключ OpenAI API; для настоящих агентов — Claude Code или Codex.',
	},
	footer: 'blu — нативное приложение для macOS. Swift, SwiftUI и Metal.',
	docsHref: 'ru/docs/',
};

/** A site path (no leading slash) under Astro's base. */
export const url = (path = '') => `${import.meta.env.BASE_URL.replace(/\/$/, '')}/${path}`;

export const landing = { en, ru };
