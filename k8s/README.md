# Kubernetes Manifests (Kustomize)

All Kubernetes manifests for **Moodle on GCP (GKE Autopilot & Standard)** are organized as composable [Kustomize](https://kustomize.io/) bases, components, and overlays — native to `kubectl apply -k` with zero external templating dependencies.

## Layout

```text
k8s/
├── create-overlay.sh              # Generates a gitignored overlay at k8s/overlays/local/ from 0-infra/envs.sh
├── base/                          # Single source of truth: Namespace, ConfigMap, Secrets, Deployment, Service, BackendConfig, Ingress, HPA
├── components/                    # Reusable opt-in Kustomize Components
│   ├── storage-filestore/         # Cloud Filestore NFS PV + PVC (ReadWriteMany, multi-pod HA)
│   ├── storage-regional-pd/       # Regional Replicated Persistent Disk StorageClass + PV + PVC (ReadWriteOnce, single-pod, removes HPA)
│   ├── uploads/                   # Dedicated 10 GB+ streaming upload pods (isolated etc/nginx-uploads & etc/php83-uploads subPaths + Ingress routes)
│   ├── proxysql/                  # ProxySQL 2.7.1 connection multiplexer for high-concurrency MySQL workloads
│   ├── ssl-redirect/              # Google-managed SSL certificate + FrontendConfig HTTP->HTTPS 301 redirect
│   └── ingress-nginx/             # Optional OSS NGINX Ingress Controller alternative
├── jobs/
│   └── migrate-rootless-pvc.yaml  # Opt-in one-shot Job to migrate legacy root-owned PVCs (chown 1000:1000 + /tmp/run NGINX/PHP-FPM patches)
└── overlays/
    ├── default/                   # base + storage-filestore + ssl-redirect
    ├── regional-pd/               # base + storage-regional-pd + ssl-redirect
    ├── production-ha/             # base + storage-filestore + uploads + proxysql + ssl-redirect
    └── sample-pt-br/              # base + storage-filestore + uploads + ssl-redirect + pt_BR localization
```

## Quick Start

1. Generate a gitignored local overlay populated from `0-infra/envs.sh`:
   ```bash
   ./k8s/create-overlay.sh
   ```
   Optional toggles before running: `STORAGE_TYPE=filestore|regional-pd`, `ENABLE_UPLOADS=true`, `ENABLE_PROXYSQL=true`, `ENABLE_SSL_REDIRECT=true`.

2. Preview the rendered YAML manifests:
   ```bash
   kubectl kustomize k8s/overlays/local
   ```

3. Apply to GKE:
   ```bash
   kubectl apply -k k8s/overlays/local
   ```

Or copy any overlay under `k8s/overlays/` (`default`, `regional-pd`, `production-ha`, `sample-pt-br`), replace the `<YOUR-...>` placeholders via Kustomize patches/images, and deploy directly with `kubectl apply -k`.
