import { definePluginSettings } from "@api/Settings";
import { sleep } from "@utils/misc";
import { Queue } from "@utils/Queue";
import { useForceUpdater } from "@utils/react";
import definePlugin, { OptionType } from "@utils/types";
import { Message } from "@vencord/discord-types";
import { filters, findStoreLazy, waitFor } from "@webpack";
import { ChannelStore, Constants, MessageStore, React, RelationshipStore, RestAPI, useEffect, UserStore } from "@webpack/common";

import { filterArray, filterMemberList, filterObject, shallowEqual } from "./filters";

const REPLY = 19;
const DM = 1;

function toggle(description: string) {
    return { type: OptionType.BOOLEAN, description, default: true } as const;
}

const settings = definePluginSettings({
    includeIgnored: toggle("Treat ignored users like blocked users"),
    messages: toggle("Hide their messages, without the \"blocked messages\" bar"),
    replies: toggle("Hide replies to their messages, and their slash command results"),
    replyChains: toggle("Hide replies to messages that reply to or mention them, however long the chain"),
    unreads: toggle("Don't mark channels unread for messages hidden by the two options above"),
    reactions: toggle("Hide their reactions and subtract them from the counts"),
    mentions: toggle("Remove mentions of them from other people's messages"),
    typing: toggle("Hide their typing indicator"),
    voiceList: toggle("Hide them from voice channels and calls"),
    voiceAudio: {
        ...toggle("Mute them in voice"),
        onChange: () => applyVoiceMutes(),
    },
    memberList: toggle("Hide them from the server member list"),
    directMessages: toggle("Hide your DMs with them"),
    pinsAndInbox: toggle("Hide their messages in pins and the mentions inbox"),
});

function isHidden(userId: string | null | undefined): boolean {
    if (!userId || userId === UserStore.getCurrentUser()?.id) return false;
    return RelationshipStore.isBlocked(userId)
        || (settings.store.includeIgnored && RelationshipStore.isIgnored(userId));
}

const ReferencedMessageStore = findStoreLazy("ReferencedMessageStore");

interface Authored {
    author?: { id: string; };
}

/** The fields shared by stored message records and raw gateway payloads. */
interface AnyMessage extends Authored {
    type: number;
    interaction?: { user?: { id: string; }; };
    interaction_metadata?: { user?: { id: string; }; };
    /** User ids on stored records, user objects in payloads. */
    mentions?: (string | { id: string; })[];
    messageReference?: { channel_id: string; message_id: string; };
    message_reference?: { channel_id: string; message_id: string; };
    referenced_message?: Authored | null;
}

/** The message `message` replies to, if Discord has it loaded. */
function replyTarget(message: AnyMessage): AnyMessage | undefined {
    if (message.type !== REPLY) return;
    const reference = message.messageReference ?? message.message_reference;
    if (!reference) return message.referenced_message as AnyMessage | undefined;

    // The stored message first: unlike a quoted copy, it is sure to have its own reference.
    // discord-types mistypes `interaction`, hence the cast.
    return (MessageStore.getMessage(reference.channel_id, reference.message_id) as unknown as AnyMessage | undefined)
        ?? message.referenced_message
        ?? ReferencedMessageStore.getMessageByReference(reference)?.message;
}

/** Whether a message is by, replies to or mentions a hidden user, directly or up its reply chain. */
function involvesHidden(message: AnyMessage, depth = 0): boolean {
    if (isHidden(message.author?.id)) return true;
    if (isHidden((message.interaction ?? message.interaction_metadata)?.user?.id)) return true;
    if (message.mentions?.some(user => isHidden(typeof user === "string" ? user : user.id))) return true;

    // shortcut: a chain is only followed through loaded messages, fetch the rest if misses show up
    const target = depth < 20 ? replyTarget(message) : undefined;
    return target !== undefined && involvesHidden(target, depth + 1);
}

function hidesMessage(message: AnyMessage): boolean {
    const { messages, replies, replyChains } = settings.store;
    if (messages && isHidden(message.author?.id)) return true;
    if (replies && isHidden((message.interaction ?? message.interaction_metadata)?.user?.id)) return true;
    if (!replies && !replyChains) return false;

    const target = replyTarget(message);
    if (!target) return false;
    return (replies && isHidden(target.author?.id)) || (replyChains && involvesHidden(target));
}

// Store getters are wrapped instead of patched: their names survive Discord's minifier.

const restores: (() => void)[] = [];

/**
 * Filters what `store[method]` returns. An unchanged result is returned as the same object as
 * last time, since React rerenders, possibly forever, on a new one per call.
 */
function wrap(storeName: string, method: string, filter: (value: any) => any) {
    const last = new Map<string, any>();

    // Not findStoreLazy: reading a method off it in the tick it was created in yields another
    // lazy proxy, which resolves to the wrapper itself and recurses.
    waitFor(filters.byStoreName(storeName), store => {
        const original = store[method];
        restores.push(() => { delete store[method]; });
        store[method] = function (this: unknown, ...args: any[]) {
            const value = original.apply(this, args);
            if (value == null) return value;

            const next = filter(value);
            if (next === value) return value;

            const key = args.map(arg => arg?.id ?? arg?.name ?? arg).join();
            const previous = last.get(key);
            if (previous !== undefined && sameResult(previous, next)) return previous;
            last.set(key, next);
            return next;
        };
    }, { isIndirect: true });
}

function sameResult(a: any, b: any): boolean {
    if (a instanceof Map) return shallowEqual(Object.fromEntries(a), Object.fromEntries(b));
    if (a.rows && a.groups) {
        return a.version === b.version && shallowEqual(a.rows, b.rows)
            && a.groups.length === b.groups.length
            && a.groups.every((group: any, i: number) => shallowEqual(group, b.groups[i]));
    }
    // One level deeper for the favorites and default DM lists, and voice states per channel.
    const keys = Object.keys(a);
    return keys.length === Object.keys(b).length
        && keys.every(key => shallowEqual(a[key], b[key]));
}

function isHiddenDM(channelId: string): boolean {
    if (!settings.store.directMessages) return false;
    const channel = ChannelStore.getChannel(channelId);
    return channel?.type === DM && isHidden(channel.recipients?.[0]);
}

function wrapStores() {
    wrap("TypingStore", "getTypingUsers", users =>
        filterObject(users, (_, id) => !settings.store.typing || !isHidden(id)));

    const inVoice = (state: { user?: { id: string; }; }) => !settings.store.voiceList || !isHidden(state.user?.id);
    wrap("SortedVoiceStateStore", "getVoiceStatesForChannel", states => filterArray(states, inVoice));
    wrap("SortedVoiceStateStore", "getVoiceStatesForChannelAlt", states => filterArray(states, inVoice));
    wrap("SortedVoiceStateStore", "getVoiceStates", channels => {
        const next: Record<string, unknown[]> = {};
        let changed = false;
        for (const [id, states] of Object.entries<{ user?: { id: string; }; }[]>(channels)) {
            next[id] = filterArray(states, inVoice);
            changed ||= next[id] !== states;
        }
        return changed ? next : channels;
    });
    for (const method of ["getParticipants", "getFilteredParticipants", "getVideoParticipants", "getStreamParticipants", "getStageSpeakerParticipants"]) {
        wrap("ChannelRTCStore", method, participants => filterArray(participants, inVoice));
    }

    wrap("ChannelMemberStore", "getProps", list =>
        settings.store.memberList ? filterMemberList(list, isHidden) : list);

    wrap("PrivateChannelSortStore", "getPrivateChannelIds", ids =>
        filterArray<string>(ids, id => !isHiddenDM(id)));
    wrap("PrivateChannelSortStore", "getSortedChannels", lists => {
        const next = lists.map((list: { channelId: string; }[]) => filterArray(list, item => !isHiddenDM(item.channelId)));
        return next.some((list: unknown, i: number) => list !== lists[i]) ? next : lists;
    });

    const shown = (message: AnyMessage) =>
        !settings.store.pinsAndInbox || (!isHidden(message.author?.id) && !hidesMessage(message));
    wrap("ChannelPinsStore", "getPins", pins => filterArray<{ message: AnyMessage; }>(pins, pin => shown(pin.message)));
    wrap("RecentMentionsStore", "getMentions", messages => filterArray(messages, shown));
    wrap("RecentMentionsStore", "getSettingsFilteredMentions", messages => filterArray(messages, shown));

    // Who reacted: the tooltip, the reactions modal and WhoReacted's avatars.
    wrap("MessageReactionsStore", "getReactions", (users: Map<string, unknown>) => {
        if (!settings.store.reactions) return users;
        const next = new Map([...users].filter(([id]) => !isHidden(id)));
        return next.size === users.size ? users : next;
    });
}

// Voice audio

const MediaEngineStore = findStoreLazy("MediaEngineStore");
const muted = new Set<string>();

/** Mutes on the live connections only, leaving the saved per-user mute settings alone. */
function applyVoiceMutes(enabled = settings.store.voiceAudio) {
    const hide = new Set(enabled ? [...RelationshipStore.getBlockedOrIgnoredIDs()].filter(isHidden) : []);
    const engine = MediaEngineStore.getMediaEngine();

    for (const id of new Set([...muted, ...hide])) {
        const mute = hide.has(id) || MediaEngineStore.isLocalMute(id);
        engine.eachConnection((connection: { setLocalMute(userId: string, mute: boolean): void; }) => connection.setLocalMute(id, mute));
        if (hide.has(id)) muted.add(id);
        else muted.delete(id);
    }
}

// Discord applies its own per-user settings to a new connection or speaker, so mute after that.
const muteSoon = () => void setTimeout(applyVoiceMutes, 1000);

// Reaction counts

interface Emoji {
    id?: string | null;
    name: string;
}

/** Everyone known to have used a reaction, by message, emoji and reaction type. */
const reactors = new Map<string, { fetched: boolean; users: Set<string>; }>();
const listeners = new Set<() => void>();
const queue = new Queue();

function reactorEntry(messageId: string, emoji: Emoji, type: number) {
    const key = `${messageId}:${emoji.id ?? emoji.name}:${type}`;
    let entry = reactors.get(key);
    if (!entry) reactors.set(key, entry = { fetched: false, users: new Set() });
    return entry;
}

function hiddenReactions(message: Message, emoji: Emoji, type: number): number {
    const entry = reactorEntry(message.id, emoji, type);

    if (!entry.fetched) {
        entry.fetched = true;
        queue.push(() => RestAPI.get({
            url: Constants.Endpoints.REACTIONS(message.channel_id, message.id, emoji.id ? `${emoji.name}:${emoji.id}` : emoji.name),
            // shortcut: first 100 reactors only, paginate if a miss on bigger reactions matters
            query: { limit: 100, type },
            oldFormErrors: true,
        })
            .then(res => {
                for (const user of res.body) entry.users.add(user.id);
                listeners.forEach(update => update());
            })
            .catch(() => { entry.fetched = false; })
            .finally(() => sleep(250)));
    }

    let count = 0;
    for (const id of entry.users) if (isHidden(id)) count++;
    return count;
}

interface ReactionProps {
    message: Message;
    emoji: Emoji;
    type: number;
    count: number;
    burst_count: number;
}

/** Rerenders the caller when a reactor list arrives. */
function useReactors() {
    const forceUpdate = useForceUpdater();
    useEffect(() => {
        listeners.add(forceUpdate);
        return () => void listeners.delete(forceUpdate);
    }, [forceUpdate]);
    return settings.use(["reactions"]).reactions && RelationshipStore.getBlockedOrIgnoredIDs().size > 0;
}

/**
 * Drops reactions only hidden users used. A row left with none renders nothing, not even its
 * "add reaction" button.
 */
function useVisibleReactions(message: Message) {
    if (!useReactors()) return message.reactions;

    return filterArray<any>(message.reactions, ({ emoji, count, burst_count, me_vote }) =>
        me_vote != null
        || (count > 0 && count > hiddenReactions(message, emoji, 0))
        || (burst_count > 0 && burst_count > hiddenReactions(message, emoji, 1)));
}

function memoReaction(memo: typeof React.memo, Reaction: React.FunctionComponent<ReactionProps>) {
    return memo((props: ReactionProps) => {
        const anyHidden = useReactors();
        const { message, emoji, type } = props;
        const key = type === 1 ? "burst_count" : "count";

        const hidden = anyHidden && props[key] > 0 ? hiddenReactions(message, emoji, type) : 0;
        if (hidden === 0) return <Reaction {...props} />;
        if (hidden >= props[key]) return null;
        return <Reaction {...props} {...{ [key]: props[key] - hidden }} />;
    });
}

function onReaction(userId: string, messageId: string, emoji: Emoji, type = 0, added = true) {
    const { users } = reactorEntry(messageId, emoji, type);
    if (added) users.add(userId);
    else users.delete(userId);
}

interface ReactionEvent {
    userId: string;
    messageId: string;
    emoji: Emoji;
    reactionType?: number;
}

export default definePlugin({
    name: "OutOfSight",
    description: "Removes every trace of blocked and ignored users: messages, replies, reactions, mentions, typing, voice, member list, DMs, pins and inbox.",
    authors: [{ name: "tdortman", id: 0n }],
    enabledByDefault: true,
    settings,

    patches: [
        {
            // The builder of the message list.
            find: "pinFirstMessage:",
            replacement: {
                match: /\i\.forEach\((\i)=>\{(?=.{0,60}?\.isFirstMessageInForumPost\(\i\)\)return)/,
                replace: "$&if($self.hidesMessage($1))return;",
            },
        },
        {
            // The row under a message: its reactions and the button to add one.
            find: "visibleReactionsCount:",
            group: true,
            replacement: [
                {
                    match: /hoistReaction:\i\}=\i,(?=\{combinedReactions:)/,
                    replace: "$&vcReactions=$self.useVisibleReactions(arguments[0].message),",
                },
                {
                    match: /\(\i\.reactions,(\i)\),(?=\i=null!=)/,
                    replace: "(vcReactions,$1),",
                },
                {
                    match: /\[(\i,\i),\i\.reactions\]/,
                    replace: "[$1,vcReactions]",
                },
            ],
        },
        {
            find: ",reactionRef:",
            replacement: {
                match: /(\i\.memo)\((?=function\(\i\)\{let \i,\i,\{me:\i,me_burst:\i,)/,
                replace: "$self.memoReaction($1,",
            },
        },
        {
            // The mention parser rather than its renderer, which ValidUser replaces.
            find: 'return{type:"mention",userId:',
            replacement: {
                match: /return\{type:"mention",userId:(\i),(?=.{0,100}?parsedUserId:(\i)\?(\i):null)/,
                replace: 'if($self.hidesMention($1??($2?$3:null)))return{type:"text",content:""};$&',
            },
        },
        {
            find: '"ReadStateStore"',
            replacement: {
                match: /MESSAGE_CREATE:function\((\i)\)\{/,
                replace: "$&if($self.hidesUnread($1.message))return;",
            },
        },
    ],

    memoReaction,
    useVisibleReactions,
    hidesMessage,

    hidesMention(userId: string | null | undefined) {
        return settings.store.mentions && isHidden(userId);
    },

    hidesUnread(message: AnyMessage) {
        return settings.store.unreads && hidesMessage(message);
    },

    flux: {
        CONNECTION_OPEN() {
            reactors.clear();
            muteSoon();
        },
        MESSAGE_REACTION_ADD(e: ReactionEvent) {
            onReaction(e.userId, e.messageId, e.emoji, e.reactionType);
        },
        MESSAGE_REACTION_REMOVE(e: ReactionEvent) {
            onReaction(e.userId, e.messageId, e.emoji, e.reactionType, false);
        },
        MESSAGE_REACTION_ADD_MANY(e: { messageId: string; reactions: { users: string[]; emoji: Emoji; reactionType?: number; }[]; }) {
            for (const { users, emoji, reactionType } of e.reactions) {
                for (const userId of users) onReaction(userId, e.messageId, emoji, reactionType);
            }
        },
        VOICE_STATE_UPDATES: muteSoon,
        RTC_CONNECTION_STATE: muteSoon,
        RELATIONSHIP_ADD: muteSoon,
        RELATIONSHIP_UPDATE: muteSoon,
        RELATIONSHIP_REMOVE: muteSoon,
    },

    start() {
        wrapStores();
    },

    stop() {
        for (const restore of restores.splice(0)) restore();
        applyVoiceMutes(false);
        reactors.clear();
    },
});
