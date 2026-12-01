# Jiukong first-party character readings

`characters.tsv` contains original, manually reviewed character readings that
Jiukong intentionally supports in addition to the pinned CNS11643 snapshot.
It is not copied or derived from another input method or lexicon.

Each non-comment row contains exactly one character, one tab, then one
canonical Bopomofo reading. A supplemental character must already exist in the
pinned CNS11643 character set; the dictionary builder reuses that character's
CNS code and source position so repertoire filtering and deterministic ranking
continue to work normally.


## General-repertoire additions

By default Jiukong offers only CNS11643 plane 1 and 2 characters; later
planes appear only after the user turns on 「顯示罕用字」. A few later-plane
characters are still part of ordinary writing, such as 鰟 (plane 3) and 鮍
(plane 5) in the fish name 「鰟鮍」.

`general-repertoire.tsv` lists those reviewed exceptions. Each non-comment row
is exactly one character, one tab, then a non-empty review note saying why the
character belongs in the default candidate list. The dictionary builder
rejects a character that is not in the dictionary or that is already a plane
1/2 character, so a typo or a redundant row fails the build. A listed
character is offered for every one of its readings; its CNS code, source
position, and usage tier are unchanged, so it still ranks after the MOE common
and semi-common characters until the user chooses it.
