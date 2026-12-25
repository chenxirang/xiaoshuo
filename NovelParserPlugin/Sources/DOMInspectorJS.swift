import Foundation

/// 注入到 WKWebView 的手动定位与自动抓取 JS 脚本
public enum DOMInspectorJS {

    /// 注入一次性初始化脚本：点击元素高亮、生成 CSS 选择器、列表自动泛化、抓取方法
    public static let bootstrapScript = #"""
    (function() {
      if (window.__gnoixNP) return;

      const style = document.createElement('style');
      style.id = '__gnoix-np-style';
      style.textContent = `
        .__gnoix-np-picked {
          outline: 3px solid #007AFF !important;
          outline-offset: -2px !important;
          background-color: rgba(0, 122, 255, 0.14) !important;
        }
        .__gnoix-np-preview {
          outline: 2px dashed #34C759 !important;
          outline-offset: -1px !important;
          background-color: rgba(52, 199, 89, 0.10) !important;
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

      // 为单个元素生成尽可能稳健的 CSS 选择器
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

      // 针对目录页：当用户点击某一条章节链接时，自动泛化出覆盖整页同类章节的选择器
      function buildListSelector(target) {
        const anchor = target.closest('a') || target;
        const tag = anchor.tagName.toLowerCase();
        const parts = [];
        let cur = anchor;
        let depth = 0;

        // 从链接向上找带 id 或语义 class 的列表容器
        while (cur && cur.nodeType === 1 && cur !== document.body && depth < 5) {
          const classes = getCleanClasses(cur);
          if (depth === 0) {
            parts.unshift(tag);
          } else if (cur.id && /^[a-zA-Z][\w-]*$/.test(cur.id)) {
            parts.unshift('#' + escapeIdent(cur.id));
            break;
          } else if (classes.length > 0) {
            const c = '.' + classes[0];
            parts.unshift(cur.tagName.toLowerCase() + c);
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
        if (removeSelectors) {
          try {
            clone.querySelectorAll(removeSelectors).forEach(n => n.remove());
          } catch (_) {}
        }
        clone.querySelectorAll('br').forEach(br => br.replaceWith('\n'));
        clone.querySelectorAll('p, div, h1, h2, h3, li').forEach(b => {
          b.appendChild(document.createTextNode('\n\n'));
        });
        return normalizeText(clone.textContent || '');
      }

      const state = {
        pickMode: false,
        listMode: false
      };

      document.addEventListener('click', function(e) {
        if (!state.pickMode) return;
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();

        clearHighlights();
        const el = state.listMode ? (e.target.closest('a') || e.target) : e.target;
        const selector = state.listMode ? buildListSelector(el) : buildUniqueSelector(el);

        let matched = [];
        try {
          matched = Array.from(document.querySelectorAll(selector));
        } catch (_) {}
        matched.slice(0, 100).forEach(n => n.classList.add(state.listMode ? '__gnoix-np-preview' : '__gnoix-np-picked'));
        el.classList.add('__gnoix-np-picked');

        window.webkit.messageHandlers.gnoixNP.postMessage({
          type: 'picked',
          selector: selector,
          tag: el.tagName.toLowerCase(),
          text: normalizeText(el.innerText || el.textContent || '').slice(0, 200),
          href: el.href || '',
          matchCount: matched.length
        });
      }, true);

      window.__gnoixNP = {
        setPickMode(enabled, listMode) {
          state.pickMode = !!enabled;
          state.listMode = !!listMode;
          if (!enabled) clearHighlights();
        },
        highlight(selector) {
          clearHighlights();
          if (!selector) return 0;
          try {
            const nodes = document.querySelectorAll(selector);
            nodes.forEach((n, i) => { if (i < 150) n.classList.add('__gnoix-np-preview'); });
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
        extractCatalog(listSel) {
          if (!listSel) return '[]';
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
          return JSON.stringify(out);
        },
        extractContent(contentSel, removeSel, nextPageSel) {
          let content = '';
          if (contentSel) {
            try {
              const el = document.querySelector(contentSel);
              if (el) content = extractRichText(el, removeSel || 'script, style');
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
