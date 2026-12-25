// A small application that uses the parts together. Services and models are in appsettings.json, see docs/ai/configuration.md.
//
//   az login
//   dotnet run --project ai/dotnet/Example -- --environment Development --urls http://localhost:5000
//   curl http://localhost:5000/summary -H "Content-Type: application/json" -d '{"text":"Hello, can you send the offer until Friday?"}'
//
// Jobs need a PostgreSQL database, and are switched on by its connection string. Run it once with --setup to create the tables:
//   ConnectionStrings__Database="Host=localhost;Username=postgres;Password=..."
using System.Data.Common;
using System.Security.Claims;
using System.Threading.RateLimiting;
using AiParts;
using Example;
using Microsoft.Extensions.AI;
using Npgsql;

var builder = WebApplication.CreateBuilder(args);
builder.Services.AddAi(builder.Configuration.GetSection("Ai"));
builder.Services.AddProblemDetails();

// One person cannot use up the budget of everybody. Each copy of the application counts for itself.
builder.Services.AddRateLimiter(limiter =>
{
    limiter.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    limiter.AddPolicy("ai", context => RateLimitPartition.GetFixedWindowLimiter(Name(context.User),
        _ => new FixedWindowRateLimiterOptions { PermitLimit = 20, Window = TimeSpan.FromMinutes(1) }));
});

var database = builder.Configuration.GetConnectionString("Database");
if (!string.IsNullOrEmpty(database))
{
    builder.Services.AddSingleton<DbDataSource>(NpgsqlDataSource.Create(database));
    builder.Services.AddJobs(builder.Configuration.GetSection("Jobs"), "postgresql");
    builder.Services.AddKeyedScoped<IJobHandler, SummaryJob>(SummaryJob.Kind);
}

var app = builder.Build();
if (args.Contains("--setup"))
{
    await app.Services.GetRequiredService<JobTable>().SetupAsync();
    await using var command = app.Services.GetRequiredService<DbDataSource>().CreateCommand(SummaryJob.Table);
    await command.ExecuteNonQueryAsync();
    return;
}

app.UseRateLimiter();

// It does not ask the model. A model that is busy is no reason to start the application again.
app.MapGet("/health", () => "ok");

// Everything that costs money: a switch for bad days, and the limit.
var ai = app.MapGroup("").RequireRateLimiting("ai").AddEndpointFilter(async (context, next) =>
    context.HttpContext.RequestServices.GetRequiredService<IConfiguration>().GetValue("Features:Summary", true)
        ? await next(context)
        : Results.Problem("This feature is switched off at the moment.", statusCode: 503));

// Somebody waits: one call, and an answer that says what they can do.
ai.MapPost("/summary", async (Mail mail, [FromKeyedServices("writer")] IChatClient model, ILogger<Mail> logger, CancellationToken cancel) =>
{
    if (mail.Problem is { } problem) return problem;
    try
    {
        return Results.Ok(await Summaries.WriteAsync(model, mail.Text!, CallBudget.Request, logger, cancel));
    }
    catch (ModelCallException error)
    {
        logger.Failed(error);
        return error.Problem switch
        {
            CallProblem.Refused => Results.Problem("This text was refused. Please change it.", statusCode: 422),
            CallProblem.Unavailable => Results.Problem("The service is busy. Try again in a minute.", statusCode: 503),
            _ => Results.Problem("This did not work, and we have been told.", statusCode: 502),
        };
    }
});

// It takes longer: write it down, answer at once, and show the progress.
if (!string.IsNullOrEmpty(database))
{
    ai.MapPost("/jobs", async (Mail mail, ClaimsPrincipal person, JobTable queue, CancellationToken cancel) =>
    {
        if (mail.Problem is { } problem) return problem;
        var id = Guid.NewGuid();
        await queue.EnqueueAsync(id, SummaryJob.Kind, id.ToString(), Name(person), (transaction, stop) => SummaryJob.SaveMailAsync(transaction, id, mail.Text!, stop), cancel);
        return Results.Accepted($"/jobs/{id}", new { id });
    });

    app.MapGet("/jobs/{id:guid}", async (Guid id, ClaimsPrincipal person, DbDataSource data, JobTable queue, CancellationToken cancel) =>
        await queue.GetAsync(id, cancel) is { } job && job.RequestedBy == Name(person)
            ? Results.Ok(new { job.Status, job.Step, job.Problem, Summary = await SummaryJob.ReadAsync(data, id, cancel) })
            : Results.NotFound());

    app.MapDelete("/jobs/{id:guid}", async (Guid id, ClaimsPrincipal person, JobTable queue, CancellationToken cancel) =>
        await queue.GetAsync(id, cancel) is { } job && job.RequestedBy == Name(person) && await queue.CancelAsync(id, cancel)
            ? Results.NoContent()
            : Results.NotFound());
}

app.Run();

// There is no sign-in in this example, so everybody is "nobody". In your application add one, and .RequireAuthorization() to each address.
static string Name(ClaimsPrincipal person) => person.Identity?.Name ?? "nobody";
