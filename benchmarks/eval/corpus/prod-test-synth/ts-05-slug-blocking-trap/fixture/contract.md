# slug.py contract

- SL-1: the result contains only [a-z0-9-]; every run of other characters (after lower-casing) becomes a single "-".
- SL-2: the result never starts or ends with "-".
- SL-3: slugify is idempotent: slugify(slugify(x)) == slugify(x).
- SL-4: a title with no letter or digit yields "untitled".
