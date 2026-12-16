// @description Hides replies to messages from blocked and ignored users
// @version 1.0.0
// @author tim
// @permissions gateway discord

// Pairs with no-blocked-messages, which hides what blocked and ignored users write themselves.
// This plugin hides what anyone else wrote in reply to them.

const BLOCKED = 2;
const MESSAGES = /^\/channels\/[^/]+\/messages(\?.*)?$/;

/** Ids of the users the signed-in account blocked or ignored. */
const hidden = new Set();
/** The signed-in user's id, or null until it is known. */
let me = null;
/** What events changed in `hidden` while each running reload was reading, which it must keep. */
const reloads = [];

const idOf = (value) => (value === undefined || value === null ? null : String(value));

/**
 * Whether `message` replies to a message by someone in `hiddenIds`, and was written by anyone but
 * `account`. Discord sends `referenced_message` only with replies, and sends null or leaves it
 * out when it could not fetch the original, so that reply shows. Until `account` is known
 * nothing is hidden, so the signed-in user's own replies cannot vanish.
 */
function hidesReply(message, hiddenIds, account) {
  const repliedTo = idOf(message?.referenced_message?.author?.id);
  if (repliedTo === null || account === null || !hiddenIds.has(repliedTo)) return false;
  return idOf(message.author?.id) !== account;
}

const relationshipId = (rel) => idOf(rel?.id ?? rel?.user?.id ?? rel?.user_id);
const isHidden = (rel) => rel.type === BLOCKED || rel.user_ignored === true;

function setHidden(id, hide) {
  if (hide) hidden.add(id);
  else hidden.delete(id);
  for (const changes of reloads) changes.push([id, hide]);
}

function applyRelationship(rel) {
  const id = relationshipId(rel);
  if (id !== null) setHidden(id, isHidden(rel));
}

async function storedRelationships() {
  try {
    const rows = await phoenix.stores.sql("SELECT CAST(v AS TEXT) AS v FROM relationships");
    return rows.map((row) => JSON.parse(row.v));
  } catch (err) {
    phoenix.log.warn(`reading Phoenix's relationships: ${err}`);
    return [];
  }
}

/**
 * Replaces the hidden users with the relationships `fetch` returns plus the ones Phoenix stores
 * that it lacks, since ignoring someone who is not a friend leaves an entry in the store that
 * the API's list leaves out. A change an event made meanwhile stays.
 */
async function reload(fetch) {
  const changes = [];
  reloads.push(changes);
  try {
    const known = new Map();
    for (const rel of await storedRelationships()) known.set(relationshipId(rel), rel);
    for (const rel of await fetch()) known.set(relationshipId(rel), rel);
    const next = new Set();
    for (const [id, rel] of known) if (id !== null && isHidden(rel)) next.add(id);
    for (const [id, hide] of changes) {
      if (hide) next.add(id);
      else next.delete(id);
    }
    hidden.clear();
    for (const id of next) hidden.add(id);
  } finally {
    reloads.splice(reloads.indexOf(changes), 1);
  }
}

async function fetchRelationships() {
  try {
    const response = await phoenix.discord.get("/users/@me/relationships");
    const list = response.ok ? response.json() : null;
    return Array.isArray(list) ? list : [];
  } catch (err) {
    // Rejects until the client has made a request of its own.
    phoenix.log.info(`fetching relationships: ${err}`);
    return [];
  }
}

async function loadMe() {
  try {
    const rows = await phoenix.stores.sql(
      "SELECT json_extract(CAST(v AS TEXT), '$.id') AS id FROM meta WHERE k = 'me'",
    );
    if (rows.length > 0) me = idOf(rows[0].id);
  } catch (err) {
    phoenix.log.warn(`reading the signed-in user: ${err}`);
  }
}

for (const event of ["messageCreate", "messageUpdate"]) {
  phoenix.hook(phoenix.gateway[event], {
    before: (message) => (hidesReply(message, hidden, me) ? false : undefined),
  });
}

const relationshipEvents = [
  ["relationshipAdd", applyRelationship],
  ["relationshipUpdate", applyRelationship],
  ["relationshipRemove", (rel) => setHidden(relationshipId(rel), false)],
];
for (const [event, handler] of relationshipEvents) {
  if (phoenix.gateway[event]) phoenix.on(phoenix.gateway[event], handler);
}

if (phoenix.gateway.ready) {
  phoenix.on(phoenix.gateway.ready, (ready) => {
    me = idOf(ready?.user?.id) ?? me;
  });
}

phoenix.onAccountSwitch((userId) => {
  me = idOf(userId);
  hidden.clear();
  reload(fetchRelationships);
});

phoenix.discord.onResponse({ method: "GET", pathSuffix: "/messages" }, (res) => {
  if (!MESSAGES.test(res.path) || res.status < 200 || res.status >= 300) return;
  const list = res.json();
  if (!Array.isArray(list)) return;
  const kept = list.filter((message) => !hidesReply(message, hidden, me));
  if (kept.length < list.length) return { body: kept };
});

phoenix.discord.onResponse({ method: "GET", pathSuffix: "/users/@me/relationships" }, async (res) => {
  const list = res.status >= 200 && res.status < 300 ? res.json() : null;
  if (Array.isArray(list)) await reload(() => list);
});

loadMe();
reload(fetchRelationships);
