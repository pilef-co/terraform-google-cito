-- The job history's tables and views. Columns are only ever added: the tables live in customers'
-- projects. ${ds} is project.dataset.

CREATE TABLE IF NOT EXISTS `${ds}.jobs` (
  job_id INT64 NOT NULL,
  run_id INT64,
  run_attempt INT64,
  installation INT64,
  repository STRING,
  workflow STRING,
  job STRING,
  branch STRING,
  repo_labels ARRAY<STRING>,
  labels ARRAY<STRING>,
  conclusion STRING,
  runner STRING,
  preempted BOOL,
  vm STRING,
  zone STRING,
  machine_type STRING,
  provisioning_model STRING,
  image STRING,
  price_per_hour FLOAT64,
  estimated_cost_usd FLOAT64,
  queued_at TIMESTAMP,
  launched_at TIMESTAMP,
  vm_created_at TIMESTAMP,
  started_at TIMESTAMP,
  completed_at TIMESTAMP NOT NULL,
  cpus INT64,
  cpu_percent FLOAT64,
  memory_mb INT64,
  memory_peak_mb INT64,
  oom_kills INT64,
  disk_gb INT64,
  disk_peak_mb INT64,
  team STRING,
  cpu_peak_percent FLOAT64,
  actor STRING,
  actor_type STRING,
  actor_avatar STRING,
  run_number INT64,
  event STRING,
  work_peak_mb INT64,
  tmpfs BOOL,
  cpu_busy_ms ARRAY<INT64>
)
PARTITION BY DATE(completed_at)
CLUSTER BY repository, conclusion
OPTIONS (partition_expiration_days = 400);

ALTER TABLE `${ds}.jobs`
  ADD COLUMN IF NOT EXISTS cpus INT64,
  ADD COLUMN IF NOT EXISTS cpu_percent FLOAT64,
  ADD COLUMN IF NOT EXISTS memory_mb INT64,
  ADD COLUMN IF NOT EXISTS memory_peak_mb INT64,
  ADD COLUMN IF NOT EXISTS oom_kills INT64,
  ADD COLUMN IF NOT EXISTS disk_gb INT64,
  ADD COLUMN IF NOT EXISTS disk_peak_mb INT64,
  ADD COLUMN IF NOT EXISTS team STRING,
  ADD COLUMN IF NOT EXISTS cpu_peak_percent FLOAT64,
  ADD COLUMN IF NOT EXISTS actor STRING,
  ADD COLUMN IF NOT EXISTS actor_type STRING,
  ADD COLUMN IF NOT EXISTS actor_avatar STRING,
  ADD COLUMN IF NOT EXISTS run_number INT64,
  ADD COLUMN IF NOT EXISTS event STRING,
  ADD COLUMN IF NOT EXISTS work_peak_mb INT64,
  ADD COLUMN IF NOT EXISTS tmpfs BOOL,
  ADD COLUMN IF NOT EXISTS cpu_busy_ms ARRAY<INT64>;

CREATE TABLE IF NOT EXISTS `${ds}.job_events` (
  time TIMESTAMP NOT NULL,
  event_id STRING NOT NULL,
  job_id INT64 NOT NULL,
  event STRING NOT NULL,
  severity STRING,
  repository STRING,
  payload JSON
)
PARTITION BY DATE(time)
CLUSTER BY job_id, event
OPTIONS (partition_expiration_days = 400);

CREATE TABLE IF NOT EXISTS `${ds}.job_steps` (
  job_id INT64 NOT NULL,
  run_id INT64,
  run_attempt INT64,
  repository STRING,
  workflow STRING,
  job STRING,
  branch STRING,
  number INT64 NOT NULL,
  name STRING,
  conclusion STRING,
  started_at TIMESTAMP,
  completed_at TIMESTAMP NOT NULL,
  duration_ms INT64,
  cpu_percent FLOAT64,
  cpu_peak_percent FLOAT64,
  iowait_percent FLOAT64,
  memory_peak_mb INT64,
  disk_read_mb FLOAT64,
  disk_write_mb FLOAT64,
  network_rx_mb FLOAT64,
  network_tx_mb FLOAT64,
  bottleneck STRING
)
PARTITION BY DATE(completed_at)
CLUSTER BY job_id, repository
OPTIONS (partition_expiration_days = 400);

CREATE OR REPLACE VIEW `${ds}.jobs_deduped` AS
SELECT * EXCEPT (n),
  TIMESTAMP_DIFF(launched_at, queued_at, MILLISECOND) AS wait_ms,
  TIMESTAMP_DIFF(vm_created_at, launched_at, MILLISECOND) AS launch_ms,
  TIMESTAMP_DIFF(started_at, vm_created_at, MILLISECOND) AS boot_ms,
  TIMESTAMP_DIFF(started_at, queued_at, MILLISECOND) AS queued_ms,
  TIMESTAMP_DIFF(completed_at, started_at, MILLISECOND) AS duration_ms
FROM (
  SELECT *,
    ROW_NUMBER() OVER (
      PARTITION BY job_id, repository, conclusion, completed_at ORDER BY vm IS NULL
    ) AS n
  FROM `${ds}.jobs`
)
WHERE n = 1;

CREATE OR REPLACE VIEW `${ds}.job_events_deduped` AS
SELECT * EXCEPT (n)
FROM (
  SELECT *, ROW_NUMBER() OVER (PARTITION BY job_id, event_id, event, repository, time) AS n
  FROM `${ds}.job_events`
)
WHERE n = 1;

CREATE OR REPLACE VIEW `${ds}.job_steps_deduped` AS
SELECT * EXCEPT (n)
FROM (
  SELECT *, ROW_NUMBER() OVER (PARTITION BY job_id, number, completed_at) AS n
  FROM `${ds}.job_steps`
)
WHERE n = 1;

-- Each step of each workflow's jobs over the last 30 days: how long it takes, and what it waits on
-- most often.
CREATE OR REPLACE VIEW `${ds}.step_durations` AS
SELECT repository, workflow, job, name AS step,
  COUNT(*) AS runs,
  APPROX_QUANTILES(duration_ms, 100)[OFFSET(50)] AS p50_ms,
  APPROX_QUANTILES(duration_ms, 100)[OFFSET(90)] AS p90_ms,
  APPROX_TOP_COUNT(bottleneck, 1)[OFFSET(0)].value AS bottleneck
FROM `${ds}.job_steps_deduped`
WHERE completed_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 30 DAY)
GROUP BY repository, workflow, job, step;
