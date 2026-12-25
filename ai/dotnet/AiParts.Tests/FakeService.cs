using System.ClientModel;
using System.ClientModel.Primitives;
using System.Net;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.AI;
using OpenAI;

namespace AiParts.Tests;

/// <summary>A real HTTP server on this computer that answers like the service, and the real client that talks to it.</summary>
internal sealed class FakeService : IDisposable
{
    private readonly HttpListener _listener;

    public FakeService(params (int Status, string Body, string? RetryAfter)[] replies)
    {
        int port;
        (_listener, port) = Listen();
        Address = new Uri($"http://127.0.0.1:{port}/openai/v1/");
        _ = Serve(replies);
        Client = new OpenAIClient(new ApiKeyCredential("test"), new OpenAIClientOptions
        {
            Endpoint = Address, RetryPolicy = new ClientRetryPolicy(0),
        }).GetChatClient("test-model").AsIChatClient();
    }

    public Uri Address { get; }
    public IChatClient Client { get; }
    public int Requests { get; private set; }
    public string LastRequest { get; private set; } = "";
    public string? LastAuthorization { get; private set; }

    public static (int, string, string?) Reply(string? text, string finish = "stop", string? refusal = null) => (200, JsonSerializer.Serialize(new
    {
        id = "1", @object = "chat.completion", created = 1, model = "test-model",
        choices = new[] { new { index = 0, finish_reason = finish, message = new { role = "assistant", content = text, refusal } } },
        usage = new { prompt_tokens = 11, completion_tokens = 5, total_tokens = 16 },
    }), null);

    private async Task Serve((int Status, string Body, string? RetryAfter)[] replies)
    {
        while (_listener.IsListening)
        {
            HttpListenerContext context;
            try { context = await _listener.GetContextAsync(); } catch (Exception) { return; }
            LastAuthorization = context.Request.Headers["Authorization"];
            using (var reader = new StreamReader(context.Request.InputStream)) LastRequest = await reader.ReadToEndAsync();
            var (status, body, retryAfter) = replies[Math.Min(Requests++, replies.Length - 1)];
            if (status == 0) continue; // never answers
            context.Response.StatusCode = status;
            context.Response.ContentType = "application/json";
            if (retryAfter is not null) context.Response.Headers["Retry-After"] = retryAfter;
            context.Response.Close(Encoding.UTF8.GetBytes(body), true);
        }
    }

    /// <summary>Another program can take the port between the two steps, so try again.</summary>
    private static (HttpListener, int) Listen()
    {
        for (var attempt = 1; ; attempt++)
        {
            var (listener, port) = (new HttpListener(), FreePort());
            listener.Prefixes.Add($"http://127.0.0.1:{port}/");
            try
            {
                listener.Start();
                return (listener, port);
            }
            catch (HttpListenerException) when (attempt < 5) { }
        }
    }

    private static int FreePort()
    {
        using var socket = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
        socket.Start();
        return ((IPEndPoint)socket.LocalEndpoint).Port;
    }

    public void Dispose()
    {
        _listener.Close();
        Client.Dispose();
    }
}
