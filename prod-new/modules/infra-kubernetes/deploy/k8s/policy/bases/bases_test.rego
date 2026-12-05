# Unit tests for bases.rego: the control and both directions of the unit <-> base rule.
package bases

import rego.v1

b(name) := {"path": sprintf("/k8s/base/%s/kustomization.yaml", [name]), "contents": {}}

units(ids) := [{"id": i, "kind": "service"} | some i in ids]

test_control_units_match_bases if {
	count(deny) == 0 with input as [b("orders")] with data.units as units(["orders"])
}

test_no_units_only_example_allowed if {
	count(deny) == 0 with input as [b("example")] with data.units as []
}

test_unit_without_base_denied if {
	some m in deny with input as [b("example")] with data.units as units(["orders"])
	startswith(m, "unit-without-base:")
}

test_base_without_unit_denied if {
	some m in deny with input as [b("orders"), b("ghost")] with data.units as units(["orders"])
	startswith(m, "base-without-unit:")
}

test_non_service_unit_needs_no_base if {
	count(deny) == 0 with input as [b("example")] with data.units as [{"id": "db", "kind": "database"}]
}

test_example_denied_once_real_units_exist if {
	some m in deny with input as [b("orders"), b("example")] with data.units as units(["orders"])
	startswith(m, "example-with-units:")
}

test_nested_base_denied if {
	n := {"path": "/k8s/base/example/ghost/kustomization.yaml", "contents": {}}
	some m in deny with input as [b("example"), n] with data.units as []
	startswith(m, "nested-base:")
}
