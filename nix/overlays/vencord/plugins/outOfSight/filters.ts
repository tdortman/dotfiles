// Pure data filters, free of Discord imports so `bun test` runs them.

export type Hidden = (userId: string) => boolean;

export interface MemberRow {
    type: string;
    userId?: string;
}

export interface MemberGroup {
    index: number;
    count: number;
}

export interface MemberList {
    rows: (MemberRow | undefined)[];
    groups: MemberGroup[];
}

/**
 * Drops hidden members and lowers their group's count. `rows` is sparse (unloaded rows are
 * holes), and every hole has to keep its place relative to its neighbours.
 */
export function filterMemberList<T extends MemberList>(list: T, hidden: Hidden): T {
    const rows: T["rows"] = new Array(list.rows.length);
    const removedAt: number[] = [];

    for (let i = 0; i < list.rows.length; i++) {
        const row = list.rows[i];
        if (row?.type === "MEMBER" && hidden(row.userId!)) removedAt.push(i);
        else if (i in list.rows) rows[i - removedAt.length] = row;
    }
    if (removedAt.length === 0) return list;
    rows.length -= removedAt.length;

    const removedBefore = (index: number) => removedAt.filter(at => at < index).length;
    const groups = list.groups.map(group => {
        // A group spans its header row and then `count` members.
        const before = removedBefore(group.index);
        const inside = removedBefore(group.index + group.count + 1) - before;
        return before === 0 && inside === 0
            ? group
            : { ...group, index: group.index - before, count: group.count - inside };
    });

    return { ...list, rows, groups };
}

export function shallowEqual(a: unknown, b: unknown): boolean {
    if (Object.is(a, b)) return true;
    if (typeof a !== "object" || typeof b !== "object" || a === null || b === null) return false;
    const keys = Object.keys(a);
    return keys.length === Object.keys(b).length
        && keys.every(key => key in b && Object.is(a[key], b[key]));
}

/** Returns `value` itself when nothing is removed, so React sees no change. */
export function filterArray<T>(value: T[], keep: (item: T) => boolean): T[] {
    const next = value.filter(keep);
    return next.length === value.length ? value : next;
}

/** `filterArray` for the values of an object. */
export function filterObject<T>(value: Record<string, T>, keep: (item: T, key: string) => boolean): Record<string, T> {
    const entries = Object.entries(value);
    const next = entries.filter(([key, item]) => keep(item, key));
    return next.length === entries.length ? value : Object.fromEntries(next);
}
