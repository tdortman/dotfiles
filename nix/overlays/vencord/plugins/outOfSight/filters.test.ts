import { expect, test } from "bun:test";

import { filterArray, filterMemberList } from "./filters";

test("member list keeps groups and unloaded rows aligned", () => {
    const rows = new Array(8);
    rows[0] = { type: "GROUP" };
    rows[1] = { type: "MEMBER", userId: "blocked" };
    rows[2] = { type: "MEMBER", userId: "a" };
    rows[3] = { type: "GROUP" };
    rows[5] = { type: "MEMBER", userId: "blocked" };
    rows[6] = { type: "MEMBER", userId: "b" };
    const list = { rows, groups: [{ index: 0, count: 2 }, { index: 3, count: 4 }] };

    const next = filterMemberList(list, id => id === "blocked");

    expect(next.groups).toEqual([{ index: 0, count: 1 }, { index: 2, count: 3 }]);
    expect(next.rows.length).toBe(6);
    expect(next.rows[1]?.userId).toBe("a");
    expect(3 in next.rows).toBe(false);
    expect(next.rows[4]?.userId).toBe("b");
});

test("nothing to hide returns the same objects", () => {
    const list = { rows: [{ type: "MEMBER", userId: "a" }], groups: [{ index: 0, count: 1 }] };
    expect(filterMemberList(list, () => false)).toBe(list);
    const array = [1, 2];
    expect(filterArray(array, () => true)).toBe(array);
});
