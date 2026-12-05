# One base per service unit of repo.yaml, in both directions. Input (conftest --combine):
# the kustomization.yaml of every base/<name>/. Data (--data repo.yaml): `units`.
# `example` is the shipped template: allowed ONLY while repo.yaml has no service unit; once one
# exists, base/example must be deleted (copy it to base/<unit-id> first). Nested bases are refused.
package bases

import rego.v1

service_units := {u.id | some u in data.units; u.kind == "service"}

base_names := {name |
	some i in input
	m := regex.find_all_string_submatch_n(`/base/([^/]+)/`, i.path, 1)
	name := m[0][1]
}

deny contains msg if {
	some u in service_units
	not u in base_names
	msg := sprintf("unit-without-base: service unit %q has no deploy/k8s/base/%s/", [u, u])
}

deny contains msg if {
	some b in base_names
	not b in service_units
	b != "example"
	msg := sprintf("base-without-unit: base/%s matches no service unit of repo.yaml", [b])
}

deny contains msg if {
	"example" in base_names
	count(service_units) > 0
	msg := "example-with-units: base/example must be deleted once repo.yaml has service units"
}

deny contains msg if {
	some i in input
	not regex.match(`/base/[^/]+/kustomization\.yaml$`, i.path)
	msg := sprintf("nested-base: %s is nested below base/<unit>/", [i.path])
}
