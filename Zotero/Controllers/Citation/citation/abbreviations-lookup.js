/* global CSL, zoteroAbbreviations */

// Journal abbreviations for citeproc-js, ported from desktop Zotero's `Zotero.Cite.getAbbreviation`
// (chrome/content/zotero/xpcom/cite.js). The data (`zoteroAbbreviations`) is in abbreviations.js, which is
// loaded on demand by `loadAbbreviationsIfNeeded()` because it is large and most styles never use it.

let abbreviationsPromise = null;
let abbreviationCategories = null;

// Styles call getAbbreviation only for short titles; desktop's list covers container titles.
function styleUsesShortContainerTitles(styleXml) {
	return /container-title-short|variable="container-title"[^>]*form="short"|form="short"[^>]*variable="container-title"/.test(styleXml);
}

// Resolves to true if the abbreviation data is available.
function loadAbbreviationsIfNeeded(styleXml) {
	if (!styleUsesShortContainerTitles(styleXml)) {
		return Promise.resolve(false);
	}
	if (!abbreviationsPromise) {
		abbreviationsPromise = new Promise((resolve) => {
			const script = document.createElement('script');
			script.src = 'abbreviations.js';
			script.onload = () => resolve(typeof zoteroAbbreviations === 'object');
			script.onerror = () => {
				log('abbreviations.js failed to load');
				resolve(false);
			};
			document.head.appendChild(script);
		});
	}
	return abbreviationsPromise;
}

function normalizeAbbreviationKey(key) {
	// Strip periods, normalize spacing, and convert to lowercase
	return key.toString()
		.replace(/(?:\b|^)(?:and|et|y|und|l[ae]|the|[ld]')(?:\b|$)|[\x21-\x2C.\/\x3A-\x40\x5B-\x60\\\x7B-\x7E]/ig, "")
		.replace(/\s+/g, " ")
		.trim();
}

function lookupAbbreviationKey(key) {
	return key.toLowerCase().replace(/\s*\./g, ".");
}

function getAbbreviation(listname, obj, jurisdiction, category, key) { //eslint-disable-line no-unused-vars
	if (typeof zoteroAbbreviations !== 'object') return;
	const abbreviations = zoteroAbbreviations;

	if (!abbreviationCategories) {
		abbreviationCategories = {};
		for (const jur in abbreviations) {
			for (const cat in abbreviations[jur]) {
				abbreviationCategories[cat] = true;
			}
		}
	}

	// Short circuit if we know we don't handle this kind of abbreviation
	if (!abbreviationCategories[category] && !abbreviationCategories[category + "-word"]) return;

	const normalizedKey = normalizeAbbreviationKey(key);
	const lcNormalizedKey = lookupAbbreviationKey(normalizedKey);
	let abbreviation;
	if (!normalizedKey) return;

	const jurisdictions = ["default"];
	if (jurisdiction !== "default" && abbreviations[jurisdiction]) {
		jurisdictions.unshift(jurisdiction);
	}

	// Look for full abbreviation
	let jur, cat;
	for (let i = 0; i < jurisdictions.length && !abbreviation; i++) {
		if ((jur = abbreviations[jurisdictions[i]]) && (cat = jur[category])) {
			abbreviation = cat[lcNormalizedKey];
		}
	}

	if (!abbreviation) {
		// Abbreviate words individually
		const words = normalizedKey.split(/([ \-])/);

		if (words.length > 1) {
			const lcWords = [];
			for (let j = 0; j < words.length; j += 2) {
				lcWords[j] = lookupAbbreviationKey(words[j]);
			}
			for (let j = 0; j < words.length; j += 2) {
				const word = words[j];
				const lcWord = lcWords[j];
				let newWord;
				let exactMatch = false;

				for (let i = 0; i < jurisdictions.length && newWord === undefined; i++) {
					if (!(jur = abbreviations[jurisdictions[i]])) continue;
					if (!(cat = jur[category + "-word"])) continue;

					if (cat.hasOwnProperty(lcWord)) {
						// Complete match
						newWord = cat[lcWord];
						exactMatch = true;
					}
					else if (lcWord.charAt(lcWord.length - 1) == 's' && cat.hasOwnProperty(lcWord.substr(0, lcWord.length - 1))
							// Only remove short plural stop words (e.g., das, dos), not "less" or "others"
							&& (cat[lcWord.substr(0, lcWord.length - 1)] || lcWord.length <= 3)) {
						// Try dropping 's'
						newWord = cat[lcWord.substr(0, lcWord.length - 1)];
						exactMatch = true;
					}
					else {
						if (j < words.length - 2) {
							// Two-word match
							newWord = cat[lcWord + words[j + 1] + lcWords[j + 2]];
							if (newWord !== undefined) {
								words.splice(j + 1, 2);
								lcWords.splice(j + 1, 2);
								exactMatch = true;
							}
						}

						if (newWord === undefined) {
							// Partial match
							for (let k = lcWord.length; k > 0 && newWord === undefined; k--) {
								newWord = cat[lcWord.substr(0, k) + "-"];
							}
						}
					}
				}

				// Don't substitute with a longer word
				if (newWord && !exactMatch && word.length - newWord.length < 1) {
					newWord = word;
				}

				// Fall back to full word
				if (newWord === undefined) newWord = word;

				// Keep capital letters after the first word (e.g., Part A)
				if (!newWord && j > 0 && word.length == 1 && word != lcWord) newWord = word;

				// Don't discard last word (e.g. Climate of the Past => Clim. Past)
				if (!newWord && j == words.length - 1) newWord = word;

				words[j] = newWord.substr(0, 1).toUpperCase() + newWord.substr(1);
			}
			abbreviation = words.join("").replace(/\s+/g, " ").trim();
		}
		else {
			abbreviation = key;
		}
	}

	if (!abbreviation) abbreviation = key; // this should never happen, but just in case

	// Add to jurisdiction object
	if (!obj[jurisdiction]) {
		obj[jurisdiction] = new CSL.AbbreviationSegments();
	}
	obj[jurisdiction][category][key] = abbreviation;
}
