using System.ClientModel;
using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using Microsoft.Extensions.AI;

namespace AiParts;

/// <summary>
/// How long a call may take in total, with all attempts and pauses. Somebody waits for it, or a job holds a place.
/// PerAttempt ends an attempt that hangs, so that there is time left for the next one.
/// </summary>
public sealed record CallBudget(int Attempts, TimeSpan Total, TimeSpan? PerAttempt = null)
{
    /// <summary>Somebody looks at the screen: one attempt. A second one would only make them wait longer.</summary>
    public static CallBudget Request { get; } = new(1, TimeSpan.FromSeconds(60));

    /// <summary>A job in the background can wait until the service has room again.</summary>
    public static CallBudget Job { get; } = new(4, TimeSpan.FromMinutes(6), TimeSpan.FromMinutes(2));
}

public enum CallProblem
{
    /// <summary>The content filter stopped the question or the answer, or the model does not want to. Trying again gives the same.</summary>
    Refused,
    /// <summary>The answer was cut off, is no valid JSON, or breaks a rule of your own.</summary>
    BadAnswer,
    /// <summary>Too many requests, an error of the service, no connection, or no time left.</summary>
    Unavailable,
    /// <summary>Wrong address, no rights, wrong model. A person has to look.</summary>
    Setup,
    /// <summary>Only in the log: the person closed the page, or the application stops.</summary>
    Cancelled,
}

public sealed class ModelCallException(CallProblem problem, string message, Exception? inner = null) : Exception(message, inner)
{
    public CallProblem Problem { get; } = problem;
}

/// <summary>One line for the log. No text of the user in it, and none of the model.</summary>
public sealed record CallRecord(string Step, string? Model, int Attempts, TimeSpan Time, long? InputTokens, long? OutputTokens, CallProblem? Problem);

/// <summary>Every call to a model goes through here, so that there is one place for retries, time limits, refusals and the log.</summary>
public static class ModelCall
{
    /// <param name="client">A client without retries of its own. Two that retry inside each other multiply the attempts.</param>
    /// <param name="step">A name for the log, with the version of the prompt: "summary-v3".</param>
    /// <param name="system">Your instructions. Nothing from a user or a file.</param>
    /// <param name="data">The data, each piece fenced with <see cref="PromptText.Fence"/>.</param>
    /// <param name="budget">See <see cref="CallBudget"/>.</param>
    /// <param name="check">Says what is wrong with an answer, or null. For rules that a JSON schema cannot express.</param>
    /// <param name="log">Gets one record for each call, also when it failed.</param>
    /// <param name="options">Temperature, longest answer and so on.</param>
    /// <param name="time">Only for tests.</param>
    /// <param name="cancel">Stops the call.</param>
    public static async Task<T> AskAsync<T>(
        IChatClient client, string step, string system, string data, CallBudget budget,
        Func<T, string?>? check = null, Action<CallRecord>? log = null, ChatOptions? options = null,
        TimeProvider? time = null, CancellationToken cancel = default)
    {
        ArgumentOutOfRangeException.ThrowIfLessThan(budget.Attempts, 1);
        time ??= TimeProvider.System;
        var start = time.GetTimestamp();
        using var limit = new CancellationTokenSource(budget.Total, time);
        using var both = CancellationTokenSource.CreateLinkedTokenSource(cancel, limit.Token);
        ChatResponse<T>? response = null;
        CallProblem? problem = null;
        var attempt = 0;
        try
        {
            while (true)
            {
                attempt++;
                TimeSpan pause;
                using var hanging = new CancellationTokenSource(budget.PerAttempt ?? budget.Total, time);
                using var one = CancellationTokenSource.CreateLinkedTokenSource(both.Token, hanging.Token);
                try
                {
                    response = await client.GetResponseAsync<T>(
                        [new ChatMessage(ChatRole.System, system), new ChatMessage(ChatRole.User, data)], options, cancellationToken: one.Token);
                    return Read(response, check);
                }
                catch (Exception error) when (error is not ModelCallException && !both.IsCancellationRequested)
                {
                    var (kind, wait) = Classify(error, time);
                    pause = wait ?? TimeSpan.FromSeconds(2 * Math.Pow(2.5, attempt - 1));
                    if (kind != CallProblem.Unavailable || attempt >= budget.Attempts || time.GetElapsedTime(start) + pause >= budget.Total)
                        throw new ModelCallException(kind, $"{step}: {error.Message}", error);
                }
                await Task.Delay(pause, time, both.Token);
            }
        }
        catch (ModelCallException error)
        {
            problem = error.Problem;
            throw;
        }
        catch (Exception error) when (!cancel.IsCancellationRequested)
        {
            problem = CallProblem.Unavailable;
            throw new ModelCallException(CallProblem.Unavailable, $"{step}: no answer within {budget.Total.TotalSeconds:0} seconds.", error);
        }
        catch (Exception)
        {
            problem = CallProblem.Cancelled;
            throw;
        }
        finally
        {
            log?.Invoke(new CallRecord(step, response?.ModelId, attempt, time.GetElapsedTime(start),
                response?.Usage?.InputTokenCount, response?.Usage?.OutputTokenCount, problem));
        }
    }

    private static T Read<T>(ChatResponse<T> response, Func<T, string?>? check)
    {
        // A refusal comes in three forms: as an error for the question, as an empty answer, and as the words of the model itself.
        if (response.FinishReason == ChatFinishReason.ContentFilter)
            throw new ModelCallException(CallProblem.Refused, "The content filter stopped the answer.");
        if (response.Messages.SelectMany(message => message.Contents).OfType<ErrorContent>().Any())
            throw new ModelCallException(CallProblem.Refused, "The model refused to answer.");
        if (response.FinishReason == ChatFinishReason.Length)
            throw new ModelCallException(CallProblem.BadAnswer, "The answer was cut off. Allow a longer one, or ask for less.");
        if (!response.TryGetResult(out var result) || result is null)
            throw new ModelCallException(CallProblem.BadAnswer, "The answer does not have the form that was asked for.");
        return check?.Invoke(result) is { } wrong ? throw new ModelCallException(CallProblem.BadAnswer, wrong) : result;
    }

    /// <summary>Error codes that mean: not this text. They are part of the message of the error.</summary>
    private static readonly string[] Refusals = ["content_filter", "content_policy_violation", "invalid_prompt"];

    private static (CallProblem Kind, TimeSpan? Wait) Classify(Exception error, TimeProvider time)
    {
        var status = error switch
        {
            ClientResultException fromSdk => fromSdk.Status, // 0: no answer at all
            HttpRequestException fromHttp => (int)(fromHttp.StatusCode ?? 0),
            IOException or TimeoutException or OperationCanceledException => 0, // cancelled here means: this attempt took too long
            _ => -1,
        };
        if (status == 400 && Refusals.Any(code => error.Message.Contains(code, StringComparison.OrdinalIgnoreCase))) return (CallProblem.Refused, null);
        if (status is 0 or (int)HttpStatusCode.RequestTimeout or (int)HttpStatusCode.TooManyRequests or >= 500)
            return (CallProblem.Unavailable, RetryAfter(error, time));
        return (CallProblem.Setup, null);
    }

    /// <summary>Seconds or a date, both are allowed.</summary>
    private static TimeSpan? RetryAfter(Exception error, TimeProvider time)
    {
        if ((error as ClientResultException)?.GetRawResponse() is not { } response || !response.Headers.TryGetValue("Retry-After", out var value) ||
            !RetryConditionHeaderValue.TryParse(value, out var after)) return null;
        var wait = after.Delta ?? after.Date - time.GetUtcNow();
        return wait > TimeSpan.Zero ? wait : TimeSpan.Zero;
    }
}
