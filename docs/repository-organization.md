# Repository organization

This repository groups infrastructure scripts, container image build assets, and composable Kustomize Kubernetes manifests so organizations can deploy **Modern Moodle on Google Cloud (GKE)** cleanly and reproducibly.

---

## `0-infra/`

First step to perform. Shell scripts that provision and manage Moodle's underlying Google Cloud infrastructure:
* [`envs.sh`](../0-infra/envs.sh): Environment variables consumed by all infrastructure scripts and `k8s/create-overlay.sh`.
* [`infra-creation.sh`](../0-infra/infra-creation.sh): Provisions VPC, Cloud NAT, GKE (`autopilot` or `standard`), Cloud SQL (`MYSQL_8_4` or `POSTGRES_16`), Memorystore for Redis / Redis Cluster, Filestore or Regional Replicated Persistent Disk, Artifact Registry, and an optional Jumpbox.
* [`infra-pause.sh`](../0-infra/infra-pause.sh) / [`infra-resume.sh`](../0-infra/infra-resume.sh) / [`infra-destroy.sh`](../0-infra/infra-destroy.sh): Lifecycle management scripts for pausing, resuming, or tearing down non-production environments.
* [`terraform/`](../0-infra/terraform/README.md): Modular Terraform implementation following Cloud Foundation Fabric (CFF) conventions (`modules/network`, `modules/gke`, `modules/database`, `modules/redis`, `modules/storage`, `modules/platform`), supporting both Standalone VPC and pre-provisioned Shared VPC (`network_mode = "standalone" | "shared_vpc"`), plus `scripts/preflight-shared-vpc.sh`, `scripts/teardown.sh`, and offline `tests/moodle_infra.tftest.hcl`.

---

## `4-moodle-image-builder/`

Container image build pipeline for Alpine + NGINX + PHP 8.3 FPM + GNU `libiconv` + Moodle + Moosh:
* [`build-nginx-based-image.sh`](../4-moodle-image-builder/build-nginx-based-image.sh): Triggers Google Cloud Build to build and push the Moodle runtime image into Artifact Registry.
* [`cloudbuild-nginx.yaml`](../4-moodle-image-builder/cloudbuild-nginx.yaml): Cloud Build specification.
* [`Dockerfile.nginx`](../4-moodle-image-builder/Dockerfile.nginx): Multi-stage Alpine + NGINX + PHP-FPM Moodle runtime image.
* [`base/opt/setup_moodle.sh`](../4-moodle-image-builder/base/opt/setup_moodle.sh) & `base/opt/lib/`: Modular POSIX `sh` startup pipeline (`01_runtime_config.sh`, `02_moodle_install.sh`, `03_moodle_autoupgrade.sh`, `04_moosh_and_plugins.sh`, `05_redis_muc_and_cron.sh`).
* [`scripts/update-moodle-semver.py`](../4-moodle-image-builder/scripts/update-moodle-semver.py): Coordinated Moodle SemVer and compatibility-gated Alpine updater.

---

## `k8s/` (Kustomize Manifests)

All Kubernetes manifests are consolidated under [`k8s/`](../k8s/README.md) using native **Kustomize** (`kubectl apply -k`) with a single base, opt-in components, and ready-to-use overlays:

* [`k8s/create-overlay.sh`](../k8s/create-overlay.sh): Generates a gitignored local overlay at `k8s/overlays/local/` populated from `0-infra/envs.sh`.
* [`k8s/base/`](../k8s/base/): Single source of truth for core workloads:
  * [`namespace.yaml`](../k8s/base/namespace.yaml): Creates the `moodle` namespace.
  * [`moodle-configmap.yaml`](../k8s/base/moodle-configmap.yaml): Single source of truth for all Moodle environment variables.
  * [`moodle-secrets.yaml`](../k8s/base/moodle-secrets.yaml): Kubernetes Secrets (`moodle-admin-password`, `moodle-externaldb`, `moodle-optional-secrets`).
  * [`moodle-deployment.yaml`](../k8s/base/moodle-deployment.yaml): Moodle web Deployment (`Guaranteed` QoS, 3-zone spread, zero-DB `/healthz` probes, `preStop` draining).
  * [`moodle-service.yaml`](../k8s/base/moodle-service.yaml): Container-native NEG `ClusterIP` Service linked to `ingress-backendconfig`.
  * [`backendconfig.yaml`](../k8s/base/backendconfig.yaml): Cloud Load Balancer `BackendConfig` with Cloud CDN (`USE_ORIGIN_HEADERS`) and health checks.
  * [`ingress.yaml`](../k8s/base/ingress.yaml): GCE External Ingress routing traffic to `moodle`.
  * [`hpa.yaml`](../k8s/base/hpa.yaml): HorizontalPodAutoscaler (`autoscaling/v2`, 3–9 replicas).
* [`k8s/components/`](../k8s/components/): Opt-in Kustomize Components:
  * `storage-filestore/`: Cloud Filestore NFS `PersistentVolume` + `PersistentVolumeClaim` (`ReadWriteMany`).
  * `storage-regional-pd/`: Regional Replicated Persistent Disk `StorageClass` + `PV` + `PVC` (`ReadWriteOnce`, automatically sets `replicas: 1`, `Recreate` strategy, and removes HPA).
  * `storage-nfs-ganesha/`: In-cluster NFS-Ganesha `ReadWriteMany` dynamic provisioner over Regional Replicated PD (`GKE Standard` only, `CAP_DAC_READ_SEARCH` on the NFS server pod while Moodle pods stay rootless and preserve `replicas: 3` + `HPA` without Cloud Filestore).
  * `uploads/`: Dedicated streaming upload pods (`moodle-configmap-uploads` with 7 upload overrides, `moodle-deployment-uploads` with isolated `etc/nginx-uploads` & `etc/php83-uploads` `subPath`s and 15 GiB disk-backed `/tmp`, `Service`, `BackendConfig` with CDN disabled, `HPA`, and Ingress path patch for `/repository/repository_ajax.php`, `/repository/draftfiles_ajax.php`, and `/webservice/upload.php`).
  * `proxysql/`: ProxySQL `2.7.1` TLS MySQL connection multiplexer (enabled by default for MySQL overlays, patches Moodle pods to `moodle-proxysql:6033`, supports `caching_sha2_password`, Cloud SQL `ENCRYPTED_ONLY` TLS, and optional Read Replica `hostgroup 20` splitting).
  * `ssl-redirect/`: `ManagedCertificate` + `FrontendConfig` (HTTP→HTTPS `301` redirect) + Ingress annotations patch.
  * `ingress-nginx/`: Optional OSS NGINX Ingress Controller alternative replacing GCE Ingress.
* [`k8s/overlays/`](../k8s/overlays/): Ready-to-deploy compositions (`default`, `regional-pd`, `gke-standard-nfs-ganesha`, `production-ha`, `sample-pt-br`).

### `moodle-configmap.yaml` Environment Variables Reference

  - `MOODLE_URL`: The Moodle archive URL, **which deploys the 5.2.6 version by default**.
  - `MOODLE_SHA256`: Optional SHA-256 checksum for verifying the downloaded Moodle archive before extraction.
  - `MOODLE_AUTOUPGRADE`: Declarative core auto-upgrade toggle (**defaults to `'false'`** to avoid unexpected plugin conflicts). When set to `'true'`, updating `MOODLE_URL` (and `MOODLE_SHA256`) in `moodle-configmap` causes a single leader pod to download, stage, preserve `config.php` and non-core plugins, atomically swap the Moodle tree, run `admin/cli/upgrade.php`, and record the reconciled state in `moodledata/.moodle-version-state` without entering a boot loop.
  - `MOOSH_URL`: The Moosh archive URL (**deploys `1.51+`**).
  - `MOOSH_SHA256`: Optional SHA-256 checksum for verifying the downloaded Moosh archive before extraction.
  - `LANG` / `LANGUAGE` / `MOODLE_LANGUAGE`: Locale and Moodle language (**defaults to `en_US.UTF-8` / `en`**; see `k8s/overlays/sample-pt-br/` for Brazilian Portuguese).
  - `SITE_URL`: Public Moodle URL (e.g., `https://moodle.example.com`).
  - `MOODLE_ROOT_PATH` / `MOODLE_DATAROOT_PATH` / `MOODLE_PATH`: Shared storage root, `moodledata`, and `moodle` directories.
  - `DB_TYPE`: Database driver (`mysqli` for Cloud SQL MySQL 8.4 or `pgsql` for Cloud SQL PostgreSQL / AlloyDB).
  - `DB_HOST` / `DB_HOST_PORT` / `DB_NAME` / `DB_USER` / `DB_PREFIX`: Database connection parameters (`DB_PASS` comes from Secret `moodle-externaldb`).
  - `MOODLE_SITENAME` / `MOODLE_SITESUMMARY` / `MOODLE_USERNAME` / `MOODLE_EMAIL`: Initial site metadata (`MOODLE_SITENAME` **defaults to `'Moodle 5.2.6 On GKE'`**; `MOODLE_PASSWORD` comes from Secret `moodle-admin-password`).
  - `DB_READ_REPLICA_*`: Optional read replica connection details (`DB_READ_REPLICA_PASSWORD` comes from `moodle-optional-secrets`).
  - `REDIS_SESSION_ID_*` / `REDIS_APP_*` / `REDIS_SESSION_*` / `REDIS_LOCK_*`: Memorystore for Redis endpoints for sessions, MUC caches, and `local_redislock` (`*_AUTH_STRING` secrets come from `moodle-optional-secrets`).
  - `SSLPROXY`: Enables reverse-proxy HTTPS termination behind Cloud Load Balancer (**defaults to `'true'`**).
  - `NOEMAIL_EVER` / `SMTP_*` / `MOODLE_MAIL_*`: Outgoing email settings (`SMTP_PASSWORD` comes from `moodle-optional-secrets`).

---

## `tests/`

* [`verify-scripts-and-configs.sh`](../tests/verify-scripts-and-configs.sh): Validates shell syntax, YAML schemas, Kustomize overlay rendering (`kubectl kustomize`), security/performance invariants, declarative `MOODLE_AUTOUPGRADE` reconciliation, and mocked-CLI script behavior.
* [`smoke-test-container-image.sh`](../tests/smoke-test-container-image.sh): Builds `Dockerfile.nginx` locally with Docker/Podman and verifies PHP extensions, GNU libiconv `//TRANSLIT`, `nginx -t`, and `php-fpm83 -t`.
* [`load/`](../tests/load/README.md): Reusable distributed load-testing suite (`seed_loadtest.php`, `moodle-loadtest.js`, Cloud Run Jobs `Dockerfile` + `entrypoint.sh`, `run_load_step.sh`, and `aggregate_k6.py`) exercising realistic read/write Moodle personas (course browsing, Cloud CDN assets, poll votes, forum replies, activity completion, and 5-question quizzes).
