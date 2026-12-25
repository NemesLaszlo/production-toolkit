-- A queue for long work, such as an analysis that takes minutes. The table is the queue: a job survives a restart, several
-- servers can share the work, and "what happened to my job?" is a SELECT. No other service is needed.
--
-- Each block is one statement of the application. :name is a parameter.

-- setup
CREATE TABLE ai_jobs (
    id           uuid PRIMARY KEY,
    kind         text        NOT NULL,
    subject_id   text        NOT NULL,                  -- what the job works on, such as a document
    requested_by text        NOT NULL,                  -- its rights are checked again when the job starts
    status       text        NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'running', 'done', 'failed', 'cancelled')),
    step         text,                                  -- for the progress on the screen
    attempts     int         NOT NULL DEFAULT 0,
    claimed_by   uuid,                                  -- a new value for every run. An old run cannot save anything after a new one has started
    created_at   timestamptz NOT NULL DEFAULT now(),
    started_at   timestamptz,
    heartbeat_at timestamptz,
    finished_at  timestamptz,
    problem      text                                   -- a short reason from a fixed list, never the text of a user
);
CREATE INDEX ai_jobs_open ON ai_jobs (created_at) WHERE status = 'queued';
-- One open job for each subject: a second click finds the first job.
CREATE UNIQUE INDEX ai_jobs_one_open ON ai_jobs (kind, subject_id) WHERE status IN ('queued', 'running');

-- enqueue: no row means that there is an open job already
INSERT INTO ai_jobs (id, kind, subject_id, requested_by) VALUES (:id, :kind, :subject_id, :requested_by)
ON CONFLICT (kind, subject_id) WHERE status IN ('queued', 'running') DO NOTHING RETURNING id;

-- claim: only kinds that this version of the application knows, such as 'summary,analysis'. While an update runs, there are two versions.
-- SKIP LOCKED lets several workers ask at the same time. The attempt counts now, so a job that kills the process ends too
UPDATE ai_jobs SET status = 'running', claimed_by = :claim, attempts = attempts + 1, started_at = now(), heartbeat_at = now()
WHERE id = (SELECT id FROM ai_jobs WHERE status = 'queued' AND kind = ANY(string_to_array(:kinds, ',')) ORDER BY created_at LIMIT 1 FOR UPDATE SKIP LOCKED)
RETURNING id, kind, subject_id, requested_by, attempts;

-- heartbeat: every few seconds. No row means: cancelled, or taken over. Stop
UPDATE ai_jobs SET heartbeat_at = now(), step = :step WHERE id = :id AND claimed_by = :claim AND status = 'running' RETURNING id;

-- finish: in the same transaction as the result. No row means that the result must not be saved
UPDATE ai_jobs SET status = :status, problem = :problem, finished_at = now()
WHERE id = :id AND claimed_by = :claim AND status = 'running' AND :status IN ('done', 'failed') RETURNING id;

-- release: the application is being updated. The job goes back into the queue, and this attempt does not count
UPDATE ai_jobs SET status = 'queued', claimed_by = NULL, step = NULL, attempts = attempts - 1
WHERE id = :id AND claimed_by = :claim AND status = 'running' RETURNING id;

-- get: for the progress on the screen. Show it only to people who may see it
SELECT status, step, problem, requested_by FROM ai_jobs WHERE id = :id;

-- running: for the health page. 0 is a good moment for an update
SELECT count(*) FROM ai_jobs WHERE status = 'running';

-- cancel
UPDATE ai_jobs SET status = 'cancelled', finished_at = now() WHERE id = :id AND status IN ('queued', 'running') RETURNING id;

-- expire: every minute, before recover. A job that hangs can still have a heartbeat. Choose more time than all its calls may take together
UPDATE ai_jobs SET status = 'failed', claimed_by = NULL, problem = 'took too long', finished_at = now()
WHERE status = 'running' AND started_at < now() - interval '30 minutes';

-- recover: every minute, and at the start. A worker without a heartbeat is dead
UPDATE ai_jobs SET status = CASE WHEN attempts < 3 THEN 'queued' ELSE 'failed' END, claimed_by = NULL, step = NULL,
    problem = CASE WHEN attempts < 3 THEN NULL ELSE 'stopped too often' END,
    finished_at = CASE WHEN attempts < 3 THEN NULL ELSE now() END
WHERE status = 'running' AND heartbeat_at < now() - interval '2 minutes';

-- clean: every night
DELETE FROM ai_jobs WHERE finished_at < now() - interval '90 days';
