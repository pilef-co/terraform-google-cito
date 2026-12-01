# Changelog

The module's releases, newest first. [README.md](README.md#versions) names the cito version each
installs.

## v0.2.0 (2026-12-01)

- Installs cito v0.3.0. `size=auto` can pick the machine family, plans a workflow's sizes at
  `cito.yaml`'s `minute_worth`, and may run a job on Spot unless the label sets `spot=false`. The
  job log charts the job's CPU and memory over time.
- The job history table gains the column `cpu_busy_ms`. The upgrade adds it.

## v0.1.0 (2026-11-26)

- First public release. `install.sh` and the panel's upgrade apply the module from this
  repository, at a release's tag.
