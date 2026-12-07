# Security Recommendations & Container Hardening

This repository implements defense-in-depth across the container image, Kubernetes runtime manifests, application configuration, and Google Cloud edge services.

---

## 1. Rootless, Read-Only Container Hardening

Both `k8s/base/moodle-deployment.yaml` and `k8s/components/uploads/moodle-deployment-uploads.yaml` run the Moodle NGINX + PHP-FPM image as a sealed, unprivileged workload:

| Layer | Control | Effect if a shell (`kubectl exec` / `docker exec`) is obtained |
| :--- | :--- | :--- |
| **Container Image** (`Dockerfile.nginx`) | `USER 1000:1000` (`www:www`), no `sudo`, no `vim`, SUID/SGID bits stripped (`chmod a-s`) | Attacker lands as UID `1000` with zero privilege-escalation paths and no package manager or SUID helpers. |
| **Immutable Scripts & Templates** | `/opt`, `/opt/*.sh`, `/opt/lib/*.sh`, `/usr/local/bin/moosh`, and `/usr/share/moodle/templates/` are owned by `root:root` (`0555`/`0444`) | User `www` can execute startup/CLI scripts but cannot tamper with them or inject persistent code into `/opt` or `/usr/local/bin`. |
| **Pod `securityContext`** | `runAsNonRoot: true`, `runAsUser: 1000`, `runAsGroup: 1000`, `fsGroup: 1000`, `fsGroupChangePolicy: OnRootMismatch`, `seccompProfile: RuntimeDefault` | Kubernetes rejects any root container and applies the default kernel syscall filter (`seccomp`). |
| **Container `securityContext`** | `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: [ALL]` | OS root filesystem (`/`, `/usr`, `/bin`, `/etc/passwd`) is mounted read-only; all Linux capabilities are dropped. Only `/tmp` (`emptyDir`) and the explicit Moodle/config PVC subPaths are writable. |
| **Rootless In-Pod Cron** (`/opt/moodle-cron-loop.sh`) | Replaces root `/usr/sbin/crond` + `sudo -u www` with a non-overlapping `flock` POSIX `sh` worker running as UID `1000` | Eliminates root `crond`, works identically with `Regional PD (RWO)` and `Filestore (RWX)`, and is automatically disabled (`MOODLE_ENABLE_IN_POD_CRON: "false"`) on dedicated upload pods. |

### Upgrading Pre-Existing Root-Owned Persistent Volumes

New deployments automatically receive `GID 1000` ownership via `fsGroup: 1000`. On startup, `01_runtime_config.sh` automatically migrates pre-existing `/etc/nginx/nginx.conf`, `/etc/php83/php-fpm.conf`, and `/etc/php83/php-fpm.d/moodle.conf` files from `/var/run` to `/tmp/run` and fails fast with an actionable error if the PVC is not writable by UID `1000`.

If you are upgrading a pre-existing **Filestore NFS** or **Regional PD** volume created by an older root-based image (where `etc/nginx` or `etc/php83` files are owned by `root:root 0644`), run the opt-in one-shot migration Job (`k8s/jobs/migrate-rootless-pvc.yaml`, which runs `/opt/migrate_rootless_pvc.sh` with minimal `CHOWN`/`DAC_OVERRIDE`/`FOWNER` capabilities and auto-deletes after 5 minutes — keeping `moodle-deployment` strictly `PodSecurity: restricted`):

```bash
# 1. For Regional PD (ReadWriteOnce) only, scale the deployment to 0 so the disk can attach to the Job:
kubectl scale deployment/moodle-deployment -n moodle --replicas=0

# 2. Update `image:` (and `claimName: pvc-regional-pd` if using Regional PD) in k8s/jobs/migrate-rootless-pvc.yaml, then run:
kubectl apply -f k8s/jobs/migrate-rootless-pvc.yaml
kubectl wait --for=condition=complete job/moodle-migrate-rootless-pvc -n moodle --timeout=600s
kubectl logs job/moodle-migrate-rootless-pvc -n moodle

# 3. Roll out the rootless image (and scale back to replicas=1 if using Regional PD).
```

The Job adjusts ownership (`1000:1000`), preserves `config.php` (`0444`), migrates both standard (`etc/nginx`, `etc/php83`) and dedicated upload (`etc/nginx-uploads`, `etc/php83-uploads`) configs to `/tmp/run`, and seeds any missing Alpine PHP `conf.d` INIs (`apcu.ini`, `00_pdo.ini`, etc.).

---

## 2. Application & Secret Controls

- **Secrets isolation**: Database credentials (`moodle-externaldb`), Moodle admin password (`moodle-admin-password`), and optional Redis/SMTP/read-replica credentials (`moodle-optional-secrets`) live in Kubernetes `Secret` manifests (never committed in `moodle-configmap.yaml`). `k8s/create-overlay.sh` writes local secret patches with `0600` permissions inside the gitignored `k8s/overlays/local/` directory.
- **Read-only `config.php` (`0444`) & no plaintext secrets**: `DB_READ_REPLICA_PASSWORD` is read dynamically via `getenv()` in `config.php`, `config.php.bak` is deleted immediately after template splicing, and `nginx.conf` blocks `.bak`, `/vendor/`, `composer.json`, `.lock`, and hidden dotfiles (`MDL-69333`).
- **PHP-FPM & Admin GUI guardrails**: `disable_functions = exec,passthru,shell_exec,system`, `allow_url_fopen = off`, `$CFG->preventexecpath = true;`, and `fpm-status`/`fpm-ping` restricted strictly to `127.0.0.1`.
- **Cloud CDN privacy boundaries**: Authenticated endpoints (`/pluginfile.php`, `/draftfile.php`, `/tokenpluginfile.php`, `/webservice/pluginfile.php`, `/repository/`, `/login/`) explicitly emit `Cache-Control: private, no-store, no-cache, must-revalidate` so private course files and student submissions are never cached at the CDN edge.
- **Supply-chain verification**: `MOODLE_SHA256` and `MOOSH_SHA256` verify downloaded archives before extraction, and `Dockerfile.nginx` validates the Composer installer SHA-384 checksum dynamically at build time.
