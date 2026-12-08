// a variable has no literal validator: the lint cannot judge it (the module's gate checks the declarative file); a SPREAD is refused (bad/spread_in_a_command_object.js)
const spec = JSON.parse("{}");
db.getSiblingDB("app").runCommand({ collMod: "items", validator: spec.validator, validationAction: spec.validationAction });
