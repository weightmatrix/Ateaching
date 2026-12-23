(function () {
    function ensureRoot() {
        var root = document.getElementById('md-root');
        if (!root) {
            root = document.createElement('div');
            root.id = 'md-root';
            document.body.appendChild(root);
        }
        return root;
    }

    var levelPrefixes;
    function configuredPrefixes() {
        if (!levelPrefixes) {
            var bytes = Uint8Array.from(atob(ensureRoot().dataset.levelPrefixes || 'W10='), function (char) {
                return char.charCodeAt(0);
            });
            levelPrefixes = JSON.parse(new TextDecoder().decode(bytes));
        }
        return levelPrefixes;
    }

    var kpLabelsCache;
    function configuredKPLabels() {
        if (!kpLabelsCache) {
            try {
                var encoded = ensureRoot().dataset.kpLabels || '';
                if (encoded) {
                    var bytes = Uint8Array.from(atob(encoded), function (char) { return char.charCodeAt(0); });
                    var decoded = JSON.parse(new TextDecoder().decode(bytes));
                    if (Array.isArray(decoded) && decoded.length === 5) kpLabelsCache = decoded;
                }
            } catch (e) {}
            if (!kpLabelsCache) kpLabelsCache = ['0级', '1级', '2级', '3级', '4级'];
        }
        return kpLabelsCache;
    }

    function shouldShowKPBadges() {
        var root = ensureRoot();
        if (root.dataset.exportCompatibility === 'true') return root.dataset.kpShowExport === 'true';
        return root.dataset.kpShowEditor !== 'false';
    }

    var kpTrailingRegex = /[ \t]*<!--\s*kp:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}:L([0-4])\s*-->[ \t]*$/;
    function transformKnowledgePointLines(markdown, keepBadge) {
        if (!markdown || markdown.indexOf('<!--') < 0) return markdown;
        var lines = String(markdown).split('\n');
        var inFence = false;
        return lines.map(function (line) {
            var trimmed = line.trim();
            if (trimmed.indexOf('```') === 0 || trimmed.indexOf('~~~') === 0) {
                inFence = !inFence;
                return line;
            }
            if (inFence) return line;
            return line.replace(kpTrailingRegex, function (_match, level) {
                return keepBadge ? '<md-kp-slot data-level="' + level + '"></md-kp-slot>' : '';
            });
        }).join('\n');
    }

    var blocks = [];
    var heights = [];
    var tree = [0];
    var mounted = new Map();
    var virtualized = true;
    var framePending = false;
    var topSpacer, bottomSpacer;
    var renderedFirst = -1, renderedLast = -1;
    var pendingSourceLine = null;
    var resizeObserver = typeof ResizeObserver === 'function' ? new ResizeObserver(function () { scheduleViewport(); }) : null;
    var renderedCount = 0;
    var fragmentCache = new Map(), fragmentCacheCost = 0;
    function rememberFragment(key, html) {
        if (html.length > 262144) return;
        if (fragmentCache.has(key)) { fragmentCacheCost -= fragmentCache.get(key).length; fragmentCache.delete(key); }
        fragmentCache.set(key, html); fragmentCacheCost += html.length;
        while (fragmentCache.size > 96 || fragmentCacheCost > 2 * 1024 * 1024) {
            var oldest = fragmentCache.keys().next().value;
            fragmentCacheCost -= fragmentCache.get(oldest).length; fragmentCache.delete(oldest);
        }
    }
    // Huge code/text blocks keep their source in memory and materialize only nearby chunks.
    // Rich/nested blocks retain the complete parser path rather than cutting Markdown delimiters.
    function richParagraphChunks(markdown) {
        if (/\$|\\[([]/.test(markdown) || !window.marked || typeof window.marked.lexer !== 'function') return null;
        var tokens = window.marked.lexer(markdown, {gfm:true, breaks:true});
        if (tokens.length !== 1 || tokens[0].type !== 'paragraph') return null;
        var chunks = [], current = '', length = 0;
        function flush() { if (current) chunks.push(current); current = ''; length = 0; }
        function walk(values, wrappers) {
            for (var i = 0; i < values.length; i++) {
                var token = values[i], tag;
                if (token.type === 'strong' || token.type === 'em' || token.type === 'del' || token.type === 'link') {
                    if (token.type === 'link' && !window.markdownContent.safeURL(token.href || '', 'link')) return false;
                    tag = token.type === 'link' ? ['<a href="' + escapeHTML(token.href || '').replace(/"/g,'&quot;') + '">','</a>']
                        : ['<' + token.type + '>','</' + token.type + '>'];
                    if (!walk(token.tokens || [], wrappers.concat([tag]))) return false;
                } else if (token.type === 'text' || token.type === 'escape' || token.type === 'codespan' || token.type === 'br') {
                    if (token.tokens) { if (!walk(token.tokens, wrappers)) return false; continue; }
                    var text = token.text || (token.type === 'br' ? '\n' : '');
                    for (var start = 0; start < text.length;) {
                        var end = Math.min(text.length, start + 2048);
                        if (end < text.length && text.charCodeAt(end - 1) >= 0xD800 && text.charCodeAt(end - 1) <= 0xDBFF) end--;
                        var raw = text.slice(start,end);
                        // Marked already resolves Markdown escapes. Escape HTML text once.
                        var entity = document.createElement('textarea');
                        entity.innerHTML = raw;
                        var html = escapeHTML(entity.value).replace(/\n/g,'<br>');
                        if (token.type === 'codespan') html = '<code>' + html + '</code>';
                        for (var w = wrappers.length - 1; w >= 0; w--) html = wrappers[w][0] + html + wrappers[w][1];
                        current += html; length += raw.length; start = end;
                        if (length >= 4096) flush();
                    }
                } else return false; // raw HTML/images retain their complete semantic block
            }
            return true;
        }
        if (!walk(tokens[0].tokens || [], [])) return null;
        flush(); return chunks.length ? chunks : null;
    }
    function hugeBlock(markdown) {
        if (markdown.length < 32768) return null;
        var fence = /^( {0,3})(`{3,}|~{3,})([^\n]*)\n([\s\S]*)$/.exec(markdown);
        var body, code = false;
        if (fence) {
            var closing = new RegExp('\\n {0,3}' + fence[2][0] + '{' + fence[2].length + ',}[ \t]*$');
            body = fence[4].replace(closing, ''); code = true;
        } else if (!/[`*_<>\[\]\\$~|&]/.test(markdown) && !/^ {0,3}(?:#|>|[-+]|[0-9]+[.)]) /m.test(markdown)) {
            body = markdown;
        } else {
            var rich = richParagraphChunks(markdown);
            return rich ? {chunks:rich, starts:[], code:false, html:true, heights:[], offsets:[], width:-1} : null;
        }
        var chunks = [], starts = [], cursor = 0, line = 0;
        while (cursor < body.length) {
            var end = Math.min(body.length, cursor + 4096);
            if (end < body.length) {
                var newline = body.lastIndexOf('\n', end);
                if (newline > cursor) end = newline + 1;
                if (body.charCodeAt(end - 1) >= 0xD800 && body.charCodeAt(end - 1) <= 0xDBFF) end--;
            }
            var part = body.slice(cursor, end);
            chunks.push(part); starts.push(line);
            line += (part.match(/\n/g) || []).length;
            cursor = end;
        }
        return { chunks: chunks, starts: starts, code: code, heights: [], offsets: [], width: -1, lineHeight: 0 };
    }
    function renderHuge(node, block) {
        var huge = block.huge;
        if (!virtualized || !huge) return false;
        var metrics = estimationMetrics(), width = ensureRoot().clientWidth;
        if (huge.width !== width) {
            huge.width = width; huge.offsets = [0]; huge.heights = [];
            huge.chunks.forEach(function (chunk) {
                var height = estimate(chunk, metrics);
                huge.heights.push(height); huge.offsets.push(huge.offsets[huge.offsets.length - 1] + height);
            });
        }
        var top = node.getBoundingClientRect().top;
        var lower = Math.max(0, -top - 1000), upper = -top + window.innerHeight + 1000;
        var first = 0, last = huge.chunks.length - 1;
        while (first < last && huge.offsets[first + 1] < lower) first++;
        last = first;
        while (last + 1 < huge.chunks.length && huge.offsets[last] < upper) last++;
        if (node.dataset.hugeWindow === first + ':' + last + ':' + width && node.dataset.hash === block.hash) return true;
        node.dataset.hash = block.hash; node.dataset.hugeWindow = first + ':' + last + ':' + width;
        node.replaceChildren();
        var before = document.createElement('div'), after = document.createElement('div');
        before.style.height = huge.offsets[first] + 'px'; before.setAttribute('aria-hidden','true'); node.appendChild(before);
        var measured = [];
        for (var i = first; i <= last; i++) {
            var element = document.createElement(huge.code ? 'pre' : 'div');
            element.style.margin = '0'; element.style.whiteSpace = 'pre-wrap'; element.style.overflowWrap = 'anywhere';
            element.style.lineHeight = metrics.lineHeight + 'px';
            if (huge.code) {
                var code = document.createElement('code'); code.textContent = huge.chunks[i]; element.appendChild(code);
            } else if (huge.html) element.innerHTML = huge.chunks[i];
            else element.textContent = huge.chunks[i];
            element.dataset.hugeChunk = String(i); node.appendChild(element); measured.push([i, element]);
        }
        node.appendChild(after);
        measured.forEach(function (pair) { huge.heights[pair[0]] = Math.max(1, pair[1].getBoundingClientRect().height); });
        huge.offsets = [0]; huge.heights.forEach(function (height) { huge.offsets.push(huge.offsets[huge.offsets.length - 1] + height); });
        before.style.height = huge.offsets[first] + 'px';
        after.style.height = (huge.offsets[huge.heights.length] - huge.offsets[last + 1]) + 'px';
        return true;
    }


    function rebuildHeights() {
        tree = new Array(heights.length + 1).fill(0);
        for (var i = 1; i < tree.length; i++) {
            tree[i] += heights[i - 1];
            var parent = i + (i & -i);
            if (parent < tree.length) tree[parent] += tree[i];
        }
    }
    function sum(end) {
        var result = 0;
        for (var i = Math.min(end, heights.length); i > 0; i -= i & -i) result += tree[i];
        return result;
    }
    function setHeight(index, value) {
        value = Math.max(1, value);
        var delta = value - heights[index];
        if (Math.abs(delta) < 0.5) return false;
        heights[index] = value;
        for (var i = index + 1; i < tree.length; i += i & -i) tree[i] += delta;
        return true;
    }
    function indexAt(y) {
        if (!blocks.length) return 0;
        var index = 0, offset = 0, bit = 1;
        while (bit * 2 < tree.length) bit *= 2;
        for (; bit; bit >>= 1) {
            var next = index + bit;
            if (next < tree.length && offset + tree[next] <= y) { index = next; offset += tree[next]; }
        }
        return Math.min(index, blocks.length - 1);
    }
    function contentTop() {
        var root = ensureRoot();
        return root.getBoundingClientRect().top + window.scrollY + (parseFloat(getComputedStyle(root).paddingTop) || 0);
    }
    function estimationMetrics() {
        var style = getComputedStyle(ensureRoot());
        return { lineHeight: parseFloat(style.lineHeight) || 26, columns: Math.max(20, Math.floor((ensureRoot().clientWidth - 36) / ((parseFloat(style.fontSize) || 15) * 0.65))) };
    }
    function estimate(markdown, metrics) {
        var lineHeight = metrics.lineHeight;
        var columns = metrics.columns;
        var lines = String(markdown || '').split('\n');
        var count = 0;
        for (var i = 0; i < lines.length; i++) count += Math.max(1, Math.ceil(lines[i].length / columns));
        return Math.max(32, count * lineHeight + 16);
    }
    function setupSpacers() {
        var root = ensureRoot();
        if (topSpacer && topSpacer.parentNode === root) return;
        root.style.overflowAnchor = 'none';
        topSpacer = document.createElement('div'); bottomSpacer = document.createElement('div');
        topSpacer.setAttribute('aria-hidden', 'true'); bottomSpacer.setAttribute('aria-hidden', 'true');
        topSpacer.dataset.virtualSpacer = 'top'; bottomSpacer.dataset.virtualSpacer = 'bottom';
        root.replaceChildren(topSpacer, bottomSpacer);
    }
    function fullIndexAtClientY(y) {
        var low = 0, high = blocks.length;
        while (low < high) {
            var mid = (low + high) >> 1, node = mounted.get(mid);
            if (node && node.getBoundingClientRect().bottom <= y) low = mid + 1; else high = mid;
        }
        return Math.min(low, Math.max(0, blocks.length - 1));
    }
    function anchor() {
        if (!virtualized && blocks.length) {
            var index = fullIndexAtClientY(0), node = mounted.get(index);
            if (node) return { index: index, offset: -node.getBoundingClientRect().top };
        }
        var y = window.scrollY - contentTop();
        var index = indexAt(Math.max(0, y));
        return { index: index, offset: y - sum(index) };
    }
    function scheduleViewport() {
        if (framePending) return;
        framePending = true;
        window.requestAnimationFrame(function () { framePending = false; renderViewport(); });
    }
    var lectureRegions = [];
    var lectureLevels = [];

    function planLectureRegions() {
        lectureRegions = [];
        lectureLevels = [];
        if (ensureRoot().dataset.lectureLayout !== 'true') return;
        var style = getComputedStyle(document.documentElement);
        for (var level = 1; level <= 12; level++) {
            var get = (key, fallback = '') => style.getPropertyValue('--lecture-' + key + '-' + level).trim() || fallback;
            lectureLevels[level] = {
                kind: get('region'), next: get('region-start') === 'next', last: Number(get('region-end')),
                inset: get('inset', '0px'), gap: get('spacing', '0px'), radius: get('tint-radius', '0px'),
                padding: get('tint-padding', '0px'), border: get('tint-border-width', '0px'),
                borderColor: get('tint-border-color', 'transparent'),
                fill: get('tint-color', 'color-mix(in srgb,var(--ink) 8%,transparent)'),
                accent: get('accent', '#738AA2'), rule: get('rule'),
                ruleEdge: get('rule-edge', 'bottom'), ruleBefore: get('rule-before', '0px'), ruleAfter: get('rule-after', '0px')
            };
        }

        if (!lectureLevels.some(level => level.kind)) return;
        var active = [];
        for (var index = 0; index < blocks.length; index++) {
            var heading = /^ {0,3}(#{1,6})(?:[ \t]|$)/.exec(blocks[index].markdown);
            var incoming = heading && heading[1].length;
            var list = /^([ \t]*)(?:[-+*]|\d{1,9}[.)])(?:[ \t]|$)/.exec(blocks[index].markdown);
            var bodyLevel = list ? Math.min(11, 7 + Math.floor(list[1].replace(/\t/g, "    ").length / 2))
                : /^\s*>/.test(blocks[index].markdown) ? 12 : 7;
            active = active.filter(region => !region.last || (incoming || bodyLevel) <= region.last);
            if (incoming) {
                active = active.filter(region => incoming > region.level && (!region.last || incoming <= region.last));
                var config = lectureLevels[incoming];
                if (config.kind) active.push({...config, level: incoming, from: index + (config.next ? 1 : 0)});
            }
            lectureRegions[index] = active.filter(region => region.from <= index);
        }
    }

    function paintLectureRegion(target, region, starts, ends, offset = '0px') {
        var tint = region.kind === 'tint';
        var layer = document.createElement('span');
        layer.className = 'md-web-lecture-layer';
        layer.setAttribute('aria-hidden', 'true');
        layer.style.insetInline = offset + ' calc(' + offset + ' + ' + region.inset + ')';
        layer.style.insetBlockStart = starts ? region.gap : '0px';
        layer.style.backgroundColor = tint ? region.fill : 'transparent';
        layer.style.borderInlineStart = tint
            ? region.border + ' solid ' + region.borderColor
            : '2px solid color-mix(in srgb,' + region.accent + ' 55%,transparent)';
        if (tint) {
            layer.style.borderInlineEnd = region.border + ' solid ' + region.borderColor;
            if (starts) {
                layer.style.borderBlockStart = layer.style.borderInlineEnd;
                layer.style.borderStartStartRadius = layer.style.borderStartEndRadius = region.radius;
            }
            if (ends) {
                layer.style.borderBlockEnd = layer.style.borderInlineEnd;
                layer.style.borderEndStartRadius = layer.style.borderEndEndRadius = region.radius;
            }
        }
        target.append(layer);
    }

    function applyLectureRegion(node, index) {
        var regions = lectureRegions[index] || [];
        var starts = regions.map(region => region.from === index);
        var ends = regions.map(region => !lectureRegions[index + 1]?.includes(region));
        var key = JSON.stringify([regions.map(region => region.level), starts, ends]);
        if (node.dataset.lectureRegionKey === key) return;
        node.dataset.lectureRegionKey = key;
        node.querySelectorAll(':scope > .md-web-lecture-layer').forEach(layer => layer.remove());
        node.classList.toggle('md-web-lecture-region', regions.length > 0);
        var sides = ['0px'], before = ['0px'], after = ['0px'];
        for (var position = 0; position < regions.length; position++) {
            var region = regions[position];
            paintLectureRegion(node, region, starts[position], ends[position], 'calc(' + sides.join(' + ') + ')');
            sides.push(region.inset);
            if (starts[position]) {
                before.push(region.gap);
                if (region.kind === 'tint') before.push(region.padding);
            }
            if (ends[position] && region.kind === 'tint') after.push(region.padding);
        }
        node.style.setProperty('--md-web-region-inset', 'calc(' + sides.join(' + ') + ')');
        node.style.setProperty('--md-web-region-before', 'calc(' + before.join(' + ') + ')');
        node.style.setProperty('--md-web-region-after', 'calc(' + after.join(' + ') + ')');
    }

    function renderViewport(savedAnchor) {
        setupSpacers();
        var root = ensureRoot();
        if (!blocks.length) {
            mounted.forEach(function (node) { if (resizeObserver) resizeObserver.unobserve(node); node.remove(); });
            mounted.clear(); topSpacer.style.height = bottomSpacer.style.height = '0px';
            renderedFirst = renderedLast = -1;
            return;
        }
        var saved = savedAnchor || anchor();
        var y = Math.max(0, window.scrollY - contentTop());
        var buffer = Math.max(800, window.innerHeight);
        var first = virtualized ? indexAt(Math.max(0, y - buffer)) : 0;
        var last = virtualized ? indexAt(y + window.innerHeight + buffer) : blocks.length - 1;
        mounted.forEach(function (node, index) {
            if (index < first || index > last) {
                if (resizeObserver) resizeObserver.unobserve(node);
                node.remove(); mounted.delete(index);
            }
        });
        for (var i = first; i <= last; i++) {
            var node = mounted.get(i);
            if (!node) {
                node = document.createElement('section');
                node.dataset.blockIndex = String(i);
                mounted.set(i, node);
                // Insert in source order without replacing unchanged visible content or selection.
                var successor = bottomSpacer;
                for (var j = i + 1; j <= last; j++) { if (mounted.has(j)) { successor = mounted.get(j); break; } }
                root.insertBefore(node, successor);
                if (resizeObserver) resizeObserver.observe(node);
            }
            node.style.display = virtualized ? 'flow-root' : 'block';
            var block = blocks[i];
            node.dataset.sourceLineStart = String(block.startLine || 0);
            if (renderHuge(node, block)) continue;
            if (node.dataset.hash !== block.hash || node.dataset.hugeWindow) {
                delete node.dataset.hugeWindow;
                node.dataset.hash = block.hash;
                var cacheKey = (shouldShowKPBadges() ? 'kp1:' : 'kp0:') + block.markdown;
                var cachedHTML = fragmentCache.get(cacheKey);
                node.innerHTML = cachedHTML || renderMarkdown(block.markdown);
                if (!cachedHTML) rememberFragment(cacheKey, node.innerHTML);
                prepareRenderedBlock(node);
                delete node.dataset.lectureRegionKey;
                delete node.dataset.headingPrefixKey;
                renderedCount++;
                node.querySelectorAll('img').forEach(function (img) {
                    img.loading = virtualized ? 'lazy' : 'eager'; img.decoding = 'async';
                    img.addEventListener('load', scheduleViewport, { once: true });
                    img.addEventListener('error', scheduleViewport, { once: true });
                });
            }
            if (lectureRegions.length) applyLectureRegion(node, i);
            if (configuredPrefixes().length && node.dataset.headingPrefixKey !== block.headingPrefixKey) {
                node.dataset.headingPrefixKey = block.headingPrefixKey;
                node.querySelectorAll('h1,h2,h3,h4,h5,h6').forEach(function (heading, index) {
                    var ordinal = block.headingOrdinals[index];
                    if (ordinal) {
                        heading.dataset.mdHeadingPrefix = window.markdownContent.levelPrefixLabel(
                            configuredPrefixes()[Number(heading.localName[1]) - 1], ordinal
                        );
                    } else {
                        delete heading.dataset.mdHeadingPrefix;
                    }
                });
            }
        }
        var changed = false;
        mounted.forEach(function (node, index) { changed = setHeight(index, node.getBoundingClientRect().height) || changed; });
        topSpacer.style.height = sum(first) + 'px';
        bottomSpacer.style.height = Math.max(0, sum(blocks.length) - sum(last + 1)) + 'px';
        renderedFirst = first; renderedLast = last;
        if (changed) {
            var corrected = contentTop() + sum(saved.index) + saved.offset;
            if (!virtualized && mounted.has(saved.index)) corrected = window.scrollY + mounted.get(saved.index).getBoundingClientRect().top + saved.offset;
            // Preserve the current source-block anchor while estimated heights become exact.
            if (Math.abs(corrected - window.scrollY) > 0.5) diagnosticScrollTo(window.scrollX, corrected, 'measure');
            scheduleViewport();
        }
    }

    var diagramSequence = 0;
    var diagramJobs = new Set();
    var mermaidReady = false;
    function prepareRenderedBlock(node) {
        var listNumbers = new Map();
        var prefixNumbers = new Map();
        var prefixes = configuredPrefixes();
        var lectureLayout = ensureRoot().dataset.lectureLayout === 'true';
        node.querySelectorAll('h1,h2,h3,h4,h5,h6,p,blockquote,li,pre,.md-preserved-numbered').forEach(function (block) {
            var tag = block.localName;
            if (/^h[1-6]$/.test(tag)) block.dataset.mdLayout = tag[1];
            else if (tag === 'blockquote') {
                block.dataset.mdLayout = '12';
                if (prefixes[11]) block.dataset.mdHeadingPrefix = window.markdownContent.levelPrefixLabel(prefixes[11], 1);
            }
            else if (tag === 'li') {
                var list = block.parentElement;
                var depth = 0;
                for (var parent = list; parent && parent !== node; parent = parent.parentElement) {
                    if (parent.matches('ol,ul')) depth++;
                }
                block.dataset.mdLayout = 6 + Math.min(5, Math.max(1, depth));
                var task = block.querySelector(':scope > input[type=checkbox], :scope > p > input[type=checkbox]');
                var label = ['•', '◦', '▪'][Math.max(0, depth - 1) % 3];
                if (list.localName === 'ol') {
                    var number = block.hasAttribute('value') ? block.value : (listNumbers.get(list) ?? list.start);
                    listNumbers.set(list, number + (list.reversed ? -1 : 1));
                    label = String(number) + '.';
                }
                if (!task && prefixes[Number(block.dataset.mdLayout) - 1]) {
                    var ordinal = (prefixNumbers.get(list) || 0) + 1;
                    prefixNumbers.set(list, ordinal);
                    label = window.markdownContent.levelPrefixLabel(prefixes[Number(block.dataset.mdLayout) - 1], ordinal);
                }
                block.dataset.mdMarker = task ? '' : label;
                var markerWidth = Array.from(block.dataset.mdMarker).reduce(
                    (sum, char) => sum + (/[\u2e80-\uffff]/u.test(char) ? 1 : .60), 0
                );
                block.style.setProperty('--md-marker-width', task || !label ? '0px'
                    : lectureLayout
                        ? 'calc(' + markerWidth + ' * var(--lecture-number-size, 1em) + var(--lecture-number-spacing, .45em))'
                        : Math.max(3, label.length + 1) * .65 + 'em');
                block.style.setProperty('--md-marker-indent', 'calc(var(--md-indent, 0px) + ' + (Math.max(0, depth - 1) * 2) + 'ch)');
            } else if (!block.closest('li,blockquote')) block.dataset.mdLayout = lectureLayout ? '7' : '13';
        });
        if (lectureLevels.length) {
            node.querySelectorAll('[data-md-layout]').forEach(function (item) {
                var config = lectureLevels[Number(item.dataset.mdLayout)];
                if (!config?.rule) return;
                item.classList.add('md-web-lecture-rule');
                item.style.setProperty('--md-web-rule-width', config.rule);
                item.style.setProperty('--md-web-rule-edge', config.ruleEdge);
                item.style.setProperty('--md-web-rule-accent', config.accent);
                item.style.setProperty('--md-web-rule-before', config.ruleBefore);
                item.style.setProperty('--md-web-rule-after', config.ruleAfter);
            });
            node.querySelectorAll(':is(li, blockquote)[data-md-layout]').forEach(function (item) {
                var region = lectureLevels[Number(item.dataset.mdLayout)];
                if (!region?.kind) return;
                var targets = region.next ? item.querySelectorAll(':scope > :is(ul, ol, blockquote)') : [item];
                for (var target of targets) {
                    target.classList.add('md-web-lecture-region');
                    paintLectureRegion(target, region, true, true);
                    target.style.setProperty('--md-web-region-inset', region.inset);
                    target.style.setProperty('--md-web-region-before', region.kind === 'tint'
                        ? 'calc(' + region.gap + ' + ' + region.padding + ')' : region.gap);
                    target.style.setProperty('--md-web-region-after', region.kind === 'tint' ? region.padding : '0px');
                }
            });
        }
        node.querySelectorAll('.md-kp-pin').forEach(function (pin) {
            var level = pin.dataset.kpLevel;
            var owner = pin.closest('h1,h2,h3,h4,h5,h6,li,blockquote,p');
            pin.remove();
            if (!owner || !/^[0-4]$/.test(level || '')) return;
            var idx = Number(level);
            var labels = configuredKPLabels();
            var badge = document.createElement('span');
            badge.className = 'md-kp-badge md-kp-l' + idx;
            badge.dataset.kpLevel = String(idx);
            badge.textContent = labels[idx] || (idx + '级');
            owner.classList.add('md-kp-row', 'md-kp-row-l' + idx);
            var target = (owner.localName === 'li' || owner.localName === 'blockquote')
                ? (owner.querySelector(':scope > p') || owner)
                : owner;
            target.prepend(badge);
        });
        var highlightedLevels = new Set((ensureRoot().dataset.levelHighlights || '').split(' '));
        node.querySelectorAll('[data-md-layout]').forEach(function (block) {
            if (!highlightedLevels.has(block.dataset.mdLayout)) return;
            var slots = block.matches('li,blockquote') ? [block, ...block.querySelectorAll(':scope > p')] : [block];
            slots.forEach(function (slot) {
                var span = null;
                Array.from(slot.childNodes).forEach(function (child) {
                    if (child.nodeType === Node.ELEMENT_NODE &&
                        child.matches('p,ol,ul,blockquote,pre,table,div,h1,h2,h3,h4,h5,h6')) { span = null; return; }
                    if (!span) {
                        span = document.createElement('span');
                        span.className = 'md-level-inline';
                        slot.insertBefore(span, child);
                    }
                    span.appendChild(child);
                });
            });
        });
        var usesLocalImages = ensureRoot().dataset.localImages === 'true';
        var imageSource = function (path) {
            return path && !/^[a-z][a-z0-9+.-]*:/i.test(path)
                ? 'ateaching-md-image://relative/?path=' + encodeURIComponent(path) : path;
        };
        node.querySelectorAll('img').forEach(function (img) {
            var suffix = img.nextSibling;
            var width = suffix?.nodeType === Node.TEXT_NODE && /^\{width=(\d+)\}/.exec(suffix.data);
            if (width) {
                img.width = Math.min(2400, Math.max(1, Number(width[1])));
                suffix.deleteData(0, width[0].length);
            }
            var imageBlock = img.closest('p,li');
            if (imageBlock && imageBlock.querySelectorAll('img').length === 1 &&
                !imageBlock.querySelector('ol,ul,table') && !imageBlock.textContent.trim()) {
                imageBlock.classList.add('md-image-only');
            }
            if (!usesLocalImages) return;
            var source = img.getAttribute('src');
            var candidates = img.getAttribute('srcset');
            if (source) img.setAttribute('src', imageSource(source));
            if (candidates) img.setAttribute('srcset', candidates.split(',').map(function (candidate) {
                return candidate.trim().replace(/^\S+/, imageSource);
            }).join(', '));
        });
        node.querySelectorAll('table').forEach(function (table) {
            if (table.parentElement.classList.contains('md-table-scroll')) return;
            var wrapper = document.createElement('div');
            wrapper.className = 'md-table-scroll';
            wrapper.tabIndex = 0;
            table.before(wrapper);
            wrapper.appendChild(table);
        });
        node.querySelectorAll('pre > code.language-mermaid').forEach(function (code) {
            if (!window.mermaid) return;
            if (!mermaidReady) {
                window.mermaid.initialize({startOnLoad: false, securityLevel: 'strict', suppressErrorRendering: true});
                mermaidReady = true;
            }
            var source = code.textContent;
            var job = window.mermaid.render('md-diagram-' + (++diagramSequence), source).then(function (result) {
                if (!code.isConnected || !node.contains(code)) return;
                var diagram = document.createElement('div');
                diagram.className = 'md-mermaid';
                diagram.innerHTML = result.svg;
                code.parentElement.replaceWith(diagram);
                scheduleViewport();
            }).catch(function () {
                if (code.isConnected) code.parentElement.setAttribute('data-mermaid-error', 'true');
            });
            diagramJobs.add(job);
            job.finally(function () { diagramJobs.delete(job); });
        });
    }

    function sectionStartLine(section) {
        var raw = section && section.dataset ? section.dataset.sourceLineStart : '';
        var value = parseInt(raw || '0', 10);
        return isNaN(value) ? 0 : value;
    }

    function changeVirtualization(enabled) {
        var saved = blocks.length ? anchor() : null;
        virtualized = !!enabled;
        mounted.forEach(function (node, index) { if (blocks[index] && blocks[index].huge) node.dataset.hash = ''; });
        renderViewport(saved);
    }
    function currentCenterSourceLine() {
        if (!blocks.length) return 0;
        if (!virtualized) return blocks[fullIndexAtClientY(window.innerHeight * 0.5)].startLine || 0;
        var center = Math.max(0, window.scrollY + window.innerHeight * 0.5 - contentTop());
        var index = indexAt(center), block = blocks[index], huge = block.huge;
        if (virtualized && huge && huge.code && huge.offsets.length > 1) {
            var local = center - sum(index), chunk = 0;
            while (chunk + 1 < huge.chunks.length && huge.offsets[chunk + 1] <= local) chunk++;
            var lineCount = (huge.chunks[chunk].match(/\n/g) || []).length;
            var fraction = Math.max(0, Math.min(1, (local - huge.offsets[chunk]) / huge.heights[chunk]));
            return (block.startLine || 0) + 1 + huge.starts[chunk] + Math.floor(lineCount * fraction);
        }
        return block.startLine || 0;
    }

    function scrollToSourceLine(sourceLine) {
        if (!blocks.length) {
            pendingSourceLine = sourceLine;
            return;
        }
        var targetLine = Math.max(0, parseInt(sourceLine || 0, 10) || 0);
        var low = 0, high = blocks.length;
        while (low < high) {
            var middle = (low + high) >> 1;
            if ((blocks[middle].startLine || 0) <= targetLine) low = middle + 1; else high = middle;
        }
        var index = Math.max(0, low - 1);
        window.clearTimeout(markdownScrollSyncTimer);
        markdownScrollSyncTimer = null;
        var generation = ++externalScrollGeneration;
        window.markdownRenderer.isApplyingExternalScroll = true;
        if (!mounted.has(index)) {
            diagnosticScrollTo(0, Math.max(0, contentTop() + sum(index) - window.innerHeight * 0.5), 'sourceJump');
            renderViewport();
        }
        var node = mounted.get(index), huge = blocks[index].huge;
        if (virtualized && huge && huge.code && huge.offsets.length > 1) {
            var localLine = Math.max(0, targetLine - (blocks[index].startLine || 0) - 1), chunk = 0;
            while (chunk + 1 < huge.starts.length && huge.starts[chunk + 1] <= localLine) chunk++;
            var count = Math.max(1, (huge.chunks[chunk].match(/\n/g) || []).length);
            var fraction = Math.min(1, (localLine - huge.starts[chunk]) / count);
            diagnosticScrollTo(0, Math.max(0, contentTop() + sum(index) + huge.offsets[chunk] + fraction * huge.heights[chunk] - window.innerHeight * 0.5), 'codeJump');
            renderViewport();
        } else if (node) {
            var rect = node.getBoundingClientRect();
            diagnosticScrollTo(0, Math.max(0, window.scrollY + rect.top + rect.height * 0.5 - window.innerHeight * 0.5), 'centerJump');
            renderViewport();
        }
        window.requestAnimationFrame(function () {
            window.requestAnimationFrame(function () {
                if (generation === externalScrollGeneration) window.markdownRenderer.isApplyingExternalScroll = false;
            });
        });
    }

    function renderMarkdown(markdown) {
        if (!/^ {0,3}(?:`{3,}|~{3,})/.test(markdown)) {
            markdown = transformKnowledgePointLines(markdown, shouldShowKPBadges());
            markdown = preserveExplicitNumberedLines(markdown);
        }
        // A marker-only line needs a space too. Fenced code above bypasses this rule.
        if (/^ {0,3}#{1,6}$/.test(markdown)) return '<p>' + escapeHTML(markdown) + '</p>';
        if (window.marked && typeof window.marked.parse === 'function') {
            return window.markdownContent.parse(markdown, false, false, ensureRoot().dataset.exportCompatibility === "true");
        }
        return renderBasicMarkdown(markdown);
    }

    function escapeHTML(value) {
        return String(value)
            .replace(/&/g, '&amp;')
            .replace(/</g, '&lt;')
            .replace(/>/g, '&gt;')
            .replace(/"/g, '&quot;');
    }

    function renderInlineMarkdown(value) {
        return window.markdownContent.parse(value, true, true);
    }

    function renderBasicMarkdown(value) {
        return escapeHTML(value)
            .replace(/\*\*([^*\n]+)\*\*/g, '<strong>$1</strong>')
            .replace(/__([^_\n]+)__/g, '<strong>$1</strong>')
            .replace(/`([^`\n]+)`/g, '<code>$1</code>')
            .replace(/\n/g, '<br/>');
    }

    function preserveExplicitNumberedLines(markdown) {
        var lines = String(markdown || '').split('\n');
        var inFence = false;
        return lines.map(function (line) {
            var trimmed = line.trim();
            if (trimmed.indexOf('```') === 0 || trimmed.indexOf('~~~') === 0) {
                inFence = !inFence;
                return line;
            }
            if (inFence) return line;
            if (/^\s*(?:#|<|\$\$|\\\[)/.test(line)) return line;
            var match = /^( *)(.*?\d+)\. +(.*)$/.exec(line);
            if (!match || /^\d{1,9}$/.test(match[2])) return line;
            var indent = match[1].length;
            var marker = match[2] + '. ';
            var body = match[3] || '';
            var pad = Math.max(0, indent) * 0.72;
            return '<div class="md-preserved-numbered" style="padding-left:' + pad + 'em"><span class="md-preserved-marker">' + escapeHTML(marker) + '</span>' + renderInlineMarkdown(body) + '</div>';
        }).join('\n');
    }

    var lessonInsertionLine = null;
    window.addEventListener('click', function (event) {
        if (ensureRoot().dataset.lectureLayout !== 'true') return;
        var section = event.target.closest?.('[data-source-line-start]');
        if (section) lessonInsertionLine = sectionStartLine(section) + 1;
    });
    window.markdownRenderer = {
        lessonInsertionLine: function () { return lessonInsertionLine; },
        isApplyingExternalScroll: false,
        apply: function (total, patches) {
            setupSpacers();
            var saved = blocks.length ? anchor() : null;
            total = Math.max(0, Math.floor(total));
            var oldTotal = blocks.length, countChanged = oldTotal !== total;
            blocks.length = total; heights.length = total;
            for (var i = oldTotal; i < total; i++) {
                blocks[i] = { hash: '', markdown: '', startLine: 0, headingOrdinals: [], headingPrefixKey: '' };
                heights[i] = 32;
            }
            var metrics = estimationMetrics();
            for (var p = 0; p < patches.length; p++) {
                var patch = patches[p], index = patch.index;
                if (index < 0 || index >= total) continue;
                var hash = String(patch.hash);
                if (blocks[index].hash !== hash) {
                    var height = estimate(patch.markdown, metrics);
                    if (countChanged) heights[index] = height; else setHeight(index, height);
                }
                var headingOrdinals = patch.headingOrdinals || [];
                blocks[index] = {
                    hash: hash, markdown: patch.markdown || '', startLine: patch.startLine || 0,
                    huge: hugeBlock(patch.markdown || ''), headingOrdinals: headingOrdinals,
                    headingPrefixKey: headingOrdinals.join(',')
                };
            }
            planLectureRegions();
            if (countChanged) rebuildHeights();
            if (saved && total && renderedFirst >= 0) {
                var last = Math.min(renderedLast, total - 1);
                topSpacer.style.height = sum(Math.min(renderedFirst, total)) + 'px';
                bottomSpacer.style.height = Math.max(0, sum(total) - sum(last + 1)) + 'px';
                diagnosticScrollTo(0, Math.max(0, contentTop() + sum(Math.min(saved.index, total - 1)) + saved.offset), 'patch');
            }
            renderViewport();
            if (total && pendingSourceLine !== null) {
                var target = pendingSourceLine;
                pendingSourceLine = null;
                scrollToSourceLine(target);
            }
        },
        setVirtualized: function (enabled) {
            changeVirtualization(enabled);
        },
        diagnostics: function () {
            return { total: blocks.length, mounted: mounted.size, first: renderedFirst, last: renderedLast, rendered: renderedCount, estimatedHeight: sum(blocks.length), virtualized: virtualized };
        },
        pendingDiagramCount: function () { return diagramJobs.size; },
        whenDiagramsReady: function () { return Promise.all(Array.from(diagramJobs)); },
        currentCenterSourceLine: currentCenterSourceLine,
        scrollToSourceLine: scrollToSourceLine
    };

    var restoreAfterPrint = false;
    var selectionExpanded = false;
    window.addEventListener('beforeprint', function () {
        restoreAfterPrint = virtualized;
        changeVirtualization(false);
    });
    window.addEventListener('afterprint', function () {
        if (restoreAfterPrint) changeVirtualization(true);
        restoreAfterPrint = false;
    });
    // Explicit whole-document selection may intentionally incur whole-document work.
    window.addEventListener('keydown', function (event) {
        if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'a' && virtualized) {
            selectionExpanded = true; changeVirtualization(false);
        }
    });
    document.addEventListener('selectionchange', function () {
        var selection = window.getSelection();
        if (selectionExpanded && (!selection || selection.isCollapsed)) {
            selectionExpanded = false; changeVirtualization(true);
        }
    });

    var wheelAt = -Infinity, wheelDelta = 0, lastScrollY = 0, lastReport = -Infinity;
    var lastCorrection = null;
    var externalScrollGeneration = 0, userScrollAt = -Infinity, pointerDown = false;
    function reportScroll(stage, from, target) {
        var now = performance.now();
        var handler = window.webkit?.messageHandlers?.markdownScrollTrace;
        if (!handler || now - wheelAt > 900 || now - lastReport < 250) return;
        lastReport = now;
        handler.postMessage({
            stage: stage, from: from, target: target, actual: window.scrollY,
            wheel: wheelDelta, height: document.documentElement.scrollHeight,
            viewport: window.innerHeight, estimated: sum(blocks.length),
            first: renderedFirst, last: renderedLast, blocks: blocks.length,
            correctionAge: lastCorrection ? now - lastCorrection.time : -1,
            correction: lastCorrection
        });
    }
    function diagnosticScrollTo(x, y, reason) {
        var before = window.scrollY;
        var movement = y - before;
        var automatic = reason === 'measure' || reason === 'patch' || reason === 'resize';
        if (automatic && performance.now() - wheelAt < 800
            && (Math.abs(movement) >= Math.max(120, window.innerHeight / 3) || movement * wheelDelta < -2)) {
            reportScroll('suppressed', before, y);
            return;
        }
        if (Math.abs(movement) <= 0.5 && Math.abs(x - window.scrollX) <= 0.5) return;
        lastCorrection = {reason: reason, from: before, target: y, time: performance.now()};
        window.scrollTo(x, y);
        if (Math.abs(y - before) > 24 || (wheelDelta > 0 && y < before - 2)) {
            reportScroll(reason, before, y);
        }
    }
    window.addEventListener('wheel', function (event) {
        if (Math.abs(event.deltaY) <= Math.abs(event.deltaX)) return;
        wheelAt = performance.now();
        userScrollAt = wheelAt;
        wheelDelta = event.deltaY;
        lastScrollY = window.scrollY;
    }, {passive: true});
    window.addEventListener('pointerdown', function () { pointerDown = true; userScrollAt = performance.now(); }, {passive: true});
    function endPointerScroll() { pointerDown = false; }
    window.addEventListener('pointerup', endPointerScroll, {passive: true});
    window.addEventListener('pointercancel', endPointerScroll, {passive: true});
    window.addEventListener('blur', endPointerScroll);
    window.addEventListener('keydown', function (event) {
        if (['ArrowUp', 'ArrowDown', 'PageUp', 'PageDown', 'Home', 'End', ' '].includes(event.key)) userScrollAt = performance.now();
    });
    var markdownScrollSyncTimer = null;
    window.addEventListener('scroll', function () {
        var y = window.scrollY;
        if ((wheelDelta > 0 && y < lastScrollY - 12) || (wheelDelta < 0 && y > lastScrollY + 12)) {
            reportScroll('reverse', lastScrollY, y);
        }
        lastScrollY = y;
        scheduleViewport();
        if (window.markdownRenderer.isApplyingExternalScroll
            || (!pointerDown && performance.now() - userScrollAt > 800)) return;
        if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.markdownScrollSync) return;
        if (markdownScrollSyncTimer !== null) return;
        markdownScrollSyncTimer = window.setTimeout(function () {
            markdownScrollSyncTimer = null;
            if (!window.markdownRenderer.isApplyingExternalScroll) {
                window.webkit.messageHandlers.markdownScrollSync.postMessage(currentCenterSourceLine());
            }
        }, 80);
    }, { passive: true });
    window.addEventListener('resize', function () {
        var saved = anchor();
        var metrics = estimationMetrics();
        heights = blocks.map(function (block) { return estimate(block.markdown, metrics); });
        rebuildHeights();
        if (blocks.length) {
            if (renderedFirst >= 0) {
                topSpacer.style.height = sum(renderedFirst) + 'px';
                bottomSpacer.style.height = Math.max(0, sum(blocks.length) - sum(renderedLast + 1)) + 'px';
            }
            diagnosticScrollTo(0, Math.max(0, contentTop() + sum(saved.index) + saved.offset), 'resize');
        }
        renderViewport(saved);
    }, { passive: true });
})();
