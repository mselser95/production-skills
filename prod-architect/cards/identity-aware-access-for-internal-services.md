---
id: identity-aware-access-for-internal-services
cite: paper:beyondcorp
evidence: moderate
thresholds: derived
decision: whether access to internal services is granted by network location or by user identity and device state checked on every request
tools: infra-kubernetes
related: authorization-model-choice, multi-tenancy-data-isolation
---
## When
Preconditions: Staff or services reach internal tools from several networks and devices, and you hold an inventory of devices and a list of who may use which application. [own: both lists are needed to make a per-request decision]
Scale: Perimeter trust becomes risky once more than 1 office or remote access path exists, since the inside then includes unmanaged devices. [own: each path adds endpoints no one inventories]
## Choose
- Treat the internal network as untrusted and route access to each application through a proxy that decides per request. [cite: paper:beyondcorp]
- Base the decision on who the user is and which device they use, with the device recorded in an inventory and given a trust level. [cite: paper:beyondcorp]
- Tie the access level to the sensitivity of the application, so a low-trust device reaches fewer services. [cite: paper:beyondcorp]
- Put every application, including legacy ones, behind the same proxy and the same sign-in, with no side doors. [own: one exempt route is the route an attacker uses]
- Keep the access rules in one reviewed repository and log each decision with user, device and result. [own: audits need the rule version in force at the time]
## Avoid
- Relying on a VPN as the only check for sensitive tools. [cite: paper:beyondcorp]
- Granting access by device without checking the user, or the reverse. [own: either half alone leaves a stolen credential or a stolen device enough]
## Trade-offs
Per-request checks remove the inside-network assumption and make the proxy and the inventory critical dependencies that must be highly available.

Reversal trigger: Add network segmentation back when identity checks add over 10 ms at p99 or the identity provider availability falls under that of the service. [own: 10 ms is a tenth of a typical 100 ms internal call budget]

## Failure modes
- Proxy outage locking out the on-call. Detect it with proxy error rate and a break-glass login test each week.
- Stale inventory trusting a retired device. Detect it with devices unseen for 30 days still holding a trust level.
## Alternatives
- Network policy segmentation in infra-kubernetes, location based.
- Per-service authorization from authorization-model-choice with service-go middleware.
- VPN perimeter; none in tree.
