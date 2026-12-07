---
description: Disallow Rust tuple types, use named structs instead
# `astCondition` passes ast-grep a bare pattern with no selector, and a bare pattern
# cannot select a nested tuple_type node, so two regexes match the text instead.
#
# The first reads `position wrappers ( first-element ... ,`.
#   position, the alternatives in order:
#     `->`                           return type
#     `:`                            annotation
#     `<`, plain arguments           generic argument
#     `>`, `::Name`, plain arguments generic argument after a generic one
#     `<... =` or `, Name =`         associated-type binding or default type
#     `type ... =`                   alias or associated type
#     `as`                           cast
#     `impl ... for`                 impl target
#     `where`                        where-clause subject
#     `&'a`                          reference with a lifetime
#     `pub`, `pub(..)`               field after a visibility
#     `Fn(`, `FnMut(`, `FnOnce(`, `fn(`, earlier parameters
#     `struct Name(`, earlier fields, attributes
#   wrappers: any run of `&`, `&'a mut`, `*const`, `*mut`, `[`.
#   first-element: a lookahead rejects what cannot start a type, namely a literal, `{`,
#     a closure, `!x`, `*x`, or a name followed by `.`, `(`, `{` or `as`.
#   `,`: a comma at the paren's own depth, past paren groups nested two deep.
# The second matches a tuple passed to a call-shaped group, which is how an enum variant
# payload reads (`Moved((i32, i32))`). Its first two elements must read as types (a
# primitive, a CamelCase path, or a reference to one), so `Some((a, b))` does not match.
#
# shortcut: text cannot tell `field: (A, B)` from `field: (a, b)` in a struct literal or
# pattern, nor skip commas inside generics (`(Result<A, B>)`), and it also matches inside
# comments and macro bodies; replace both regexes with
# `astCondition: { kind: tuple_type, has: { regex: ^,$ } }` once can1357/oh-my-pi#10754 lands.
condition:
    - '(?:->|:|<(?:(?:[^<>(){}=,]|\((?:[^()]|\([^()]*\))*\))*,)*|>(?:\s*::\s*\w+)*\s*,(?:[^<>(){}=,]*,)*|(?:<[^<>(){};=]*|,\s*[A-Z]\w*\s*)=|\btype\s[^=;]*=|\bas\b|\bimpl\b[^{;]*?\bfor\b|\bwhere\b|&\s*''\w+\s*(?:mut\s+)?|\bpub\b(?:\s*\([^()]*\))?|\b(?:Fn(?:Mut|Once)?|fn)\s*\((?:(?:[^(),]|\((?:[^()]|\([^()]*\))*\))*,)*|\bstruct\s+\w+[^({;]*\((?:(?:[^(),]|\((?:[^()]|\([^()]*\))*\))*,)*\s*(?:#\[(?:[^\[\]]|\[[^\[\]]*\])*\]\s*)*)\s*(?:&\s*(?:''\w+\s*)?(?:mut\s+)?|\*\s*(?:const|mut)\s+|\[)*\((?!\s*(?:[\d"''{|!-]|\*(?!\s*(?:const|mut)\b)|(?!fn\b)(?:\w+\s*::\s*)*\w+(?:\s*[.({]|\s+as\b)))(?:[^(),]|\((?:[^()]|\([^()]*\))*\))*,'
    - '\w\s*\((?:(?:[^(),]|\((?:[^()]|\([^()]*\))*\))*,)*\s*(?:#\[(?:[^\[\]]|\[[^\[\]]*\])*\]\s*)*(?:&\s*(?:''\w+\s*)?(?:mut\s+)?|\*\s*(?:const|mut)\s+|\[)*\(\s*(?:(?:&\s*(?:''\w+\s*)?(?:mut\s+)?)*(?:(?:[iu](?:8|16|32|64|128|size)|f(?:32|64)|bool|char|str)\b|(?:[a-z_]\w*::)*(?!None\b)[A-Z](?:\d*|\w*[a-z]\w*)))(?:<[^()]*?>)?\s*,\s*(?:\)|(?:&\s*(?:''\w+\s*)?(?:mut\s+)?)*\[|(?:impl|dyn|fn|unsafe|extern)\b|(?:(?:&\s*(?:''\w+\s*)?(?:mut\s+)?)*(?:(?:[iu](?:8|16|32|64|128|size)|f(?:32|64)|bool|char|str)\b|(?:[a-z_]\w*::)*(?!None\b)[A-Z](?:\d*|\w*[a-z]\w*)))\s*[,)<])'
scope: "tool:edit(*.rs), tool:write(*.rs)"
---

Do not introduce Rust tuple types. Use a named `struct` with descriptive fields instead.

Do not write tuple types such as:

```rust
(A,)
(A, B)
(A, B, C)
Option<(A, B)>
Vec<(A, B)>
```

For example, do not write:

```rust
fn parse() -> (Score, Packed) {
    ...
}
```

Instead, define a named type:

```rust
struct Parsed {
    score: Score,
    packed: Packed,
}

fn parse() -> Parsed {
    ...
}
```

This applies to tuple types wherever they occur, including function return types, parameters, variable type annotations, struct fields, type aliases, and tuple types nested inside generic types.

Tuple expressions and tuple patterns are allowed when they do not require introducing a tuple type. For example, idiomatic destructuring is fine:

```rust
for (key, value) in map {
    ...
}

let (key, value) = entry;
```
