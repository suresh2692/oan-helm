# OAN NIDP Integration

OpenAgriNet (OAN) farmer profile dedup service from
[oan-nidp-integration](https://github.com/Centre-for-Open-Societal-Systems/oan-nidp-integration): checks farmers'
national IDs with NIDP (Fayda) and retries the Gen 2 Farmer Registry's unverified farmers. One API Deployment with
its background workers and its own PostgreSQL; every registry write is off by default.

Credentials come from the Secret `oan-nidp-integration` (created by the delivery, completed by an administrator).
The release keeps its own ECR pull secret.
See the [chart README](https://github.com/Centre-for-Open-Societal-Systems/oan-helm/tree/main/charts/oan-nidp-integration).
