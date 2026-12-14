# Running a benchmark to check the performance

Once your Moodle instance is up and running, there are a set of recommended steps you can take to refine it for a better user experience. The very first one would be running a general performance test to get a sense of the environment's performance.

A good first step towards that is running one of the most utilized and praised plugins ever developed by Moodle community for that purpose: [Moodle Benchmark](https://moodle.org/plugins/report_benchmark).

It does verify, at a high level, the following aspects of the installation.

* Server speed
* Processor speed
* Harddrive speed
* Database speed
* Loading page speed

<p align="left">
    <img src="../img/bench-en1.jpeg">
</p>

Moving forward, we'll describe the steps needed to install and execute the plugin from your Moodle administrative panel.

## 1. Installing the plugin

The easiest way for installing Moodle Benchmark is through adding it directly from the "Moodle Plugins directory", in the administrative panel, as described below.

* Log in as an admin and go to Site administration > Plugins > Install plugins.

* Click the button "Install plugins from Moodle plugins directory".

* Search for "Moodle benchmark" and once you find it, click the Install button then click Continue.

* Confirm the installation request

* Check the plugin validation report

That's it. 

## 2. Running Moodle Benchmark

After the plugin is installed, proceed as follows to get your environment tested. 

* Go to "Site administration" > "Reports" > "Benchmark" > "Start the benchmark" to perform the benchmark. 
  
* The benchmark tests should last less than 1 minute and will be aborted at 2 minutes regardless, revealing whether there are worries on your platform. The lower the score, the better, and if all is green, it generally indicates that our Moodle site should be in good shape.

## 3. Distributed Load Testing with k6 on Cloud Run Jobs

`report_benchmark` measures single-request synthetic latency, not multi-user concurrency. To validate real read and write concurrency (course browsing, Cloud CDN static hits, poll votes, forum replies, activity completion toggles, and 5-question graded quizzes), use the reusable k6 + Cloud Run Jobs suite in [`tests/load/`](../tests/load/README.md).

### Reference Measurements (Moodle 5.2.6, GKE Autopilot, Regional PD, Valkey 8.0 Cluster)

Measured on `us-central1` with Cloud SQL for MySQL 8.4 Enterprise (TLS), Cloud CDN (`USE_ORIGIN_HEADERS`), Memorystore for Valkey 8.0 Cluster (3 shards, 1 replica), and a single Regional Replicated Persistent Disk (`pd-balanced`, `ReadWriteOnce`) pod. All steps below completed with **0.0% HTTP and functional errors**, and every database write (polls, forums, completions, quizzes) was verified directly in MySQL:

| Stage / Pod Size | Load Profile | Measured RPS | P50 / P95 / P99 | Pod CPU / RAM Peak |
| :--- | :--- | ---: | :--- | :--- |
| Baseline (`1 vCPU / 2 GiB`, `pm.max_children=8`) | 15 to 60 VUs (2-5s think) | `6.1 - 6.2 RPS` | `874 ms / 2.76 s / 3.96 s` (at 15 VUs) | `0.98 vCPU / ~0.5 GiB` |
| Vertical max (`30 vCPU / 60 GiB`, `pm.max_children=256`) | 300 VUs (2-5s think, SLO sweet spot) | `173.0 RPS` | `300 ms / 1.16 s / 1.63 s` | `27.8 vCPU / 1.92 GiB` |
| Vertical max (`30 vCPU / 60 GiB`, `pm.max_children=256`) | 500 VUs (2-5s think, CPU ceiling) | `182.6 RPS` | `802 ms / 3.66 s / 5.86 s` | `30.0 vCPU / 3.07 GiB` |
| Vertical max (`30 vCPU / 60 GiB`, `pm.max_children=256`) | 2,000 simultaneous students (20-40s think) | `176.3 RPS` | `846 ms / 5.10 s / 7.07 s` | `30.0 vCPU / 3.29 GiB` |

Key capacity takeaways from these runs:
* **Linear PHP-FPM CPU scaling**: Throughput scaled from `6.21 RPS` at `1 vCPU` to `182.57 RPS` at `30 vCPU` (`~6.1 RPS/vCPU`), while Cloud CDN static responses stayed around `3 ms`, Cloud SQL (`db-custom-32-131072`) peaked at 9 active threads, and Valkey 8.0 Cluster peaked at `23,747 ops/s` (`508 MB` used).
* **GKE Autopilot single-pod ceiling**: The default Autopilot General-Purpose compute class caps a single pod at `30 vCPU`. With Regional PD (`ReadWriteOnce`, 1 pod), that sustains roughly `173 RPS` within a `<1.2s` P95 budget (around `1,700` to `10,000` simultaneous active students depending on click pacing between 10s and 60s).
* **Scaling beyond one pod**: Workloads requiring higher sustained RPS need horizontal pod autoscaling (`HPA`) over `ReadWriteMany` storage (`storage-nfs-ganesha` over Regional PD on GKE Standard, or Cloud Filestore `REGIONAL` / `HIGH_SCALE_SSD` for higher pod counts), plus dual-port ProxySQL (`6033` writer / `6034` reader) and Cloud SQL read replicas as database concurrency grows.

### Reference Measurements (Moodle 5.2.6, GKE Standard, NFS-Ganesha RWX, Dual-Port ProxySQL TLS)

Measured on GKE Standard (`3x n2-standard-8` across 3 zones) with `storage-nfs-ganesha` over Regional PD (`pd-ssd` 200 GB), dual-port ProxySQL (`6033` writer / `6034` reader, TLS end-to-end), Cloud SQL for MySQL 8.4 Enterprise (`db-custom-8-32768` primary + read replica), and Memorystore for Valkey 8.0 Cluster (3 shards, 1 replica):

| Workload Step | Active Moodle Pods (vCPU) | Measured RPS | Read Replica `SELECT` Offload | NFS-Ganesha / ProxySQL CPU Peak |
| :--- | :--- | ---: | ---: | :--- |
| Functional smoke (`1 VU`) | 3 pods (`6 vCPU`) | `0.7 RPS` (`0.0%` err) | `45.6%` | `0.09 vCPU` / `0.05 vCPU` |
| Intensive (`150 VUs`, `2-5s` think) | 6 pods (`12 vCPU`) | `62.9 RPS` (`0.2%` err, `438 ms` P50) | `96.4%` | `0.70 vCPU` / `0.72 vCPU` |
| Intensive (`250 VUs`, `2-5s` think) | 9 pods (`18 vCPU`) | `60.4 RPS` (`0.7%` err, `961 ms` P50) | `96.3%` | `0.74 vCPU` / `0.84 vCPU` |
| Classroom peak (`2,000 VUs`, `20-40s` think) | 9 pods (`18 vCPU`, `99.99%` CPU) | `82.8 RPS` (`1,066` DB writes) | `95.6%` | `1.35 vCPU` / `1.30 vCPU` |

Key takeaways for multi-pod GKE Standard deployments:
* **OPcache and realpath tuning is mandatory over NFS**: Raising `opcache.revalidate_freq=60`, enabling `opcache.enable_file_override=1`, and setting `realpath_cache_size=16384k` cut `moodle-nfs-ganesha` CPU by `64%` (`1.99 vCPU` down to `0.70-1.35 vCPU` at `94-125 MiB` RAM) across 9 rootless pods.
* **Dual-port ProxySQL TLS + Moodle `moodle_read_replica_trait`**: Routing writes and post-write reads to `moodle-proxysql:6033` and read-only queries to `moodle-proxysql:6034` offloaded `95.6%-96.4%` of `SELECT` queries to the Cloud SQL read replica with `0` InnoDB row-lock waits and `5x` backend connection multiplexing (`175` active PHP-FPM workers multiplexed into `70` total Cloud SQL connections).
* **Sizing rule**: Multi-pod GKE Standard over NFS-Ganesha delivered `~4.6 RPS/vCPU` (`~80%` of single-pod local Regional PD efficiency) while enabling multi-zone HPA without Cloud Filestore. For workloads above `~20-24` pods (`>200 RPS`), switch the storage Kustomize component from `storage-nfs-ganesha` to `storage-filestore`.
