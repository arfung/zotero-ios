var ExtensionScriptClass = function() {};

// Attribute that carries a canvas's picture to the snapshot web view, which draws it back into the canvas (see `snapshot.js`).
var SNAPSHOT_CANVAS_ATTRIBUTE = 'data-zotero-snapshot-canvas';
// The pictures of canvases pass through the share extension's memory as part of the page, so their size is limited, in characters
// of their data URLs: each one, and all of them together.
var SNAPSHOT_CANVAS_MAX_LENGTH = 5 * 1024 * 1024;
var SNAPSHOT_CANVASES_MAX_LENGTH = 15 * 1024 * 1024;

// Returns the page's HTML for a webpage snapshot, as a whole document.
//
// The snapshot is taken from this HTML in a web view where the page's own scripts don't run (see `SnapshotWebViewHandler`), so it
// keeps what the page shows now, including what the HTML of its elements alone would lose:
// - The doctype and the `<html>` element's attributes: without the doctype the snapshot would render in quirks mode, where layouts
//   that rely on percentage heights break.
// - Rules that page scripts add with `CSSStyleSheet.insertRule` (CSS-in-JS libraries do this) or as adopted style sheets exist only
//   in the CSSOM. They're written into `<style>` elements.
// - Open shadow roots (web components), written as declarative shadow roots: `<template shadowrootmode="open">`.
// - Pictures drawn into canvases (charts, for example).
// `<noscript>` elements are left out. Here they only hold text, but where scripts don't run they become content: the snapshot web
// view would load what's in them, such as tracking pixels. SingleFile removes them from snapshots anyway.
function serializeForSnapshot(drawn) {
    var doctype = document.doctype ? new XMLSerializer().serializeToString(document.doctype) + '\n' : '';
    // The page is copied into a document without a window, so that the copies of its custom elements aren't created by its scripts.
    var snapshotDocument = document.implementation.createHTMLDocument('');
    var clone = snapshotDocument.importNode(document.documentElement, true);
    var state = { document: snapshotDocument, canvasesLength: 0, canvasPictures: drawn && drawn.pictures, canvasRecordings: drawn && drawn.recordings };
    prepareSnapshotElements(
        [document.documentElement].concat(Array.from(document.documentElement.querySelectorAll('*'))),
        [clone].concat(Array.from(clone.querySelectorAll('*'))),
        state
    );
    var adopted = adoptedStyleSheetsText(document);
    if (adopted) {
        var style = snapshotDocument.createElement('style');
        style.textContent = adopted;
        (clone.querySelector('head') || clone).appendChild(style);
    }
    return doctype + clone.outerHTML;
}

// Copies into `copies` what their HTML would lose from `originals`. `copies` are copies of `originals`, in the same (document) order;
// if they don't match, nothing is copied.
function prepareSnapshotElements(originals, copies, state) {
    if (originals.length != copies.length) return;
    for (var i = 0; i < originals.length; i++) {
        var original = originals[i];
        var copy = copies[i];
        switch (original.localName) {
            case 'noscript':
                copy.remove();
                continue;

            case 'style':
                var rulesText = cssomOnlyRulesText(original);
                if (rulesText !== null) {
                    copy.textContent = rulesText;
                }
                break;

            case 'canvas':
                var picture = canvasPicture(original, state);
                if (picture) {
                    copy.setAttribute(SNAPSHOT_CANVAS_ATTRIBUTE, picture);
                }
                var replay = state.canvasRecordings && state.canvasRecordings.get(original);
                if (replay && state.canvasesLength + replay.length <= SNAPSHOT_CANVASES_MAX_LENGTH) {
                    state.canvasesLength += replay.length;
                    copy.setAttribute(SNAPSHOT_CANVAS_REPLAY_ATTRIBUTE, replay);
                }
                break;
        }
        if (original.shadowRoot) {
            try {
                copy.insertBefore(shadowRootTemplate(original.shadowRoot, state), copy.firstChild);
            }
            catch (e) {}
        }
    }
}

// Returns a declarative shadow root with the contents of `shadowRoot`.
function shadowRootTemplate(shadowRoot, state) {
    var template = state.document.createElement('template');
    template.setAttribute('shadowrootmode', shadowRoot.mode);
    if (shadowRoot.delegatesFocus) {
        template.setAttribute('shadowrootdelegatesfocus', '');
    }
    var content = template.content;
    Array.prototype.forEach.call(shadowRoot.childNodes, function (node) { content.appendChild(state.document.importNode(node, true)); });
    prepareSnapshotElements(Array.from(shadowRoot.querySelectorAll('*')), Array.from(content.querySelectorAll('*')), state);
    var adopted = adoptedStyleSheetsText(shadowRoot);
    if (adopted) {
        var style = state.document.createElement('style');
        style.textContent = adopted;
        content.appendChild(style);
    }
    return template;
}

// Returns the rules of a `<style>` element if its text doesn't have all of them, i.e. a script added rules to its CSSOM. Otherwise `null`.
function cssomOnlyRulesText(style) {
    var rules;
    try {
        rules = style.sheet && style.sheet.cssRules;
    }
    catch (e) {}
    if (!rules || !rules.length) return null;
    var textRuleCount = 0;
    var text = style.textContent;
    if (text.trim().length) {
        try {
            var parsed = new CSSStyleSheet();
            parsed.replaceSync(text);
            textRuleCount = parsed.cssRules.length;
        }
        catch (e) {
            return null;
        }
    }
    if (rules.length <= textRuleCount) return null;
    return Array.prototype.map.call(rules, function (rule) { return rule.cssText; }).join('\n');
}

// Returns the rules of the style sheets adopted by a document or shadow root, or an empty string.
function adoptedStyleSheetsText(root) {
    var texts = [];
    try {
        (root.adoptedStyleSheets || []).forEach(function (sheet) {
            Array.prototype.forEach.call(sheet.cssRules, function (rule) { texts.push(rule.cssText); });
        });
    }
    catch (e) {}
    return texts.join('\n');
}

// Returns the picture drawn into a canvas as a PNG data URL, or `null` if it's empty, can't be read (it shows another site's images)
// or is over the size limits. Pictures taken by `drawBlankCanvases` are used for the canvases they show.
function canvasPicture(canvas, state) {
    var url = state.canvasPictures && state.canvasPictures.get(canvas);
    if (!url) {
        url = readCanvas(canvas);
        if (!url || isBlankPicture(canvas, url)) return null;
    }
    if (url.length > SNAPSHOT_CANVAS_MAX_LENGTH || state.canvasesLength + url.length > SNAPSHOT_CANVASES_MAX_LENGTH) {
        return null;
    }
    state.canvasesLength += url.length;
    return url;
}

// Returns the picture of a canvas as a PNG data URL, or `null` if it has no size or can't be read.
function readCanvas(canvas) {
    if (!canvas.width || !canvas.height) return null;
    try {
        var url = canvas.toDataURL('image/png');
        return url && url.length > 'data:,'.length ? url : null;
    }
    catch (e) {
        return null;
    }
}

// Pictures of empty canvases, by size.
var blankCanvasPictures = {};

// Whether `url`, the picture of `canvas`, shows nothing.
function isBlankPicture(canvas, url) {
    var size = canvas.width + 'x' + canvas.height;
    if (!(size in blankCanvasPictures)) {
        var blank = document.createElement('canvas');
        blank.width = canvas.width;
        blank.height = canvas.height;
        blankCanvasPictures[size] = blank.toDataURL('image/png');
    }
    return url === blankCanvasPictures[size];
}

// Canvases smaller than this, in CSS pixels on either side, aren't drawn by `drawBlankCanvases`.
var SNAPSHOT_DRAW_MIN_SIZE = 100;
// At most this many canvases of each kind are drawn, within this time in all (ms): Safari waits only about two seconds for this
// script's result, and gives the share extension nothing if it takes longer. After the page is asked to draw them again, it gets
// `SNAPSHOT_REDRAW_DELAY` to draw them; a canvas that's still missing then is scrolled into view, and gets at most
// `SNAPSHOT_DRAW_CANVAS_TIMEOUT` more.
var SNAPSHOT_DRAW_MAX_CANVASES = 12;
var SNAPSHOT_DRAW_TIMEOUT = 1000;
var SNAPSHOT_DRAW_CANVAS_TIMEOUT = 400;
var SNAPSHOT_REDRAW_DELAY = 200;

// Returns the canvases of `root` and of the open shadow roots in it.
function allCanvases(root) {
    var canvases = Array.from(root.querySelectorAll('canvas'));
    Array.prototype.forEach.call(root.querySelectorAll('*'), function (element) {
        if (element.shadowRoot) {
            canvases = canvases.concat(allCanvases(element.shadowRoot));
        }
    });
    return canvases;
}

// Resolves at the page's next frame, after the page's own frame callbacks have run, or after a short time if frames don't come
// (the page isn't shown). Resolves with whether a frame came.
function afterNextFrame() {
    return new Promise(function (resolve) {
        // Requested from a timer, so that the callback runs after the ones the page requested during its last frame. That's when a
        // WebGL canvas still holds what the page drew: unless the page asks to keep it, it's cleared once the frame is shown.
        setTimeout(function () { requestAnimationFrame(function () { resolve(true); }); }, 0);
        setTimeout(function () { resolve(false); }, 100);
    });
}

// Returns the outermost element that holds `canvas` and no other canvas of `canvases`, below `<body>`.
function canvasBox(canvas, canvases) {
    var box = canvas;
    var parent = canvas.parentElement;
    while (parent && parent !== document.body && parent !== document.documentElement) {
        var others = canvases.some(function (other) { return other !== canvas && parent.contains(other); });
        if (others) break;
        box = parent;
        parent = parent.parentElement;
    }
    return box;
}

// Asks the page to draw `targets` (canvases of `canvases`) again, the way a window resize would: a resize event, and the canvases'
// boxes made a pixel narrower for a frame. Graphics redraw when their container's size changes. `read` is called right after the page
// has handled each of these, while a WebGL canvas still holds what the page drew. Resolves when the boxes have their sizes back.
function askToRedraw(targets, canvases, read) {
    window.dispatchEvent(new Event('resize'));
    read('resize event');
    var boxes = [];
    targets.forEach(function (canvas) {
        var box = canvasBox(canvas, canvases);
        if (box !== canvas && boxes.indexOf(box) < 0) boxes.push(box);
    });
    if (!boxes.length || typeof ResizeObserver === 'undefined') {
        return Promise.resolve();
    }
    // Created after the page's observers, so it's told after them, once the page has drawn.
    var observer = new ResizeObserver(function () { read('resize observer'); });
    var styles = boxes.map(function (box) {
        observer.observe(box);
        return { width: box.style.getPropertyValue('width'), priority: box.style.getPropertyPriority('width') };
    });
    var widths = boxes.map(function (box) { return Math.max(0, box.getBoundingClientRect().width - 1); });
    boxes.forEach(function (box, index) {
        box.style.setProperty('width', widths[index] + 'px', 'important');
    });
    function restore() {
        boxes.forEach(function (box, index) {
            if (styles[index].width) {
                box.style.setProperty('width', styles[index].width, styles[index].priority);
            }
            else {
                box.style.removeProperty('width');
            }
        });
    }
    return afterNextFrame()
        .then(function () { restore(); return afterNextFrame(); }, function () { restore(); })
        .then(function () { observer.disconnect(); });
}

// Attribute that carries how the page drew a canvas that can't be read, to the snapshot web view, which draws it again (see
// `recordDrawing` and `snapshot.js`).
var SNAPSHOT_CANVAS_REPLAY_ATTRIBUTE = 'data-zotero-snapshot-canvas-replay';
// A recording is kept only up to this many commands and characters.
var SNAPSHOT_RECORD_MAX_COMMANDS = 300000;
var SNAPSHOT_RECORD_MAX_LENGTH = 8 * 1024 * 1024;
// A recording ends once the page hasn't drawn for this long (ms).
var SNAPSHOT_RECORD_QUIET_TIME = 150;

// Whether `canvas` can't be read because it shows another site's images: browsers lock such canvases.
function isLockedCanvas(canvas) {
    if (!canvas.width || !canvas.height) return false;
    try {
        canvas.toDataURL('image/png');
        return false;
    }
    catch (e) {
        return e.name === 'SecurityError';
    }
}

// Safari runs this script in a world of its own, apart from the page's scripts: it shares the page's elements, but not its
// JavaScript objects, so what it changes on a canvas's context doesn't change what the page's scripts call. The recorder runs in
// the page's world instead, as a script element, and this script talks to it through events and attributes of the canvas.
var SNAPSHOT_RECORDER_EVENT = 'zotero-snapshot-recorder';
var SNAPSHOT_RECORDER_READY_ATTRIBUTE = 'data-zotero-snapshot-recorder';
var SNAPSHOT_RECORDER_ACTION_ATTRIBUTE = 'data-zotero-snapshot-recorder-action';
var SNAPSHOT_RECORDER_RESULT_ATTRIBUTE = 'data-zotero-snapshot-recorder-result';
var SNAPSHOT_RECORDER_DATA_ATTRIBUTE = 'data-zotero-snapshot-recorder-data';

// Runs in the page's world (see `installPageRecorder`), so it uses nothing from outside itself but `options`.
//
// Records what the page draws into 2D canvases that can't be read because they show another site's images. Each call the page makes
// on a canvas's context, and each property it sets, is recorded, with images recorded by their addresses; the snapshot web view draws
// it all again into its copy of the canvas, with the images loaded by the app, which aren't locked. Only what the page draws after the
// last time it cleared the whole canvas (or resized it) is kept, with the state it had then.
//
// It's told what to do with `options.event`, sent to a canvas whose `options.action` attribute says what: `start` recording, tell
// its `status`, or `stop`. It answers in the canvas's `options.result` attribute, as JSON: for `start`, `{ started }`, and `reason`
// if it didn't; for `status`, `{ drawCount, quietTime }`; for `stop`, `{ recorded }`, with the recording, if there is one, in the
// canvas's `options.data` attribute (the JSON for `SNAPSHOT_CANVAS_REPLAY_ATTRIBUTE`).
function pageRecorder(options) {
    var root = document.documentElement;
    if (window.__zoteroSnapshotRecorder) {
        root.setAttribute(options.ready, 'ready');
        return;
    }
    Object.defineProperty(window, '__zoteroSnapshotRecorder', { value: true });
    var recorders = new Map();

    function start(canvas) {
        var context = canvas.getContext('2d');
        if (!context || typeof CanvasRenderingContext2D === 'undefined' || !(context instanceof CanvasRenderingContext2D)) return null;
        var prototype = CanvasRenderingContext2D.prototype;
        var methods = [];
        var properties = [];
        Object.getOwnPropertyNames(prototype).forEach(function (name) {
            if (name === 'constructor') return;
            var descriptor = Object.getOwnPropertyDescriptor(prototype, name);
            if (typeof descriptor.value === 'function') {
                methods.push({ name: name, original: descriptor.value });
            }
            else if (descriptor.get && descriptor.set) {
                properties.push({ name: name, descriptor: descriptor });
            }
        });

        // Gradients and patterns the page made while recording, and the calls that made them.
        var objects = [];
        var objectCalls = [];
        var commands = [];
        var drawCount = 0;
        var lastCommandTime = Date.now();
        var width = canvas.width;
        var height = canvas.height;
        var failure = null;
        var recording = true;

        function fail(reason) {
            if (!failure) failure = reason;
        }

        // Returns a value as JSON can hold it: images by their address, the page's gradients and patterns by their number.
        function recorded(value) {
            if (value === null || value === undefined || typeof value === 'number' || typeof value === 'string' || typeof value === 'boolean') {
                return value === undefined ? null : value;
            }
            if (Array.isArray(value)) return value.map(recorded);
            if (typeof HTMLImageElement !== 'undefined' && value instanceof HTMLImageElement) {
                var source = value.currentSrc || value.src;
                if (!source) fail('image without address');
                return { image: source };
            }
            if (typeof HTMLCanvasElement !== 'undefined' && value instanceof HTMLCanvasElement) {
                try {
                    return { image: value.toDataURL('image/png') };
                }
                catch (e) {
                    fail('locked canvas drawn into it');
                    return null;
                }
            }
            if (typeof DOMMatrix !== 'undefined' && value instanceof DOMMatrix) {
                return { matrix: [value.a, value.b, value.c, value.d, value.e, value.f] };
            }
            var index = objects.indexOf(value);
            if (index >= 0) return { object: index };
            fail('unsupported value: ' + Object.prototype.toString.call(value));
            return null;
        }

        // The state the context has now, as commands. Gradients and patterns made before recording can't be recorded, so they're
        // left out (the page usually sets them again before using them).
        function currentState() {
            var state = [];
            properties.forEach(function (property) {
                var value = property.descriptor.get.call(context);
                if (value !== null && typeof value === 'object' && objects.indexOf(value) < 0) return;
                state.push(['=', property.name, recorded(value)]);
            });
            try {
                var t = context.getTransform();
                state.push(['setTransform', t.a, t.b, t.c, t.d, t.e, t.f]);
                state.push(['setLineDash', context.getLineDash()]);
            }
            catch (e) {}
            return state;
        }

        // Drops what was drawn before the canvas was resized (which empties it and resets its state) or cleared all over.
        function startOverIfCleared(name, args) {
            if (canvas.width !== width || canvas.height !== height) {
                width = canvas.width;
                height = canvas.height;
                commands = [];
                return;
            }
            if (name === 'clearRect' && args[0] <= 0 && args[1] <= 0) {
                try {
                    var t = context.getTransform();
                    var isIdentityScale = t.b === 0 && t.c === 0 && t.e === 0 && t.f === 0;
                    if (isIdentityScale && args[2] * t.a >= width && args[3] * t.d >= height) {
                        commands = currentState();
                    }
                }
                catch (e) {}
            }
        }

        function add(command) {
            lastCommandTime = Date.now();
            if (commands.length >= options.maxCommands) {
                fail('over ' + options.maxCommands + ' commands');
                return;
            }
            commands.push(command);
        }

        commands = currentState();
        methods.forEach(function (method) {
            context[method.name] = function () {
                var result = method.original.apply(this, arguments);
                if (!recording || this !== context) return result;
                var args = Array.prototype.slice.call(arguments);
                startOverIfCleared(method.name, args);
                if (/^(fill|stroke|draw|put|clear)/.test(method.name)) drawCount++;
                if (/^create(Linear|Radial|Conic)Gradient$|^createPattern$/.test(method.name) && result) {
                    // Made once, before the commands, when the recording is drawn again.
                    objects.push(result);
                    objectCalls.push([method.name].concat(args.map(recorded)));
                    var gradient = result;
                    var index = objects.length - 1;
                    if (typeof gradient.addColorStop === 'function') {
                        var addColorStop = gradient.addColorStop;
                        gradient.addColorStop = function (offset, color) {
                            addColorStop.call(this, offset, color);
                            if (recording) objectCalls.push(['addColorStop', index, offset, color]);
                        };
                    }
                    lastCommandTime = Date.now();
                    return result;
                }
                if (/^(get|is)/.test(method.name) || method.name === 'measureText' || method.name === 'createImageData') return result;
                add([method.name].concat(args.map(recorded)));
                return result;
            };
        });
        properties.forEach(function (property) {
            Object.defineProperty(context, property.name, {
                configurable: true,
                enumerable: true,
                get: function () { return property.descriptor.get.call(this); },
                set: function (value) {
                    property.descriptor.set.call(this, value);
                    if (recording && this === context) add(['=', property.name, recorded(value)]);
                }
            });
        });

        return {
            status: function () {
                return { drawCount: drawCount, quietTime: Date.now() - lastCommandTime };
            },
            // Puts the context back as it was. Returns the recording, or `null` if what the page drew can't be recorded or it didn't
            // draw.
            stop: function () {
                recording = false;
                methods.forEach(function (method) { delete context[method.name]; });
                properties.forEach(function (property) { delete context[property.name]; });
                if (failure || !drawCount) return null;
                var json = JSON.stringify({ width: width, height: height, objects: objectCalls, commands: commands });
                return json.length <= options.maxLength ? json : null;
            }
        };
    }

    document.addEventListener(options.event, function (event) {
        var canvas = event.composedPath()[0];
        if (!canvas || typeof canvas.getAttribute !== 'function') return;
        event.stopImmediatePropagation();
        var action = canvas.getAttribute(options.action);
        var answer = null;
        try {
            var recorder = recorders.get(canvas);
            if (action === 'start') {
                if (recorder) recorder.stop();
                recorder = start(canvas);
                if (recorder) recorders.set(canvas, recorder);
                answer = recorder ? { started: true } : { started: false, reason: 'no 2d context' };
            }
            else if (action === 'status' && recorder) {
                answer = recorder.status();
            }
            else if (action === 'stop' && recorder) {
                recorders.delete(canvas);
                var json = recorder.stop();
                if (json) canvas.setAttribute(options.data, json);
                answer = { recorded: !!json };
            }
        }
        catch (e) {
            answer = { started: false, reason: 'error: ' + e };
        }
        canvas.setAttribute(options.result, JSON.stringify(answer));
    }, true);
    root.setAttribute(options.ready, 'ready');
}

// Whether the recorder runs in the page's world (see `pageRecorder`). The page may refuse scripts that it didn't list in its
// content security policy: the script gets the nonce of the page's own scripts, if they have one.
var pageRecorderState = null;
function installPageRecorder() {
    if (pageRecorderState !== null) return pageRecorderState;
    var root = document.documentElement;
    root.removeAttribute(SNAPSHOT_RECORDER_READY_ATTRIBUTE);
    var options = {
        event: SNAPSHOT_RECORDER_EVENT,
        ready: SNAPSHOT_RECORDER_READY_ATTRIBUTE,
        action: SNAPSHOT_RECORDER_ACTION_ATTRIBUTE,
        result: SNAPSHOT_RECORDER_RESULT_ATTRIBUTE,
        data: SNAPSHOT_RECORDER_DATA_ATTRIBUTE,
        maxCommands: SNAPSHOT_RECORD_MAX_COMMANDS,
        maxLength: SNAPSHOT_RECORD_MAX_LENGTH
    };
    try {
        var script = document.createElement('script');
        var nonced = document.querySelector('script[nonce]');
        var nonce = nonced && (nonced.nonce || nonced.getAttribute('nonce'));
        if (nonce) script.nonce = nonce;
        script.textContent = '(' + pageRecorder.toString() + ')(' + JSON.stringify(options) + ');';
        (document.head || root).appendChild(script);
        script.remove();
    }
    catch (e) {}
    pageRecorderState = root.getAttribute(SNAPSHOT_RECORDER_READY_ATTRIBUTE) === 'ready';
    root.removeAttribute(SNAPSHOT_RECORDER_READY_ATTRIBUTE);
    return pageRecorderState;
}

// Sends `action` to the page's recorder for `canvas` (see `pageRecorder`). Returns its answer, or `null` if there wasn't one.
function tellPageRecorder(canvas, action) {
    canvas.setAttribute(SNAPSHOT_RECORDER_ACTION_ATTRIBUTE, action);
    canvas.removeAttribute(SNAPSHOT_RECORDER_RESULT_ATTRIBUTE);
    canvas.dispatchEvent(new Event(SNAPSHOT_RECORDER_EVENT, { composed: true }));
    var answer = canvas.getAttribute(SNAPSHOT_RECORDER_RESULT_ATTRIBUTE);
    canvas.removeAttribute(SNAPSHOT_RECORDER_ACTION_ATTRIBUTE);
    canvas.removeAttribute(SNAPSHOT_RECORDER_RESULT_ATTRIBUTE);
    try {
        return answer ? JSON.parse(answer) : null;
    }
    catch (e) {
        return null;
    }
}

// Starts recording what the page draws into `canvas`, a 2D canvas that can't be read because it shows another site's images (see
// `pageRecorder`). Returns `{ failure }` if it can't, or an object with `status()`, which returns `{ drawCount, quietTime }`, and
// `stop()`, which returns the JSON for `SNAPSHOT_CANVAS_REPLAY_ATTRIBUTE`, or `null` if what the page drew can't be recorded.
function recordDrawing(canvas) {
    if (!installPageRecorder()) return { failure: 'the page didn\'t run the recorder' };
    var answer = tellPageRecorder(canvas, 'start');
    if (!answer || !answer.started) return { failure: answer ? answer.reason : 'no answer from the recorder' };
    return {
        status: function () {
            return tellPageRecorder(canvas, 'status') || { drawCount: 0, quietTime: 0 };
        },
        stop: function () {
            tellPageRecorder(canvas, 'stop');
            var recording = canvas.getAttribute(SNAPSHOT_RECORDER_DATA_ATTRIBUTE);
            canvas.removeAttribute(SNAPSHOT_RECORDER_DATA_ATTRIBUTE);
            return recording;
        }
    };
}

// Scrolls `element` into the middle of the window, vertically.
function scrollIntoMiddle(element) {
    var rect = element.getBoundingClientRect();
    window.scrollTo({
        left: window.scrollX,
        top: Math.max(0, window.scrollY + rect.top - Math.max(0, (window.innerHeight - rect.height) / 2)),
        behavior: 'instant'
    });
}

// Gets what the page shows in large canvases that a copy of the page can't show: canvases that are empty now, and canvases that can't
// be read because they show another site's images. Pages draw some canvases only while they're on the screen (interactive graphics
// often do), and WebGL canvases are cleared once what the page drew is shown, unless the page asks to keep it. Empty canvases are
// read as soon as the page draws them; how the page draws canvases that can't be read is recorded (see `recordDrawing`).
//
// Safari waits only about two seconds for this script's result, so this has `SNAPSHOT_DRAW_TIMEOUT` in all. First the page is asked
// to draw all the canvases again at once (`askToRedraw`); then each canvas that's still missing is scrolled into view and asked again,
// while there's time. The page's scroll position is restored afterwards.
//
// Resolves with a map from canvases to the data URLs of their pictures, and one from canvases to their recordings (the JSON for
// `SNAPSHOT_CANVAS_REPLAY_ATTRIBUTE`).
function drawBlankCanvases() {
    var pictures = new Map();
    var recordings = new Map();
    var canvases = allCanvases(document);
    var large = canvases.filter(function (canvas) {
        var rect = canvas.getBoundingClientRect();
        return rect.width >= SNAPSHOT_DRAW_MIN_SIZE && rect.height >= SNAPSHOT_DRAW_MIN_SIZE;
    });
    var blank = large.filter(function (canvas) {
        var url = readCanvas(canvas);
        return url !== null && isBlankPicture(canvas, url);
    }).slice(0, SNAPSHOT_DRAW_MAX_CANVASES);
    var locked = large.filter(isLockedCanvas).slice(0, SNAPSHOT_DRAW_MAX_CANVASES);
    if (!blank.length && !locked.length) {
        return Promise.resolve({ pictures: pictures, recordings: recordings });
    }
    var deadline = Date.now() + SNAPSHOT_DRAW_TIMEOUT;
    var scrollX = window.scrollX;
    var scrollY = window.scrollY;

    var recorders = new Map();
    locked.forEach(function (canvas) {
        var recorder = recordDrawing(canvas);
        if (!recorder.failure) {
            recorders.set(canvas, recorder);
        }
    });
    var missing = blank.concat(Array.from(recorders.keys()));

    // Reads the empty canvases the page has drawn since, and drops them and the canvases it has finished drawing (it hasn't drawn into
    // them for a while) from `missing`.
    function check() {
        missing = missing.filter(function (canvas) {
            if (!canvas.isConnected) return false;
            var recorder = recorders.get(canvas);
            if (recorder) {
                var status = recorder.status();
                return !(status.drawCount > 0 && status.quietTime > SNAPSHOT_RECORD_QUIET_TIME);
            }
            var url = readCanvas(canvas);
            if (url && !isBlankPicture(canvas, url)) {
                pictures.set(canvas, url);
                return false;
            }
            return true;
        });
    }

    // Waits for frames until `canvases` aren't missing anymore, or until `until`.
    function waitFor(canvases, until) {
        return afterNextFrame().then(function () {
            check();
            var left = canvases.filter(function (canvas) { return missing.indexOf(canvas) >= 0; });
            if (!left.length || Date.now() > Math.min(until, deadline)) return;
            return waitFor(canvases, until);
        });
    }

    // Scrolls a canvas that's still missing into view, and asks the page to draw it again if it doesn't.
    function drawOnScreen(canvas) {
        if (missing.indexOf(canvas) < 0 || Date.now() > deadline) return Promise.resolve();
        scrollIntoMiddle(canvas);
        var until = Date.now() + SNAPSHOT_DRAW_CANVAS_TIMEOUT;
        return waitFor([canvas], Date.now() + SNAPSHOT_REDRAW_DELAY).then(function () {
            if (missing.indexOf(canvas) < 0 || Date.now() > deadline) return;
            return askToRedraw([canvas], canvases, check).then(function () { return waitFor([canvas], until); });
        });
    }

    var drawing = afterNextFrame()
        .then(function () {
            check();
            return askToRedraw(missing, canvases, check);
        })
        .then(function () {
            return waitFor(missing.slice(), Date.now() + SNAPSHOT_REDRAW_DELAY);
        })
        .then(function () {
            return missing.slice().reduce(function (previous, canvas) {
                return previous.then(function () { return drawOnScreen(canvas); });
            }, Promise.resolve());
        });
    return drawing.catch(function () {}).then(function () {
        recorders.forEach(function (recorder, canvas) {
            var recording = recorder.stop();
            if (recording) {
                recordings.set(canvas, recording);
            }
        });
        window.scrollTo({ left: scrollX, top: scrollY, behavior: 'instant' });
        return { pictures: pictures, recordings: recordings };
    });
}

// Returns the size of the page's layout viewport in CSS pixels, so that the snapshot can be laid out at the same size: SingleFile
// removes elements that are hidden, and media queries decide which ones are. The layout viewport doesn't change with pinch zoom,
// unlike `window.innerWidth`.
function viewportForSnapshot() {
    var element = document.compatMode === 'BackCompat' ? document.body : document.documentElement;
    if (!element) return null;
    return { "width": element.clientWidth, "height": element.clientHeight };
}

ExtensionScriptClass.prototype = {
    run: function(arguments) {
        var cookies = "";
        try {
            cookies = document.cookie;
        } catch (e) {}

        if (!document) {
            arguments.completionFunction({"hasDocument": false,
                                          "cookies": cookies,
                                          "userAgent": window.navigator.userAgent});
            return;
        }
        if (!document.documentElement) {
            arguments.completionFunction({"hasDocument": true,
                                          "title": document.title,
                                          "url": document.URL,
                                          "contentType": document.contentType,
                                          "cookies": cookies,
                                          "userAgent": window.navigator.userAgent,
                                          "referrer": document.referrer});
            return;
        }

        // The page is read once canvases it hasn't drawn yet are drawn. The completion function is called exactly once.
        var completion = arguments.completionFunction;
        var completed = false;
        function complete(drawn) {
            if (completed) return;
            completed = true;
            completion(pageData(cookies, drawn));
        }
        var drawing;
        try {
            drawing = drawBlankCanvases();
        }
        catch (e) {
            drawing = Promise.resolve(null);
        }
        drawing.then(complete, function () { complete(null); });
        // In case the page stops the drawing from finishing: Safari doesn't wait long for the result.
        setTimeout(function () { complete(null); }, SNAPSHOT_DRAW_TIMEOUT + 300);
    }
};

// Returns what the share extension needs from the page.
function pageData(cookies, drawn) {
    let allFrames = document.querySelectorAll('iframe, frame');
    var frames = [];

    for (var idx = 0; idx < allFrames.length; idx++) {
        let frame = allFrames[idx];
        let url = new URL(frame.src, document.location.href);

        // Don't bother trying if domain is different
        if (url.host != document.location.host) {
            frames.push("");
            continue;
        }

        // This might fail for other reasons ('sandbox' attribute?)
        try {
            frames.push(frame.contentWindow.document.documentElement.innerHTML);
        }
        catch (e) {
            frames.push("");
        }
    }

    var snapshotHtml = null;
    try {
        snapshotHtml = serializeForSnapshot(drawn);
    }
    catch (e) {}

    var snapshotViewport = null;
    try {
        snapshotViewport = viewportForSnapshot();
    }
    catch (e) {}

    return {"hasDocument": true,
            "snapshotHtml": snapshotHtml,
            "snapshotViewport": snapshotViewport,
            "title": document.title,
            "url": document.URL,
            "contentType": document.contentType,
            "html": document.documentElement.innerHTML,
            "cookies": cookies,
            "frames": frames,
            "userAgent": window.navigator.userAgent,
            "referrer": document.referrer};
}

// The JavaScript file must contain a global object named "ExtensionPreprocessingJS".
var ExtensionPreprocessingJS = new ExtensionScriptClass;
