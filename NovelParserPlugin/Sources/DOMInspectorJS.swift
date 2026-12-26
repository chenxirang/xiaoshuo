import Foundation

/// 注入到 WKWebView 的手动定位（支持 扩大/缩小/确定/取消）与自动抓取 JS 脚本
public enum DOMInspectorJS {

    public static let bootstrapScript = #"""
    (function() {
      if (window.__gnoixNP) return;

      const style = document.createElement('style');
      style.id = '__gnoix-np-style';
      style.textContent = `
        .__gnoix-np-picked {
          outline: 3px solid #007AFF !important;
          outline-offset: -2px !important;
          background-color: rgba(0, 122, 255, 0.20) !important;
        }
        .__gnoix-np-preview {
          outline: 2px dashed #34C759 !important;
          outline-offset: -1px !important;
          background-color: rgba(52, 199, 89, 0.12) !important;
        }
      `;
      (document.head || document.documentElement).appendChild(style);

      function clearHighlights() {
        document.querySelectorAll('.__gnoix-np-picked, .__gnoix-np-preview').forEach(el => {
          el.classList.remove('__gnoix-np-picked', '__gnoix-np-preview');
        });
      }

      function escapeIdent(s) {
        if (window.CSS && CSS.escape) return CSS.escape(s);
        return String(s).replace(/([^a-zA-Z0-9_-])/g, '\\$1');
      }

      function getCleanClasses(el) {
        if (!el.classList) return [];
        return Array.from(el.classList).filter(c =>
          c && !c.startsWith('__gnoix-np-') && c.length <= 40 && !/^\d+$/.test(c)
        );
      }

      function buildUniqueSelector(el) {
        if (!el || el.nodeType !== 1) return '';
        if (el.id && /^[a-zA-Z][\w-]*$/.test(el.id)) {
          return '#' + escapeIdent(el.id);
        }
        const parts = [];
        let cur = el;
        let depth = 0;
        while (cur && cur.nodeType === 1 && cur !== document.body && cur !== document.documentElement && depth < 6) {
          if (cur.id && /^[a-zA-Z][\w-]*$/.test(cur.id)) {
            parts.unshift('#' + escapeIdent(cur.id));
            break;
          }
          let part = cur.tagName.toLowerCase();
          const classes = getCleanClasses(cur);
          if (classes.length > 0) {
            part += '.' + classes.slice(0, 2).map(escapeIdent).join('.');
          } else {
            const parent = cur.parentElement;
            if (parent) {
              const siblings = Array.from(parent.children).filter(x => x.tagName === cur.tagName);
              if (siblings.length > 1) {
                part += ':nth-of-type(' + (siblings.indexOf(cur) + 1) + ')';
              }
            }
          }
          parts.unshift(part);
          cur = cur.parentElement;
          depth++;
          const candidate = parts.join(' > ');
          try {
            if (document.querySelectorAll(candidate).length === 1) return candidate;
          } catch (_) {}
        }
        return parts.join(' > ');
      }

      function buildListSelector(target) {
        const anchor = target.closest('a') || target;
        const tag = anchor.tagName.toLowerCase();
        const parts = [];
        let cur = anchor;
        let depth = 0;

        while (cur && cur.nodeType === 1 && cur !== document.body && depth < 5) {
          const classes = getCleanClasses(cur);
          if (depth === 0) {
            parts.unshift(tag);
          } else if (cur.id && /^[a-zA-Z][\w-]*$/.test(cur.id)) {
            parts.unshift('#' + escapeIdent(cur.id));
            break;
          } else if (classes.length > 0) {
            parts.unshift(cur.tagName.toLowerCase() + '.' + escapeIdent(classes[0]));
          } else {
            parts.unshift(cur.tagName.toLowerCase());
          }
          const sel = parts.join(' ');
          try {
            const count = document.querySelectorAll(sel).length;
            if (depth >= 1 && count >= 5 && count <= 5000) {
              return sel;
            }
          } catch (_) {}
          cur = cur.parentElement;
          depth++;
        }
        return parts.join(' ') || tag;
      }

      function buildContentSelector(target) {
        const tag = target.tagName.toLowerCase();
        const targetClasses = getCleanClasses(target);
        if ((tag === 'span' || tag === 'p' || tag === 'div') && targetClasses.length > 0) {
          const sameClassSel = tag + '.' + escapeIdent(targetClasses[0]);
          try {
            const nodes = document.querySelectorAll(sameClassSel);
            if (nodes.length >= 3) {
              let totalLen = 0;
              nodes.forEach(n => totalLen += (n.innerText || n.textContent || '').trim().length);
              if (totalLen >= 150) {
                return { selector: sameClassSel, el: target, count: nodes.length };
              }
            }
          } catch (_) {}
        }

        let cur = target;
        while (cur && cur.nodeType === 1 && cur !== document.body && cur !== document.documentElement) {
          const ctag = cur.tagName.toLowerCase();
          if (['div', 'article', 'main', 'section'].includes(ctag)) {
            const pCount = cur.querySelectorAll('p').length;
            const textLen = (cur.innerText || cur.textContent || '').trim().length;
            if (pCount >= 2 || textLen >= 300) {
              return { selector: buildUniqueSelector(cur), el: cur, count: 1 };
            }
          }
          cur = cur.parentElement;
        }
        return { selector: buildUniqueSelector(target), el: target, count: 1 };
      }

      function normalizeText(raw) {
        if (!raw) return '';
        return raw
          .replace(/\r\n/g, '\n')
          .replace(/\u00a0/g, ' ')
          .replace(/[ \t]+\n/g, '\n')
          .replace(/\n{3,}/g, '\n\n')
          .trim();
      }

      function extractRichText(el, removeSelectors) {
        if (!el) return '';
        const clone = el.cloneNode(true);
        const defaultNoise = 'script, style, ins, .review-count, .comment-count, .j_chapterCount, [class*="review-num"], [class*="comment"]';
        const mergedRemove = removeSelectors ? (removeSelectors + ', ' + defaultNoise) : defaultNoise;
        try {
          clone.querySelectorAll(mergedRemove).forEach(n => n.remove());
        } catch (_) {}
        clone.querySelectorAll('img').forEach(img => {
          const rawSrc = img.getAttribute('data-src') || img.getAttribute('data-original') || img.getAttribute('data-echo') || img.getAttribute('src') || '';
          if (!rawSrc || rawSrc.startsWith('data:image/svg')) { img.remove(); return; }
          let abs = rawSrc;
          try { abs = new URL(rawSrc, location.href).href; } catch (_) {}
          img.replaceWith(document.createTextNode('\n__GNOIX_IMG__' + abs + '\n'));
        });
        clone.querySelectorAll('br').forEach(br => br.replaceWith('\n'));
        clone.querySelectorAll('p, div, h1, h2, h3, li').forEach(b => {
          b.appendChild(document.createTextNode('\n\n'));
        });
        return normalizeText(clone.textContent || '');
      }

      const state = {
        pickMode: false,
        mode: 'single', // 'single' | 'list' | 'content'
        currentEl: null,
        currentSelector: '',
        history: []
      };

      function emitPreview(selector, el, matched, stage) {
        const previewText = matched.length > 1
          ? normalizeText(matched.slice(0, 3).map(n => n.innerText || n.textContent || '').join(' / ')).slice(0, 120)
          : normalizeText((el && (el.innerText || el.textContent)) || '').slice(0, 120);

        window.webkit.messageHandlers.gnoixNP.postMessage({
          type: stage, // 'preview' | 'picked'
          selector: selector,
          tag: el ? el.tagName.toLowerCase() : '',
          text: previewText,
          href: (el && el.href) || '',
          matchCount: matched.length
        });
      }

      function applyElementSelection(el, selector, stage) {
        clearHighlights();
        let matched = [];
        try { matched = Array.from(document.querySelectorAll(selector)); } catch (_) {}
        if (matched.length > 1) {
          matched.slice(0, 150).forEach(n => n.classList.add('__gnoix-np-preview'));
          if (el) el.classList.add('__gnoix-np-picked');
        } else if (el) {
          el.classList.add('__gnoix-np-picked');
        }
        state.currentEl = el;
        state.currentSelector = selector;
        emitPreview(selector, el, matched, stage);
      }

      document.addEventListener('click', function(e) {
        if (!state.pickMode) return;
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();

        state.history = [];
        let el = e.target;
        let selector = '';
        if (state.mode === 'list') {
          el = e.target.closest('a') || e.target;
          selector = buildListSelector(el);
        } else if (state.mode === 'content') {
          const res = buildContentSelector(e.target);
          el = res.el;
          selector = res.selector;
        } else {
          selector = buildUniqueSelector(el);
        }
        applyElementSelection(el, selector, 'preview');
      }, true);

      window.__gnoixNP = {
        setPickMode(enabled, mode) {
          state.pickMode = !!enabled;
          if (typeof mode === 'string') {
            state.mode = mode;
          } else {
            state.mode = mode ? 'list' : 'single';
          }
          if (!enabled) {
            state.currentEl = null;
            state.currentSelector = '';
            state.history = [];
            clearHighlights();
          }
        },
        expand() {
          if (!state.currentEl) return;
          const parent = state.currentEl.parentElement;
          if (!parent || parent === document.documentElement) return;
          state.history.push({ el: state.currentEl, selector: state.currentSelector });
          const nextSel = state.mode === 'list' ? buildListSelector(parent) : buildUniqueSelector(parent);
          applyElementSelection(parent, nextSel, 'preview');
        },
        shrink() {
          if (state.history.length === 0) return;
          const prev = state.history.pop();
          applyElementSelection(prev.el, prev.selector, 'preview');
        },
        confirmSelection() {
          if (!state.currentSelector) return;
          let matched = [];
          try { matched = Array.from(document.querySelectorAll(state.currentSelector)); } catch (_) {}
          emitPreview(state.currentSelector, state.currentEl, matched, 'picked');
          state.pickMode = false;
          state.currentEl = null;
          state.currentSelector = '';
          state.history = [];
          clearHighlights();
        },
        cancelSelection() {
          state.pickMode = false;
          state.currentEl = null;
          state.currentSelector = '';
          state.history = [];
          clearHighlights();
        },
        highlight(selector) {
          clearHighlights();
          if (!selector) return 0;
          try {
            const nodes = document.querySelectorAll(selector);
            nodes.forEach((n, i) => { if (i < 200) n.classList.add('__gnoix-np-preview'); });
            if (nodes.length > 0) {
              nodes[0].scrollIntoView({ behavior: 'smooth', block: 'center' });
            }
            return nodes.length;
          } catch (_) {
            return 0;
          }
        },
        extractDetail(titleSel, authorSel, introSel) {
          const readOne = (sel) => {
            if (!sel) return '';
            try {
              const el = document.querySelector(sel);
              return el ? extractRichText(el, 'script, style') : '';
            } catch (_) { return ''; }
          };
          return JSON.stringify({
            title: readOne(titleSel) || document.title || '',
            author: readOne(authorSel),
            intro: readOne(introSel)
          });
        },
        extractCatalog(listSel, nextPageSel) {
          if (!listSel) return JSON.stringify({ items: [], nextURL: '' });
          const out = [];
          const seen = new Set();
          try {
            document.querySelectorAll(listSel).forEach(node => {
              const a = node.tagName === 'A' ? node : node.querySelector('a');
              if (!a) return;
              const rawHref = a.getAttribute('href') || '';
              if (!rawHref || rawHref.startsWith('javascript:')) return;
              let abs = rawHref;
              try { abs = new URL(rawHref, location.href).href; } catch (_) {}
              if (seen.has(abs)) return;
              const title = normalizeText(a.innerText || a.textContent || '');
              if (!title) return;
              seen.add(abs);
              out.push({ title, url: abs });
            });
          } catch (_) {}
          let nextURL = '';
          if (nextPageSel) {
            try {
              const nextEl = document.querySelector(nextPageSel);
              const a = nextEl && (nextEl.tagName === 'A' ? nextEl : nextEl.closest('a') || nextEl.querySelector('a'));
              const rawNext = a && a.getAttribute('href');
              if (rawNext && !rawNext.startsWith('javascript:')) {
                nextURL = new URL(rawNext, location.href).href;
              }
            } catch (_) {}
          }
          return JSON.stringify({ items: out, nextURL });
        },
        extractContent(contentSel, removeSel, nextPageSel) {
          let content = '';
          if (contentSel) {
            try {
              const nodes = Array.from(document.querySelectorAll(contentSel));
              if (nodes.length > 0) {
                const parts = nodes
                  .map(el => extractRichText(el, removeSel || 'script, style'))
                  .filter(t => t.length > 0);
                content = normalizeText(parts.join('\n\n'));
              }
            } catch (_) {}
          }
          let nextURL = '';
          if (nextPageSel) {
            try {
              const a = document.querySelector(nextPageSel);
              if (a && a.getAttribute('href')) {
                nextURL = new URL(a.getAttribute('href'), location.href).href;
              }
            } catch (_) {}
          }
          return JSON.stringify({ content, nextURL });
        }
      };
    })();
    """#
}
