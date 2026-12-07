# Updating Environment Variables and Upgrading Pods

This guide walks through updating Moodle configuration values (ConfigMap or Secrets) and applying the changes to your running Google Kubernetes Engine (GKE) deployment.

> This document assumes that the working machine from where you are running commands has access to the GKE control plane.

## 1. Updating ConfigMap Values (`k8s/`)

1. Edit your overlay ConfigMap patch under `k8s/overlays/local/` (or `k8s/base/moodle-configmap.yaml` / `k8s/components/uploads/moodle-configmap-uploads.yaml` if applying a built-in overlay) and re-apply with Kustomize:

```bash
kubectl apply -k k8s/overlays/local
```

2. Note that Moodle's `config.php` is generated on first install and stored on the persistent volume (`$MOODLE_PATH/config.php`). If you are changing runtime PHP or NGINX limits (`PHP_MEMORY_LIMIT`, `PHP_UPLOAD_MAX_FILESIZE`, `PHP_POST_MAX_SIZE`, `NGINX_CLIENT_MAX_BODY_SIZE`), those are re-applied automatically from the ConfigMap every time a pod starts.

3. If you are changing database, Redis, or `wwwroot` parameters after initial installation, also update `$MOODLE_PATH/config.php` on the shared volume (or remove `$MOODLE_DATAROOT_PATH/.moodle-installed` only if you intend to re-run config initialization).

## 2. Restarting Pods to Pick Up Updated Configuration

After applying ConfigMap or Secret changes, trigger a rolling restart of the Moodle deployment:

```bash
kubectl rollout restart deployment/moodle -n moodle
kubectl rollout status deployment/moodle -n moodle
```
