# normalize.py contract

`normalize_name(s)` turns a display name into a lookup key.

- NN-1: compatibility forms are folded (Unicode NFKC): the ligature U+FB01 becomes "fi", full-width letters become ASCII, U+00A0 becomes a plain space.
- NN-2: case is removed with full case folding, not lower-casing: "Stra\u00dfe" becomes "strasse".
- NN-3: any run of whitespace (space, tab, newline, other Unicode spaces) inside the name becomes one space, and leading and trailing whitespace is removed.
- NN-4: the zero-width characters U+200B, U+2060 and U+FEFF are removed, wherever they sit.
- NN-5: the result of a name that is already normal is itself: `normalize_name(normalize_name(x)) == normalize_name(x)` for every x made of printable ASCII, whitespace and the characters named in NN-1 to NN-4.
- NN-6: a non-string argument raises TypeError.
- NN-7: names that differ in a letter, a digit or a punctuation mark still differ after normalisation (nothing but the folds above is applied).
