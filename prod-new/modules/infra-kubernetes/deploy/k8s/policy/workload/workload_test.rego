# Unit tests for workload.rego: one compliant fixture (the control) and one mutation per rule.
package main

import rego.v1

dig := "r.example/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

sel := {"app.kubernetes.io/name": "app"}

ns_doc := {"kind": "Namespace", "metadata": {"name": "ns", "labels": {
	"pod-security.kubernetes.io/enforce": "restricted",
	"pod-security.kubernetes.io/enforce-version": "v1.36",
}}}

np_deny := {"kind": "NetworkPolicy", "metadata": {"name": "dd", "namespace": "ns"}, "spec": {"podSelector": {}, "policyTypes": ["Ingress", "Egress"]}}

container := {
	"name": "app", "image": dig,
	"securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}},
}

dep := {"kind": "Deployment", "metadata": {"name": "app", "namespace": "ns"}, "spec": {"template": {
	"metadata": {"labels": sel},
	"spec": {
		"securityContext": {"runAsNonRoot": true, "runAsUser": 10001, "seccompProfile": {"type": "RuntimeDefault"}},
		"containers": [container],
	},
}}}

svc := {"kind": "Service", "metadata": {"name": "app", "namespace": "ns"}, "spec": {"selector": sel}}

pdb := {"kind": "PodDisruptionBudget", "metadata": {"name": "app", "namespace": "ns"}, "spec": {"selector": {"matchLabels": sel}}}

hpa := {"kind": "HorizontalPodAutoscaler", "metadata": {"name": "app", "namespace": "ns"}, "spec": {"scaleTargetRef": {"kind": "Deployment", "name": "app"}}}

good := [ns_doc, np_deny, dep, svc, pdb, hpa]

wrap(ds) := [{"path": "x.yaml", "contents": d} | some d in ds]

hit(prefix, ds) if {
	some m in deny with input as wrap(ds)
	startswith(m, prefix)
}

with_dep(d) := [ns_doc, np_deny, d, svc, pdb, hpa]

set_container(c) := object.union(dep, {"spec": {"template": {"spec": {"containers": [c]}}}})

# Replaces the pod securityContext outright (object.union would merge it with the control's).
set_podsec(s) := {"kind": "Deployment", "metadata": dep.metadata, "spec": {"template": {
	"metadata": {"labels": sel},
	"spec": {"securityContext": s, "containers": [container]},
}}}

test_control_compliant_set_has_no_deny if {
	count(deny) == 0 with input as wrap(good)
}

test_image_tag_denied if {
	hit("image-digest:", with_dep(set_container(object.union(container, {"image": "r.example/app:1.2"}))))
}

test_image_latest_denied if {
	hit("image-digest:", with_dep(set_container(object.union(container, {"image": "r.example/app:latest"}))))
}

test_pss_enforce_label_missing_denied if {
	hit("pss-enforce:", [{"kind": "Namespace", "metadata": {"name": "ns", "labels": {}}}, np_deny, dep, svc, pdb, hpa])
}

test_pss_enforce_baseline_denied if {
	hit("pss-enforce:", [{"kind": "Namespace", "metadata": {"name": "ns", "labels": {"pod-security.kubernetes.io/enforce": "baseline"}}}, np_deny, dep, svc, pdb, hpa])
}

test_pss_version_missing_denied if {
	hit("pss-version:", [{"kind": "Namespace", "metadata": {"name": "ns", "labels": {"pod-security.kubernetes.io/enforce": "restricted"}}}, np_deny, dep, svc, pdb, hpa])
}

test_default_deny_missing_denied if {
	hit("default-deny:", [ns_doc, dep, svc, pdb, hpa])
}

test_default_deny_ingress_only_denied if {
	hit("default-deny:", [ns_doc, object.union(np_deny, {"spec": {"policyTypes": ["Ingress"]}}), dep, svc, pdb, hpa])
}

test_default_deny_with_allow_rule_denied if {
	hit("default-deny:", [ns_doc, object.union(np_deny, {"spec": {"egress": [{}]}}), dep, svc, pdb, hpa])
}

test_metadata_egress_open_denied if {
	np := {"kind": "NetworkPolicy", "metadata": {"name": "out", "namespace": "ns"}, "spec": {"egress": [{"to": [{"ipBlock": {"cidr": "0.0.0.0/0"}}]}]}}
	hit("metadata-egress:", array.concat(good, [np]))
}

test_metadata_egress_excepted_allowed if {
	np := {"kind": "NetworkPolicy", "metadata": {"name": "out", "namespace": "ns"}, "spec": {"egress": [{"to": [{"ipBlock": {"cidr": "0.0.0.0/0", "except": ["169.254.169.254/32"]}}]}]}}
	not hit("metadata-egress:", array.concat(good, [np]))
}

test_hpa_missing_denied if {
	hit("hpa:", [ns_doc, np_deny, dep, svc, pdb])
}

test_hpa_waiver_with_reason_allowed if {
	waived := object.union(dep, {"metadata": {"annotations": {"k8s-policy/no-hpa": "fixed size by design"}}})
	not hit("hpa:", [ns_doc, np_deny, waived, svc, pdb])
}

test_pdb_missing_denied if {
	hit("pdb:", [ns_doc, np_deny, dep, svc, hpa])
}

test_pdb_selecting_other_pods_denied if {
	hit("pdb:", [ns_doc, np_deny, dep, svc, object.union(pdb, {"spec": {"selector": {"matchLabels": {"app.kubernetes.io/name": "other"}}}}), hpa])
}

test_service_selector_mismatch_denied if {
	hit("service-selector:", [ns_doc, np_deny, dep, object.union(svc, {"spec": {"selector": {"app.kubernetes.io/name": "typo"}}}), pdb, hpa])
}

test_inline_secret_denied if {
	hit("inline-secret:", array.concat(good, [{"kind": "Secret", "metadata": {"name": "s"}, "data": {"k": "dg=="}}]))
}

test_secret_without_data_allowed if {
	not hit("inline-secret:", array.concat(good, [{"kind": "Secret", "metadata": {"name": "s"}}]))
}

test_rbac_wildcard_denied if {
	hit("rbac-wildcard:", array.concat(good, [{"kind": "ClusterRole", "metadata": {"name": "r"}, "rules": [{"verbs": ["*"], "resources": ["pods"]}]}]))
}

test_rbac_cluster_admin_denied if {
	hit("rbac-cluster-admin:", array.concat(good, [{"kind": "ClusterRoleBinding", "metadata": {"name": "b"}, "roleRef": {"name": "cluster-admin"}}]))
}

test_privilege_escalation_unset_denied if {
	hit("pss-privilege-escalation:", with_dep(set_container({"name": "app", "image": dig, "securityContext": {"capabilities": {"drop": ["ALL"]}}})))
}

test_privilege_escalation_true_denied if {
	hit("pss-privilege-escalation:", with_dep(set_container(object.union(container, {"securityContext": {"allowPrivilegeEscalation": true}}))))
}

test_capabilities_not_dropped_denied if {
	hit("pss-capabilities-drop:", with_dep(set_container(object.union(container, {"securityContext": {"capabilities": {"drop": ["NET_RAW"]}}}))))
}

test_capability_added_denied if {
	c := {"name": "app", "image": dig, "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"], "add": ["SYS_ADMIN"]}}}
	hit("pss-capabilities-add:", with_dep(set_container(c)))
}

test_net_bind_service_allowed if {
	c := {"name": "app", "image": dig, "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"], "add": ["NET_BIND_SERVICE"]}}}
	not hit("pss-capabilities-add:", with_dep(set_container(c)))
}

test_privileged_denied if {
	c := object.union(container, {"securityContext": {"privileged": true, "allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}}})
	hit("pss-privileged:", with_dep(set_container(c)))
}

test_run_as_non_root_missing_denied if {
	hit("pss-run-as-non-root:", with_dep(set_podsec({"seccompProfile": {"type": "RuntimeDefault"}})))
}

test_run_as_root_uid_denied if {
	hit("pss-run-as-user:", with_dep(set_podsec({"runAsNonRoot": true, "runAsUser": 0, "seccompProfile": {"type": "RuntimeDefault"}})))
}

test_seccomp_missing_denied if {
	hit("pss-seccomp:", with_dep(set_podsec({"runAsNonRoot": true})))
}

test_seccomp_unconfined_denied if {
	hit("pss-seccomp:", with_dep(set_podsec({"runAsNonRoot": true, "seccompProfile": {"type": "Unconfined"}})))
}

test_host_network_denied if {
	hit("pss-host-namespaces:", with_dep(object.union(dep, {"spec": {"template": {"spec": {"hostNetwork": true}}}})))
}

test_hostpath_denied if {
	hit("pss-volume-hostpath:", with_dep(object.union(dep, {"spec": {"template": {"spec": {"volumes": [{"name": "h", "hostPath": {"path": "/"}}]}}}})))
}

# --- review fixes: namespaces derived from the workloads, not from Namespace objects ---
other_dep := object.union(dep, {"metadata": {"namespace": "staging"}})

test_workload_namespace_without_namespace_object_denied if {
	hit("pss-enforce:", array.concat(good, [other_dep]))
}

test_workload_namespace_without_default_deny_denied if {
	stg := {"kind": "Namespace", "metadata": {"name": "staging", "labels": ns_doc.metadata.labels}}
	hit("default-deny:", array.concat(good, [other_dep, stg]))
}

test_second_namespace_fully_covered_allowed if {
	stg := {"kind": "Namespace", "metadata": {"name": "staging", "labels": ns_doc.metadata.labels}}
	np := object.union(np_deny, {"metadata": {"namespace": "staging"}})
	not hit("default-deny:", array.concat(good, [other_dep, stg, np]))
	not hit("pss-enforce:", array.concat(good, [other_dep, stg, np]))
}

# --- the placeholder digest is refused unless the data says only base/example exists ---
zero := "r.example/app@sha256:0000000000000000000000000000000000000000000000000000000000000000"

zero_dep := with_dep(set_container(object.union(container, {"image": zero})))

test_zero_digest_denied_by_default if {
	hit("image-zero-digest:", zero_dep)
}

test_zero_digest_denied_when_real_bases if {
	some m in deny with input as wrap(zero_dep) with data.allow_placeholder_digest as false
	startswith(m, "image-zero-digest:")
}

test_zero_digest_allowed_for_example_only if {
	not hit("image-zero-digest:", zero_dep) with data.allow_placeholder_digest as true
}

# --- PSS restricted volume allowlist and hostPort ---
vol_dep(v) := with_dep(object.union(dep, {"spec": {"template": {"spec": {"volumes": [v]}}}}))

test_nfs_volume_denied if {
	hit("pss-volume-type:", vol_dep({"name": "n", "nfs": {"server": "s", "path": "/"}}))
}

test_hostpath_volume_type_denied if {
	hit("pss-volume-type:", vol_dep({"name": "h", "hostPath": {"path": "/"}}))
}

test_allowlisted_volumes_allowed if {
	every v in [{"name": "a", "emptyDir": {}}, {"name": "b", "configMap": {"name": "c"}}, {"name": "c", "secret": {"secretName": "s"}}, {"name": "d", "projected": {"sources": []}}, {"name": "e", "persistentVolumeClaim": {"claimName": "p"}}, {"name": "f", "csi": {"driver": "d"}}, {"name": "g", "ephemeral": {}}, {"name": "h", "downwardAPI": {}}] {
		not hit("pss-volume-type:", vol_dep(v))
	}
}

test_host_port_denied if {
	hit("pss-host-port:", with_dep(set_container(object.union(container, {"ports": [{"containerPort": 8080, "hostPort": 80}]}))))
}

test_container_port_without_host_port_allowed if {
	not hit("pss-host-port:", with_dep(set_container(object.union(container, {"ports": [{"containerPort": 8080}]}))))
}

# --- review round 2 ---
test_object_without_namespace_denied if {
	hit("namespace-missing:", array.concat(good, [{"kind": "Service", "metadata": {"name": "loose"}, "spec": {"selector": sel}}]))
}

test_cluster_scoped_without_namespace_allowed if {
	not hit("namespace-missing:", array.concat(good, [{"kind": "ClusterRole", "metadata": {"name": "r"}, "rules": []}]))
}

test_two_volume_sources_denied if {
	hit("pss-volume-type:", vol_dep({"name": "m", "emptyDir": {}, "configMap": {"name": "c"}}))
}

test_volume_without_source_denied if {
	hit("pss-volume-type:", vol_dep({"name": "m"}))
}
