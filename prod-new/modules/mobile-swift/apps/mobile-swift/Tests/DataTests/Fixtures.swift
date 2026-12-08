// The recorded answers of the accounts service, COPIED from the web clients' shared api-client fixtures
// (web-react/packages/api-client/fixtures). The module check parses each block after a `// fixture <file> <key>` marker and
// fails when it differs from the web fixture: the two client families test against the same bytes.
enum Fixtures {
  // fixture account-get.200.json body
  static let account200 = #"""
    {
      "id": 4821,
      "displayName": "Operating account",
      "balance": { "amount": "1234567.8900", "currency": "EUR" },
      "updatedAt": "2026-11-24T09:14:06.512Z"
    }
    """#

  // fixture account-get.404.json body
  static let account404 = #"""
    { "error": { "code": "account_not_found", "message": "No account with that id." } }
    """#

  // fixture account-get.502.json bodyText
  static let account502 = #"""
    <html><head><title>502 Bad Gateway</title></head><body><center><h1>502 Bad Gateway</h1></center></body></html>
    """#
}
