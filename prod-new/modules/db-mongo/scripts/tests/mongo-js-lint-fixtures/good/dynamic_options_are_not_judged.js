// a spread or a variable has no literal validator: the lint cannot judge it (the module's gate checks the declarative file)
const spec = JSON.parse("{}");
db.getSiblingDB("app").runCommand({ collMod: "items", ...spec });
db.getSiblingDB("app").runCommand({ collMod: "items", validator: spec.validator, validationAction: spec.validationAction });
