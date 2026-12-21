"""The HTTP-shaped edge of the store: handlers take headers and return (status, headers, payload)."""


def put_document(store, doc_id, body, headers):
    """PUT /docs/<id>. Creates the document (201) or replaces it (200)."""
    if store.exists(doc_id):
        want = headers.get("If-Match")
        current = store.get(doc_id)["version"]
        if want is not None and want != '"%d"' % current:
            return 412, {"ETag": '"%d"' % current}, {"error": "precondition_failed"}
        doc = store.replace(doc_id, body)
        return 200, {"ETag": '"%d"' % doc["version"]}, {"id": doc_id, "version": doc["version"]}
    doc = store.create(doc_id, body)
    return 201, {"ETag": '"%d"' % doc["version"]}, {"id": doc_id, "version": doc["version"]}
