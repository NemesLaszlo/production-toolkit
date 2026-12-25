using System.Data.Common;
using System.Text.RegularExpressions;

namespace AiParts;

/// <param name="Id">The number of the job, for the address where its progress is shown.</param>
/// <param name="Kind">Which handler does it.</param>
/// <param name="SubjectId">What it works on, such as a document.</param>
/// <param name="RequestedBy">Check the rights of this person again: hours can lie between the click and the start.</param>
/// <param name="Attempts">1 for the first run.</param>
/// <param name="Claim">New for every run. A run that lost its job cannot save anything.</param>
public sealed record Job(Guid Id, string Kind, string SubjectId, string RequestedBy, int Attempts, Guid Claim);

/// <summary>For the screen. Show it only to people who may see it: compare RequestedBy.</summary>
public sealed record JobState(string Status, string? Step, string? Problem, string RequestedBy);

/// <summary>
/// The table ai_jobs of your own database as a queue. The statements are those of ai/jobs/postgresql.sql or sqlserver.sql. It works
/// with every ADO.NET provider that has a DbDataSource.
/// </summary>
public sealed partial class JobTable
{
    private readonly DbDataSource _database;
    private readonly Dictionary<string, string> _statements = [];

    /// <param name="database">For example NpgsqlDataSource.Create(...) or SqlClientFactory.Instance.CreateDataSource(...).</param>
    /// <param name="sql">The content of the .sql file.</param>
    public JobTable(DbDataSource database, string sql)
    {
        _database = database;
        string? name = null;
        foreach (var line in sql.Split('\n').Select(line => line.TrimEnd('\r')))
        {
            if (BlockName().Match(line) is { Success: true } match) _statements[name = match.Groups[1].Value] = "";
            else if (name is not null && !line.StartsWith("--", StringComparison.Ordinal)) _statements[name] += line + "\n";
        }
    }

    /// <summary>Creates the table. In a real application this belongs into your migrations.</summary>
    public Task SetupAsync(CancellationToken cancel = default) => RunAsync("setup", cancel);

    /// <summary>False when there is an open job for this subject already. Then nothing was saved.</summary>
    /// <param name="id">A new one: Guid.NewGuid().</param>
    /// <param name="kind">The name of the handler.</param>
    /// <param name="subjectId">What it works on, such as a document.</param>
    /// <param name="requestedBy">The person.</param>
    /// <param name="save">What the job needs, in the same transaction: never a job without its data, or data without a job.</param>
    /// <param name="cancel">Stops it.</param>
    public Task<bool> EnqueueAsync(
        Guid id, string kind, string subjectId, string requestedBy, Func<DbTransaction, CancellationToken, Task>? save = null, CancellationToken cancel = default) =>
        TogetherAsync("enqueue", save, cancel, ("id", id), ("kind", kind), ("subject_id", subjectId), ("requested_by", requestedBy));

    public async Task<JobState?> GetAsync(Guid id, CancellationToken cancel = default)
    {
        await using var command = Command("get", null, ("id", id));
        await using var row = await command.ExecuteReaderAsync(cancel);
        return await row.ReadAsync(cancel)
            ? new JobState(row.GetString(0), row.IsDBNull(1) ? null : row.GetString(1), row.IsDBNull(2) ? null : row.GetString(2), row.GetString(3))
            : null;
    }

    /// <summary>A job that is running stops when its worker sends the next heartbeat.</summary>
    public async Task<bool> CancelAsync(Guid id, CancellationToken cancel = default) => await RunAsync("cancel", cancel, ("id", id)) is not null;

    /// <summary>For the health page: 0 is a good moment for an update.</summary>
    public async Task<int> RunningAsync(CancellationToken cancel = default) =>
        Convert.ToInt32(await RunAsync("running", cancel), System.Globalization.CultureInfo.InvariantCulture);

    /// <param name="kinds">Those that this copy has a handler for.</param>
    /// <param name="cancel">Stops it.</param>
    public async Task<Job?> ClaimAsync(IEnumerable<string> kinds, CancellationToken cancel = default)
    {
        var claim = Guid.NewGuid();
        await using var command = Command("claim", null, ("claim", claim), ("kinds", string.Join(',', kinds)));
        await using var row = await command.ExecuteReaderAsync(cancel);
        return await row.ReadAsync(cancel) ? new Job(row.GetGuid(0), row.GetString(1), row.GetString(2), row.GetString(3), row.GetInt32(4), claim) : null;
    }

    /// <summary>False: somebody cancelled the job, or another worker has it. Stop.</summary>
    public async Task<bool> HeartbeatAsync(Job job, string? step, CancellationToken cancel = default) =>
        await RunAsync("heartbeat", cancel, ("id", job.Id), ("claim", job.Claim), ("step", Short(step))) is not null;

    /// <summary>Back into the queue, because the application stops. This attempt does not count.</summary>
    public async Task<bool> ReleaseAsync(Job job, CancellationToken cancel = default) =>
        await RunAsync("release", cancel, ("id", job.Id), ("claim", job.Claim)) is not null;

    /// <summary>The result and "done" are saved together, or neither of them. False: the job is not yours any more, and nothing was saved.</summary>
    /// <param name="job">The job.</param>
    /// <param name="problem">Null when it went well, otherwise a word from a fixed list. Never a text of a user.</param>
    /// <param name="save">Writes the result. Use the connection of this transaction.</param>
    /// <param name="cancel">Stops it.</param>
    public Task<bool> FinishAsync(Job job, string? problem, Func<DbTransaction, CancellationToken, Task>? save = null, CancellationToken cancel = default) =>
        TogetherAsync("finish", save, cancel, ("id", job.Id), ("claim", job.Claim), ("status", problem is null ? "done" : "failed"), ("problem", Short(problem)));

    private async Task<bool> TogetherAsync(
        string name, Func<DbTransaction, CancellationToken, Task>? save, CancellationToken cancel, params (string Name, object? Value)[] parameters)
    {
        await using var connection = await _database.OpenConnectionAsync(cancel);
        await using var transaction = await connection.BeginTransactionAsync(cancel);
        await using var command = Command(name, transaction, parameters);
        if (await command.ExecuteScalarAsync(cancel) is null) return false;
        if (save is not null) await save(transaction, cancel);
        await transaction.CommitAsync(cancel);
        return true;
    }

    /// <summary>Every minute: ends jobs that hang, and puts those of dead workers back into the queue.</summary>
    public async Task RecoverAsync(CancellationToken cancel = default)
    {
        await RunAsync("expire", cancel);
        await RunAsync("recover", cancel);
    }

    /// <summary>Deletes finished jobs that are old.</summary>
    public Task CleanAsync(CancellationToken cancel = default) => RunAsync("clean", cancel);

    /// <summary>The columns of SQL Server have a length. A long name of a file must not stop the heartbeat.</summary>
    private static string? Short(string? text) => text is { Length: > 200 } ? text[..200] : text;

    private async Task<object?> RunAsync(string name, CancellationToken cancel, params (string Name, object? Value)[] parameters)
    {
        await using var command = Command(name, null, parameters);
        return await command.ExecuteScalarAsync(cancel);
    }

    private DbCommand Command(string name, DbTransaction? transaction, params (string Name, object? Value)[] parameters)
    {
        DbCommand command;
        if (transaction is null) command = _database.CreateCommand();
        else (command = transaction.Connection!.CreateCommand()).Transaction = transaction;
        command.CommandText = _statements[name];
        foreach (var (parameterName, value) in parameters)
        {
            var parameter = command.CreateParameter();
            (parameter.ParameterName, parameter.Value) = (parameterName, value ?? DBNull.Value);
            command.Parameters.Add(parameter);
        }
        return command;
    }

    [GeneratedRegex("^-- ([a-z]+)(:|$)")]
    private static partial Regex BlockName();
}
