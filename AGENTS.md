# Agent & Coding Configuration Guide (`google/moodle-on-gcp`)

This file configures coding agents working on `google/moodle-on-gcp`.
*(Note: `.jules/sentinel.md` is retained as a historical read-only security journal; do not delete prior entries.)*

---

## 1. Repository Architecture & Current Stack (`main`)

`google/moodle-on-gcp` provisions and deploys a cloud-native, horizontally scalable **Moodle LMS (`v5.2.6`)** on **Google Kubernetes Engine (GKE)** backed by **Cloud SQL for MySQL Enterprise (`MYSQL_8_4`)** or **PostgreSQL (`POSTGRES_16`)**, **Memorystore for Redis / Redis Cluster (`local_redislock`)**, selectable shared storage (**Filestore NFS (`RWX`)** or **Regional Replicated Persistent Disk (`regional-pd`)**), and **Google Cloud CDN (`USE_ORIGIN_HEADERS`)**.

| Directory | Purpose | Key Files |
| :--- | :--- | :--- |
| `0-infra/` | Dual-mode GCP infrastructure: sequential `gcloud` lifecycle scripts (`envs.sh`, `infra-creation.sh`, `infra-pause.sh`, `infra-resume.sh`, `infra-destroy.sh`) and modular CFF-pattern Terraform (`0-infra/terraform/`, supporting Standalone VPC & pre-provisioned Shared VPC + safe teardown). | `0-infra/envs.sh`, `0-infra/infra-creation.sh`, `0-infra/infra-destroy.sh`, `0-infra/terraform/main.tf`, `0-infra/terraform/scripts/teardown.sh` |
| `4-moodle-image-builder/` | Multi-stage Alpine `3.25` + PHP `8.3` + GNU `libiconv 1.18` (`preloadable_libiconv.so`) + Moodle `v5.2.6` + Moosh + `local_redislock` image, NGINX/PHP-FPM templates, modular `/opt/lib/` startup libraries, and coordinated SemVer updater. | `4-moodle-image-builder/Dockerfile.nginx`, `4-moodle-image-builder/base/opt/setup_moodle.sh`, `4-moodle-image-builder/base/opt/lib/01_runtime_config.sh`..`05_redis_muc_and_cron.sh`, `4-moodle-image-builder/scripts/update-moodle-semver.py` |
| `k8s/` | Canonical Kustomize Kubernetes manifests (`base/`, reusable `components/`, ready-to-use `overlays/`) and local overlay generator script. | `k8s/base/moodle-configmap.yaml`, `k8s/base/moodle-deployment.yaml`, `k8s/components/`, `k8s/overlays/`, `k8s/create-overlay.sh` |
| `docs/` | Deployment, storage, Cloud CDN, SSL, Redis, benchmarking, and security guides. | `docs/repository-organization.md`, `docs/install-moodle-nginx.md` |
| `tests/` | Automated syntax, Kustomize rendering, guardrail, behavioral CLI, and container smoke-test suite. | `tests/verify-scripts-and-configs.sh`, `tests/smoke-test-container-image.sh` |

---

## 2. Mandatory Guardrails (Preventing PR #38 Regressions)

Every automated agent **MUST** enforce these rules derived from the 110 inline review comments on PR `#38`:

1. **Preserve `<YOUR-...>` and `<ANGLE_BRACKETS>` Placeholders**:
   - Never replace template placeholders (e.g., `"<YOUR-PROJECT-ID>"`, `"<MOODLE_CLOUD_SQL_PRIVATE_IP>"`, `"<NAME-OF-YOUR-DOMAIN-LIKE-example.com>"`, `"<YOUR-LB-EXTERNAL-IP>"`) in `0-infra/envs.sh` or `k8s/` tracked manifests with hardcoded or dummy values (`moodle-project-12345`, `10.119.0.3`, `moodle.example.com`).
   - Always keep `<YOUR-...>` placeholders wrapped in double quotes in `0-infra/envs.sh` so `source 0-infra/envs.sh` never triggers Bash `<`/`>` redirection errors.
   - Generated environment-specific overlays belong exclusively in the gitignored `k8s/overlays/local/` directory.
2. **Keep Sensitive `REDIS_*_AUTH_STRING` Values Empty in Tracked ConfigMaps**:
   - In `k8s/base/moodle-configmap.yaml`, `REDIS_*_AUTH_STRING` values must remain `''` (and credentials stay in `k8s/base/moodle-secrets.yaml` / `moodle-optional-secrets`).
3. **Preserve `MOODLE_LANGUAGE: 'pt_BR'` in the `sample-pt-br` Overlay**:
   - `k8s/base/moodle-configmap.yaml` uses `'en'`, while `k8s/overlays/sample-pt-br/moodle-configmap-patch.yaml` intentionally showcases `'pt_BR'`.
4. **Isolate Upload Pod PVC `subPath` Mounts**:
   - `k8s/base/moodle-deployment.yaml` mounts `subPath: moodleroot-instance1/etc/nginx` and `subPath: moodleroot-instance1/etc/php83`.
   - `k8s/components/uploads/moodle-deployment-uploads.yaml` **MUST** mount `subPath: moodleroot-instance1/etc/nginx-uploads` and `subPath: moodleroot-instance1/etc/php83-uploads` so `setup_moodle.sh`'s `sed -i` overrides (`UPLOAD_MAX_FILESIZE: "10G"`) do not overwrite `php.ini` / `nginx.conf` for the standard web pods on shared storage.
5. **Keep Dynamic `sed -i` Overrides Immediately After `envsubst` in `01_runtime_config.sh`**:
   - In `4-moodle-image-builder/base/opt/lib/01_runtime_config.sh`, the `sed -i` overrides for `PHP_MEMORY_LIMIT`, `UPLOAD_MAX_FILESIZE`, `POST_MAX_SIZE`, `PHP_MAX_EXECUTION_TIME`, `PHP_MAX_INPUT_TIME`, `CLIENT_MAX_BODY_SIZE`, and `PHP_FPM_MAX_CHILDREN` must execute immediately after `envsubst`, before NGINX and PHP-FPM start.
6. **Preserve Moodle 5.1+ `/public` Webroot (`MDL-83424`), Router (`r.php`), and Cloud CDN Headers**:
   - Keep Moodle 5.1+ `/public` auto-detection, `try_files` `/r.php` routing, `location ^~ /localcachedir/` & `location ^~ /dataroot/`, `fastcgi_hide_header Set-Cookie;` on public static loaders, and `Cache-Control: private, no-store, no-cache, must-revalidate` on `/pluginfile.php` & `/draftfile.php`.
7. **Preserve NGINX & PHP-FPM Container Tuning & Guaranteed QoS**:
   - Keep `fastcgi_request_buffering off;`, `fpm-status`/`fpm-ping` loopback ACLs (`allow 127.0.0.1; deny all;`), `Guaranteed` QoS (`1000m`/`2Gi`), and zero-DB-load `/healthz` probes.
8. **Preserve Multi-Stage `gnu-libiconv` (`preloadable_libiconv.so`), Composer, and `local_redislock`**:
   - In `4-moodle-image-builder/Dockerfile.nginx`, keep the `iconv-builder` stage (`libiconv-1.18`), `ENV LD_PRELOAD=/usr/lib/preloadable_libiconv.so`, `composer install --no-dev --classmap-authoritative`, and `local_redislock`.
9. **Keep `PRs` Atomic and Linear on `main`**:
   - Never combine unrelated infrastructure, runtime, and documentation changes into a single monolithic PR. Target `main` directly (`delete_branch_on_merge` is enabled on this repository).
10. **Never Delete `.jules/sentinel.md` Entries**:
    - Treat `.jules/sentinel.md` as read-only historical record; never delete prior entries.
11. **Preserve the Usage Attribution Label and Its Opt-Out**:
    - Keep `goog-packaged-solution=moodle-on-gcp` on every label-capable resource created by `0-infra/terraform/` (module `labels` + provider `default_labels`) and `0-infra/*.sh` (`--labels`, address `--update-labels`, and the Cloud SQL Admin API patch), together with the one-line opt-out (`enable_solution_attribution` / `ENABLE_SOLUTION_ATTRIBUTION`).
    - The label must stay free of personal or customer data, and repository files must not reference internal systems.

---

## 3. Verification & Test Suite (Run Before Every Commit / PR)

Always run these verification commands locally before committing or opening a PR:

```bash
# 1. Validate Bash syntax on all infrastructure & Kustomize overlay generator scripts
bash -n 0-infra/*.sh 0-infra/terraform/scripts/*.sh 4-moodle-image-builder/build-nginx-based-image.sh k8s/create-overlay.sh

# 2. Validate POSIX sh syntax on container entrypoint, startup libraries & build scripts
sh -n 4-moodle-image-builder/scripts/*.sh 4-moodle-image-builder/base/opt/*.sh 4-moodle-image-builder/base/opt/lib/*.sh

# 3. Validate all Kustomize overlays render cleanly
for overlay in k8s/base k8s/overlays/default k8s/overlays/regional-pd k8s/overlays/gke-standard-nfs-ganesha k8s/overlays/production-ha k8s/overlays/sample-pt-br; do
  kubectl kustomize "$overlay" >/dev/null
done

# 4. Run the automated verification and edge-case test suite
./tests/verify-scripts-and-configs.sh

# 5. (Optional, requires Docker or Podman) Build and smoke-test the container image,
#    mandatory when changing 4-moodle-image-builder/Dockerfile.nginx or its Alpine base image
CONTAINER_CLI=podman ./tests/smoke-test-container-image.sh
```
