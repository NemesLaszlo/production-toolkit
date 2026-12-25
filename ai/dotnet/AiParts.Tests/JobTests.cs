using System.Data.Common;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Npgsql;

namespace AiParts.Tests;

/// <summary>The real worker with real databases. tests/ai/jobs.sh starts them and sets the variables. Without them these tests are skipped.</summary>
public sealed class JobTests : IAsyncLifetime
{
    private static readonly TimeSpan Patience = TimeSpan.FromSeconds(20);
    private static CancellationToken Cancel => TestContext.Current.CancellationToken;

    private readonly string? _kind = Environment.GetEnvironmentVariable("AI_TEST_DATABASE");
    private DbDataSource _database = null!;
    private JobTable _queue = null!;

    /// <summary>Does what the test wants, and remembers what it saw.</summary>
    private sealed class Handler : IJobHandler
    {
        public Func<Job, Action<string>, CancellationToken, Task<JobResult>> Do { get; set; } = (_, _, _) => Task.FromResult(new JobResult());
        public TaskCompletionSource<Job> Started { get; private set; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public void Again() => Started = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public Task<JobResult> RunAsync(Job job, Action<string> progress, CancellationToken cancel)
        {
            Started.TrySetResult(job);
            return Do(job, progress, cancel);
        }
    }

    private readonly Handler _handler = new();

    public async ValueTask InitializeAsync()
    {
        Assert.SkipWhen(_kind is null, "AI_TEST_DATABASE is not set. Run tests/ai/jobs.sh");
        var connection = Environment.GetEnvironmentVariable("AI_TEST_CONNECTION")!;
        _database = _kind == "postgresql" ? NpgsqlDataSource.Create(connection) : SqlClientFactory.Instance.CreateDataSource(connection);
        await using var host = NewHost();
        _queue = host.Services.GetRequiredService<JobTable>();
        await SqlAsync("DROP TABLE IF EXISTS ai_jobs");
        await SqlAsync("DROP TABLE IF EXISTS results");
        await SqlAsync("CREATE TABLE results (job varchar(50) NOT NULL)");
        await _queue.SetupAsync(Cancel);
    }

    public async ValueTask DisposeAsync()
    {
        if (_database is not null) await _database.DisposeAsync();
    }

    private async Task<int> SqlAsync(string sql)
    {
        await using var command = _database.CreateCommand();
        command.CommandText = sql;
        return Convert.ToInt32(await command.ExecuteScalarAsync(Cancel), System.Globalization.CultureInfo.InvariantCulture);
    }

    private sealed class Running(IHost host) : IAsyncDisposable
    {
        public IServiceProvider Services => host.Services;
        public Task StartAsync() => host.StartAsync(Cancel);
        public Task StopAsync() => host.StopAsync(Cancel);

        public async ValueTask DisposeAsync()
        {
            await host.StopAsync(CancellationToken.None);
            host.Dispose();
        }
    }

    private Running NewHost(string paused = "false", (string Name, string Value)? more = null)
    {
        var builder = Host.CreateEmptyApplicationBuilder(new HostApplicationBuilderSettings());
        builder.Configuration.AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["Jobs:Poll"] = "00:00:00.1", ["Jobs:Heartbeat"] = "00:00:00.2", ["Jobs:Paused"] = paused,
        });
        if (more is { } setting) builder.Configuration[$"Jobs:{setting.Name}"] = setting.Value;
        builder.Services.AddSingleton<DbDataSource>(_ => new Borrowed(_database));
        builder.Services.AddKeyedSingleton<IJobHandler>("work", _handler);
        builder.Services.AddJobs(builder.Configuration.GetSection("Jobs"), _kind!);
        return new Running(builder.Build());
    }

    /// <summary>A data source that several hosts share, one after the other.</summary>
    private sealed class Borrowed(DbDataSource inner) : DbDataSource
    {
        public override string ConnectionString => inner.ConnectionString;
        protected override DbConnection CreateDbConnection() => inner.CreateConnection();
    }

    private async Task<Guid> EnqueueAsync(string subject = "doc-1", string kind = "work")
    {
        var id = Guid.NewGuid();
        Assert.True(await _queue.EnqueueAsync(id, kind, subject, "anna", cancel: Cancel));
        return id;
    }

    private async Task<JobState> WaitAsync(Guid id, string status)
    {
        using var patience = new CancellationTokenSource(Patience);
        while (true)
        {
            var state = await _queue.GetAsync(id, Cancel);
            if (state?.Status == status) return state;
            if (patience.IsCancellationRequested) Assert.Fail($"The job is '{state?.Status}' with '{state?.Problem}', and should be '{status}'.");
            await Task.Delay(50, Cancel);
        }
    }

    private static Func<DbTransaction, CancellationToken, Task> Save(Guid id) => async (transaction, cancel) =>
    {
        await using var command = transaction.Connection!.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = $"INSERT INTO results (job) VALUES ('{id}')";
        await command.ExecuteNonQueryAsync(cancel);
    };

    [Fact]
    public async Task A_job_is_done_and_its_result_is_saved_with_it()
    {
        var id = await EnqueueAsync();
        var second = Guid.NewGuid();
        Assert.False(await _queue.EnqueueAsync(second, "work", "doc-1", "ben", Save(second), Cancel)); // a second click saves nothing
        Assert.Equal(0, await SqlAsync("SELECT count(*) FROM results"));
        _handler.Do = (job, _, _) => Task.FromResult(new JobResult(Save: Save(job.Id)));
        await using var host = NewHost();
        await host.StartAsync();
        Assert.Equal(("done", null, "anna"), (await WaitAsync(id, "done")) is var state ? (state.Status, state.Problem, state.RequestedBy) : default);
        Assert.Equal(1, await SqlAsync("SELECT count(*) FROM results"));
        Assert.Equal(0, await _queue.RunningAsync(Cancel));
        Assert.True(await _queue.EnqueueAsync(Guid.NewGuid(), "work", "doc-1", "ben", cancel: Cancel)); // now it is possible again
    }

    [Fact]
    public async Task A_failure_has_a_word_from_a_fixed_list_and_saves_nothing()
    {
        await using var host = NewHost();
        await host.StartAsync();
        _handler.Do = (_, _, _) => throw new ModelCallException(CallProblem.Refused, "secret text");
        Assert.Equal("Refused", (await WaitAsync(await EnqueueAsync("a"), "failed")).Problem);
        // The result was written, and then the transaction broke.
        _handler.Do = (job, _, _) => Task.FromResult(new JobResult(Save: async (transaction, cancel) =>
        {
            await Save(job.Id)(transaction, cancel);
            throw new InvalidOperationException("secret text");
        }));
        Assert.Equal("error", (await WaitAsync(await EnqueueAsync("b"), "failed")).Problem);
        Assert.Equal(0, await SqlAsync("SELECT count(*) FROM results"));
    }

    [Fact]
    public async Task A_cancelled_job_stops_and_saves_nothing()
    {
        var stopped = new TaskCompletionSource();
        _handler.Do = async (job, step, cancel) =>
        {
            step("reading");
            try { await Task.Delay(Patience, cancel); } finally { stopped.TrySetResult(); }
            return new JobResult(Save: Save(job.Id));
        };
        await using var host = NewHost();
        await host.StartAsync();
        var id = await EnqueueAsync();
        await _handler.Started.Task.WaitAsync(Patience, Cancel);
        while ((await _queue.GetAsync(id, Cancel))?.Step != "reading") await Task.Delay(50, Cancel); // the progress is visible
        Assert.True(await _queue.CancelAsync(id, Cancel));
        await stopped.Task.WaitAsync(TimeSpan.FromSeconds(5), Cancel);
        Assert.Equal("cancelled", (await WaitAsync(id, "cancelled")).Status);
        Assert.Equal(0, await SqlAsync("SELECT count(*) FROM results"));
    }

    [Fact]
    public async Task An_update_of_the_application_gives_the_job_to_the_next_version()
    {
        _handler.Do = async (_, _, cancel) => { await Task.Delay(Patience, cancel); return new JobResult(); };
        var id = await EnqueueAsync();
        await using (var old = NewHost())
        {
            await old.StartAsync();
            await _handler.Started.Task.WaitAsync(Patience, Cancel);
            await old.StopAsync();
        }
        Assert.Equal("queued", (await _queue.GetAsync(id, Cancel))?.Status);
        _handler.Again();
        _handler.Do = (_, _, _) => Task.FromResult(new JobResult());
        await using var next = NewHost();
        await next.StartAsync();
        Assert.Equal(1, (await _handler.Started.Task.WaitAsync(Patience, Cancel)).Attempts); // the first run did not count
        await WaitAsync(id, "done");
    }

    [Fact]
    public async Task A_job_for_the_next_version_waits_for_it()
    {
        var unknown = await EnqueueAsync("a", "new-kind");
        var known = await EnqueueAsync("b");
        await using var host = NewHost();
        await host.StartAsync();
        await WaitAsync(known, "done");
        Assert.Equal("queued", (await _queue.GetAsync(unknown, Cancel))?.Status);
    }

    [Fact]
    public async Task A_long_step_and_a_short_failure_of_the_database_do_no_harm()
    {
        var attempts = 0;
        _handler.Do = async (job, progress, cancel) =>
        {
            progress(new string('x', 5_000));
            while ((await _queue.GetAsync(job.Id, cancel))?.Step is not { Length: 200 }) await Task.Delay(50, cancel);
            return new JobResult(Save: async (transaction, last) =>
            {
                await Save(job.Id)(transaction, last);
                if (++attempts > 1) return;
                await using var command = transaction.Connection!.CreateCommand();
                (command.Transaction, command.CommandText) = (transaction, "SELECT * FROM no_such_table");
                await command.ExecuteNonQueryAsync(last);
            });
        };
        await using var host = NewHost();
        await host.StartAsync();
        await WaitAsync(await EnqueueAsync(), "done");
        Assert.Equal((2, 1), (attempts, await SqlAsync("SELECT count(*) FROM results")));
    }

    [Theory]
    [InlineData("Heartbeat", "10")] // ten days
    [InlineData("Heartbeat", "00:05:00")]
    [InlineData("Pasued", "true")]
    public async Task A_wrong_setting_stops_the_start(string name, string value)
    {
        await using var host = NewHost(more: (name, value));
        await Assert.ThrowsAnyAsync<Exception>(host.StartAsync);
    }

    [Fact]
    public async Task A_break_takes_no_new_jobs()
    {
        var id = await EnqueueAsync();
        await using var host = NewHost(paused: "true");
        await host.StartAsync();
        await Task.Delay(1_000, Cancel);
        Assert.Equal("queued", (await _queue.GetAsync(id, Cancel))?.Status);
    }

    [Fact]
    public async Task Two_copies_share_the_work_and_do_every_job_once()
    {
        _handler.Do = async (job, _, cancel) => { await Task.Delay(20, cancel); return new JobResult(Save: Save(job.Id)); };
        await using var one = NewHost();
        await using var two = NewHost();
        await Task.WhenAll(one.StartAsync(), two.StartAsync());
        var ids = await Task.WhenAll(Enumerable.Range(0, 30).Select(i => EnqueueAsync($"doc-{i}")));
        foreach (var id in ids) await WaitAsync(id, "done");
        Assert.Equal(30, await SqlAsync("SELECT count(DISTINCT job) FROM results"));
        Assert.Equal(30, await SqlAsync("SELECT count(*) FROM results"));
    }
}
