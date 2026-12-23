(function () {
    const mathCommands = /^\\(mathrm|mathbf|mathit|mathsf|mathtt|mathcal|mathbb|mathfrak|mathscr|mathnormal|boldsymbol|bm|text|textrm|textbf|textit|textsf|texttt|textnormal|operatorname\*?|ce|pu|frac|dfrac|tfrac|binom|dbinom|tbinom|sqrt|boxed|overline|underline|vec|hat|widehat|tilde|widetilde|dot|ddot)(?![a-zA-Z])/;
    const mathEnvironment = /^\\begin\{(equation\*?|align\*?|alignat\*?|gather\*?|CD)\}/;
    const mathDelimiters = [["$$", "$$", true], ["\\[", "\\]", true], ["\\(", "\\)", false], ["$", "$", false]];

    function mathAt(source) {
        for (const [open, close, display] of mathDelimiters) {
            if (!source.startsWith(open) || (open === "$" && /^\$[\s$]/.test(source))) continue;
            let end = open.length;
            for (; end < source.length; end++) {
                if (open === "$" && source[end] === "\n") break;
                if (source.startsWith(close, end) && !(open === "$" && source[end + 1] === "$")) {
                    const latex = source.slice(open.length, end).trim();
                    if (latex) return {raw: source.slice(0, end + close.length), latex, display};
                    break;
                }
                if (source[end] === "\\") end++;
            }
        }
        const environment = mathEnvironment.exec(source);
        if (environment) {
            const endTag = "\\end{" + environment[1] + "}";
            const end = source.indexOf(endTag, environment[0].length);
            if (end >= 0) {
                const raw = source.slice(0, end + endTag.length);
                return {raw, latex: raw, display: true};
            }
        }

        const command = mathCommands.exec(source);
        if (!command) return null;
        let end = command[0].length;
        if (command[1] === "sqrt") {
            const index = /^\s*\[[^\]\n]*\]/.exec(source.slice(end));
            if (index) end += index[0].length;
        }
        const groups = /^(?:[dt]?frac|[dt]?binom)$/.test(command[1]) ? 2 : 1;
        for (let group = 0; group < groups; group++) {
            const next = /^\s*\{/.exec(source.slice(end));
            if (!next) return null;
            end += next[0].length;
            let level = 1;
            while (end < source.length && level > 0) {
                const char = source[end++];
                if (char === "\\") { end++; continue; }
                if (char === "{") level++;
                if (char === "}") level--;
            }
            if (level) return null;
        }
        const raw = source.slice(0, end);
        return {raw, latex: raw, display: false};
    }

    const htmlTags = new Set(("a abbr acronym address area article aside audio b bdi bdo big blockquote br button caption center cite code col colgroup data datalist dd del details dfn dialog dir div dl dt em fieldset figcaption figure font footer form h1 h2 h3 h4 h5 h6 header hgroup hr i img input ins kbd label legend li main map mark menu meter nav ol optgroup option output p picture pre progress q rp rt ruby s samp search section select small source span strike strong sub summary sup table tbody td textarea tfoot th thead time tr track tt u ul var video wbr").split(" "));
    const svgTags = new Set("svg g defs symbol use title desc path rect circle ellipse line polyline polygon text tspan textPath image clipPath mask pattern linearGradient radialGradient stop marker".toLowerCase().split(" "));
    const mathTags = new Set("math mrow mi mn mo mtext mspace ms mfrac msqrt mroot mstyle merror mpadded mphantom mfenced menclose msub msup msubsup munder mover munderover mmultiscripts mprescripts none mtable mtr mtd maligngroup malignmark semantics annotation".split(" "));
    const omit = new Set("base embed iframe frame frameset link meta noscript object script style template portal".split(" "));
    const attributes = new Set(("abbr accept alt aria autocomplete axis border cellpadding cellspacing checked cite class color cols colspan controls coords datetime decoding dir disabled download face headers height hidden high href hreflang id kind label lang list loop low max maxlength media min minlength multiple muted name nowrap open optimum placeholder playsinline poster preload readonly rel reversed role rows rowspan scope selected shape size slot span src srcset sizes start step style tabindex target title translate type usemap valign value width align bgcolor char charoff compact datetime default display notation mathvariant mathsize mathcolor mathbackground stretchy symmetric largeop movablelimits lspace rspace accent accentunder fence separator form scriptlevel displaystyle bevelled columnalign rowalign columnspacing rowspacing columnspan rowlines columnlines linethickness encoding viewbox preserveaspectratio d x y x1 y1 x2 y2 cx cy r rx ry dx dy rotate points fill fill-rule fill-opacity stroke stroke-width stroke-linecap stroke-linejoin stroke-dasharray stroke-opacity transform opacity clip-path mask marker-start marker-mid marker-end offset stop-color stop-opacity gradientunits gradienttransform patternunits patterntransform text-anchor dominant-baseline xmlns xlink:href").split(" "));
    const cssProperties = /^(?:color|background(?:-color)?|border(?:-[a-z]+)*|font(?:-[a-z]+)*|text(?:-[a-z]+)*|line-height|letter-spacing|word-spacing|white-space|overflow-wrap|word-break|margin(?:-[a-z]+)?|padding(?:-[a-z]+)?|(?:min-|max-)?(?:width|height)|vertical-align|display|opacity|list-style(?:-type|-position)?|table-layout|caption-side|empty-cells|direction|unicode-bidi|align-items|justify-content|gap|grid-template-columns|grid-template-rows|flex(?:-[a-z]+)?|object-fit|aspect-ratio|box-sizing|float|clear)$/;
    const safeCSSValue = /^[\p{L}\p{N}\s#.%+,()'"-]+$/u;
    const cssFunctions = new Set(["rgb", "rgba", "hsl", "hsla", "hwb", "calc", "min", "max", "clamp", "repeat", "minmax", "fit-content"]);

    function imageURL(value, resolver) {
        const url = value.trim();
        return resolver && !/^(?:[a-z][a-z0-9+.-]*:|\/)/i.test(url) ? resolver(url) : url;
    }

    function safeURL(value, kind) {
        const url = value.trim();
        if (!url || /[\u0000-\u0020\u007f]/.test(url.replace(/ /g, "")) || /^[\\]|^\/\//.test(url)) return false;
        if (kind === "svg") return url.startsWith("#");
        if (/^data:/i.test(url)) return kind === "image" && /^data:image\/(?:png|jpeg|gif|webp|avif);base64,/i.test(url);
        const scheme = /^([a-z][a-z0-9+.-]*):/i.exec(url)?.[1]?.toLowerCase();
        return !scheme || scheme === "https" || scheme === "http" || (kind === "link" && ["mailto", "tel"].includes(scheme));
    }

    function fragment(html, options = {}) {
        const template = document.createElement("template");
        template.innerHTML = html;
        const result = document.createDocumentFragment();

        function copy(source, target, depth) {
            if (depth > 48) return;
            for (const child of source.childNodes) {
                if (child.nodeType === 3) { target.append(document.createTextNode(child.data)); continue; }
                if (child.nodeType !== 1) continue;
                const name = child.localName.toLowerCase();
                const svg = child.namespaceURI === "http://www.w3.org/2000/svg";
                const math = child.namespaceURI === "http://www.w3.org/1998/Math/MathML";
                if (omit.has(name)) continue;
                if (name === "md-raw-slot" && options.rawBlocks?.length) {
                    const raw = options.rawBlocks[Number(child.getAttribute("data-index"))];
                    if (raw !== undefined) {
                        const content = fragment(raw, {imageURL: options.imageURL});
                        renderMathText(content, options.katex);
                        target.append(content);
                        continue;
                    }
                }
                if (name === "md-kp-slot") {
                    const level = child.getAttribute("data-level");
                    if (/^[0-4]$/.test(level || "")) {
                        const pin = document.createElement("span");
                        pin.className = "md-kp-pin";
                        pin.dataset.kpLevel = level;
                        target.append(pin);
                    }
                    continue;
                }
                if (name === "md-math-slot" && options.formulas?.length) {
                    const token = options.formulas[Number(child.getAttribute("data-index"))];
                    if (token) {
                        const slot = document.createElement("span");
                        slot.textContent = token.raw;
                        if (options.katex) renderToken(slot, token, options.katex);
                        target.append(slot);
                        continue;
                    }
                }
                if (!(svg ? svgTags : math ? mathTags : htmlTags).has(name)) {
                    copy(child, target, depth + 1);
                    continue;
                }

                const element = svg || math
                    ? document.createElementNS(child.namespaceURI, child.localName)
                    : document.createElement(name);
                for (const {name: key, value} of child.attributes) {
                    const lower = key.toLowerCase();
                    if (!attributes.has(lower) && !/^aria-[a-z-]+$/.test(lower)) continue;
                    if (lower === "style") {
                        for (const property of Array.from(child.style ?? [])) {
                            const cssValue = child.style.getPropertyValue(property);
                            const functions = [...cssValue.matchAll(/([a-z-]+)\(/gi)];
                            if (cssProperties.test(property) && safeCSSValue.test(cssValue)
                                && functions.every(match => cssFunctions.has(match[1].toLowerCase()))) {
                                element.style.setProperty(property, cssValue);
                            }
                        }
                        continue;
                    }
                    if (lower === "srcset") {
                        const candidates = value.split(",").flatMap(candidate => {
                            const match = /^(\S+)(\s+(?:\d+w|\d+(?:\.\d+)?x))?$/.exec(candidate.trim());
                            return match && !/^data:/i.test(match[1]) && safeURL(match[1], "image")
                                ? [imageURL(match[1], options.imageURL) + (match[2] ?? "")] : [];
                        });
                        if (candidates.length) element.setAttribute(key, candidates.join(", "));
                        continue;
                    }
                    if (["href", "xlink:href", "src", "poster", "cite"].includes(lower)) {
                        const kind = svg ? "svg" : name === "img" || lower === "poster" ? "image" : name === "a" || name === "area" ? "link" : "media";
                        if (!safeURL(value, kind)) continue;
                        if (kind === "image") {
                            element.setAttribute(key, imageURL(value, options.imageURL));
                            continue;
                        }
                    }
                    if (svg && /url\s*\(/i.test(value) && !/^url\(#[\w:.-]+\)$/i.test(value.trim())) continue;
                    if (lower === "type" && name === "input" && value.toLowerCase() === "file") continue;
                    if (lower === "target" && !["_blank", "_self"].includes(value.toLowerCase())) continue;
                    if (lower === "form" || lower === "tabindex") continue;
                    if (lower === "xlink:href") element.setAttributeNS("http://www.w3.org/1999/xlink", key, value);
                    else element.setAttribute(key, value);
                }
                if (["button", "input", "select", "textarea"].includes(name)) element.disabled = true;
                if (name === "a" || name === "area") element.rel = "noopener noreferrer";
                copy(child, element, depth + 1);
                target.append(element);
            }
        }

        copy(template.content, result, 0);
        return result;
    }

    function renderToken(element, token, katex) {
        element.classList.add("formula");
        katex.render(token.latex, element, {
            displayMode: token.display, trust: false, strict: "ignore",
            throwOnError: false, maxExpand: 300, maxSize: 20
        });
    }

    function renderMathText(root, katex) {
        if (!katex) return;
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
            acceptNode(node) {
                return node.parentElement?.closest("pre, code, kbd, samp, textarea, svg, math, .katex")
                    ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
            }
        });
        const nodes = [];
        while (walker.nextNode()) nodes.push(walker.currentNode);
        for (const node of nodes) {
            const text = node.data;
            if (!/[\\$]/.test(text)) continue;
            const output = document.createDocumentFragment();
            let start = 0;
            for (let i = 0; i < text.length; i++) {
                if (text[i] !== "\\" && text[i] !== "$") continue;
                const token = mathAt(text.slice(i, i + 8192));
                if (!token) {
                    if (text[i] === "\\" && /[\\$]/.test(text[i + 1] ?? "")) i++;
                    continue;
                }
                output.append(text.slice(start, i));
                const slot = document.createElement("span");
                renderToken(slot, token, katex);
                output.append(slot);
                start = i + token.raw.length;
                i = start - 1;
            }
            if (start) {
                output.append(text.slice(start));
                node.replaceWith(output);
            }
        }
    }

    function parse(source, inline, deferMath = false, exportCompatibility = false) {
        if (!window.marked?.Marked) {
            const text = document.createElement("span");
            text.textContent = source;
            return text.innerHTML;
        }
        const formulas = [];
        const rawBlocks = [];
        const parser = new window.marked.Marked({gfm: true, breaks: true});
        parser.use({
            walkTokens(token) {
                if (!exportCompatibility || token.type !== "list") return;
                for (const item of token.items) {
                    if (item.tokens.length !== 1) continue;
                    const [child] = item.tokens;
                    // An older classroom list format padded sized images
                    // enough for CommonMark to read the image as code.
                    if (child.codeBlockStyle === "indented"
                        && /^!\[[^\n]*?\]\([^\n]+\)\{width=\d+\}[ \t]*$/.test(child.text)) {
                        child.type = "paragraph";
                        child.tokens = parser.Lexer.lexInline(child.text, parser.defaults);
                    }
                }
            },
            renderer: {
                html(html, block) {
                    if (!block) return false;
                    return '<md-raw-slot data-index="' + (rawBlocks.push(html) - 1) + '"></md-raw-slot>';
                }
            },
            extensions: [{
            name: "teachingMath", level: "inline",
            start(text) { return text.search(/[\\$]/); },
            tokenizer(text, tokens) {
                if (text[0] !== "\\" && text[0] !== "$") return;
                const token = mathAt(text.slice(0, 8192));
                if (!token) return;
                if (exportCompatibility && token.raw.startsWith("$$")) {
                    const before = tokens.map(previous => previous.raw).join("").split("\n").at(-1);
                    const after = text.slice(token.raw.length).split("\n", 1)[0];
                    if (before.trim() || after.trim()) token.display = false;
                }
                return {...token, type: "teachingMath"};
            },
            renderer(token) {
                if (deferMath) {
                    const text = document.createElement("span");
                    text.textContent = token.raw;
                    return text.innerHTML;
                }
                return '<md-math-slot data-index="' + (formulas.push(token) - 1) + '"></md-math-slot>';
            }
        }]});
        const wrapper = document.createElement("div");
        wrapper.append(fragment(inline ? parser.parseInline(source) : parser.parse(source), {formulas, rawBlocks, katex: window.katex}));
        return wrapper.innerHTML;
    }

    function chineseOrdinal(number, financial) {
        const digits = financial ? "零壹贰叁肆伍陆柒捌玖" : "零一二三四五六七八九";
        const localUnits = financial ? ["", "拾", "佰", "仟"] : ["", "十", "百", "千"];
        const groupUnits = ["", "万", "亿", "兆"];
        const groups = [];
        while (number > 0) {
            groups.unshift(number % 10000);
            number = Math.floor(number / 10000);
        }
        let text = "", gap = false;
        groups.forEach((group, index) => {
            if (!group) {
                if (text) gap = true;
                return;
            }
            if (text && (gap || group < 1000)) text += digits[0];
            gap = false;
            let groupText = "", digitGap = false;
            for (let position = 3; position >= 0; position--) {
                const unit = 10 ** position;
                const digit = Math.floor(group / unit) % 10;
                if (!digit) {
                    if (groupText && group % unit) digitGap = true;
                    continue;
                }
                if (digitGap) groupText += digits[0];
                if (financial || position !== 1 || digit !== 1 || groupText || text) groupText += digits[digit];
                groupText += localUnits[position];
                digitGap = false;
            }
            text += groupText + groupUnits[groups.length - index - 1];
        });
        return text || digits[0];
    }

    function alphabeticOrdinal(number, alphabet) {
        let text = "";
        while (number > 0) {
            number--;
            text = alphabet[number % alphabet.length] + text;
            number = Math.floor(number / alphabet.length);
        }
        return text;
    }

    function romanOrdinal(number) {
        let text = "";
        for (const [value, symbol] of [[1000, "M"], [900, "CM"], [500, "D"], [400, "CD"], [100, "C"], [90, "XC"],
            [50, "L"], [40, "XL"], [10, "X"], [9, "IX"], [5, "V"], [4, "IV"], [1, "I"]]) {
            text += symbol.repeat(Math.floor(number / value));
            number %= value;
        }
        return text;
    }

    function levelPrefixUsesOrdinal(template) {
        return Boolean(template && template[1] !== "none");
    }

    function levelPrefixLabel(template, ordinal) {
        if (!template) return "";
        const [prefix, format, suffix] = template;
        let number = "";
        switch (format) {
        case "arabic": number = String(ordinal); break;
        case "chinese": number = chineseOrdinal(ordinal, false); break;
        case "financial": number = chineseOrdinal(ordinal, true); break;
        case "greek": number = alphabeticOrdinal(ordinal, "αβγδεζηθικλμνξοπρστυφχψω"); break;
        case "roman": number = romanOrdinal(ordinal); break;
        case "heavenlyStems": number = alphabeticOrdinal(ordinal, "甲乙丙丁戊己庚辛壬癸"); break;
        }
        return prefix + number + suffix;
    }

    const chineseDigits = "零一二三四五六七八九"
    const financialDigits = "零壹贰叁肆伍陆柒捌玖"
    const greekDigits = "αβγδεζηθικλμνξοπρστυφχψω"
    const romanDigits = [["M",1000],["CM",900],["D",500],["CD",400],["C",100],["XC",90],["L",50],
      ["XL",40],["X",10],["IX",9],["V",5],["IV",4],["I",1]]

    function parseChineseOrdinal(text) {
      const units = {"十":10,"拾":10,"百":100,"佰":100,"千":1000,"仟":1000}
      let sum = 0, digit = 0
      for (const char of text) {
        if (units[char]) {
          sum += (digit || 1) * units[char]
          digit = 0
        } else {
          digit = Math.max(chineseDigits.indexOf(char), financialDigits.indexOf(char))
          if (digit < 0) return 0
        }
      }
      return sum + digit
    }

    function nextOrdinal(value, render) {
      if (/^\d{1,9}$/.test(value)) return String(Number(value) + 1).padStart(value.length, "0")
      if (/^[IVXLCDM]+$/i.test(value)) {
        let rest = value.toUpperCase(), n = 0
        for (const [letter, weight] of romanDigits) {
          while (rest.startsWith(letter)) { n += weight; rest = rest.slice(letter.length) }
        }
        if (rest || n < 1 || n >= 3999) return null
        const label = render(["", "roman", ""], n + 1)
        return value === value.toLowerCase() ? label.toLowerCase() : label
      }
      if ([...value.toLowerCase()].every(char => greekDigits.includes(char))) {
        const n = [...value.toLowerCase()].reduce((sum,char) => sum * greekDigits.length + greekDigits.indexOf(char) + 1, 0)
        if (!Number.isSafeInteger(n) || n >= 1000000) return null
        const label = render(["", "greek", ""], n + 1)
        return value === value.toUpperCase() ? label.toUpperCase() : label
      }
      const n = parseChineseOrdinal(value)
      if (n > 0 && n < 9999) {
        return render(["", /[壹贰叁肆伍陆柒捌玖拾佰仟]/.test(value) ? "financial" : "chinese", ""], n + 1)
      }
      const stems = "甲乙丙丁戊己庚辛壬癸"
      const stem = stems.indexOf(value)
      return value.length === 1 && stem >= 0 ? render(["", "heavenlyStems", ""], stem + 2) : null
    }

    const ordinalPattern = /^([第（(【\[]?)([0-9]+|[IVXLCDM]+|[α-ωΑ-Ω]+|[零一二三四五六七八九十百千壹贰叁肆伍陆柒捌玖拾佰仟]+|[甲乙丙丁戊己庚辛壬癸])([章节篇题条项部分、.．:：)）】\]]*(?:[ \t]+|(?=$))|[章节篇题条项部分、.．:：)）】\]]+)/i

    function nextNumberedPrefix(text) {
      const match = ordinalPattern.exec(text)
      const next = match && nextOrdinal(match[2], levelPrefixLabel)
      return next ? {length: match[0].length, next: match[1] + next + match[3]} : null
    }

    window.markdownContent = {fragment, mathAt, renderMathText, parse, safeURL, levelPrefixLabel, levelPrefixUsesOrdinal, nextNumberedPrefix};
})();
