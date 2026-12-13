# Distributed k6 Load-Testing Suite (Cloud Run Jobs)

This kit benchmarks a live `google/moodle-on-gcp` deployment with realistic mixed read and write traffic using [Grafana k6](https://k6.io/) distributed across Google Cloud Run Jobs.

## How It Improves on Moodle's Stock JMeter Plan

Moodle's built-in `admin/tool/generator/testplan.template.jmx` exercises a single course, one page view, and one forum reply. This k6 suite extends it with:

- **3 weighted student personas** running concurrently across 3 courses (`LOADTEST_1`..`LOADTEST_3`) and 2,000+ disjoint accounts partitioned via `CLOUD_RUN_TASK_INDEX` (zero session-lock collisions):
  - **60% Course Reader**: Login (`logintoken` + bcrypt) -> `/my/` Dashboard -> Course -> Page -> Static asset (Cloud CDN) -> Forum browse -> Participants -> Logout.
  - **25% Interactive Learner**: Login -> Course -> Vote/update Poll (`POST /mod/choice/view.php`) -> Post Forum Reply (`POST /mod/forum/post.php`) -> Toggle Activity Completion (`POST /course/togglecompletion.php`) -> Logout.
  - **15% Exam / Quiz Taker**: Login -> Start 5-question multiple-choice quiz (`POST /mod/quiz/startattempt.php`) -> Answer all 5 questions & finish graded attempt (`POST /mod/quiz/processattempt.php`) -> Logout.
- **Zero PHPUnit dependency**: `seed_loadtest.php` uses native Moodle 5.x runtime APIs (`add_moduleinfo`, `forum_add_discussion`, `question_bank`, `quiz_add_quiz_question`) so it runs directly against production `--no-dev` container images.
- **Measured verification**: every step checks rendered Moodle HTML for errors, records per-journey P50/P95/P99 latency, samples live GKE pod CPU/RAM, PHP-FPM `/fpm-status`, MySQL `SHOW GLOBAL STATUS`, and Memorystore Valkey/Redis Cluster `INFO`, and audits MySQL row-count deltas (`mdl_choice_answers`, `mdl_forum_posts`, `mdl_quiz_attempts`, `mdl_course_modules_completion`).

## Quick Start

> **Warning:** Run this suite only against dedicated staging or benchmark environments, never against production sites.

### 1. Seed Courses, Students, Polls, Forums, and Quizzes

```bash
export PROJECT_ID="<YOUR-PROJECT-ID>"
export REGION="us-central1"
export LOADTEST_PASSWORD="<YOUR-STRONG-TEST-PASSWORD>"

POD="$(kubectl get pods -n moodle -l app.kubernetes.io/name=moodle -o jsonpath='{.items[0].metadata.name}')"

# Optional: run Moodle report_benchmark baseline
kubectl exec -i -n moodle "$POD" -- env RUN_BENCHMARK=1 BENCHMARK_ONLY=1 php83 < tests/load/seed_loadtest.php

# Generate 3 realistic courses with Moodle's official tool_generator
for sn in LOADTEST_1 LOADTEST_2 LOADTEST_3; do
  kubectl exec -n moodle "$POD" -- php83 /moodleroot-instance1/moodle/public/admin/tool/generator/cli/maketestcourse.php \
    --shortname="$sn" --fullname="Load Test Course $sn" --size=S --bypasscheck --quiet
done

# Seed 2,000 unique students + interactive modules and export load-manifest.json
kubectl exec -i -n moodle "$POD" -- env LOADTEST_USERS=2000 LOADTEST_PASSWORD="$LOADTEST_PASSWORD" php83 \
  < tests/load/seed_loadtest.php | tee /tmp/seed_output.log
awk '/---MANIFEST_START---/{flag=1;next}/---MANIFEST_END---/{flag=0}flag' /tmp/seed_output.log > tests/load/load-manifest.json
```

### 2. Prepare a GCS Results Bucket and Build the k6 Cloud Run Job

```bash
export RESULTS_BUCKET="<YOUR-LOADTEST-RESULTS-BUCKET>"
export K6_IMAGE="${REGION}-docker.pkg.dev/${PROJECT_ID}/moodle-filestore/moodle-k6-runner:v1"

gcloud services enable run.googleapis.com --project="$PROJECT_ID"
gcloud storage buckets create "gs://${RESULTS_BUCKET}" --project="$PROJECT_ID" --location="$REGION" --uniform-bucket-level-access

PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"
gcloud storage buckets add-iam-policy-binding "gs://${RESULTS_BUCKET}" \
  --member="serviceAccount:${PROJECT_NUMBER}-compute@developer.gserviceaccount.com" \
  --role="roles/storage.objectAdmin"

gcloud builds submit tests/load --project="$PROJECT_ID" --region="$REGION" --tag="$K6_IMAGE"
gcloud run jobs create moodle-k6-runner \
  --project="$PROJECT_ID" --region="$REGION" --image="$K6_IMAGE" \
  --cpu=4 --memory=4Gi --tasks=1 --parallelism=1 --task-timeout=25m --max-retries=0
```

### 3. Run the 1-VU Functional Smoke Gate, Then Stepped Load Curves

```bash
# 1-VU functional gate: verifies all 3 personas and all 4 MySQL write types
PROJECT_ID="$PROJECT_ID" RESULTS_BUCKET="$RESULTS_BUCKET" USER_PASSWORD="$LOADTEST_PASSWORD" \
  RUN_ID="smoke-01" STAGE_NAME="smoke" TASKS=1 VUS_PER_TASK=1 SMOKE_MODE=true \
  ./tests/load/run_load_step.sh

# Example stepped capacity ramp (300 active VUs with 2-5s intensive think time)
PROJECT_ID="$PROJECT_ID" RESULTS_BUCKET="$RESULTS_BUCKET" USER_PASSWORD="$LOADTEST_PASSWORD" \
  RUN_ID="step-300vus" STAGE_NAME="capacity" TASKS=6 VUS_PER_TASK=50 \
  RAMP_UP=30s HOLD_DURATION=2m RAMP_DOWN=15s THINK_TIME_MIN=2 THINK_TIME_MAX=5 \
  ./tests/load/run_load_step.sh

# Example realistic classroom concurrency run (2,000 simultaneous students, 20-40s think time)
PROJECT_ID="$PROJECT_ID" RESULTS_BUCKET="$RESULTS_BUCKET" USER_PASSWORD="$LOADTEST_PASSWORD" \
  RUN_ID="classroom-2000vus" STAGE_NAME="classroom" TASKS=20 VUS_PER_TASK=100 \
  RAMP_UP=45s HOLD_DURATION=2m30s RAMP_DOWN=15s THINK_TIME_MIN=20 THINK_TIME_MAX=40 \
  ./tests/load/run_load_step.sh
```

> **Note:** Remove the generated `tests/load/load-manifest.json` before committing changes (it is environment-specific and ignored via `.gitignore`).

### 4. Clean Up Load-Test Resources

```bash
gcloud run jobs delete moodle-k6-runner --project="$PROJECT_ID" --region="$REGION" --quiet
gcloud storage rm -r "gs://${RESULTS_BUCKET}" --quiet
```
