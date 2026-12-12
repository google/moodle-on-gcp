# Modern Moodle on Google Cloud Platform (GCP)

**Welcome to a modern version of Moodle on GCP!**

<p align="center">
    <img src="img/moodle-gcp.png">
</p>

This repo groups a set of resources designed by Google Cloud's Engineers specialized in Education that allows organizations to deploy [Moodle](https://moodle.com/) on top of GCP's high-scalable services, unlocking the prime benefits of a modern cloud-native architecture (based on containers and [Kubernetes](https://kubernetes.io/)) for one of the most utilized eLearning platforms around the World.

Below you can find the documentation that outlines all the different aspects related to the solution, like installation, details about tests and performance, initial vision about costs, and so on.

## Documentation

### Basic installation 

1. [Project Overview](docs/project-overview.md)
2. [Architecture](docs/architecture.md)
3. [Repository organization](docs/repository-organization.md)
4. [Deployment](docs/deployment.md)
   1. [Pre-requisites](docs/pre-requisites.md)
   2. [File "env.sh"](docs/file-env-sh.md)
   3. [Choosing and configuring storage (Filestore vs. Regional Replicated Persistent Disk)](docs/choosing-and-configuring-storage.md)
   4. [Deploying infrastructure (`gcloud` scripts)](docs/deploying-infrastructure.md) & [Modular Terraform (CFF pattern, Standalone & Shared VPC)](0-infra/terraform/README.md)
   5. [Deploying persistent volume](docs/deploying-persistent-volume.md)
   6. [Deploying Moodle's namespace](docs/deploying-namespace.md)
   7. [Deploying a persistent volume claim](docs/deploying-persistent-volume-claim.md)
   8. [Building Moodle's container image](docs/building-moodle-image.md)
   9. [Deploying Moodle with Kustomize (`k8s/`, Recommended)](k8s/README.md) & [NGINX + PHP 8.3 deployment guide](docs/install-moodle-nginx.md)
   10. [Deploying backend config](docs/deploying-backend-config.md)
   11. [Configuring Cloud CDN and dedicated upload pods](docs/configuring-cloud-cdn.md)
   12. [Configuring SSL and forcing HTTPS redirect](docs/provisioning-certificate-forcing-https.md)
   13. [Deploying ingress](docs/deploying-ingress.md)
       1.  [Google Cloud Load Balancer](docs/deploying-ingress-cloud-load-balancer.md)
       2.  [NGINX](docs/deploying-ingress-nginx.md)
   14. [Enabling horizontal scalability for Pods (HPA)](docs/enabling-hpa.md)
5. [Configuring Redis Cache with Moodle](docs/configuring-redis-cache-with-moodle.md)
6. [Running a benchmark to check the performance](docs/moodle-report-benchmark.md)

### Post-installation

* [Update environment variables values and upgrade the pods](docs/post-installation-values-update.md)
* [Migration recommendations](docs/migration-recommendations.md)
* [Security recommendations](docs/security-recommendations.md)

## Usage attribution

Resources created by the Terraform stack in [`0-infra/terraform/`](0-infra/terraform/README.md) and by the `gcloud` scripts in [`0-infra/`](0-infra/) carry the label `goog-packaged-solution=moodle-on-gcp`, which lets Google measure adoption of this solution. The label carries no personal or customer data.

To opt out, set `enable_solution_attribution = false` in your Terraform variables, or `ENABLE_SOLUTION_ATTRIBUTION="false"` in [`0-infra/envs.sh`](0-infra/envs.sh). The Terraform Google provider also adds `goog-terraform-provisioned=true` on its own; set `add_terraform_attribution_label = false` in the provider block to remove it as well.
