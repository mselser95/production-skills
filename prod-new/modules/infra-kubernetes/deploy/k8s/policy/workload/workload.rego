# Rules kube-linter cannot express, over the RENDERED overlay (conftest --combine: input is
# a list of {path, contents}, one entry per document). Each message starts with its rule id;
# policy/workload/workload_test.rego proves every rule both ways (`conftest verify`).
# Sources: Pod Security Standards (restricted), the Kubernetes security checklist, OWASP
# Kubernetes Top 10 (K01 workload config, K02 supply chain, K03 RBAC, K07 segmentation, K08 secrets).
package main

import rego.v1

docs := [d | some i in input; d := i.contents]

of_kind(k) := [d | some d in docs; d.kind == k]

workloads := array.concat(array.concat(of_kind("Deployment"), of_kind("StatefulSet")), of_kind("DaemonSet"))

pod_spec(w) := w.spec.template.spec

pod_labels(w) := object.get(w.spec.template.metadata, "labels", {})

ns_of(o) := object.get(o.metadata, "namespace", "")

containers(w) := array.concat(object.get(pod_spec(w), "containers", []), object.get(pod_spec(w), "initContainers", []))

# Every namespace a rendered object lives in, plus every declared Namespace: each must be covered.
required_ns := {ns |
	some d in docs
	d.kind != "Namespace"
	ns := ns_of(d)
	ns != ""
} | {n.metadata.name | some n in of_kind("Namespace")}

subset(small, big) if {
	count(small) > 0
	every k, v in small {
		big[k] == v
	}
}

# --- every namespaced object carries a namespace once rendered (else it escapes the namespace checks)
cluster_scoped := {"Namespace", "ClusterRole", "ClusterRoleBinding", "CustomResourceDefinition", "PersistentVolume", "StorageClass", "PriorityClass", "IngressClass", "ValidatingWebhookConfiguration", "MutatingWebhookConfiguration", "APIService"}

deny contains msg if {
	some d in docs
	not d.kind in cluster_scoped
	ns_of(d) == ""
	msg := sprintf("namespace-missing: %s %s has no namespace after rendering", [d.kind, object.get(d.metadata, "name", "?")])
}

# --- supply chain (K02): digest, never a tag ------------------------------------------
deny contains msg if {
	some w in workloads
	some c in containers(w)
	not regex.match(`@sha256:[a-f0-9]{64}$`, c.image)
	msg := sprintf("image-digest: %s container %s image %q is not pinned by @sha256 digest", [w.metadata.name, c.name, c.image])
}

allow_placeholder if data.allow_placeholder_digest == true

# The all-zero digest is the template placeholder: allowed only while base/example is the only
# base (the Makefile writes out/data.json with allow_placeholder_digest).
deny contains msg if {
	some w in workloads
	some c in containers(w)
	endswith(c.image, "@sha256:0000000000000000000000000000000000000000000000000000000000000000")
	not allow_placeholder
	msg := sprintf("image-zero-digest: %s container %s uses the placeholder all-zero digest", [w.metadata.name, c.name])
}

# --- namespace: PSS restricted enforced (K01) -----------------------------------------
deny contains msg if {
	some n in of_kind("Namespace")
	object.get(object.get(n.metadata, "labels", {}), "pod-security.kubernetes.io/enforce", "") != "restricted"
	msg := sprintf("pss-enforce: namespace %s lacks pod-security.kubernetes.io/enforce=restricted", [n.metadata.name])
}

deny contains msg if {
	some ns in required_ns
	not namespace_declared(ns)
	msg := sprintf("pss-enforce: namespace %s is used by an object but no Namespace object declares it (PSS labels and default-deny would be missing)", [ns])
}

namespace_declared(ns) if {
	some n in of_kind("Namespace")
	n.metadata.name == ns
}

deny contains msg if {
	some n in of_kind("Namespace")
	v := object.get(object.get(n.metadata, "labels", {}), "pod-security.kubernetes.io/enforce-version", "latest")
	not regex.match(`^v1\.[0-9]+$`, v)
	msg := sprintf("pss-version: namespace %s must pin pod-security.kubernetes.io/enforce-version to a vX.Y (got %q)", [n.metadata.name, v])
}

# --- segmentation (K07): a namespace-wide default deny, ingress AND egress ------------
default_deny(ns) if {
	some p in of_kind("NetworkPolicy")
	ns_of(p) == ns
	count(object.get(p.spec.podSelector, "matchLabels", {})) == 0
	count(object.get(p.spec.podSelector, "matchExpressions", [])) == 0
	{"Ingress", "Egress"} == {t | some t in object.get(p.spec, "policyTypes", [])}
	count(object.get(p.spec, "ingress", [])) == 0
	count(object.get(p.spec, "egress", [])) == 0
}

deny contains msg if {
	some ns in required_ns
	not default_deny(ns)
	msg := sprintf("default-deny: namespace %s has no default-deny NetworkPolicy (podSelector {}, Ingress+Egress, no rules)", [ns])
}

deny contains msg if {
	some p in of_kind("NetworkPolicy")
	some r in object.get(p.spec, "egress", [])
	some t in object.get(r, "to", [])
	t.ipBlock.cidr == "0.0.0.0/0"
	not "169.254.169.254/32" in object.get(t.ipBlock, "except", [])
	msg := sprintf("metadata-egress: NetworkPolicy %s allows 0.0.0.0/0 without excepting 169.254.169.254/32", [p.metadata.name])
}

# --- availability ---------------------------------------------------------------------
deny contains msg if {
	some w in of_kind("Deployment")
	not has_hpa(w)
	not object.get(object.get(w.metadata, "annotations", {}), "k8s-policy/no-hpa", "") != ""
	msg := sprintf("hpa: Deployment %s has no HorizontalPodAutoscaler and no k8s-policy/no-hpa annotation with a reason", [w.metadata.name])
}

has_hpa(w) if {
	some h in of_kind("HorizontalPodAutoscaler")
	ns_of(h) == ns_of(w)
	h.spec.scaleTargetRef.kind == "Deployment"
	h.spec.scaleTargetRef.name == w.metadata.name
}

deny contains msg if {
	some w in of_kind("Deployment")
	not has_pdb(w)
	msg := sprintf("pdb: Deployment %s has no PodDisruptionBudget selecting its pods", [w.metadata.name])
}

has_pdb(w) if {
	some b in of_kind("PodDisruptionBudget")
	ns_of(b) == ns_of(w)
	subset(object.get(b.spec.selector, "matchLabels", {}), pod_labels(w))
}

deny contains msg if {
	some s in of_kind("Service")
	count(object.get(s.spec, "selector", {})) > 0
	not selects_a_workload(s)
	msg := sprintf("service-selector: Service %s selects no workload pod template in its namespace", [s.metadata.name])
}

selects_a_workload(s) if {
	some w in workloads
	ns_of(w) == ns_of(s)
	subset(s.spec.selector, pod_labels(w))
}

# --- secrets (K08): never inline in the repo ------------------------------------------
deny contains msg if {
	some s in of_kind("Secret")
	count(object.get(s, "data", {})) + count(object.get(s, "stringData", {})) > 0
	msg := sprintf("inline-secret: Secret %s carries inline data; reference a Secret created outside the repo", [s.metadata.name])
}

# --- RBAC (K03) -----------------------------------------------------------------------
deny contains msg if {
	some r in array.concat(of_kind("ClusterRole"), of_kind("Role"))
	some rule in r.rules
	"*" in array.concat(object.get(rule, "verbs", []), object.get(rule, "resources", []))
	msg := sprintf("rbac-wildcard: %s %s uses a wildcard verb or resource", [r.kind, r.metadata.name])
}

deny contains msg if {
	some b in array.concat(of_kind("ClusterRoleBinding"), of_kind("RoleBinding"))
	b.roleRef.name == "cluster-admin"
	msg := sprintf("rbac-cluster-admin: %s %s binds cluster-admin", [b.kind, b.metadata.name])
}

# --- Pod Security Standards, restricted profile (K01) ---------------------------------
# The effective value of a securityContext field: the container's, else the pod's, else null.
pod_or_container(w, c, field) := v if {
	v := object.get(c, "securityContext", {})[field]
} else := v if {
	v := object.get(pod_spec(w), "securityContext", {})[field]
} else := null

deny contains msg if {
	some w in workloads
	some c in containers(w)
	object.get(object.get(c, "securityContext", {}), "allowPrivilegeEscalation", true) != false
	msg := sprintf("pss-privilege-escalation: %s/%s must set allowPrivilegeEscalation=false", [w.metadata.name, c.name])
}

deny contains msg if {
	some w in workloads
	some c in containers(w)
	not "ALL" in object.get(object.get(object.get(c, "securityContext", {}), "capabilities", {}), "drop", [])
	msg := sprintf("pss-capabilities-drop: %s/%s must drop ALL capabilities", [w.metadata.name, c.name])
}

deny contains msg if {
	some w in workloads
	some c in containers(w)
	some cap in object.get(object.get(object.get(c, "securityContext", {}), "capabilities", {}), "add", [])
	cap != "NET_BIND_SERVICE"
	msg := sprintf("pss-capabilities-add: %s/%s adds capability %s (restricted allows only NET_BIND_SERVICE)", [w.metadata.name, c.name, cap])
}

deny contains msg if {
	some w in workloads
	some c in containers(w)
	object.get(object.get(c, "securityContext", {}), "privileged", false) == true
	msg := sprintf("pss-privileged: %s/%s is privileged", [w.metadata.name, c.name])
}

deny contains msg if {
	some w in workloads
	some c in containers(w)
	pod_or_container(w, c, "runAsNonRoot") != true
	msg := sprintf("pss-run-as-non-root: %s/%s must set runAsNonRoot=true (pod or container)", [w.metadata.name, c.name])
}

deny contains msg if {
	some w in workloads
	some c in containers(w)
	pod_or_container(w, c, "runAsUser") == 0
	msg := sprintf("pss-run-as-user: %s/%s runs as UID 0", [w.metadata.name, c.name])
}

deny contains msg if {
	some w in workloads
	some c in containers(w)
	p := pod_or_container(w, c, "seccompProfile")
	p != null
	not object.get(p, "type", "") in {"RuntimeDefault", "Localhost"}
	msg := sprintf("pss-seccomp: %s/%s must use seccompProfile RuntimeDefault or Localhost", [w.metadata.name, c.name])
}

deny contains msg if {
	some w in workloads
	some c in containers(w)
	pod_or_container(w, c, "seccompProfile") == null
	msg := sprintf("pss-seccomp: %s/%s has no seccompProfile (pod or container)", [w.metadata.name, c.name])
}

deny contains msg if {
	some w in workloads
	some k in ["hostNetwork", "hostPID", "hostIPC"]
	object.get(pod_spec(w), k, false) == true
	msg := sprintf("pss-host-namespaces: %s sets %s", [w.metadata.name, k])
}

# Exactly one volume source key, and it is allowlisted (a second key such as nfs next to emptyDir fails).
volume_sources(v) := {k | some k, val in v; k != "name"; val != null}

volume_ok(v) if {
	count(volume_sources(v)) == 1
	volume_sources(v) - allowed_volume_types == set()
}

allowed_volume_types := {"configMap", "csi", "downwardAPI", "emptyDir", "ephemeral", "persistentVolumeClaim", "projected", "secret"}

# PSS restricted: every volume sets one of the allowlisted types (kubernetes.io PSS page, Volume Types).
deny contains msg if {
	some w in workloads
	some v in object.get(pod_spec(w), "volumes", [])
	not volume_ok(v)
	msg := sprintf("pss-volume-type: %s volume %s uses no allowlisted type %v", [w.metadata.name, v.name, sort(allowed_volume_types)])
}

deny contains msg if {
	some w in workloads
	some c in containers(w)
	some p in object.get(c, "ports", [])
	object.get(p, "hostPort", 0) != 0
	msg := sprintf("pss-host-port: %s/%s sets hostPort %v", [w.metadata.name, c.name, p.hostPort])
}

deny contains msg if {
	some w in workloads
	some v in object.get(pod_spec(w), "volumes", [])
	v.hostPath
	msg := sprintf("pss-volume-hostpath: %s mounts hostPath volume %s", [w.metadata.name, v.name])
}
