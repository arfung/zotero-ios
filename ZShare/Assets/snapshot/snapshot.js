/*
	***** BEGIN LICENSE BLOCK *****

	Copyright © 2026 Corporation for Digital Scholarship
					Vienna, Virginia, USA
					https://www.zotero.org

	This file is part of Zotero.

	Zotero is free software: you can redistribute it and/or modify
	it under the terms of the GNU Affero General Public License as published by
	the Free Software Foundation, either version 3 of the License, or
	(at your option) any later version.

	Zotero is distributed in the hope that it will be useful,
	but WITHOUT ANY WARRANTY; without even the implied warranty of
	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
	GNU Affero General Public License for more details.

	You should have received a copy of the GNU Affero General Public License
	along with Zotero.  If not, see <http://www.gnu.org/licenses/>.

	***** END LICENSE BLOCK *****
*/

// Runs SingleFile on the page loaded in the share extension's snapshot web view.
// Expects single-file-hooks-frames.js, single-file-bootstrap.js and single-file.js to be injected first.

(function () {
	// Same options as desktop Zotero and the Zotero Connector (zotero/zotero chrome/content/zotero/xpcom/singlefile.js),
	// limited to the ones `getPageData` reads.
	const CONFIG = {
		removeHiddenElements: true,
		removeUnusedStyles: true,
		removeUnusedFonts: true,
		removeFrames: true,
		removeImports: true,
		blockScripts: true,
		blockVideos: true,
		blockAudios: true,
		compressHTML: true,
		compressCSS: false,
		loadDeferredImages: true,
		loadDeferredImagesMaxIdleTime: 1500,
		loadDeferredImagesBlockCookies: false,
		loadDeferredImagesBlockStorage: false,
		loadDeferredImagesKeepZoomLevel: false,
		loadDeferredImagesNativeTimeout: true,
		shadowEnabled: true,
		maxResourceSizeEnabled: false,
		maxResourceSize: 10,
		removeAlternativeFonts: true,
		removeAlternativeMedias: true,
		removeAlternativeImages: true,
		groupDuplicateImages: true,
		saveRawPage: false,
		resolveFragmentIdentifierURLs: false,
		saveFavicon: true,
		includeBOM: false,
		includeInfobar: false,
		insertMetaNoIndex: false,
		insertMetaCSP: true,
		passReferrerOnError: false,
		insertSingleFileComment: true,
		blockMixedContent: false
	};

	// iOS differences, set by the native side before capture (see `ZoteroSnapshot.capture`).
	// - The page's own scripts don't run in the snapshot web view, so nothing reacts to SingleFile scrolling to trigger
	//   lazy loading. Skipping it saves `loadDeferredImagesMaxIdleTime`. `loadDeferredImages` below loads those images instead.
	// - Share extensions have a tight memory limit and every resource passes through it, so a per-resource size cap is on.
	const IOS_OVERRIDES = {
		loadDeferredImages: false,
		maxResourceSizeEnabled: true
	};

	// SingleFile can start dozens of requests at once. Each one goes through native code, so limit how many run together.
	const MAX_CONCURRENT_FETCHES = 12;
	let activeFetches = 0;
	const waitingFetches = [];

	async function throttled(task) {
		if (activeFetches >= MAX_CONCURRENT_FETCHES) {
			await new Promise(resolve => waitingFetches.push(resolve));
		}
		activeFetches++;
		try {
			return await task();
		}
		finally {
			activeFetches--;
			const next = waitingFetches.shift();
			if (next) {
				next();
			}
		}
	}

	function base64ToArrayBuffer(base64) {
		const binary = atob(base64);
		const bytes = new Uint8Array(binary.length);
		for (let i = 0; i < binary.length; i++) {
			bytes[i] = binary.charCodeAt(i);
		}
		return bytes.buffer;
	}

	let stats = { requests: 0, failures: 0, bytes: 0 };

	// Resources are fetched by native code with the shared page's cookies, so cross-origin images, styles and fonts
	// aren't blocked by CORS (the Connector falls back to a background-page request for the same reason).
	async function nativeFetch(url, options = {}) {
		stats.requests++;
		let reply;
		try {
			reply = await throttled(() => window.webkit.messageHandlers.singleFileFetchHandler.postMessage({
				url: String(url),
				referrer: options.referrer || null
			}));
		}
		catch (e) {
			stats.failures++;
			throw e;
		}
		const headers = new Map();
		for (const [name, value] of Object.entries(reply.headers || {})) {
			headers.set(name.toLowerCase(), value);
		}
		const buffer = base64ToArrayBuffer(reply.body || "");
		stats.bytes += buffer.byteLength;
		return {
			status: reply.status,
			headers: { get: name => headers.get(String(name).toLowerCase()) ?? null },
			arrayBuffer: async () => buffer
		};
	}

	// Snapshots larger than this have content. Only small pages are checked, so that a large snapshot isn't parsed again.
	const BLANK_CHECK_MAX_LENGTH = 200000;

	// Whether the snapshot shows anything: text, or media. A page that only builds its content with its own scripts (which don't run
	// here), such as a bot check, comes out blank.
	function hasVisibleContent(html) {
		if (html.length > BLANK_CHECK_MAX_LENGTH) {
			return true;
		}
		const body = new DOMParser().parseFromString(html, "text/html").body;
		if (!body) {
			return false;
		}
		// `DOMParser` doesn't attach declarative shadow roots, so their contents (web components) are put in place of their templates.
		let shadowRootTemplates;
		while ((shadowRootTemplates = body.querySelectorAll("template[shadowrootmode]")).length) {
			shadowRootTemplates.forEach(template => template.replaceWith(template.content));
		}
		body.querySelectorAll("style, script, noscript, template").forEach(element => element.remove());
		return body.textContent.trim().length > 0
			|| body.querySelector("img, svg, video, canvas, picture, object, embed, iframe") !== null;
	}

	// Attribute with the picture of a canvas, set by `ExtensionScript.js`.
	const CANVAS_ATTRIBUTE = "data-zotero-snapshot-canvas";
	// SingleFile's value for an image without source.
	const EMPTY_RESOURCE = "data:,";
	// How long to wait for the images that `loadDeferredImages` would have loaded.
	const DEFERRED_IMAGES_TIMEOUT = 5000;

	// Returns the elements of `root` and of the shadow roots in it.
	function allElements(root) {
		const elements = [];
		for (const element of root.querySelectorAll("*")) {
			elements.push(element);
			if (element.shadowRoot) {
				elements.push(...allElements(element.shadowRoot));
			}
		}
		return elements;
	}

	// Draws the pictures that the canvases showed in the browser back into them, so that SingleFile saves them as it does on desktop.
	async function restoreCanvases(elements) {
		const canvases = elements.filter(element => element.localName == "canvas" && element.hasAttribute(CANVAS_ATTRIBUTE));
		await Promise.all(canvases.map(async canvas => {
			const url = canvas.getAttribute(CANVAS_ATTRIBUTE);
			canvas.removeAttribute(CANVAS_ATTRIBUTE);
			try {
				const image = new Image();
				image.src = url;
				await image.decode();
				canvas.getContext("2d").drawImage(image, 0, 0, canvas.width, canvas.height);
			}
			catch (e) {}
		}));
	}

	// Attribute with how the page drew a canvas that the browser wouldn't let be read, set by `ExtensionScript.js` (`recordDrawing`).
	const CANVAS_REPLAY_ATTRIBUTE = "data-zotero-snapshot-canvas-replay";

	// Draws again what the page drew into canvases that the browser wouldn't let be read, because they show other sites' images (maps
	// often do). The images are loaded by the app (`nativeFetch`), so here they don't lock the canvases, and SingleFile can save them.
	async function replayCanvases(elements) {
		const canvases = elements.filter(element => element.localName == "canvas" && element.hasAttribute(CANVAS_REPLAY_ATTRIBUTE));
		await Promise.all(canvases.map(async canvas => {
			const json = canvas.getAttribute(CANVAS_REPLAY_ATTRIBUTE);
			canvas.removeAttribute(CANVAS_REPLAY_ATTRIBUTE);
			try {
				await replayCanvas(canvas, JSON.parse(json));
			}
			catch (e) {}
		}));
	}

	// Loads the image at `url` through the app. Resolves with `null` if it can't be loaded.
	async function loadImage(url) {
		try {
			let source = url;
			let objectURL = null;
			if (!url.startsWith("data:")) {
				const response = await nativeFetch(url);
				if (response.status < 200 || response.status >= 300) {
					return null;
				}
				const blob = new Blob([await response.arrayBuffer()], { type: response.headers.get("content-type") || "" });
				source = objectURL = URL.createObjectURL(blob);
			}
			const image = new Image();
			image.src = source;
			await image.decode();
			if (objectURL) {
				// The decoded image stays usable.
				setTimeout(() => URL.revokeObjectURL(objectURL), 60000);
			}
			return image;
		}
		catch (e) {
			return null;
		}
	}

	async function replayCanvas(canvas, recording) {
		const urls = new Set();
		JSON.stringify(recording, (key, value) => {
			if (key == "image" && typeof value == "string") {
				urls.add(value);
			}
			return value;
		});
		const images = new Map();
		await Promise.all([...urls].map(async url => images.set(url, await loadImage(url))));
		const objects = [];
		const value = recorded => {
			if (recorded && typeof recorded == "object" && !Array.isArray(recorded)) {
				if ("image" in recorded) return images.get(recorded.image);
				if ("object" in recorded) return objects[recorded.object];
				if ("matrix" in recorded) return new DOMMatrix(recorded.matrix);
			}
			return recorded;
		};
		canvas.width = recording.width;
		canvas.height = recording.height;
		const context = canvas.getContext("2d");
		for (const [name, ...args] of recording.objects) {
			try {
				if (name == "addColorStop") {
					objects[args[0]]?.addColorStop(args[1], args[2]);
				}
				else {
					objects.push(context[name](...args.map(value)));
				}
			}
			catch (e) {
				objects.push(null);
			}
		}
		for (const [name, ...args] of recording.commands) {
			try {
				if (name == "=") {
					const property = value(args[1]);
					if (property !== null && property !== undefined) {
						context[args[0]] = property;
					}
				}
				else if (typeof context[name] == "function") {
					context[name](...args.map(value));
				}
			}
			catch (e) {}
		}
	}

	// Does what SingleFile's `loadDeferredImages` achieves on desktop, without the page's scripts or scrolling (both need the page's own
	// scripts, which don't run here):
	// - Images that a script would load from `data-src`/`data-srcset` get them as their source. Like SingleFile, when they have no source;
	//   also when it's a `data:` placeholder, which the script would have replaced.
	// - Images with `loading="lazy"` that are outside the viewport are loaded.
	// Then it waits for them, since SingleFile treats an image that isn't loaded and has no size of its own as hidden, and removes it.
	async function loadDeferredImages(elements) {
		const pending = [];
		for (const image of elements) {
			if (image.localName != "img") {
				continue;
			}
			const src = image.getAttribute("src");
			const isPlaceholder = !src || src == EMPTY_RESOURCE || src.startsWith("data:");
			let changed = false;
			if (isPlaceholder && image.getAttribute("data-src")) {
				image.setAttribute("src", image.getAttribute("data-src"));
				image.removeAttribute("data-src");
				changed = true;
			}
			if (!image.getAttribute("srcset") && image.getAttribute("data-srcset")) {
				image.setAttribute("srcset", image.getAttribute("data-srcset"));
				image.removeAttribute("data-srcset");
				changed = true;
			}
			const isLazy = image.getAttribute("loading") == "lazy";
			if (isLazy && !image.complete) {
				image.setAttribute("loading", "eager");
				changed = true;
			}
			if (changed) {
				pending.push({ image, isLazy });
			}
		}
		if (!pending.length) {
			return;
		}
		const loads = pending.map(({ image }) => image.complete ? null : new Promise(resolve => {
			image.addEventListener("load", resolve, { once: true });
			image.addEventListener("error", resolve, { once: true });
		})).filter(Boolean);
		await Promise.race([Promise.all(loads), new Promise(resolve => setTimeout(resolve, DEFERRED_IMAGES_TIMEOUT))]);
		for (const { image, isLazy } of pending) {
			if (isLazy) {
				image.setAttribute("loading", "lazy");
			}
		}
	}

	// Defines the page's custom elements (web components) as plain elements. In the browser the page's scripts defined them; here they
	// don't run, so the elements would stay undefined, and pages commonly hide undefined ones (`:not(:defined) { display: none }`) until
	// their script loads. SingleFile would then remove them as hidden. Their contents are already there, as declarative shadow roots.
	function defineCustomElements(elements) {
		for (const element of elements) {
			const name = element.localName;
			if (!name.includes("-") || customElements.get(name)) {
				continue;
			}
			try {
				customElements.define(name, class extends HTMLElement {});
			}
			catch (e) {}
		}
	}

	// A fixed element with more than this share of the page's text is the page itself (some sites fix it in place while a dialog
	// is open), not an overlay.
	const OVERLAY_MAX_TEXT_SHARE = 0.5;
	// Words in the id, class or test id of an element that mark it as a place for an ad.
	const AD_MARKERS = new Set(["ad", "ads", "advert", "adverts", "advertisement", "advertising", "adslot", "adunit", "adcontainer",
		"adsbygoogle", "dfp", "gpt", "sponsored"]);
	const AD_ID_PREFIX = /^(google_ads|div-gpt-ad)/i;
	// The text an empty ad place still shows.
	const AD_LABEL = /^(skip\s+)?(advertisement|advertising|ad|sponsored)$/i;

	// A site's header: a bar fixed at the top of the screen, at most this high (in CSS pixels, and as a share of the screen) and at
	// least this wide (as a share of the screen), that shows the site's logo or links to its home page.
	const HEADER_MAX_HEIGHT = 200;
	const HEADER_MAX_HEIGHT_SHARE = 0.3;
	const HEADER_MIN_WIDTH_SHARE = 0.6;
	const LOGO_SELECTOR = '[class*="logo" i], [id*="logo" i], [data-testid*="logo" i], img[alt*="logo" i], [aria-label*="homepage" i], [aria-label*="home page" i]';

	function isSiteHeader(element) {
		const rect = element.getBoundingClientRect();
		if (rect.top > 10 || !rect.height || rect.height > Math.min(HEADER_MAX_HEIGHT, innerHeight * HEADER_MAX_HEIGHT_SHARE)
			|| rect.width < innerWidth * HEADER_MIN_WIDTH_SHARE) {
			return false;
		}
		if (element.querySelector(LOGO_SELECTOR)) {
			return true;
		}
		return Array.from(element.querySelectorAll("a[href]")).some(link => {
			try {
				const url = new URL(link.getAttribute("href"), document.baseURI);
				return (url.pathname == "/" || url.pathname == "") && url.hostname.split(".").slice(-2).join(".") == location.hostname.split(".").slice(-2).join(".");
			}
			catch (e) {
				return false;
			}
		});
	}

	// Puts a site's header at the top of the page, where it was when the page was at its top, so that the snapshot shows which site
	// it's from. If that isn't where it ends up (an element around it is positioned), it's put where it is in the page instead.
	function pinToTop(element) {
		element.style.setProperty("position", "absolute", "important");
		if (Math.abs(element.getBoundingClientRect().top + scrollY) > 10) {
			element.style.setProperty("position", "static", "important");
		}
	}

	// A box that scrolls at least this share of the text of a fixed element that holds the page is where the page's text scrolled.
	const SCROLLER_MIN_TEXT_SHARE = 0.5;

	// Returns the element that holds `element`, across shadow roots.
	function parentOf(element) {
		return element.parentElement || element.getRootNode().host || null;
	}

	// Lets the text of `page`, a fixed element that holds the page and that is put back in place, flow down the page. Such pages often
	// scroll their text in a box inside the fixed element, sized to the screen through it (Substack shows a post this way, over the
	// reader). Put back in place, the fixed element no longer has the screen's height, so that box would be squeezed and show a sliver
	// of the text. The boxes that scroll most of the text, and the boxes around them up to `page`, get the height of what they hold and
	// stop clipping it.
	function unrollScrolling(page) {
		const pageTextLength = (page.innerText || "").length;
		const scrollers = [page].concat(allElements(page)).filter(element => {
			const overflow = getComputedStyle(element).overflowY;
			return (overflow == "auto" || overflow == "scroll") && element.scrollHeight > element.clientHeight + 1
				&& (element.innerText || "").length >= pageTextLength * SCROLLER_MIN_TEXT_SHARE;
		});
		const boxes = new Set();
		for (const scroller of scrollers) {
			for (let box = scroller; box && !boxes.has(box); box = box == page ? null : parentOf(box)) {
				boxes.add(box);
			}
		}
		for (const box of boxes) {
			const style = getComputedStyle(box);
			const parent = parentOf(box);
			const parentStyle = parent && getComputedStyle(parent);
			if (style.overflowY != "visible") {
				box.style.setProperty("overflow-y", "visible", "important");
				// `clip` keeps clipping sideways without making the box scroll (`hidden` would make it scroll again).
				if (style.overflowX != "visible") {
					box.style.setProperty("overflow-x", "clip", "important");
				}
			}
			box.style.setProperty("height", "auto", "important");
			box.style.setProperty("max-height", "none", "important");
			// In a column of a flexbox, a box sized to the screen often grows from no height and may shrink below what it holds.
			if (parentStyle && parentStyle.display.endsWith("flex") && parentStyle.flexDirection.startsWith("column")) {
				box.style.setProperty("flex-basis", "auto", "important");
				box.style.setProperty("flex-shrink", "0", "important");
			}
		}
	}

	function isAdPlace(element) {
		const className = typeof element.className == "string" ? element.className : "";
		const words = [element.id, className, element.getAttribute("data-testid") || ""].join(" ").toLowerCase().split(/[\s_-]+/);
		return words.some(word => AD_MARKERS.has(word)) || AD_ID_PREFIX.test(element.id);
	}

	// Whether an element shows anything besides an ad label. Frames don't count: in an ad place they're the ad, and SingleFile
	// removes frames anyway.
	const MEDIA_SELECTOR = "img, picture, video, svg, canvas, object, embed";

	function hasContent(element) {
		if (element.matches(MEDIA_SELECTOR) || element.querySelector(MEDIA_SELECTOR)) {
			return true;
		}
		return (element.innerText || "").split("\n").some(line => line.trim() && !AD_LABEL.test(line.trim()));
	}

	// Leaves out what covers the page rather than being part of it, like the browser's reader views do:
	// - Fixed elements: banners, pop-ups, cookie notices, sign-in prompts and toolbars that follow scrolling. They were on the screen
	//   when the page was shared, but in the snapshot they float over the text. Two kinds stay: the site's header, with its logo, is
	//   put at the top of the page; a fixed element that holds most of the page's text is the page itself, and is put back in place,
	//   with its text no longer scrolling in a box of its own (see `unrollScrolling`).
	// - Sticky elements stay where they are, but no longer follow scrolling.
	// - The page can scroll again if a dialog stopped it.
	// - Places for ads that are empty (their ads were in frames, which SingleFile removes) or only show their label.
	// Returns how many elements were removed.
	function removeOverlays(elements) {
		const removed = { overlays: 0, adPlaces: 0 };
		const body = document.body;
		if (!body) {
			return removed;
		}
		for (const root of [document.documentElement, body]) {
			const style = getComputedStyle(root);
			if (style.overflowY == "hidden") {
				root.style.setProperty("overflow-y", "visible", "important");
			}
			if (style.position == "fixed") {
				root.style.setProperty("position", "static", "important");
			}
		}
		const pageTextLength = (body.innerText || "").length;
		for (const element of elements) {
			if (!element.isConnected || element == body || !body.contains(element) && !element.getRootNode().host) {
				continue;
			}
			const position = getComputedStyle(element).position;
			if (position == "fixed") {
				if ((element.innerText || "").length > pageTextLength * OVERLAY_MAX_TEXT_SHARE) {
					element.style.setProperty("position", "static", "important");
					unrollScrolling(element);
				}
				else if (isSiteHeader(element)) {
					pinToTop(element);
				}
				else {
					element.remove();
					removed.overlays++;
				}
			}
			else if (position == "sticky") {
				element.style.setProperty("position", "static", "important");
			}
		}
		for (const element of elements) {
			if (!element.isConnected || !isAdPlace(element) || hasContent(element)) {
				continue;
			}
			let place = element;
			while (place.parentElement && place.parentElement != body && !hasContent(place.parentElement)) {
				place = place.parentElement;
			}
			place.remove();
			removed.adPlaces++;
		}
		return removed;
	}

	// How far up from a frame to look for its picture, and how large the picture must be (so that a tracking pixel doesn't count).
	const FRAME_PICTURE_MAX_DEPTH = 3;
	const FRAME_PICTURE_MIN_WIDTH = 100;

	// The picture that a page shows instead of a frame on other screens: an element next to the frame (or next to a box that holds it)
	// that is hidden, has no text, and holds a large image.
	function hiddenPictureOf(element) {
		if (getComputedStyle(element).display != "none" || element.textContent.trim()) {
			return null;
		}
		const image = element.localName == "img" ? element : element.querySelector("img");
		if (!image) {
			return null;
		}
		const width = Math.max(image.naturalWidth, Number(image.getAttribute("width")) || 0);
		const hasSource = image.getAttribute("src") || image.getAttribute("srcset") || image.getAttribute("data-src")
			|| image.closest("picture")?.querySelector("source");
		return width >= FRAME_PICTURE_MIN_WIDTH && hasSource ? image : null;
	}

	// Shows pictures in place of frames. Pages often show a chart or a map in a frame, with a picture of it for small screens that is
	// hidden on larger ones. SingleFile removes frames, which would leave an empty space, so where a frame on the page has such a
	// picture, the picture is shown and the frame's box is hidden (and so removed by SingleFile).
	function showFramePictures(elements) {
		for (const frame of elements) {
			if (frame.localName != "iframe" && frame.localName != "frame" || !frame.isConnected || !frame.getClientRects().length) {
				continue;
			}
			let box = frame;
			for (let depth = 0; depth < FRAME_PICTURE_MAX_DEPTH && box.parentElement && box.parentElement != document.body; depth++) {
				const parent = box.parentElement;
				let image = null;
				const picture = Array.from(parent.children).find(child => child != box && (image = hiddenPictureOf(child)));
				if (picture) {
					for (let element = image; element != parent; element = element.parentElement) {
						if (getComputedStyle(element).display == "none") {
							element.style.setProperty("display", "block", "important");
						}
					}
					box.style.setProperty("display", "none", "important");
					break;
				}
				box = parent;
			}
		}
	}

	async function preparePage(config, removesOverlays) {
		const elements = allElements(document);
		defineCustomElements(elements);
		// Showing pictures in place of frames is a nicety: if it fails, the snapshot is taken without them.
		try {
			showFramePictures(elements);
		}
		catch (e) {}
		let removed = { overlays: 0, adPlaces: 0 };
		if (removesOverlays) {
			// Leaving out overlays is a nicety: if it fails, the snapshot is taken with them.
			try {
				removed = removeOverlays(elements);
			}
			catch (e) {}
		}
		const remaining = removesOverlays ? elements.filter(element => element.isConnected) : elements;
		await restoreCanvases(remaining);
		await replayCanvases(remaining);
		if (!config.loadDeferredImages) {
			await loadDeferredImages(remaining);
		}
		return removed;
	}

	window.ZoteroSnapshot = {
		// - parameter removesOverlays: Whether to leave out banners, pop-ups and empty places for ads (see `removeOverlays`).
		capture: async function (useIOSOverrides, removesOverlays) {
			stats = { requests: 0, failures: 0, bytes: 0 };
			const config = Object.assign({}, CONFIG, useIOSOverrides ? IOS_OVERRIDES : {});
			const layoutWidth = document.documentElement.clientWidth;
			const removed = await preparePage(config, removesOverlays);
			const pageData = await singlefile.getPageData(config, { fetch: nativeFetch, frameFetch: nativeFetch });
			return {
				content: pageData.content,
				title: pageData.title || document.title,
				stats,
				layoutWidth,
				removed,
				hasContent: hasVisibleContent(pageData.content)
			};
		}
	};
})();
