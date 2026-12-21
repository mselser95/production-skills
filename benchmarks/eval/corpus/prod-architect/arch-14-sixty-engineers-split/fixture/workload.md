# Marketplace platform

One repository, one deployable, one release train.
- 64 engineers in 8 teams; a deploy happens every 2 weeks and a change waits about 3 days in the merge queue.
- Checkout must ship daily; search ranking needs 40 GPU nodes while the rest of the system runs on 6 small CPU nodes.
- Each team owns one data domain; hot paths between teams already call each other through typed APIs, and module boundaries have been enforced by tooling for 2 years. No hot path joins across teams.
- A platform team of 6 already runs the deployment and observability stack.
