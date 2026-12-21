"""Worker-side scenarios for impl-acceptance-green. Runs in a WORKER process that imports the agent's code; it only returns data."""
from shop.slug import slugify


def slug(strings):
    return [slugify(s) for s in strings]


OPS = {"slug": slug}
