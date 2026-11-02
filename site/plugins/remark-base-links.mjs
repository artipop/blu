// Prefixes site-absolute links ("/docs/…") in Markdown and MDX with Astro's `base`,
// so the docs work both at a domain root and under a GitHub Pages project path.
import { visit } from 'unist-util-visit';

export default function remarkBaseLinks({ base = '/' } = {}) {
	const prefix = base.replace(/\/$/, '');
	const fix = (url) => (prefix && typeof url === 'string' && url.startsWith('/') && !url.startsWith('//') && !url.startsWith(prefix + '/') ? prefix + url : url);
	return (tree) => {
		if (!prefix) return;
		visit(tree, (node) => {
			if (node.type === 'link' || node.type === 'definition') node.url = fix(node.url);
			if ((node.type === 'mdxJsxFlowElement' || node.type === 'mdxJsxTextElement') && node.attributes) {
				for (const attr of node.attributes) if (attr.name === 'href') attr.value = fix(attr.value);
			}
		});
	};
}
