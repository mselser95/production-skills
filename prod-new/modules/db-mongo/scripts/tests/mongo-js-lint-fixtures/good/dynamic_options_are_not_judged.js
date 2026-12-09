// a DECLARED member has no literal validator: the lint cannot read inside it (the module's check validates the declarative file); a variable is refused (bad/options_in_a_variable_ttl.js); a SPREAD is refused (bad/spread_in_a_command_object.js)
const spec = DECLARED.schemas.items;
db.getSiblingDB("app").runCommand({ collMod: "items", validator: spec.validator, validationAction: spec.validationAction });
