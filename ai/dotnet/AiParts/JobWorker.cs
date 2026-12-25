using System.Data.Common;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;

namespace AiParts;

/// <param name="Problem">Null when it went well, otherwise a word from a fixed list.</param>
/// <param name="Save">Writes the result, in the same transaction as the word "done".</param>
public sealed record JobResult(string? Problem = null, Func<DbTransaction, CancellationToken, Task>? Save = null);

/// <summary>Does the jobs of one kind: services.AddKeyedScoped&lt;IJobHandler, SummaryJob&gt;("summary").</summary>
public interface IJobHandler
{
    /// <param name="job">Check the rights of job.RequestedBy first.</param>
    /// <param name="progress">Tells the person who waits what happens now: "reading", "writing".</param>
    /// <param name="cancel">The job was cancelled, or the application stops. Give it to every call.</param>
    Task<JobResult> RunAsync(Job job, Action<string> progress, CancellationToken cancel);
}

public sealed class JobSettings
{
    /// <summary>Jobs at the same time in one copy of the application. 0: this copy only takes orders.</summary>
    public int Workers { get; set; } = 2;

    /// <summary>Takes no new jobs, and finishes the running ones. Can be changed while the application runs.</summary>
    public bool Paused { get; set; }

    /// <summary>How often an idle worker looks for a job.</summary>
    public TimeSpan Poll { get; set; } = TimeSpan.FromSeconds(2);

    /// <summary>Much shorter than the two minutes in the statement "recover".</summary>
    public TimeSpan Heartbeat { get; set; } = TimeSpan.FromSeconds(10);
}

/// <summary>Takes jobs from the queue. It can run in every copy of the application.</summary>
public sealed partial class JobWorker(JobTable queue, IServiceScopeFactory scopes, IOptionsMonitor<JobSettings> settings, ILogger<JobWorker> logger)
    : BackgroundService
{
    protected override Task ExecuteAsync(CancellationToken stoppingToken) =>
        Task.WhenAll(Enumerable.Range(0, settings.CurrentValue.Workers).Select(_ => WorkAsync(stoppingToken)).Append(RepairAsync(stoppingToken)));

    private async Task WorkAsync(CancellationToken stopping)
    {
        while (!stopping.IsCancellationRequested)
        {
            try
            {
                if (!settings.CurrentValue.Paused && await queue.ClaimAsync(stopping) is { } job) await RunAsync(job, stopping);
                else await Task.Delay(settings.CurrentValue.Poll, stopping);
            }
            catch (Exception) when (stopping.IsCancellationRequested)
            {
                return;
            }
            catch (Exception error)
            {
                // The database does not answer. The next minute may be better.
                QueueProblem(error);
                await Task.Delay(TimeSpan.FromSeconds(10), stopping).ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
            }
        }
    }

    private async Task RunAsync(Job job, CancellationToken stopping)
    {
        using var lost = new CancellationTokenSource();
        using var done = new CancellationTokenSource();
        using var both = CancellationTokenSource.CreateLinkedTokenSource(stopping, lost.Token);
        var step = "";
        var heartbeat = BeatAsync(job, () => Volatile.Read(ref step), lost, done.Token);
        var problem = "error";
        try
        {
            await using var scope = scopes.CreateAsyncScope();
            var result = scope.ServiceProvider.GetKeyedService<IJobHandler>(job.Kind) is { } handler
                ? await handler.RunAsync(job, text => Volatile.Write(ref step, text), both.Token)
                : new JobResult("unknown kind");
            // From here on nothing cancels it: the work is done and paid for.
            using var last = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            if (await queue.FinishAsync(job, result.Problem, result.Save, last.Token)) Finished(job.Id, job.Kind, result.Problem ?? "done");
            else Lost(job.Id, job.Kind);
            return;
        }
        catch (Exception) when (lost.IsCancellationRequested)
        {
            Lost(job.Id, job.Kind);
            return;
        }
        catch (Exception) when (stopping.IsCancellationRequested)
        {
            problem = null;
        }
        catch (Exception error)
        {
            if (error is ModelCallException { Problem: var kind }) problem = kind.ToString();
            Failed(error, job.Id, job.Kind);
        }
        finally
        {
            await done.CancelAsync();
            await heartbeat;
        }

        // Not with the token of the application, which is cancelled when it stops. If this fails too, another worker repairs it.
        using var write = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        if (problem is null) await queue.ReleaseAsync(job, write.Token);
        else await queue.FinishAsync(job, problem, cancel: write.Token);
    }

    private async Task BeatAsync(Job job, Func<string> step, CancellationTokenSource lost, CancellationToken done)
    {
        while (!done.IsCancellationRequested)
        {
            await Task.Delay(settings.CurrentValue.Heartbeat, done).ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
            if (done.IsCancellationRequested) return;
            try
            {
                if (await queue.HeartbeatAsync(job, step(), done)) continue;
                await lost.CancelAsync();
                return;
            }
            catch (Exception) when (done.IsCancellationRequested)
            {
                return;
            }
            catch (Exception error)
            {
                QueueProblem(error); // one missing heartbeat is no reason to stop
            }
        }
    }

    private async Task RepairAsync(CancellationToken stopping)
    {
        for (var minute = 0; !stopping.IsCancellationRequested; minute++)
        {
            try
            {
                await queue.RecoverAsync(stopping);
                if (minute % 60 == 0) await queue.CleanAsync(stopping);
            }
            catch (Exception error) when (!stopping.IsCancellationRequested)
            {
                QueueProblem(error);
            }
            catch (Exception)
            {
                return;
            }
            await Task.Delay(TimeSpan.FromMinutes(1), stopping).ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
        }
    }

    [LoggerMessage(Level = LogLevel.Information, Message = "Job {Id} ({Kind}): {Result}")]
    private partial void Finished(Guid id, string kind, string result);

    [LoggerMessage(Level = LogLevel.Information, Message = "Job {Id} ({Kind}) was cancelled, or belongs to another worker now. Nothing was saved")]
    private partial void Lost(Guid id, string kind);

    [LoggerMessage(Level = LogLevel.Error, Message = "Job {Id} ({Kind}) failed")]
    private partial void Failed(Exception error, Guid id, string kind);

    [LoggerMessage(Level = LogLevel.Warning, Message = "The table of jobs does not answer")]
    private partial void QueueProblem(Exception error);
}

public static class JobSetup
{
    /// <summary>Needs a DbDataSource in the services, and one IJobHandler for each kind.</summary>
    /// <param name="services">The services of the application.</param>
    /// <param name="section">See <see cref="JobSettings"/>.</param>
    /// <param name="database">"postgresql" or "sqlserver": the file of ai/jobs that is built into this assembly.</param>
    public static IServiceCollection AddJobs(this IServiceCollection services, IConfiguration section, string database)
    {
        using var file = typeof(JobTable).Assembly.GetManifestResourceStream($"jobs.{database}.sql")
            ?? throw new ArgumentException($"There are no statements for '{database}'.", nameof(database));
        var sql = new StreamReader(file).ReadToEnd();
        services.Configure<JobSettings>(section);
        services.AddSingleton(provider => new JobTable(provider.GetRequiredService<DbDataSource>(), sql));
        return services.AddHostedService<JobWorker>();
    }
}
