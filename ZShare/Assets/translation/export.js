/*
	***** BEGIN LICENSE BLOCK *****
	
	Copyright © 2026 Center for History and New Media
					George Mason University, Fairfax, Virginia, USA
					http://zotero.org
	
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

// Runs export translators the way desktop Zotero does (`Zotero_File_Exporter`, `Zotero.QuickCopy`).
//
// The app sends items as API JSON with their child notes and attachments. The item getter below turns them into the
// objects desktop's `Zotero.Translate.ItemGetter` hands to translators, so a translator writes the same output here as
// on the desktop.

const LINK_MODES = {
	imported_file: 0,
	imported_url: 1,
	linked_file: 2,
	linked_url: 3,
	embedded_image: 4
};

/** Position of each field in desktop's field IDs, by name. */
let FIELD_ORDER = new Map();

function initTranslators(encodedTranslators) {
	const translatorData = JSON.parse(decodeBase64(encodedTranslators));
	if (translatorData) {
		Zotero.debug("Init translators");
		Zotero.Translators.init(translatorData);
	}
}

function initSchemaAndDateFormats(encodedSchema, encodedDateFormats) {
	const schemaData = JSON.parse(decodeBase64(encodedSchema));
	if (schemaData) {
		Zotero.debug("Init schema");
		Zotero.Schema.init(schemaData);
		// Desktop numbers fields in the order they first appear in the schema, each base field after the first field mapped to
		// it, and lists an item's fields in that order.
		FIELD_ORDER = new Map();
		for (const itemType of schemaData.itemTypes || []) {
			for (const field of itemType.fields || []) {
				for (const name of [field.field, field.baseField]) {
					if (name && !FIELD_ORDER.has(name)) {
						FIELD_ORDER.set(name, FIELD_ORDER.size + 1);
					}
				}
			}
		}
	}

	const dateFormats = JSON.parse(decodeBase64(encodedDateFormats));
	if (dateFormats) {
		Zotero.debug("Init date formats");
		Zotero.Date.init(dateFormats);
	}
}

/**
 * Exports items with the given translator and posts `{id, string}` or `{id, error}` to `exportHandler`.
 *
 * @param {String} messageId Identifies the export in the reply.
 * @param {String} encodedPayload Base64 JSON: `{items, collections, libraryID}`. `items` are records from the app (see
 *     `exportRecordToJSON`); `collections` are in desktop's `Zotero.Collection#serialize(true)` format, or null.
 * @param {String} translatorID
 * @param {String} encodedOptions Base64 JSON of display options, or an empty string to use the translator's own.
 */
function exportItems(messageId, encodedPayload, translatorID, encodedOptions) {
	try {
		const payload = JSON.parse(decodeBase64(encodedPayload));
		const options = encodedOptions ? JSON.parse(decodeBase64(encodedOptions)) : null;

		const translation = new Zotero.Translate.Export();
		// `setItems` stores whatever it gets until `_prepareTranslation` passes it to the item getter.
		translation.setItems(payload);
		translation.setTranslator(translatorID);
		if (options) {
			translation.setDisplayOptions(options);
		}
		translation.setHandler("done", function (obj, worked) {
			// A failed export also reports to the error handler; the app takes the first reply.
			if (worked) {
				window.webkit.messageHandlers.exportHandler.postMessage({ id: messageId, string: obj.string || "" });
			}
			else {
				window.webkit.messageHandlers.exportHandler.postMessage({ id: messageId, error: "Export failed" });
			}
		});
		translation.setHandler("error", function (obj, error) {
			window.webkit.messageHandlers.exportHandler.postMessage({ id: messageId, error: String(error && error.message || error) });
		});
		const result = translation.translate();
		if (result && result.catch) {
			result.catch(function (error) {
				window.webkit.messageHandlers.exportHandler.postMessage({ id: messageId, error: String(error && error.message || error) });
			});
		}
	} catch (error) {
		Zotero.logError(error);
		window.webkit.messageHandlers.exportHandler.postMessage({ id: messageId, error: String(error && error.message || error) });
	}
}

/**
 * Builds the object desktop's `Zotero.Item#toJSON()` returns, with properties in the same order, from a record sent by
 * the app. Records carry `key`, `version`, `itemType`, `fields` (name and value pairs), `creators`, `parentItem`,
 * `linkMode`, `contentType`, `charset`, `path`, `filename`, `note`, `tags`, `collections` (top-level items only),
 * `relations`, `inPublications`, `deleted`, `dateAdded` and `dateModified`.
 */
function exportRecordToJSON(record) {
	const json = {};
	json.key = record.key;
	json.version = record.version;
	json.itemType = record.itemType;

	// Desktop lists fields in the order of their IDs.
	const fieldID = (name) => FIELD_ORDER.get(name) || Number.MAX_SAFE_INTEGER;
	const fields = (record.fields || []).filter(([, value]) => value !== "");
	fields.sort((a, b) => fieldID(a[0]) - fieldID(b[0]));
	for (const [name, value] of fields) {
		json[name] = value;
	}

	if (record.itemType !== "note" && record.itemType !== "attachment" && record.itemType !== "annotation") {
		json.creators = (record.creators || []).map((creator) => Object.assign({}, creator));
	}
	else {
		if (record.parentItem) {
			json.parentItem = record.parentItem;
		}
		if (record.itemType === "attachment") {
			json.linkMode = record.linkMode;
			json.contentType = record.contentType || "";
			if (record.linkMode !== "embedded_image") {
				json.charset = record.charset || "";
			}
			if (record.linkMode === "linked_file") {
				json.path = record.path || "";
			}
			else if (record.linkMode !== "linked_url") {
				json.filename = record.filename || "";
			}
		}
		if (record.itemType === "note" || (record.note !== undefined && record.note !== "")) {
			json.note = record.note || "";
		}
	}

	if (record.linkMode !== "embedded_image") {
		json.tags = (record.tags || []).map((tag) => (tag.type ? { tag: tag.tag, type: tag.type } : { tag: tag.tag }));
		if (record.collections) {
			json.collections = record.collections.slice();
		}
		json.relations = Object.assign({}, record.relations || {});
	}

	if (record.inPublications) {
		json.inPublications = true;
	}
	if (record.deleted) {
		json.deleted = true;
	}
	if (record.dateAdded) {
		json.dateAdded = record.dateAdded;
	}
	if (record.dateModified) {
		json.dateModified = record.dateModified;
	}
	return json;
}

/**
 * Converts an ISO 8601 date from the API to the SQL form desktop keeps in its database.
 */
function isoToSQL(value) {
	if (typeof value !== "string" || !Zotero.Date.isISODate(value)) {
		return value;
	}
	return Zotero.Date.isoToSQL(value);
}

/**
 * Mirrors `addCompatibilityMappings` in desktop's `Zotero.Utilities.Internal.itemToExportFormat`, for translators older
 * than 4.0.27.
 */
function addCompatibilityMappings(item, record, libraryID) {
	item.uniqueFields = {};

	item.itemID = record.itemID;
	item.key = record.key;

	delete item.version;
	if (item.versionNumber) {
		item.version = item.uniqueFields.version = item.versionNumber;
		delete item.versionNumber;
	}

	item.dateAdded = isoToSQL(record.dateAdded);
	item.dateModified = isoToSQL(record.dateModified);
	if (item.accessDate) {
		item.accessDate = isoToSQL(item.accessDate);
	}

	for (const field in item) {
		const id = Zotero.ItemFields.getID(field);
		if (!id || !Zotero.ItemFields.isValidForType(id, item.itemType)) {
			continue;
		}
		const baseID = Zotero.ItemFields.getBaseIDFromTypeAndField(item.itemType, field);
		const baseField = baseID ? Zotero.ItemFields.getName(baseID) : false;
		if (!baseField || baseField == field) {
			item.uniqueFields[field] = item[field];
		}
		else {
			item[baseField] = item[field];
			item.uniqueFields[baseField] = item[field];
		}
	}

	item.itemID = record.itemID;
	item.libraryID = libraryID;

	if (item.creators) {
		for (const creator of item.creators) {
			if (creator.name) {
				creator.fieldMode = 1;
				creator.lastName = creator.name;
				delete creator.name;
			}
		}
	}

	if (record.itemType === "note" || record.itemType === "attachment") {
		item.sourceItemKey = item.parentItem;
	}

	if (item.tags) {
		for (const tag of item.tags) {
			if (!tag.type) {
				tag.type = 0;
			}
		}
	}

	item.seeAlso = [];

	if (record.itemType === "attachment") {
		item.linkMode = item.uniqueFields.linkMode = LINK_MODES[record.linkMode];
		item.mimeType = item.uniqueFields.mimeType = item.contentType;
	}

	if (item.note) {
		item.uniqueFields.note = item.note;
	}

	return item;
}

/**
 * Mirrors desktop's `Zotero.Utilities.Internal.itemToExportFormat`.
 */
function itemToExportFormat(record, legacy, libraryID) {
	const item = exportRecordToJSON(record);
	item.uri = record.uri;
	delete item.key;

	if (record.itemType !== "note" && record.itemType !== "attachment") {
		item.attachments = (record.attachments || []).map((child) => {
			const attachment = exportRecordToJSON(child);
			attachment.uri = child.uri;
			return legacy ? addCompatibilityMappings(attachment, child, libraryID) : attachment;
		});
		item.notes = (record.notes || []).map((child) => {
			const note = exportRecordToJSON(child);
			note.uri = child.uri;
			return legacy ? addCompatibilityMappings(note, child, libraryID) : note;
		});
	}

	return legacy ? addCompatibilityMappings(item, record, libraryID) : item;
}

/**
 * Replaces the translation runtime's item getter, which makes up item IDs and keys and has no collections, with one that
 * behaves like desktop's. Attachments have no `localPath`, since their files can't be read from a translator here.
 */
Zotero.Translate.ItemGetter = function () {
	this._itemsLeft = [];
	this._collectionsLeft = null;
	this._libraryID = null;
	this.legacy = false;
	this.numItems = 0;
};

Zotero.Translate.ItemGetter.prototype = {
	get numItemsRemaining() {
		return this._itemsLeft.length;
	},

	setItems: function (payload) {
		this._itemsLeft = (payload.items || []).slice();
		this._collectionsLeft = payload.collections ? payload.collections.slice() : null;
		this._libraryID = payload.libraryID === undefined ? null : payload.libraryID;
		this.numItems = this._itemsLeft.length;
	},

	setCollection: function () {
		throw new Error("Zotero.Translate.ItemGetter.prototype.setCollection: pass collections with setItems");
	},

	setCollections: function () {
		throw new Error("Zotero.Translate.ItemGetter.prototype.setCollections: pass collections with setItems");
	},

	setAll: Zotero.Promise.method(function () {
		throw new Error("Zotero.Translate.ItemGetter.prototype.setAll: pass the library's items with setItems");
	}),

	exportFiles: function () {
		throw new Error("Zotero.Translate.ItemGetter.prototype.exportFiles: not supported");
	},

	_attachmentToArray: function (record) {
		return itemToExportFormat(record, this.legacy, this._libraryID);
	},

	nextItem: function () {
		while (this._itemsLeft.length) {
			const record = this._itemsLeft.shift();
			if (record.itemType === "attachment") {
				return this._attachmentToArray(record);
			}
			const item = itemToExportFormat(record, this.legacy, this._libraryID);
			item.attachments = [];
			if (record.itemType !== "note") {
				for (const attachment of record.attachments || []) {
					item.attachments.push(this._attachmentToArray(attachment));
				}
			}
			return item;
		}
		return false;
	},

	nextCollection: function () {
		if (!this._collectionsLeft || !this._collectionsLeft.length) {
			return false;
		}
		const collection = this._collectionsLeft.shift();
		collection.id = collection.primary.collectionID;
		collection.name = collection.fields.name;
		return collection;
	}
};

function decodeBase64(base64) {
	const text = atob(base64);
	const length = text.length;
	const bytes = new Uint8Array(length);
	for (let i = 0; i < length; i++) {
		bytes[i] = text.charCodeAt(i);
	}
	const decoder = new TextDecoder();
	return decoder.decode(bytes);
}

window.addEventListener('DOMContentLoaded', function() {
	Zotero.Debug.init(1);
});
