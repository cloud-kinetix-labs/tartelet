import Foundation

/// Continuous per-job and host resource telemetry, plus step timings, test summaries, hook reports, and fleet snapshots.
public extension ControlCommands {
    enum AnalyticsErrors {
        public static let notFound = ControlErrorCode(
            "notFound", .usage, "No stored job has that ID."
        )
        public static let noSamples = ControlErrorCode(
            "noSamples", .refused, "The job is stored, but no resource samples were recorded for it."
        )
        public static let invalidSince = ControlErrorCode(
            "invalidSince", .usage, "`--since` is not a duration such as 30s, 5m, 1h or 7d."
        )
        public static let malformedReport = ControlErrorCode(
            "malformedReport", .usage, "The hook report is not a valid cache or selective-execution JSON object."
        )
        public static let stdinTooLarge = ControlErrorCode(
            "stdinTooLarge", .refused, "The hook report is larger than 1 MiB, so it was not read."
        )
        public static let invalidGroupBy = ControlErrorCode(
            "invalidGroupBy", .usage, "`--group-by` is not a comma-separated list of repo, workflow, job-name, runner-label, host and hour."
        )
        public static let hostsFile = ControlErrorCode(
            "hostsFile", .usage, "The hosts file that names fleet Macs could not be read."
        )
        public static let unknownHost = ControlErrorCode(
            "unknownHost", .usage, "`--host` names no Mac in the fleet store: give `local` or a name `analytics fleet` stored."
        )
    }

    static let analyticsFilters: [ControlFlag] = [
        ControlFlag("--repo", value: "R", summary: "Only jobs of this repository, as owner/name.", kind: .string),
        ControlFlag("--workflow", value: "W", summary: "Only jobs of this workflow name.", kind: .string),
        ControlFlag("--job-name", value: "N", summary: "Only jobs with this GitHub job name.", kind: .string),
        ControlFlag(
            "--since", value: "DURATION",
            summary: "Only jobs whose last timestamp falls in this window, as 30s, 5m, 1h or 7d.",
            kind: .string
        )
    ]

    /// How often samples are taken, in seconds. Documented on both analytics commands.
    static let telemetryIntervalSeconds = 5
    /// How long samples are kept, in days.
    static let telemetryRetentionDays = 28

    internal static let analytics: [ControlCommand] = [
        ControlCommand(
            ["analytics", "job"],
            arguments: ["JOB"],
            flags: [
                ControlFlag.bool("--series", summary: "Include the time series of samples.")
            ],
            summary: "Resource summary for one stored job.",
            details: "Reads samples taken every \(telemetryIntervalSeconds) seconds while the job's runner VM executed. "
                + "Reports p50/p90/p95/p99 CPU, peak memory, disk and network I/O totals, out-of-memory events, the VM spec, "
                + "sample count and coverage. `--series` adds the time series. Missing metrics are null, never zero. "
                + "Samples are kept for \(telemetryRetentionDays) days beside job history. Changes nothing.",
            result: "{jobID, host, pool?, runner?, sampleCount, coverage?, intervalSeconds, cpu:{p50?,p90?,p95?,p99?}, "
                + "peakMemoryBytes?, diskReadBytes?, diskWriteBytes?, networkRxBytes?, networkTxBytes?, "
                + "outOfMemoryEvents:[{timestamp, detail}], vm:{vcpus?, memoryBytes?}, series?}",
            errors: [AnalyticsErrors.notFound, AnalyticsErrors.noSamples]
        ),
        ControlCommand(
            ["analytics", "host"],
            flags: [
                ControlFlag(
                    "--since", value: "DURATION",
                    summary: "Window to summarise, as 30s, 5m, 1h or 7d. Defaults to 1h.",
                    kind: .string
                )
            ],
            summary: "Host utilization, idle time and queue depth over a window.",
            details: "Reads host samples taken every \(telemetryIntervalSeconds) seconds, including periods with no job running. "
                + "Returns utilization, idle time and queue depth summaries and the series for the window. "
                + "`--since` defaults to 1h. A bad duration exits 2. Samples are kept for \(telemetryRetentionDays) days. Changes nothing.",
            result: "{host, since, intervalSeconds, retentionSeconds, sampleCount, utilization:{p50?,p90?,p95?,p99?}, "
                + "idleSeconds?, queueDepth:{p50?,p90?,p95?,p99?}, series:[{timestamp, utilization?, idle?, queueDepth?, jobRunning}]}",
            errors: [AnalyticsErrors.invalidSince]
        ),
        ControlCommand(
            ["analytics", "steps"],
            flags: analyticsFilters,
            summary: "Per-step duration percentiles, share of job time, and wait decomposition.",
            details: "Reads job names and step timings stored by `history import`. Returns p50/p90 duration and share of job "
                + "time for each step, and flags the slowest steps. Also returns wait decomposition totals and p50/p90 per pool: "
                + "upstream workflow dependency wait, runner-pool queue wait, and VM clone, boot and readiness overhead. "
                + "Parts that cannot be determined are counted as unknown. Filters: `--repo`, `--workflow`, `--job-name`, `--since`. "
                + "A bad `--since` exits 2. Changes nothing.",
            result: "{jobs, filters:{repo?, workflow?, jobName?, since?}, steps:[{name, number, jobs, duration:{p50?,p90?}, "
                + "shareOfJobTime:{p50?,p90?}, slowest}], waits:{macOS:{jobs, upstream, queue, provisioning}, linux:{...}}}",
            errors: [AnalyticsErrors.invalidSince]
        ),
        ControlCommand(
            ["analytics", "tests"],
            flags: analyticsFilters,
            summary: "JUnit failure counts, repeatedly failing tests, slowest tests, and wait decomposition.",
            details: "Reads JUnit summaries stored by `history import` when a job uploaded a test report artifact. Jobs without "
                + "one are counted as having no test data. Returns failure counts, tests that failed in more than one job, and the "
                + "slowest tests across runs. Also returns wait decomposition totals and p50/p90 per pool. "
                + "Filters: `--repo`, `--workflow`, `--job-name`, `--since`. A bad `--since` exits 2. Changes nothing.",
            result: "{jobs, jobsWithTestData, jobsWithoutTestData, filters, total, passed, failed, skipped, "
                + "failures:[{name, failures, jobs}], repeatedlyFailing, slowest:[{name, duration:{p50?,p90?}, runs}], waits}",
            errors: [AnalyticsErrors.invalidSince]
        ),
        ControlCommand(
            ["analytics", "report"],
            summary: "Submit one cache or selective-execution hook report from standard input.",
            details: "Reads one JSON object from standard input. The report is stored only when hooks are opted in for its "
                + "repository (`analytics.hooks.repositories`) or runner template (`analytics.hooks.templates`). "
                + "When a stored job has that ID, template opt-in uses that job's runner name; a claimed template is used only when no stored job has that ID. "
                + "When both settings are empty, the default, nothing is stored and the reply is accepted false with reason hooksDisabled. "
                + "The reply waits for the save: if the analytics store cannot be written, it is accepted true, stored false with reason saveFailed, "
                + "and the report is kept in memory only, until the app quits or the next successful save. "
                + "A cache report needs kind cache, repository, jobID, key, result hit|partial|miss, sizeBytes, restoreSeconds, "
                + "saveSeconds and persistent, and may name step, stepName and template. A selective-execution report needs "
                + "kind selective, repository, jobID and outcome skipped|reduced; reduced also needs testsRun and testsSkipped; "
                + "estimatedSavedSeconds is optional. Unknown fields are dropped. Numbers have limits: jobID up to 2^53-1, "
                + "step up to 10000, sizeBytes up to 100 TB, seconds up to 10000000, testsRun and testsSkipped up to 1000000000. "
                + "Secret-named fields, string values that look like a token or private key, numbers beyond those limits, invalid "
                + "JSON and missing required fields exit 2 with malformedReport and store nothing. The report is never executed "
                + "and cannot write "
                + "outside the analytics store. Workflows may also drop the same JSON as a `.json` file in the cache share folder "
                + "`tartelet-hooks`. A rejected report does not change the job.",
            writes: true,
            result: "{accepted, stored, reason?, kind?, repository?, jobID?}",
            errors: [AnalyticsErrors.malformedReport, AnalyticsErrors.stdinTooLarge]
        ),
        ControlCommand(
            ["analytics", "cache"],
            flags: [
                ControlFlag("--repo", value: "R", summary: "Only reports of this repository, as owner/name.", kind: .string),
                ControlFlag(
                    "--since", value: "DURATION",
                    summary: "Only reports recorded in this window, as 30s, 5m, 1h or 7d.",
                    kind: .string
                )
            ],
            summary: "Cache hit rate, restore and save time, size, and slow setup with a low hit rate.",
            details: "Reads cache hook reports stored locally. Returns hit rate, restore and save time, size, persistent-cache "
                + "hit rate, and jobs whose setup steps are slow with a hit rate below 0.5. Filters: `--repo`, `--since`. "
                + "A bad `--since` exits 2. Reports older than \(telemetryRetentionDays) days are dropped. Changes nothing.",
            result: "{reports, hits, partials, misses, hitRate?, restoreSeconds:{p50?,p90?}, restoreTotalSeconds, "
                + "saveSeconds:{p50?,p90?}, saveTotalSeconds, sizeBytes:{p50?,p90?}, sizeTotalBytes, persistentReports, "
                + "persistentHitRate?, slowSetup:[{repository, jobID, setupSeconds, hitRate}], filters:{repo?, since?}}",
            errors: [AnalyticsErrors.invalidSince]
        ),
        ControlCommand(
            ["analytics", "selective"],
            summary: "Skipped jobs, reduced test runs, estimated time saved, and repositories with no hook data.",
            details: "Reads selective-execution hook reports stored locally. Returns jobs skipped because declared paths were "
                + "unchanged, test runs limited to affected tests with counts run and skipped, and estimated time saved. "
                + "Repositories that have imported jobs but no selective-execution hook data are named unknown. "
                + "Reports older than \(telemetryRetentionDays) days are dropped. Changes nothing.",
            result: "{skippedJobs:[{repository, jobID, step?, stepName?, estimatedSavedSeconds?}], "
                + "reducedRuns:[{repository, jobID, step?, stepName?, testsRun, testsSkipped, estimatedSavedSeconds?}], "
                + "testsRun, testsSkipped, estimatedSavedSeconds?, unknownRepositories:[repository]}"
        ),
        ControlCommand(
            ["analytics", "snapshot"],
            summary: "This host's analytics snapshot for the local fleet store.",
            details: "Exports jobs that ran on this host, their queue wait and duration, resource summaries, and hourly host "
                + "utilization and idle time, each job's VM vCPU count and RAM, and each pool's size and template. "
                + "The snapshot schema is 1. Each job keeps this host, repository and job ID. "
                + "hostID identifies this Mac across renames. The snapshot stays on the local network, "
                + "uses no external hosted service, and includes no secrets, job output or credentials. "
                + "Samples are kept for \(telemetryRetentionDays) days. Changes nothing.",
            result: "{schema, host, hostID, exportedAt, coverage:{from?,to?,jobCount,hostSampleCount}, "
                + "jobs:[{host, repository, jobID, workflow?, jobName?, runnerLabels, runnerName?, pool?, ranHere, "
                + "createdAt, startedAt?, completedAt?, queueWaitSeconds?, durationSeconds?, cpu, cpuPercents, peakMemoryBytes?, "
                + "diskReadBytes?, diskWriteBytes?, networkRxBytes?, networkTxBytes?, vcpus?, memoryBytes?, memoryPressureSamples?}], "
                + "hostHours:[{host, hourStart, hour, utilization?, idleSeconds?, sampleCount}], pools:[{pool, count, maximum?, template?}]}",
            errors: []
        ),
        ControlCommand(
            ["analytics", "fleet"],
            flags: [
                ControlFlag(
                    "--group-by", value: "KEYS",
                    summary: "Comma-separated keys: repo, workflow, job-name, runner-label, host, hour.",
                    kind: .string
                )
            ],
            summary: "Cross-host fleet percentiles, totals, and host coverage.",
            details: "Imports an analytics snapshot from this host and from each Mac named in the local hosts file, "
                + "over ssh on the local network. Jobs are matched across hosts by repository and job ID, so a re-import "
                + "does not duplicate them. Each record keeps its originating host. Returns p50/p90/p95/p99 for queue wait "
                + "and duration, utilization, idle time and job counts. `--group-by` may name repo, workflow, job-name, "
                + "runner-label, host and hour; hour grouping shows demand and queue wait by time of day. "
                + "Each host's last snapshot time and coverage are listed. Host status is ok, unreachable, stale, "
                + "unreachableAndStale or nonLocal. Partial fleet data is labelled partial. A snapshot imported more than 1 hour ago is stale. "
                + "A name in the hosts file that answers with this Mac's own snapshot is not stored. A destination whose ssh goes "
                + "through a proxy or outside the local network is not contacted. A Mac that does not answer within 30 seconds is unreachable. "
                + "Groups that name neither host nor hour leave utilization and idle time null. "
                + "storageProblem says when the fleet store could not be read or saved, else null. "
                + "Uses no external hosted service and includes no secrets.",
            writes: true,
            result: "{partial, staleAfterSeconds, groupBy, hosts:[{name, host?, status, lastSnapshotAt?, coverage?}], "
                + "totals:{jobCount, queueWait, duration, utilization, idleSeconds?, cpu, peakMemoryBytes?}, "
                + "groups:[{repo?, workflow?, jobName?, runnerLabel?, host?, hour?, jobCount, demand, queueWait, duration, "
                + "utilization, idleSeconds?}], storageProblem?}",
            errors: [AnalyticsErrors.invalidGroupBy, AnalyticsErrors.hostsFile]
        ),
        diagnose
    ]

    /// The window `analytics diagnose` reads when `--since` is not given: everything history keeps.
    static let diagnoseDefaultSince = "\(telemetryRetentionDays)d"

    static let diagnose = ControlCommand(
        ["analytics", "diagnose"],
        flags: [
            ControlFlag(
                "--since", value: "DURATION",
                summary: "Only data from this window, as 30s, 5m, 1h or 7d. Defaults to \(diagnoseDefaultSince).",
                kind: .string
            ),
            ControlFlag(
                "--host", value: "NAME",
                summary: "Only advice for this Mac: `local`, or a name `analytics fleet` stored. Filters the fleet store; asks no other Mac.",
                kind: .string
            )
        ],
        summary: "Ranked, advisory recommendations for VM size, pool mix, test selection, caching and time of day.",
        details: "Reads the stored fleet store, this Mac's job history (steps and JUnit summaries) and its cache and "
            + "selective-execution hook reports. It contacts no Mac, imports nothing and changes no setting, pool, VM, "
            + "workflow or repository. Each recommendation has a type, target, evidence, confidence, estimated queue-wait "
            + "and utilization change (null when there is no defensible estimate), and an apply route: `settings set`, "
            + "`allocation apply`, or a workflow pull request. Types: vmRightSize, poolRebalance, timeOfDayShift (fleet store), "
            + "redundantCI, selectiveTests, cacheKey, preinstalledTemplate (this Mac). `coverage` lists every type once as "
            + "recommended, noFinding, or withheld with a reason when its data is missing, stale or too thin. Only hosts whose "
            + "snapshot is fresh are used. Ranked by confidence, then estimated seconds saved. The same stored data gives the "
            + "same reply. `--host` filters by fleet name and is not sent over ssh; this Mac's own types are withheld for "
            + "another host. A bad `--since` exits 2 with invalidSince; an unknown `--host` exits 2 with unknownHost.",
        result: "{since, host?, window:{from?, to?}, hosts:[{name, status, used}], recommendations:[{rank, type, target, summary, "
            + "evidence:[{metric, value}], confidence, estimatedQueueWaitChange?, estimatedUtilizationChange?, "
            + "estimatedSavedSeconds?, changes:[{name, from?, to}], apply:{route, host?, keys, command?}}], "
            + "coverage:[{type, status, reason?, detail}], storageProblem?}",
        errors: [AnalyticsErrors.invalidSince, AnalyticsErrors.unknownHost]
    )
}
