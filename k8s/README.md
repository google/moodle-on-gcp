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
│   ├── storage-nfs-ganesha/       # In-cluster NFS-Ganesha RWX server over Regional PD (GKE Standard only: requires CAP_DAC_READ_SEARCH; preserves HPA)
│   ├── uploads/                   # Dedicated 10 GB+ streaming upload pods (isolated etc/nginx-uploads & etc/php83-uploads subPaths + Ingress routes)
│   ├── proxysql/                  # ProxySQL 2.7.1 dual-port TLS multiplexer (default for MySQL: 6033 writer HG 10, 6034 optional Read Replica HG 20)
│   ├── ssl-redirect/              # Google-managed SSL certificate + FrontendConfig HTTP->HTTPS 301 redirect
│   └── ingress-nginx/             # Optional OSS NGINX Ingress Controller alternative
├── jobs/
│   └── migrate-rootless-pvc.yaml  # Opt-in one-shot Job to migrate legacy root-owned PVCs (chown 1000:1000 + /tmp/run NGINX/PHP-FPM patches)
└── overlays/
    ├── default/                   # base + storage-filestore + proxysql + ssl-redirect
    ├── regional-pd/               # base + storage-regional-pd + proxysql + ssl-redirect
    ├── gke-standard-nfs-ganesha/  # base + storage-nfs-ganesha + proxysql + ssl-redirect (GKE Standard multi-pod RWX without Filestore)
    ├── production-ha/             # base + storage-filestore + uploads + proxysql + ssl-redirect
    └── sample-pt-br/              # base + storage-filestore + uploads + proxysql + ssl-redirect + pt_BR localization
```

## Quick Start

1. Generate a gitignored local overlay populated from `0-infra/envs.sh`:
   ```bash
   ./k8s/create-overlay.sh
   ```
   Optional toggles before running: `STORAGE_TYPE=filestore|regional-pd|nfs-ganesha`, `ENABLE_UPLOADS=true`, `ENABLE_PROXYSQL=true|false` (defaults to `true` for `DB_TYPE=mysqli` and `false` for `DB_TYPE=pgsql`), `ENABLE_SSL_REDIRECT=true`.

> **Note on `storage-nfs-ganesha`:** This component runs `registry.k8s.io/sig-storage/nfs-provisioner` (`NFS-Ganesha`) backed by a Regional Replicated Persistent Disk to provide `ReadWriteMany` shares without Cloud Filestore. Because NFS-Ganesha `FSAL_VFS` calls `open_by_handle_at()`, it requires `CAP_DAC_READ_SEARCH` and `seccompProfile: Unconfined`, so it targets **GKE Standard** clusters only (blocked on GKE Autopilot). Moodle web and upload pods themselves remain 100% rootless (`UID 1000`, `readOnlyRootFilesystem: true`).

2. Preview the rendered YAML manifests:
   ```bash
   kubectl kustomize k8s/overlays/local
   ```

3. Apply to GKE:
   ```bash
   kubectl apply -k k8s/overlays/local
   ```

Or copy any overlay under `k8s/overlays/` (`default`, `regional-pd`, `gke-standard-nfs-ganesha`, `production-ha`, `sample-pt-br`), replace the `<YOUR-...>` placeholders via Kustomize patches/images, and deploy directly with `kubectl apply -k`.
