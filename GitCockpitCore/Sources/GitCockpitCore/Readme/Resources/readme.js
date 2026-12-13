// README enhancements: syntax highlighting, language labels, copy buttons, GitHub alerts, height reporting.
(function () {
  const post = (name, value) => {
    const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[name];
    if (handler) handler.postMessage(value);
  };

  // > [!NOTE] … blockquotes become colored alert boxes, like on GitHub.
  const titles = { NOTE: 'Note', TIP: 'Tip', IMPORTANT: 'Important', WARNING: 'Warning', CAUTION: 'Caution' };
  document.querySelectorAll('blockquote').forEach((quote) => {
    const first = quote.firstElementChild;
    if (!first || first.tagName !== 'P') return;
    const match = first.innerHTML.match(/^\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*(<br>)?/i);
    if (!match) return;
    const kind = match[1].toUpperCase();
    first.innerHTML = first.innerHTML.slice(match[0].length);
    if (!first.textContent.trim() && !first.querySelector('img')) first.remove();
    const box = document.createElement('div');
    box.className = 'alert alert-' + kind.toLowerCase();
    const title = document.createElement('p');
    title.className = 'alert-title';
    title.textContent = titles[kind];
    box.append(title, ...quote.childNodes);
    quote.replaceWith(box);
  });

  // Code blocks: highlight (by language class, or auto-detect), label and copy button.
  if (window.hljs) hljs.configure({ ignoreUnescapedHTML: true });
  document.querySelectorAll('pre > code').forEach((code) => {
    const pre = code.parentElement;
    const declared = [...code.classList].find((c) => c.startsWith('language-'));
    const language = declared ? declared.slice(9) : '';
    if (window.hljs) {
      if (language && !hljs.getLanguage(language)) code.classList.add('nohighlight');
      else hljs.highlightElement(code);
    }
    if (language) {
      const label = document.createElement('span');
      label.className = 'lang';
      label.textContent = language;
      pre.append(label);
      pre.classList.add('has-lang');
    }
    const button = document.createElement('button');
    button.className = 'copy';
    button.textContent = 'Copy';
    button.addEventListener('click', () => {
      post('copy', code.innerText);
      button.textContent = 'Copied';
      setTimeout(() => { button.textContent = 'Copy'; }, 1200);
    });
    pre.append(button);
  });

  // Report the content height, so the view can grow instead of scrolling inside the inspector.
  const report = () => post('height', Math.ceil(document.documentElement.scrollHeight));
  new ResizeObserver(report).observe(document.body);
  document.querySelectorAll('img').forEach((img) => img.addEventListener('load', report));
  report();
})();
