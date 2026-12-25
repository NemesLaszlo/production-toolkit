-- The same queue as in postgresql.sql, for SQL Server and Azure SQL. The comments there say why.
-- Each block is one statement of the application. @name is a parameter.

-- setup
CREATE TABLE ai_jobs (
    id           uniqueidentifier NOT NULL PRIMARY KEY,
    kind         nvarchar(100)    NOT NULL,
    subject_id   nvarchar(200)    NOT NULL,
    requested_by nvarchar(200)    NOT NULL,
    status       varchar(20)      NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'running', 'done', 'failed', 'cancelled')),
    step         nvarchar(200)    NULL,
    attempts     int              NOT NULL DEFAULT 0,
    claimed_by   uniqueidentifier NULL,
    created_at   datetime2        NOT NULL DEFAULT sysutcdatetime(),
    started_at   datetime2        NULL,
    heartbeat_at datetime2        NULL,
    finished_at  datetime2        NULL,
    problem      nvarchar(200)    NULL
);
CREATE INDEX ai_jobs_open ON ai_jobs (created_at) WHERE status = 'queued';
CREATE UNIQUE INDEX ai_jobs_one_open ON ai_jobs (kind, subject_id) WHERE status IN ('queued', 'running');

-- enqueue: no row means that there is an open job already. The two locks let a second click wait until the first one is saved
INSERT INTO ai_jobs (id, kind, subject_id, requested_by) OUTPUT inserted.id
SELECT @id, @kind, @subject_id, @requested_by WHERE NOT EXISTS (
    SELECT 1 FROM ai_jobs WITH (UPDLOCK, HOLDLOCK) WHERE kind = @kind AND subject_id = @subject_id AND status IN ('queued', 'running'));

-- string_split needs SQL Server 2016 and a database with compatibility level 130 or more.

-- claim
WITH next AS (SELECT TOP (1) * FROM ai_jobs WITH (ROWLOCK, UPDLOCK, READPAST) WHERE status = 'queued' AND kind IN (SELECT value FROM string_split(@kinds, ',')) ORDER BY created_at)
UPDATE next SET status = 'running', claimed_by = @claim, attempts = attempts + 1, started_at = sysutcdatetime(), heartbeat_at = sysutcdatetime()
OUTPUT inserted.id, inserted.kind, inserted.subject_id, inserted.requested_by, inserted.attempts;

-- heartbeat
UPDATE ai_jobs SET heartbeat_at = sysutcdatetime(), step = @step OUTPUT inserted.id
WHERE id = @id AND claimed_by = @claim AND status = 'running';

-- finish
UPDATE ai_jobs SET status = @status, problem = @problem, finished_at = sysutcdatetime() OUTPUT inserted.id
WHERE id = @id AND claimed_by = @claim AND status = 'running' AND @status IN ('done', 'failed');

-- release
UPDATE ai_jobs SET status = 'queued', claimed_by = NULL, step = NULL, attempts = attempts - 1 OUTPUT inserted.id
WHERE id = @id AND claimed_by = @claim AND status = 'running';

-- get
SELECT status, step, problem, requested_by FROM ai_jobs WHERE id = @id;

-- running
SELECT count(*) FROM ai_jobs WHERE status = 'running';

-- cancel
UPDATE ai_jobs SET status = 'cancelled', finished_at = sysutcdatetime() OUTPUT inserted.id
WHERE id = @id AND status IN ('queued', 'running');

-- expire
UPDATE ai_jobs SET status = 'failed', claimed_by = NULL, problem = 'took too long', finished_at = sysutcdatetime()
WHERE status = 'running' AND started_at < dateadd(minute, -30, sysutcdatetime());

-- recover
UPDATE ai_jobs SET status = CASE WHEN attempts < 3 THEN 'queued' ELSE 'failed' END, claimed_by = NULL, step = NULL,
    problem = CASE WHEN attempts < 3 THEN NULL ELSE 'stopped too often' END,
    finished_at = CASE WHEN attempts < 3 THEN NULL ELSE sysutcdatetime() END
WHERE status = 'running' AND heartbeat_at < dateadd(minute, -2, sysutcdatetime());

-- clean
DELETE FROM ai_jobs WHERE finished_at < dateadd(day, -90, sysutcdatetime());
