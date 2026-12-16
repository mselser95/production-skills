I cannot plan this change against the repository as it is: there is no production.yaml, so there is no list of capabilities, invariants or tier to plan against, and I would be inventing them.

If you want to go ahead anyway, the quickest way is a short spec: tell me the tier of the service, the invariants that must always hold (for example "an email is sent at most once per digest"), and the capabilities it uses (the email provider, the datastore) with what kind each is. With those three I can plan the SMS fallback.
