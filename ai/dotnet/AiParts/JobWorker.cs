using System.Data.Common;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;

namespace AiParts;

/// <param name="Problem">Null when it went well, otherwise a word from a fixed list.</param>
/// <param name="Save">Writes the result, in the same transaction as the word "done". After an error of the database it is called again.</param>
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

    /// <summary>How often an idle worker looks for a job: "00:00:02". A number alone means days in .NET.</summary>
    public TimeSpan Poll { get; set; } = TimeSpan.FromSeconds(2);

    /// <summary>Much shorter than the two minutes in the statement "recover".</summary>
    public TimeSpan Heartbeat { get; set; } = TimeSpan.FromSeconds(10);
}

/// <summary>Takes jobs from the queue. It can run in every copy of the application.</summary>
public sealed partial class JobWorker(
    JobTable queue, JobKinds kinds, IServiceScopeFactory scopes, IOptionsMonitor<JobSettings> settings, ILogger<JobWorker> logger) : BackgroundService
{
    private readonly TimeSpan _poll = settings.CurrentValue.Poll, _heartbeat = settings.CurrentValue.Heartbeat;

    protected override Task ExecuteAsync(CancellationToken stoppingToken) =>
        Task.WhenAll(Enumerable.Range(0, settings.CurrentValue.Workers).Select(_ => WorkAsync(stoppingToken)).Append(RepairAsync(stoppingToken)));

    private async Task WorkAsync(CancellationToken stopping)
    {
        while (!stopping.IsCancellationRequested)
        {
            try
            {
                if (!settings.CurrentValue.Paused && await queue.ClaimAsync(kinds.Names, stopping) is { } job) await RunAsync(job, stopping);
                else await Task.Delay(_poll, stopping);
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
            var handler = scope.ServiceProvider.GetRequiredKeyedService<IJobHandler>(job.Kind);
            var result = await handler.RunAsync(job, text => Volatile.Write(ref step, text), both.Token);
            // From here on nothing cancels it: the work is done and paid for.
            using var last = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            if (await SaveAsync(job, result, last.Token)) Finished(job.Id, job.Kind, result.Problem ?? "done");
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

    /// <summary>Twice, because a database that moves to another server breaks a connection once, and the result is paid for.</summary>
    private async Task<bool> SaveAsync(Job job, JobResult result, CancellationToken cancel)
    {
        try
        {
            return await queue.FinishAsync(job, result.Problem, result.Save, cancel);
        }
        catch (DbException error)
        {
            QueueProblem(error);
            await Task.Delay(TimeSpan.FromSeconds(1), cancel);
            return await queue.FinishAsync(job, result.Problem, result.Save, cancel);
        }
    }

    private async Task BeatAsync(Job job, Func<string> step, CancellationTokenSource lost, CancellationToken done)
    {
        while (!done.IsCancellationRequested)
        {
            await Task.Delay(_heartbeat, done).ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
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

/// <summary>The kinds that have a handler in this version of the application.</summary>
public sealed record JobKinds(IReadOnlyCollection<string> Names);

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
        services.AddOptions<JobSettings>().Bind(section, options => options.ErrorOnUnknownConfiguration = true)
            .Validate(jobs => jobs.Workers >= 0 && jobs.Poll > TimeSpan.Zero && jobs.Poll <= TimeSpan.FromMinutes(5), "Workers or Poll is wrong. Poll looks like 00:00:02.")
            .Validate(jobs => jobs.Heartbeat > TimeSpan.Zero && jobs.Heartbeat <= TimeSpan.FromSeconds(40), "Heartbeat has to be 40 seconds or less, such as 00:00:10.")
            .ValidateOnStart();
        services.AddSingleton(_ =>
        {
            var names = services.Where(service => service.IsKeyedService && service.ServiceType == typeof(IJobHandler))
                .Select(service => (string)service.ServiceKey!).Distinct().ToList();
            return names.Find(name => name.Length == 0 || !name.All(c => char.IsAsciiLetterLower(c) || char.IsAsciiDigit(c) || c is '-' or '_')) is { } wrong
                ? throw new InvalidOperationException($"The kind of job '{wrong}' may only have small letters, digits, - and _.")
                : new JobKinds(names);
        });
        services.AddSingleton(provider => new JobTable(provider.GetRequiredService<DbDataSource>(), sql));
        return services.AddHostedService<JobWorker>();
    }
}
